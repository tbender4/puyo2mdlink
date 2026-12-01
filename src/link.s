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
	bsr	link_vbl
	moveq	#8,d7
	bra	link_poll

| C2 runs TCB_RX before the task table and TCB_TX after it ($a38e, $a400)
tasks_pre:
	tst.b	L_DROP
	beq	1f
	clr.b	L_DROP
	bsr	tasks_reset
1:	lea	TCB_RX,a0
	bsr	run_tcb
	lea	0xffd000,a0
	rts

tasks_post:
	move.l	0xffa184,d0
	beq	1f
	movea.l	d0,a0
	jsr	(a0)
| The arcade code queues some game messages (e.g. the ready screen's $78)
| in every mode; only linked 4P may send them. Packet bits 2-5 are those
| messages; the heartbeat and status bits stay.
1:	cmpi.b	#4,0xffa142
	beq	2f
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

| Script for the 2P VS menu entry (switch table at MD $161b6): with the link
| up take the MD's own unused 4P start ($163a8: $ffa142 = 4, all four players
| present), else the normal 2P VS script. Op 23 = goto if byte at addr == value.
	.even
vs_script:
	.word	23, 0x00ff, 0xa500
	.byte	0x81, 0
	.word	0x0001, 0x63a8
	.word	23, 0x00ff, 0xa500
	.byte	0x82, 0
	.word	0x0001, 0x63a8
	.word	6, 0x0001, 0x63e0
