| Puyo Puyo 2 (Mega Drive) 4-player link over the Model 1 EXT port.
|
| Replaces the arcade CN4 mailbox pump with a nibble handshake on $A10007:
| D0-D3 data (straight), TH out = strobe, TR in = peer strobe (TH/TR crossed).
| The arcade packet layer (parser, builder, ring helpers) is copied from the
| C2 program by build.py and sits after this code (see the c2_* symbols).
|
| Wire protocol (all lines idle high, no peer reads TH=TR=1):
|  election, paced by VBlank: TH low = present. The first console to go
|   present becomes master; the second holds TH low for 3 frames, then raises
|   it as its ack. No ack within 60 frames (both masters): both hold TH low
|   8 more frames, so neither reads the other's release as an ack, then back
|   off at random. Every other way into the election (boot, any drop) first
|   keeps TH high longer than the stall limit, so a still-linked peer always
|   times out and both start the election clean.
|  transport, polled: owner drives D and sends [credit][n][n bytes], each byte
|   high nibble first; a nibble is put on D, then TH toggles; the receiver
|   reads D and toggles its TH as ack. After the last byte the owner releases
|   D and toggles TH once more to pass the turn. credit = sender's free RX
|   ring space, n <= min(32, credit, pending TX).

	.equ	IO_DATA,  0xa10007
	.equ	IO_CTRL,  0xa1000d
	.equ	CTRL_RX,  0x40		| TH out, D0-D3 and TR in
	.equ	CTRL_TX,  0x4f		| TH and D0-D3 out, TR in

| arcade link RAM (same addresses as C2)
	.equ	LINKFLAG, 0xffa500	| bit7 established, $81 master / $82 slave
	.equ	REQFLAGS, 0xffa502
	.equ	WATCHDOG, 0xffa504
	.equ	SEQTX,    0xffa511
	.equ	SEQRX,    0xffa515
	.equ	RXHDR,    0xffa516
	.equ	TXHEAD,   0xffa520	| enqueue index (word, byte value)
	.equ	TXTAIL,   0xffa522	| drain index
	.equ	TXCOUNT,  0xffa524	| pending (word, max 255)
	.equ	RXHEAD,   0xffa528	| fill index
	.equ	RXTAIL,   0xffa52a	| parser index
	.equ	RXCOUNT,  0xffa52c	| pending (word, max 255)
	.equ	TCB_RX,   0xffa580	| arcade task: handshake, then RX parser
	.equ	TCB_TX,   0xffa5c0	| arcade task: packet builder
	.equ	TXRING,   0xffa800
	.equ	RXRING,   0xffa900

| driver state, free in both C2 and MD
	.equ	L_STATE,  0xffa560	| election state, see vbl_*
	.equ	L_LOCK,   0xffa561	| bit7: poll running
	.equ	L_TH,     0xffa562	| our TH level, 0/1
	.equ	L_LASTIN, 0xffa563	| last TR level seen
	.equ	L_TIMER,  0xffa564	| word
	.equ	L_PHASE,  0xffa566	| 0-2 send credit/count/body, 4-6 receive, 7 wait turn
	.equ	L_NIB,    0xffa567	| 0 high nibble next, 1 low
	.equ	L_CNT,    0xffa568	| body bytes left
	.equ	L_BYTE,   0xffa569
	.equ	L_CREDIT, 0xffa56a	| peer's free RX space
	.equ	L_PROG,   0xffa56b	| set by poll on progress, cleared per frame
	.equ	L_WAIT,   0xffa56c	| sender waiting for ack
	.equ	L_DROP,   0xffa56d	| link dropped, task runner restarts the tasks
	.equ	L_STALL,  0xffa56e	| word, frames without progress
	.equ	L_SPIN,   0xffa570	| byte, idle-loop counter, backoff entropy
| $ffa571: the copied settings task's done byte (build.py PATCHES)

	.equ	ST_PRESENT, 1
	.equ	ST_MWAIT,   2
	.equ	ST_MACK,    3
	.equ	ST_SLAVE,   4
	.equ	ST_LINK,    5
	.equ	ST_BACKOFF, 6
	.equ	ST_KILL,    7		| stalled or out of step: drop once the poll is out
	.equ	ST_COLLIDE, 8		| both claimed master: hold TH low, then back off

	.equ	STALL_MAX, 240		| 4 s without a nibble = link down
	.equ	QUIET,     STALL_MAX+30	| TH high this long before any re-election
	.equ	HINT_LINES, 16		| line interrupt poll interval (VDP reg 10 + 1)

| MD game routines (scheduler matches C2 $a414-$a548)
	.equ	MD_INSTALL, 0x8a54	| C2 $a46e: a1 = TCB, a2 = routine
	.equ	MD_VDPCNT,  0xc00008	| HV counter, backoff entropy

	.text
| fixed entry table, build.py patches the game to call these
	bra.w	boot_hook		| +0  replaces bsr $3c2; andi #$f8ff,sr at $308
	bra.w	waitvbl_hook		| +4  replaces the VBlank wait at $376
	bra.w	vbl_hook		| +8  replaces jsr $1b0fe at $750
	bra.w	tasks_pre		| +12 replaces lea $ffd000,a0 at $89b2
	bra.w	tasks_post		| +16 replaces the $ffa184 call at $89ec
	bra.w	link_restart		| +20 C2 parser's link-down exit ($181ea)
c2_rts:					| +24 C2 $18812, early exits of the parser
	rts

| C2 $16ce credit check for the copied arcade code: carry clear = a credit
| is there (free play)
free_play:
	andi.b	#0xfe,ccr
	rts

boot_hook:
	jsr	0x3c2			| game init (clears RAM)
	bsr	link_init
	andi.w	#0xf8ff,sr
	rts

| main loop VBlank wait: poll the link while idle
waitvbl_hook:
	move.l	d7,-(sp)
1:	moveq	#64,d7
	bsr	link_poll
	addq.b	#1,L_SPIN
	tst.w	0xffa060
	beq	1b
	clr.w	0xffa060
	move.l	(sp)+,d7
	rts

vbl_hook:
	jsr	0x1b0fe
	move.w	#0x8a00+HINT_LINES-1,0xc00004	| the game's VDP setup ($dc4) resets both
	bset	#4,0xfff000		| reg 0 shadow: HInt on from the next VBlank
	bsr	link_vbl
	moveq	#8,d7
	bra	link_poll

| line interrupt (vector $70, was an rtr stub): poll every HINT_LINES lines, so
| bytes move while the game is busy and not only when both consoles idle at once
| Fast exit while only waiting on the peer (TR unchanged and nothing of ours to
| put on D): most busy-time interrupts, at about 40% of a link_poll call.
hint_hook:
	move.l	d7,-(sp)
	moveq	#0x20,d7
	and.b	IO_DATA,d7
	lsr.b	#5,d7			| d7 = TR
	cmp.b	L_LASTIN,d7
	bne	1f			| TR moved: work to do
	cmpi.b	#4,L_PHASE
	bcc	2f			| receiving or waiting for the turn: nothing new
	tst.b	L_WAIT
	bne	2f			| sender, no ack yet
1:	moveq	#4,d7
	bsr	link_poll
2:	move.l	(sp)+,d7
	rte

| C2 runs TCB_RX before the task table and TCB_TX after it ($a38e, $a400)
tasks_pre:
	tst.b	L_DROP
	beq	1f
	clr.b	L_DROP
	bsr	tasks_reset
1:	bsr	lost_check
	lea	TCB_RX,a0
	bsr	run_tcb
	lea	0xffd000,a0
	rts

tasks_post:
	move.l	0xffa184,d0
	beq	1f
	movea.l	d0,a0
	jsr	(a0)
1:	tst.b	L_PULL		| join_check's answer unconfirmed for 256 frames: drop it
	beq	4f
	addq.b	#1,L_PULLT
	bne	4f
	clr.b	L_PULL
4:	tst.b	L_LEAVE		| match_end_input's last message is out: leave 4P
	beq	3f
	btst	#2,REQFLAGS
	bne	3f
	clr.b	L_LEAVE
	move.w	#0x0202,0xffa142
	bsr	opts_restore
| The arcade code queues some game messages (e.g. the ready screen's $78)
| in every mode; only linked 4P may send them. Packet bits 2-5 are those
| messages; the heartbeat and status bits stay.
3:	cmpi.b	#4,0xffa142
	beq	2f
	tst.l	L_SIGNTCB		| the mode menu talks before 4P starts
	bne	2f
	tst.b	L_PULL			| and join_check's answer from a 1P game
	bne	2f
	andi.b	#0xc3,REQFLAGS
2:	lea	TCB_TX,a0
run_tcb:
	tst.b	(a0)
	beq	1f
	movea.l	2(a0),a1
	jmp	(a1)
1:	rts

| C2 $181ea-$18230 minus the mailbox: clear both TCBs, restart TCB_RX
tasks_reset:
	lea	TCB_RX,a0
	moveq	#31,d0
1:	clr.l	(a0)+
	dbra	d0,1b
	lea	TCB_RX,a1
	lea	link_task,a2
	jmp	MD_INSTALL

| C2 parser gave up (watchdog or bad sequence): drop the wire link too
link_restart:
	move.w	sr,-(sp)
	ori.w	#0x700,sr
	bsr	wire_drop
	move.w	(sp)+,sr
	bra	tasks_reset

link_init:
	move.w	sr,-(sp)
	ori.w	#0x700,sr
	clr.b	L_LOCK
	clr.b	L_DROP
	clr.w	LINKFLAG		| also after a soft reset (RAM kept)
	clr.b	L_LEAVE
	clr.l	L_SIGNTCB		| a soft reset on the mode menu leaves it stale
	move.w	#QUIET,d0		| a peer still linked to our old self must time out
	bsr	wire_idle
	move.w	(sp)+,sr
	bra	tasks_reset

| TCB_RX routine: wait for the wire, then run the C2 parser loop.
| The VBlank side already reset the rings and set LINKFLAG.
link_task:
	tst.b	LINKFLAG
	bpl	1f
	lea	TCB_TX,a1
	lea	c2_builder,a2
	jsr	MD_INSTALL
	jmp	c2_parser
1:	rts

| ---- VBlank: election, stall watchdog --------------------------------
link_vbl:
	moveq	#0,d0
	move.b	L_STATE,d0
	add.w	d0,d0
	move.w	vbl_tab(pc,d0.w),d0
	jmp	vbl_tab(pc,d0.w)
vbl_tab:
	.word	vbl_ret-vbl_tab, vbl_present-vbl_tab, vbl_mwait-vbl_tab
	.word	vbl_mack-vbl_tab, vbl_slave-vbl_tab, vbl_link-vbl_tab
	.word	vbl_backoff-vbl_tab, vbl_kill-vbl_tab, vbl_collide-vbl_tab

| returns d1 = TR level 0/1
read_tr:
	moveq	#0x20,d1
	and.b	IO_DATA,d1
	lsr.b	#5,d1
	rts

vbl_present:
	move.b	#CTRL_RX,IO_CTRL	| also undoes a stray write from a dying poll
	bsr	read_tr
	bsr	th_low
	tst.b	d1
	bne	1f
	move.w	#3,L_TIMER		| peer already present: slave
	move.b	#ST_SLAVE,L_STATE
	rts
1:	move.b	#ST_MWAIT,L_STATE
	rts

vbl_mwait:
	bsr	read_tr
	tst.b	d1
	bne	vbl_ret
	clr.w	L_TIMER
	move.b	#ST_MACK,L_STATE
vbl_ret:
	rts

vbl_mack:
	bsr	read_tr
	tst.b	d1
	beq	1f
	move.b	#1,L_LASTIN		| slave acked: we own the bus
	move.b	#CTRL_TX,IO_CTRL
	clr.b	L_PHASE
	move.b	#0x81,d0
	bra	link_up
1:	addq.w	#1,L_TIMER
	cmpi.w	#60,L_TIMER
	bcs	vbl_ret
	move.w	#8,L_TIMER		| both claimed master
	move.b	#ST_COLLIDE,L_STATE
	rts

vbl_collide:
	subq.w	#1,L_TIMER
	bne	vbl_ret
	moveq	#31,d0			| both are past their timeout now
	and.b	MD_VDPCNT+1,d0
	add.b	L_SPIN,d0
	andi.w	#31,d0
	addq.w	#8,d0
	bra	wire_idle

vbl_slave:
	subq.w	#1,L_TIMER
	bne	vbl_ret
	bsr	th_high			| ack
	clr.b	L_LASTIN		| master's TH is low
	move.b	#4,L_PHASE
	move.b	#0x82,d0
	bra	link_up

vbl_backoff:
	subq.w	#1,L_TIMER
	bne	vbl_ret
	move.b	#ST_PRESENT,L_STATE
	rts

vbl_link:
	tst.b	L_PROG
	beq	1f
	clr.b	L_PROG
	clr.w	L_STALL
	rts
1:	addq.w	#1,L_STALL
	cmpi.w	#STALL_MAX,L_STALL
	bcs	vbl_ret
	move.b	#ST_KILL,L_STATE	| the idle poll stops at its next step
	rts

vbl_kill:
	tst.b	L_LOCK
	bmi	vbl_ret			| poll still finishing its step
	bsr	wire_drop
	st	L_DROP
	rts

| d0 = backoff frames before trying again
wire_idle:
	move.b	#CTRL_RX,IO_CTRL
	bsr	th_high
	move.w	d0,L_TIMER
	move.b	#ST_BACKOFF,L_STATE
	rts

wire_drop:
	clr.w	LINKFLAG
	move.w	#QUIET,d0
	bra	wire_idle

th_low:
	clr.b	L_TH
	move.b	#0x00,IO_DATA
	rts
th_high:
	move.b	#1,L_TH
	move.b	#0x40,IO_DATA
	rts

| d0 = $81/$82. C2 $181ea-$1820c ring reset plus $18352-$1836e success
| path, done here so no byte moves before the rings are clean.
link_up:
	clr.w	TXHEAD
	clr.w	TXTAIL
	clr.w	TXCOUNT
	clr.w	RXHEAD
	clr.w	RXTAIL
	clr.w	RXCOUNT
	clr.b	SEQTX
	clr.b	SEQRX
	clr.w	RXHDR
	clr.b	REQFLAGS
	clr.w	WATCHDOG
	clr.b	RXSLOT7			| rule messages: may arrive before the slave asks
	clr.b	RXSLOT4
	clr.b	RXSLOT9
	clr.b	RXSLOT10
	clr.b	RXSLOT14
	clr.w	RXSLOT5			| and the other console's pads, until its next message
	clr.b	L_SENT			| the menu sends its ready state again
	clr.b	L_STEP
	clr.b	L_LEAVE
	clr.b	L_PULL
	clr.b	L_PADS
	clr.b	L_CURSOR
	clr.b	L_NIB
	clr.b	L_WAIT
	clr.b	L_CREDIT		| until the peer's first frame
	clr.b	L_PROG
	clr.w	L_STALL
	move.b	#ST_LINK,L_STATE
	move.b	d0,LINKFLAG
	tst.b	L_PHASE
	beq	start_byte		| master: first header byte
	rts

| ---- transport poll: d7 = max steps; never waits -----------------------
link_poll:
	cmpi.b	#ST_LINK,L_STATE
	bne	9f
	bset	#7,L_LOCK		| VBlank may interrupt the idle poll
	bne	9f
	movem.l	d0-d2/a0-a1,-(sp)
	lea	IO_DATA,a0
poll_loop:
	subq.w	#1,d7
	bmi	poll_exit
	cmpi.b	#ST_LINK,L_STATE
	bne	poll_exit
	moveq	#0x20,d1
	and.b	(a0),d1
	lsr.b	#5,d1			| d1 = TR
	cmpi.b	#4,L_PHASE
	bcc	rx_step
| sender
	tst.b	L_WAIT
	beq	2f
	cmp.b	L_LASTIN,d1
	beq	poll_exit		| no ack yet
	move.b	d1,L_LASTIN
	clr.b	L_WAIT
	st	L_PROG
	bchg	#0,L_NIB
	beq	poll_loop		| high nibble acked
	bsr	next_byte		| low nibble acked
	bra	poll_loop
2:	move.b	L_BYTE,d0
	tst.b	L_NIB
	bne	3f
	lsr.b	#4,d0
3:	andi.b	#0x0f,d0
	move.b	L_TH,d2
	lsl.b	#6,d2
	or.b	d2,d0
	move.b	d0,(a0)			| data first
	bchg	#6,d0
	move.b	d0,(a0)			| then the strobe
	bchg	#0,L_TH
	st	L_WAIT
	bra	poll_loop
poll_exit:
	movem.l	(sp)+,d0-d2/a0-a1
	bclr	#7,L_LOCK
9:	rts

rx_step:
	cmp.b	L_LASTIN,d1
	beq	poll_exit		| nothing new
	move.b	d1,L_LASTIN
	st	L_PROG
	cmpi.b	#7,L_PHASE
	bne	1f
	move.b	#CTRL_TX,(IO_CTRL-IO_DATA,a0)	| turn passed to us
	clr.b	L_PHASE
	bsr	start_byte
	bra	poll_loop
1:	moveq	#0x0f,d0
	and.b	(a0),d0			| re-read: D settled before the strobe
	bchg	#0,L_TH			| ack
	move.b	L_TH,d2
	lsl.b	#6,d2
	move.b	d2,(a0)
	bchg	#0,L_NIB
	bne	2f
	lsl.b	#4,d0
	move.b	d0,L_BYTE
	bra	poll_loop
2:	or.b	L_BYTE,d0		| full byte in d0
	move.b	L_PHASE,d2
	subq.b	#5,d2
	bcs	3f
	beq	4f
	lea	RXRING,a1		| phase 6: body byte
	move.w	RXHEAD,d2
	move.b	d0,(a1,d2.w)
	addq.b	#1,RXHEAD+1
	addq.w	#1,RXCOUNT
	subq.b	#1,L_CNT
	bne	poll_loop
	bra	5f
3:	move.b	d0,L_CREDIT		| phase 4
	addq.b	#1,L_PHASE
	bra	poll_loop
4:	move.b	d0,L_CNT		| phase 5
	beq	5f
	cmpi.w	#32,d0
	bhi	6f			| over 32: wire out of step
	move.w	#255,d2
	sub.w	RXCOUNT,d2
	cmp.w	d2,d0
	bhi	6f			| more than our free space
	addq.b	#1,L_PHASE
	bra	poll_loop
6:	move.b	#ST_KILL,L_STATE	| VBlank drops the link
	bra	poll_loop
5:	move.b	#7,L_PHASE
	bra	poll_loop

| sender: a byte finished, move to the next one
next_byte:
	cmpi.b	#2,L_PHASE
	beq	1f
	addq.b	#1,L_PHASE
	bra	start_byte
1:	tst.b	L_CNT
	bne	start_byte
	move.b	#CTRL_RX,IO_CTRL	| body done: release D, pass the turn
	bchg	#0,L_TH
	move.b	L_TH,d0
	lsl.b	#6,d0
	move.b	d0,IO_DATA
	move.b	#4,L_PHASE
	rts

| sender: load L_BYTE for the current phase
start_byte:
	move.b	L_PHASE,d0
	subq.b	#1,d0
	bcs	2f
	beq	3f
	lea	TXRING,a1		| body
	move.w	TXTAIL,d0
	move.b	(a1,d0.w),L_BYTE
	addq.b	#1,TXTAIL+1
	subq.w	#1,TXCOUNT
	subq.b	#1,L_CNT
	rts
2:	move.w	#255,d0			| credit = free RX space
	sub.w	RXCOUNT,d0
	move.b	d0,L_BYTE
	rts
3:	move.w	TXCOUNT,d0		| count
	cmpi.w	#32,d0
	bls	4f
	moveq	#32,d0
4:	cmp.b	L_CREDIT,d0
	bls	5f
	move.b	L_CREDIT,d0
5:	move.b	d0,L_BYTE
	move.b	d0,L_CNT
	bne	6f
	move.b	#2,L_PHASE		| empty frame: body phase ends at once
6:	rts

| MD $653a, the centre-panel Carbuncle's start: d0 = its position table index
| * 8. As C2 $7f02-$7f20 (the MD port dropped the 4P case): 3P / 4P use entry 3,
| on the bar above the 3P / 4P mini fields instead of on their floor.
carby_pos:
	moveq	#0,d0
	move.b	0xffa130,d0
	andi.b	#3,d0
	cmpi.b	#1,d0
	bne	1f
	cmpi.b	#2,0xffa142
	beq	1f
	moveq	#3,d0
1:	lsl.b	#3,d0
	rts

| MD $4ae4 (moveq #4,d2; cmpi.b #5,$ff480e): C2 $6358-$637c in linked 4P
| starts the arcade task that sends the master's piece table and level to
| the slave ($64b2); the slave returns without generating its own table.
| Otherwise the MD's own colour count check runs as before.
	.equ	MD_ALLOC, 0x89fa	| C2 $a414: a1 = routine, new TCB in a1
handicap_hook:
	cmpi.b	#4,0xffa142
	bne	1f
	lea	c2_settings,a1		| not C2's st $ffa055: the MD script does not wait for it
	jsr	MD_ALLOC
	cmpi.b	#0x82,LINKFLAG
	bne	1f
	rts				| slave: the master's table arrives over the link
1:	moveq	#4,d2
	cmpi.b	#5,0xff480e
	jmp	0x4aee			| bcs.b $4b02 uses these flags

| MD $4ad2 (lea $4bee(pc),a2; bsr $4bf6), entry of the round's colour setup:
| C2 $6338 first resets the peer's slot 8 message, so last round's $78 cannot
| start this round. The MD has no script hold to keep the consoles in step here,
| so the other console's level select may already have sent this round's $28
| (its levels, for the 3P / 4P curry icons): that one stays.
round_hook:
	cmpi.b	#0x28,0xffa7b0
	beq	1f
	clr.b	0xffa7b0
	move.b	#0x22,0xffa7b1
1:	lea	0x4bee,a2
	jsr	0x4bf6
	jmp	0x4ada

| This console's levels for the $28 (C2 level select $5350 / $5422, build.py
| PATCHES) and the $38 that carries them on. The arcade script holds the level
| select until the master's settings $26 is out; the MD does not, so a $26 can
| take the mailbox after the $28: a cursor move would then go out as a $26 and
| the $38 (C2 $d468) with the $26's argument as the levels.
	.equ	L_LEVELS, 0xffa7d4
lv_init:			| d0 = both levels, $28 already in the mailbox
	move.b	d0,L_LEVELS
	move.b	d0,MSG+1
	rts
lv_move:			| d0 = new level in place, d1 = mask of the other player's
	and.b	d1,L_LEVELS
	or.b	d0,L_LEVELS
	cmpi.b	#0x28,MSG
	beq	1f
	btst	#2,REQFLAGS		| another message still waiting: the $38 brings the levels
	bne	2f
	move.b	#0x28,MSG
1:	move.b	L_LEVELS,MSG+1
2:	rts
send_38:
	move.b	#0x38,MSG
	move.b	L_LEVELS,MSG+1
	rts

| MD-only rule select: the master's choice counts. Replaces the script's call
| of MD $16a20 (cursor $ffa05a -> rule $ffa105, board $ffa108) after the rule
| select screen. The master sends its cursor as message slot 7 (unused by the
| arcade); the slave re-runs this call every frame until it arrives.
	.equ	CURSOR,   0xffa05a
	.equ	MSG,      0xffa530
	.equ	RXSLOT7,  0xffa7ae	| peer's slot 7 message and argument
	.equ	SCRIPT_PC, 0xffa050
	.equ	SCRIPT_STOP, 0xffa056
rule_hook:
	cmpi.b	#4,0xffa142
	bne	9f
	tst.b	LINKFLAG
	bpl	9f
	cmpi.b	#0x82,LINKFLAG
	beq	2f
	bsr	cursor_send		| master: the confirm from rule_input goes first
	tst.b	L_CURSOR
	bne	8f
	btst	#2,REQFLAGS		| the message mailbox must be free
	bne	8f
	tst.b	L_STEP
	bne	1f
	move.b	#0x07,MSG		| step 0: rule
	move.b	CURSOR,MSG+1
	bset	#2,REQFLAGS
	st	L_STEP
	bra	8f
1:	clr.b	L_STEP			| step 1: match options
	moveq	#0x1e,d0
	tst.b	OPT_SOUSAI
	beq	3f
	moveq	#0x3e,d0		| bit 5: SOUSAI on
3:	move.b	d0,MSG
	bsr	opts_pack
	move.b	d0,MSG+1
	bset	#2,REQFLAGS
	bra	9f
2:	moveq	#0x0f,d0		| slave: wait for slot 7 (rule) and slot 14 (options)
	and.b	RXSLOT7,d0
	cmpi.b	#7,d0
	bne	8f
	moveq	#-0x21,d0		| $1e / $3e
	and.b	RXSLOT14,d0
	cmpi.b	#0x1e,d0
	bne	8f
	move.b	RXSLOT7+1,CURSOR
	clr.b	RXSLOT7
	bsr	opts_apply
9:	clr.b	RXSLOT4			| leftovers of the rule screen
	clr.b	RXSLOT9
	clr.b	L_PADS
	jmp	0x16a20
8:	subq.l	#6,SCRIPT_PC		| run this call op again next frame
	st	SCRIPT_STOP
	rts

| MD options that change play, master's for the match: MARGIN TIME index
| ($ff4803), match type ($ff4812: 1 SENSYU = first to N wins, 0 POINT; copied
| to $ffa11c), RENSA SIBARI ($ff4817), SOUSAI ($ff480c, ON / OFF). Slot 14:
| message $1e, | $20 with SOUSAI on; argument margin<<4 | rensa<<1 | match.
| The slave keeps its own in L_OPTBAK / L_SOUBAK, put back when it leaves
| linked play (opts_restore).
	.equ	OPT_MARGIN, 0xff4803
	.equ	OPT_MATCH,  0xff4812
	.equ	OPT_RENSA,  0xff4817
	.equ	OPT_SOUSAI, 0xff480c
	.equ	L_SOUBAK, 0xffa7d3	| slave: own SOUSAI
	.equ	RXSLOT14, 0xffa7bc
	.equ	L_STEP,   0xffa576	| rule_hook: rule sent, options next
	.equ	L_OPTBAK, 0xffa577	| slave: own margin, match, rensa, then $ff = saved
opts_pack:
	move.b	OPT_MARGIN,d0
	lsl.b	#3,d0
	or.b	OPT_RENSA,d0
	add.b	d0,d0
	or.b	OPT_MATCH,d0
	rts
| the master's slot 14 message (consumed) -> the options
opts_apply:
	tst.b	L_OPTBAK+3
	bne	1f
	move.b	OPT_MARGIN,L_OPTBAK
	move.b	OPT_MATCH,L_OPTBAK+1
	move.b	OPT_RENSA,L_OPTBAK+2
	move.b	OPT_SOUSAI,L_SOUBAK
	st	L_OPTBAK+3
1:	move.b	RXSLOT14,d1		| $1e / $3e (rule_hook checked) -> SOUSAI 0 / 1
	lsr.b	#5,d1
	move.b	d1,OPT_SOUSAI
	move.b	RXSLOT14+1,d0
	clr.b	RXSLOT14
	moveq	#1,d1
	and.b	d0,d1
	move.b	d1,OPT_MATCH
	moveq	#0x0e,d1
	and.b	d0,d1
	lsr.b	#1,d1
	move.b	d1,OPT_RENSA
	lsr.b	#4,d0
	move.b	d0,OPT_MARGIN
	rts
opts_restore:
	tst.b	L_OPTBAK+3
	beq	1f
	move.b	L_OPTBAK,OPT_MARGIN
	move.b	L_OPTBAK+1,OPT_MATCH
	move.b	L_OPTBAK+2,OPT_RENSA
	move.b	L_SOUBAK,OPT_SOUSAI
	clr.b	L_OPTBAK+3
	movem.l	d0-d2/a1-a2,-(sp)
	jsr	0x1806			| MD: save block checksum and backup copy
	movem.l	(sp)+,d0-d2/a1-a2
1:	rts

| MD $2862 (movea.l d1,a2; bsr $1476), GAME OPTION page text, d0 = page * 4:
| the first page (its list now ends with the credit line, build.py) gets the
| X icon at tile $0f4 first.
option_page:
	movea.l	d1,a2
	tst.w	d0
	bne	2f
	movem.l	d0/a0,-(sp)
	move.w	sr,-(sp)
	ori.w	#0x700,sr
	move.l	#0x40000000+((0x0f4*32&0x3fff)<<16)+(0x0f4*32>>14),0xc00004	| VRAM write
	lea	credit_tile,a0
	moveq	#8-1,d0
1:	move.l	(a0)+,0xc00000
	dbra	d0,1b
	move.w	(sp)+,sr
	movem.l	(sp)+,d0/a0
2:	jmp	0x1476			| the MD's text routine; returns to $2868

credit_tile:
	.incbin	"credit.bin"

| End of the slave's settings task (C2 $65b4 jmp $a4d2): the MD may have
| filled a piece queue before the master's table arrived. Fill those again
| from the start of the synced table, like MD $4ce0-$4d12.
	.equ	MD_FETCH, 0x4c5c	| d0/d1 = next pair; a0 = player task, a1 = queue
	.equ	MD_ENDTASK, 0x8ab8	| C2 $a4d2: end the running task
slave_done:
	move.l	a0,-(sp)		| our TCB: MD_ENDTASK clears whatever a0 points at
	lea	0xff85a0,a1
	bsr	1f
	lea	0xff8da0,a1
	bsr	1f
	movea.l	(sp)+,a0
	jmp	MD_ENDTASK
| a1 = queue: find its player task (TCB +$32 points at the queue); none yet
| means the MD has not filled this queue either
1:	lea	0xffd000,a0
	move.w	#127,d3			| 128 TCBs like MD $89b8, $ffd000-$ffefff
3:	tst.b	(a0)
	beq	4f
	cmpa.l	0x32(a0),a1
	beq	5f
4:	lea	0x40(a0),a0
	dbra	d3,3b
	rts
5:	clr.w	8(a1)
	moveq	#4,d2
2:	jsr	MD_FETCH
	move.b	d0,(a1,d2.w)
	move.b	d1,1(a1,d2.w)
	subq.w	#2,d2
	bcc	2b
	rts

| MD rule select input (MD $24fc6, per frame, a0 = screen task, cursor at
| $26(a0)), linked 4P works like the arcade's (C2 $241ac): one cursor owned by
| the master, moved by the pads of both consoles. The slave forwards its new
| pad presses on slot 4 and mirrors the master's cursor from slot 9 ($49 moved,
| $89 confirmed); the master sends slot 9 after every move or confirm.
	.equ	PADS1,    0xfff071	| new presses: bits 0-3 up/down/left/right, 4-7 buttons
	.equ	PADS2,    0xfff077
	.equ	RXSLOT4,  0xffa7a8
	.equ	RXSLOT9,  0xffa7b2
	.equ	L_PADS,   0xffa572	| slave: presses not yet sent
	.equ	L_CURSOR, 0xffa573	| master: cursor message waiting for the mailbox (bit7 = pending)
rule_input:
	move.b	PADS1,d1
	cmpi.b	#4,0xffa142
	bne	9f
	tst.b	LINKFLAG
	bpl	9f
	or.b	PADS2,d1
	cmpi.b	#0x82,LINKFLAG
	beq	5f
| master
	bsr	cursor_send		| a move from an earlier frame may still be waiting
	moveq	#0x0f,d0
	and.b	RXSLOT4,d0
	cmpi.b	#4,d0
	bne	1f
	or.b	RXSLOT4+1,d1		| the slave's presses
	clr.b	RXSLOT4
1:	move.b	d1,d0
	andi.b	#0xf0,d0
	beq	2f
	move.b	0x26(a0),d0		| confirm: tell the slave, then the MD confirm
	ori.b	#0x80,d0
	move.b	d0,L_CURSOR
	bsr	cursor_send
	jmp	0x250f4
2:	move.b	0x26(a0),-(sp)
	jsr	0x24fd2			| MD moves the cursor (returns with rts)
	move.b	(sp)+,d0
	cmp.b	0x26(a0),d0
	beq	3f
	move.b	0x26(a0),L_CURSOR
	bset	#6,L_CURSOR		| moved, not confirmed
	bsr	cursor_send
3:	rts
| slave
5:	or.b	d1,L_PADS		| never acts on its own pads
	beq	6f
	btst	#2,REQFLAGS
	bne	6f
	move.b	#0x04,MSG
	move.b	L_PADS,MSG+1
	clr.b	L_PADS
	bset	#2,REQFLAGS
6:	moveq	#0x0f,d0
	and.b	RXSLOT9,d0
	cmpi.b	#9,d0
	bne	3b
	move.b	RXSLOT9,d2		| state: $40 moved, $80 confirmed
	clr.b	RXSLOT9
	move.b	RXSLOT9+1,d1		| master's cursor
	move.b	0x26(a0),d0
	cmp.b	d1,d0
	beq	7f
	move.b	d1,0x26(a0)
	movem.l	d1-d2,-(sp)
	jsr	0x24e1e			| dim the old board (d0 = old cursor)
	move.l	(sp),d0
	jsr	0x24df6			| highlight the new one
	move.l	(sp),d0
	jsr	0x24e42			| and show its description
	moveq	#0x51,d0
	jsr	0x1b1b8
	movem.l	(sp)+,d1-d2
7:	tst.b	d2
	bpl	3b
	jmp	0x250f4			| the master confirmed
9:	jmp	0x24fcc			| not linked: the MD's own input

| master: send L_CURSOR (bit7 confirm, bit6 move, low 3 bits cursor) on slot 9
cursor_send:
	move.b	L_CURSOR,d0
	andi.b	#0xc0,d0
	beq	1f
	btst	#2,REQFLAGS
	bne	1f
	ori.b	#0x09,d0
	move.b	d0,MSG
	moveq	#7,d0
	and.b	L_CURSOR,d0
	move.b	d0,MSG+1
	clr.b	L_CURSOR
	bset	#2,REQFLAGS
1:	rts

| MD match end countdown (MD $ba94, per frame, a0 = task, timer $28(a0)):
| in linked 4P the master decides for both consoles, like rule select. Any
| button on either console = rematch (MD's own path at $bacc: level select,
| same rule); the master's timer running out = game over for both ($baf8),
| leaving linked play. Decision on slot 10: $1a rematch, $2a game over. The
| slave forwards its presses on slot 4 and holds its timer until then.
	.equ	RXSLOT10, 0xffa7b4
	.equ	L_LEAVE,  0xffa574	| leave linked 4P once the mailbox is empty
match_end_input:
	move.b	PADS1,d0
	cmpi.b	#4,0xffa142
	bne	9f
	tst.b	LINKFLAG
	bpl	9f
	or.b	PADS2,d0
	moveq	#0x0f,d1
	and.b	RXSLOT4,d1
	cmpi.b	#4,d1
	bne	1f
	or.b	RXSLOT4+1,d0		| the slave's presses, or ours kept from a busy frame
	clr.b	RXSLOT4
1:	andi.b	#0x70,d0		| buttons
	cmpi.b	#0x82,LINKFLAG
	beq	5f
| master
	tst.b	d0
	bne	2f
	cmpi.w	#1,0x28(a0)
	bhi	4f
	moveq	#0x2a,d1		| timer out: game over for both
	bra	3f
2:	moveq	#0x1a,d1		| rematch
3:	btst	#2,REQFLAGS
	bne	10f			| mailbox busy: decide next frame
	move.b	d1,MSG
	bset	#2,REQFLAGS
	bra	6f
4:	subq.w	#1,0x28(a0)
8:	rts
10:	move.b	#0x04,RXSLOT4		| keep the presses for next frame (slot 4 is
	move.b	d0,RXSLOT4+1		| free on the slave here, read above on both)
	rts
| slave
5:	tst.b	d0
	beq	7f
	btst	#2,REQFLAGS
	beq	11f
	bsr	10b
	bra	7f
11:	move.b	#0x04,MSG
	move.b	d0,MSG+1
	bset	#2,REQFLAGS
7:	cmpi.w	#1,0x28(a0)		| hold at 1: the master's timer decides
	bls	1f
	subq.w	#1,0x28(a0)
1:	moveq	#0x0f,d1
	and.b	RXSLOT10,d1
	cmpi.b	#0x0a,d1
	bne	8b
	move.b	RXSLOT10,d1
	clr.b	RXSLOT10
| both: d1 = decision
6:	clr.b	RXSLOT4
	cmpi.b	#0x1a,d1
	bne	1f
	jmp	0xbacc			| rematch
1:	st	L_LEAVE			| game over: leave linked play once this is sent
	jmp	0xbaf8
9:	jmp	0xba9a			| not linked: the MD's own countdown

| Round end sync (copied C2 $de90/$debe, move.b #$4c,$ffa530): whether the
| match is over ($ffa141 bit 4, from each console's own set counters) is the
| master's call; its $4c carries the bit and the slave adopts it.
send_4c_master:
	move.b	#0x4c,MSG
	move.b	0xffa141,MSG+1
	rts
send_4c_slave:
	move.b	#0x4c,MSG
	btst	#4,0xffa7b9		| argument of the master's $4c (slot c)
	bne	1f
	bclr	#4,0xffa141		| the match goes on
	rts
1:	bset	#4,0xffa141		| over: as MD $b868 does when it decides so
	bne	2f
	jsr	0x32ec			| round counters from the options, for a rematch
	bset	#5,0xffa170
	jsr	0x16e3c
2:	rts

| Linked 4P only starts with the link up, so 4P with the link down means it
| dropped (unplug, the other console reset or switched off). The same when the
| other console has not been in linked 4P for 8 s (status bit 1, sent in every
| packet header): it never joined or left. lost_screen then restarts the console.
| It also keeps status bits 3 and 5 for the pause gates (below).
	.equ	L_ALONE,  0xffa7d0	| word: frames in linked 4P without the other console
	.equ	ST_LOCAL, 0xffa513	| status byte this console sends
	.equ	ST_PEER,  0xffa517	| the other console's
lost_check:
	move.b	ST_PEER,L_PPREV		| for the pause gates next frame
	move.b	ST_LOCAL,d1
	andi.b	#0xd5,ST_LOCAL		| bits 1, 3, 5: linked, paused, may pause
	cmpi.b	#4,0xffa142
	bne	7f
	bset	#1,ST_LOCAL
	cmpi.b	#8,0xffa025		| the MD's pause ($ff running)
	bne	3f
	bset	#3,ST_LOCAL
3:	tst.b	0xffa026
	beq	7f
	bset	#5,ST_LOCAL
7:	cmp.b	ST_LOCAL,d1
	beq	4f
	bset	#7,REQFLAGS		| changed: send it now, not at the next heartbeat
4:	cmpi.b	#4,0xffa142
	bne	6f
	tst.b	LINKFLAG
	bpl	lost_screen
	btst	#1,ST_PEER
	bne	6f
	addq.w	#1,L_ALONE
	cmpi.w	#8*60,L_ALONE
	bcc	lost_screen
	rts
6:	clr.w	L_ALONE
	rts

| LINK LOST on a screen of its own (any game screen may lack a font): VRAM
| cleared, the text from lost.bin at tile 1, 2 s, then the reset entry (a soft
| reset: the boot skips the RAM clear; link re-elected). Interrupts stay off;
| the sound driver keeps playing until the reset.
lost_screen:
	move.w	#0x2700,sr
	move.w	#0x0202,0xffa142	| a soft reset keeps RAM: leave 4P first
	bsr	opts_restore
	lea	0xc00000,a0
	lea	4(a0),a1
1:	move.w	(a1),d0			| also drops a half-written VDP command
	btst	#1,d0			| DMA running
	bne	1b
	lea	lost_regs,a2
	moveq	#(lost_regs_end-lost_regs)/2-1,d1
2:	move.w	(a2)+,(a1)
	dbra	d1,2b
	moveq	#0,d0
	move.l	#0x40000000,(a1)	| all of VRAM
	move.w	#0x7fff,d1
3:	move.w	d0,(a0)
	dbra	d1,3b
	move.l	#0x40000010,(a1)	| VSRAM: no scroll
	move.l	d0,(a0)
	move.l	#0xc0000000,(a1)	| palette 0: black, outline, white text
	move.l	#0x00000222,(a0)
	move.l	#0xc01e0000,(a1)
	move.w	#0x0eee,(a0)
	move.l	#0x40200000,(a1)	| tile 1
	lea	lost_tiles,a2
	move.w	#72*8-1,d1
4:	move.l	(a2)+,(a0)
	dbra	d1,4b
	moveq	#1,d0			| tile
	move.l	#0x46160003,d3		| plane A ($c000) row 12, column 11: 18 x 4, centred
	moveq	#4-1,d4
9:	move.l	d3,(a1)
	moveq	#18-1,d2
6:	move.w	d0,(a0)
	addq.w	#1,d0
	dbra	d2,6b
	addi.l	#0x00800000,d3		| next row (64 cells)
	dbra	d4,9b
	move.w	#0x8144,(a1)		| display on
	move.w	#120-1,d1
7:	btst	#3,1(a1)		| wait for the end of a VBlank, then the next
	bne	7b
8:	btst	#3,1(a1)
	beq	8b
	dbra	d1,7b
	movea.l	0.w,sp
	jmp	0x200

lost_regs:
	.word	0x8004, 0x8104, 0x8230, 0x8407, 0x8578, 0x8700, 0x8b00, 0x8c81
	.word	0x8d3d, 0x8f02, 0x9001, 0x9100, 0x9200
lost_regs_end:
lost_tiles:
	.incbin	"lost.bin"
	.even

| Linked 4P pauses both consoles, through the status byte both send in every
| packet header (no message: the arcade's top-out bits live in the mailbox byte
| during a round): bit 3 = paused, bit 5 = may pause ($ffa026), kept by
| lost_check. A console pauses with the MD's own pause when the other one starts
| a pause, and unpauses when it ends one; Start on a present pad pauses only if
| the other console may pause too (a knockout ends that on its console), and
| unpauses from either console. A console paused alone (the other one could no
| longer follow) unpauses itself. L_PPREV = the other console's status last frame.
	.equ	L_PPREV,  0xffa7d2
| MD $500 (tst.b $ffa026, then beq: not now), running: d0 / d1 free. Returns
| the flags for that beq: Z no pause, NE the MD's own Start check.
pause_gate:
	tst.b	0xffa026
	beq	9f
	cmpi.b	#4,0xffa142
	bne	9f
	btst	#3,ST_PEER
	beq	1f
	btst	#3,L_PPREV
	beq	2f			| the other console just paused
1:	btst	#5,ST_PEER
	beq	9f			| it may not pause: neither may we (Z)
	bsr	start_pressed
	beq	9f
2:	addq.l	#4,sp
	moveq	#0,d1			| $ffa027: pad 1 (linked unpause ignores it)
	jmp	0x53a			| the MD's pause
9:	rts

| MD $58c (tst.b $ffa026, then beq: unpause), paused. Flags as pause_gate's:
| Z unpause, NE the MD's own Start check.
unpause_gate:
	tst.b	0xffa026
	beq	9b			| the MD forces the unpause
	cmpi.b	#4,0xffa142
	bne	9b
	btst	#3,ST_PEER
	bne	1f
	btst	#3,L_PPREV
	bne	2f			| the other console just unpaused
	btst	#5,ST_PEER
	beq	2f			| it cannot follow this pause (a knockout there)
1:	bsr	start_pressed
	bne	2f
	addq.l	#4,sp
	jmp	0x5ec			| stay paused (the MD's sign blink)
2:	addq.l	#4,sp
	jmp	0x5b8			| the MD's unpause

| NE: Start on a present pad of this console
start_pressed:
	btst	#0,0xffa13f
	beq	1f
	btst	#7,PADS1
	bne	2f
1:	btst	#1,0xffa13f
	beq	2f
	btst	#7,PADS2
2:	rts

| Mode menu, linked: on the 2P Carbuncle, Up/Down toggles LINK; a sign over it
| (link_sign) shows (up arrow) nP LINK, then nP WAITING or nP READY! as the
| other console is ready (slot 5: $15 ready, $35 not). Only the master
| starts (A on either console; the slave asks with $55): it sends $25 and starts
| when the slave accepts ($45, confirming itself) and not if it refuses ($65),
| so starts never cross and neither console starts alone. n = pads on both
| consoles: each menu message carries its console's pad mask as the argument,
| and the $25 / $45 pair fixes the masks link_count turns into the players.
| A on a console whose peer is not ready pulls the peer in from a 1P game ($75;
| join_check answers $85, this console commits with $95); no answer in 256 frames
| gives up. Nothing reaches the menu while a start or pull is waiting.
| menu_input replaces the menu task's pad read (MD $1dab4, a0 = menu task,
| cursor $26(a0)); vs_gate replaces the script's fade call after the menu.
	.equ	RXSLOT5,  0xffa7aa
	.equ	L_VSMODE, 0xffa57b	| vs_gate's decision: nonzero = linked
	.equ	L_WANT,   0xffa57c	| LINK toggled on
	.equ	L_SIGNST, 0xffa57d	| sign state loaded in VRAM, +1 (0 none)
	.equ	L_GO,     0xffa57e	| 1 master waiting for the answer, 2 pulling, $81 / $82 agreed
	.equ	L_SENT,   0xffa57f	| last ready state sent ($15 / $35)
	.equ	L_SIGNTCB, 0xffa55c	| the sign's task (free in C2 and MD)
| $ffa7c8-$ffa7d5: free in C2 and MD
	.equ	L_PROBE1, 0xffa7c9	| pad_probe: port 1 TH-low bits 2-3, 0 = a pad is plugged in
	.equ	L_PROBE2, 0xffa7ca	| port 2
	.equ	L_MINE,   0xffa7cb	| this console's pads: bit 0 port 1, bit 1 port 2
	.equ	L_PEER,   0xffa7cc	| the other console's, from its $25 / $45
	.equ	L_GOTIME, 0xffa7cd	| frames waiting for the other console's answer
	.equ	L_PULL,   0xffa7ce	| join_check answered a pull ($85)
	.equ	L_PULLT,  0xffa7cf	| frames since
	.equ	MD_YIELD, 0x8aec
	.equ	VS_LOCAL, 0x163e0	| MD's own 2P VS script
	.equ	VS_LINKED, 0x163a8	| MD's unused 4P start
	.equ	SIGN_TILE, 0x590	| 22 tiles below the hscroll table ($b800), unused on the menu
	.equ	SIGN_VRAM, SIGN_TILE*32
	.equ	SIGN_X,   0x80+160-44	| sprite coordinates (+$80), centred over the 2P Carbuncle
	.equ	SIGN_Y,   0x80+45	| capitals on y 49-56: title ends at 38, ears start at 66
menu_input:
	move.b	PADS1,d1
	move.b	PADS2,d2
	movem.l	d3-d4,-(sp)
	bsr	link_menu
	movem.l	(sp)+,d3-d4
	jmp	0x1dac0			| the MD menu goes on with d1 / d2

link_menu:
	move.l	L_SIGNTCB,d0
	bne	1f
	lea	sign_task,a1		| first frame of this menu: the sign
	jsr	MD_ALLOC
	bcs	9f
	move.l	a1,L_SIGNTCB
	move.w	#0x7800,8(a1)		| sprite group $78, list 0 (link_sign)
	move.w	#SIGN_X,0x0a(a1)
	move.w	#SIGN_Y,0x0e(a1)
	clr.b	6(a1)
	clr.b	L_WANT
	clr.b	L_GO
	clr.b	L_SIGNST
	clr.b	L_SENT
	move.l	a1,d0
1:	movea.l	d0,a1
	tst.b	L_GO			| pads fixed once a start is under way
	bne	16f
	bsr	pads_mine
16:	btst	#2,REQFLAGS
	bne	19f
	move.b	L_MINE,MSG+1		| every menu message carries this console's pads
19:	moveq	#0,d3			| d3 = on 2P with the link up and a pad here
	tst.b	LINKFLAG
	bpl	2f
	tst.b	L_MINE
	beq	2f
	cmpi.b	#1,0x26(a0)
	bne	2f
	moveq	#1,d3
	tst.b	L_GO			| no toggling while a start is under way
	bne	2f
	move.b	d1,d0
	or.b	d2,d0
	andi.b	#3,d0			| Up / Down
	beq	2f
	bchg	#0,L_WANT
	movem.l	d1-d3/a0-a1,-(sp)
	moveq	#0x51,d0
	jsr	0x1b1b8
	movem.l	(sp)+,d1-d3/a0-a1
2:	and.b	L_WANT,d3		| d3 = ready
	moveq	#0x35,d0		| tell the other console
	tst.b	d3
	beq	3f
	moveq	#0x15,d0
3:	cmp.b	L_SENT,d0
	beq	4f
	cmpi.b	#0x15,d0		| a request ($55) already says ready: keep it
	bne	15f
	cmpi.b	#0x55,L_SENT
	beq	4f
	cmpi.b	#0x75,L_SENT
	beq	4f
15:	btst	#2,REQFLAGS
	bne	4f
	move.b	d0,MSG
	bset	#2,REQFLAGS
	move.b	d0,L_SENT
4:	move.b	RXSLOT5,d4		| d4 = the other console's latest menu message
	cmpi.b	#2,L_GO
	bne	30f
	cmpi.b	#0x85,d4		| pulling the other console in: it can join
	bne	31f
	btst	#2,REQFLAGS
	bne	7f
	move.b	#0x95,MSG		| commit; it starts its join-in on this
	bset	#2,REQFLAGS
	move.b	RXSLOT5+1,L_PEER
	clr.b	RXSLOT5
	move.b	LINKFLAG,L_GO		| $81 / $82: start here
	ori.b	#0x10,d1
	bra	6f
31:	addq.b	#1,L_GOTIME		| not in a game it can leave: give up
	bne	30f
	clr.b	L_GO
30:	cmpi.b	#0x82,LINKFLAG
	beq	20f
| master: the only one that starts (no crossed starts)
	cmpi.b	#1,L_GO
	bne	5f
	cmpi.b	#0x45,d4		| waiting for the slave's answer
	bne	12f
	move.b	RXSLOT5+1,L_PEER
	clr.b	RXSLOT5
	move.b	#0x81,L_GO		| accepted: confirm here too
	ori.b	#0x10,d1
	bra	6f
12:	cmpi.b	#0x65,d4		| refused
	beq	13f
	addq.b	#1,L_GOTIME		| a $35 is no answer (the slave may turn LINK back on and
	bne	7f			| accept): give up only after 256 frames, past the link's
13:	clr.b	L_GO			| 240-frame stall, so the slave has left the menu
	bra	7f
5:	tst.b	d3
	beq	6f
	cmpi.b	#0x55,d4		| the slave pressed A
	beq	14f
	cmpi.b	#0x75,d4		| or wants to pull this console in
	beq	14f
	move.b	d1,d0
	or.b	d2,d0
	andi.b	#0xf0,d0		| A, B, C, Start
	beq	6f
	cmpi.b	#0x15,d4
	bne	32f			| the other console is not ready: pull it in
14:	btst	#2,REQFLAGS
	bne	7f
	move.b	#0x25,MSG		| start? the slave answers $45 or $65
	bset	#2,REQFLAGS
	clr.b	L_GOTIME
	move.b	#1,L_GO
	bra	7f
| slave: asks the master, answers its start
20:	cmpi.b	#0x25,d4
	bne	22f
	move.b	RXSLOT5+1,L_PEER
	btst	#2,REQFLAGS
	bne	7f
	moveq	#0x65,d0		| not ready: refuse
	tst.b	d3
	beq	21f
	moveq	#0x45,d0
	move.b	#0x82,L_GO		| accept and confirm here
	ori.b	#0x10,d1
21:	move.b	d0,MSG
	bset	#2,REQFLAGS
	move.b	d0,L_SENT
	clr.b	RXSLOT5
	bra	6f
22:	tst.b	d3
	beq	6f
	move.b	d1,d0
	or.b	d2,d0
	andi.b	#0xf0,d0
	beq	6f
	cmpi.b	#0x15,d4
	bne	32f
	btst	#2,REQFLAGS		| A: ask the master to start
	bne	7f
	move.b	#0x55,MSG
	bset	#2,REQFLAGS
	move.b	#0x55,L_SENT
	bra	7f
32:	btst	#2,REQFLAGS		| pull the other console in from its 1P game
	bne	7f
	move.b	#0x75,MSG
	bset	#2,REQFLAGS
	move.b	#0x75,L_SENT
	clr.b	RXSLOT5			| only an $85 answering this request commits
	clr.b	L_GOTIME
	move.b	#2,L_GO
7:	andi.b	#0x0f,d1		| no button reaches the menu until both agreed
	andi.b	#0x0f,d2
6:	cmpi.b	#2,L_GO			| waiting for an answer: nothing reaches the menu
	bhi	60f
	tst.b	L_GO
	beq	60f
	clr.b	d1
	clr.b	d2
60:	moveq	#0,d0			| the sign: hidden off 2P, without the link or a pad
	tst.b	LINKFLAG
	bpl	8f
	tst.b	L_MINE
	beq	8f
	cmpi.b	#1,0x26(a0)
	bne	8f
	tst.b	L_WANT
	beq	10f
	moveq	#1,d0
	move.b	RXSLOT5,d4
	cmpi.b	#0x35,d4		| anything but "not ready" from the other console
	beq	10f
	tst.b	d4
	beq	10f
	moveq	#2,d0
10:	mulu	#3,d0			| state = text * 3 + players - 2
	move.b	L_MINE,d4
	bsr	pads_n
	add.b	d4,d0
	move.b	RXSLOT5+1,d4		| the other console's latest pads, at least one
	bsr	pads_n
	bne	23f
	moveq	#1,d4
23:	add.b	d4,d0
	subq.b	#1,d0			| - 2, + 1 for L_SIGNST
	cmp.b	L_SIGNST,d0
	beq	11f
	move.b	d0,L_SIGNST
	bsr	sign_load
11:	move.b	#0x80,6(a1)
	rts
8:	clr.b	6(a1)
9:	rts

| d0 = state + 1: its 22 tiles to VRAM at SIGN_TILE
sign_load:
	movem.l	d0-d1/a2,-(sp)
	lea	sign_tiles-22*32,a2
	mulu	#22*32,d0
	adda.l	d0,a2
	move.w	sr,-(sp)
	ori.w	#0x700,sr
	move.l	#0x40000000+((SIGN_VRAM&0x3fff)<<16)+(SIGN_VRAM>>14),0xc00004	| VRAM write
	move.w	#22*8-1,d1
1:	move.l	(a2)+,0xc00000
	dbra	d1,1b
	move.w	(sp)+,sr
	movem.l	(sp)+,d0-d1/a2
	rts

| L_MINE = this console's pads (d0 too)
pads_mine:
	moveq	#3,d0
	tst.b	L_PROBE1
	beq	1f
	bclr	#0,d0
1:	tst.b	L_PROBE2
	beq	2f
	bclr	#1,d0
2:	move.b	d0,L_MINE
	rts

| MD $15e94, in the MD's join-in check (a 1P game that a pad could join): the other
| console's menu asks to pull this one in ($75); answer $85 and join in on its $95,
| through the MD's own join-in (sound, the challenger banner, then its VS script,
| whose goto now takes vs_script). L_PULL: answered, waiting for the $95; tasks_post
| expires it. The title demo never reaches this check, so it is not pulled in.
join_check:
	tst.b	LINKFLAG
	bpl	9f
	move.b	RXSLOT5,d0
	cmpi.b	#0x95,d0
	bne	1f
	tst.b	L_PULL
	beq	9f
	clr.b	RXSLOT5
	clr.b	L_PULL
	st	L_VSMODE
	jmp	0x15ebc			| the MD's join-in
1:	cmpi.b	#0x75,d0
	bne	9f
	btst	#2,REQFLAGS
	bne	9f
	clr.b	RXSLOT5
	move.b	RXSLOT5+1,L_PEER
	bsr	pads_mine
	move.b	#0x85,MSG
	move.b	d0,MSG+1
	bset	#2,REQFLAGS
	move.b	#1,L_PULL
	clr.b	L_PULLT
9:	btst	#0,0xffa13f		| the MD's own check: pad 1 absent?
	jmp	0x15e9c

| d4 = pad mask -> d4 = pads (flags set)
pads_n:
	andi.w	#3,d4
	move.b	pads_tab(pc,d4.w),d4
	rts
pads_tab:
	.byte	0, 1, 1, 2

| MD $be4, in the pad read (a2 = $fff070 port 1 / $fff076 port 2, d2 = the TH-low
| read): keeps bits 2-3 for the menu, then the MD's own "not an MD pad: drop B and C"
pad_probe:
	andi.b	#0x0c,d2
	cmpa.l	#0xfff070,a2
	bne	1f
	move.b	d2,L_PROBE1
	bra	2f
1:	move.b	d2,L_PROBE2
2:	beq	3f
	andi.b	#0xcf,d0
3:	rts

| MD $16e4e, the unused 4P start's "4 players, all present": the players are the
| pads both consoles fixed at the start, mask local | remote << 2 like the arcade
link_count:
	movem.l	d0/d4,-(sp)
	move.b	L_MINE,d4
	bsr	pads_n
	move.b	d4,d0
	move.b	L_PEER,d4
	bsr	pads_n
	add.b	d4,d0
	move.b	d0,0xffa13e
	move.b	L_PEER,d0
	lsl.b	#2,d0
	or.b	L_MINE,d0
	move.b	d0,0xffa13f
	movem.l	(sp)+,d0/d4
	rts

sign_task:
	jsr	MD_YIELD		| nothing to do: drawn by the MD's object pass
	bra	sign_task

| the menu's fade call (MD $1cbde): use what the menu decided
vs_gate:
	clr.l	L_SIGNTCB		| the fade ends the sign's task
	clr.b	L_VSMODE
	cmpi.b	#1,0xffa05a
	bne	9f
	tst.b	LINKFLAG
	bpl	9f
	tst.b	L_GO
	bpl	9f			| $81 / $82: agreed (roles stay as elected)
	st	L_VSMODE
	clr.b	RXSLOT5
9:	clr.b	L_GO
	jmp	0x8978

| 2P VS menu entry (switch table at MD $161b6): linked or local, as vs_gate decided.
vs_script:
	.word	5
	.long	vs_pick
vs_pick:
	move.l	#VS_LOCAL,SCRIPT_PC
	tst.b	L_VSMODE
	beq	1f
	tst.b	LINKFLAG		| the link may have dropped since
	bpl	1f
	move.l	#VS_LINKED,SCRIPT_PC
1:	clr.b	L_VSMODE
	rts


| sprite list for group $78 entry 0 (the arcade's 1P join sign, unused on MD):
| count, then y, size, attribute (palette 2, tile), x: 4x2, 4x2, 3x2 = 88 x 16
	.even
link_sign:
	.word	3
	.word	0, 0x0d00, 0x4000+SIGN_TILE, 0
	.word	0, 0x0d00, 0x4000+SIGN_TILE+8, 32
	.word	0, 0x0900, 0x4000+SIGN_TILE+16, 64
sign_tiles:
	.incbin	"sign.bin"
