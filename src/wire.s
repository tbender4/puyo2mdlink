| Wire layer shared by the Mega Drive build (link.s) and the Sega C2 build
| (c2link.s): link RAM, election, transport poll, line interrupt poll.
|
| Wire protocol (all lines idle high, no peer reads strobe in = 1):
|  election, paced by VBlank: strobe low = present. The first side to go
|   present becomes master; the second holds its strobe low for 3 frames, then
|   raises it as its ack. No ack within 60 frames (both masters): both hold
|   low 8 more frames, so neither reads the other's release as an ack, then back
|   off at random. Every other way into the election (boot, any drop) first
|   keeps the strobe high longer than the stall limit, so a still-linked peer
|   always times out and both start the election clean.
|  transport, polled: the owner sends [credit][n][n bytes], each byte as
|   symbols, most significant first (MD: 2 nibbles on D0-D3; C2: 8 bits on one
|   line); a symbol is put on the data line(s), then the strobe toggles; the
|   receiver reads the data and toggles its strobe as ack. After the last byte
|   the owner toggles its strobe once more to pass the turn (the MD also
|   releases D). The MD receiver publishes the body only on that extra edge.
|   One stray edge cannot both finish a symbol and pass the turn.
|   credit = sender's free RX ring space, n <= min(32, peer credit, pending TX).
|
| The including file defines these macros before expanding WIRE_CORE and
| WIRE_HINT (names "TH"/"TR" = our strobe out / the peer's strobe in):
|  IO_TR reg       reg = TR level 0/1, from absolute addresses
|  IO_POLL_BASE    a0 = the base the poll macros use
|  IO_TR_A0        d1 = TR level 0/1, via a0
|  IO_TH level     drive TH to level 0/1 (L_TH is set by the caller)
|  IO_SET_RX, IO_SET_TX, IO_SET_TX_A0   bus direction (MD; empty on C2)
|  IO_ACKED        sender: our symbol was acked; next symbol, or bsr next_byte
|                  at the end of the byte; ends with bra poll_loop
|  IO_SEND         sender: put the current symbol of L_BYTE, toggle TH (MD: and L_TH)
|  IO_RECV         receiver: read the symbol, ack, assemble; bra poll_loop
|                  until the byte is complete, then fall out with it in d0
|  IO_PASS         sender: body done, pass the turn (toggle TH; MD: and L_TH)
|  LINK_UP_GLUE    platform RAM to clear when the link comes up
|  HINT_EXIT       return from the line interrupt
| and the constants HINT_LINES, the line interrupt poll interval (VDP reg 10 + 1),
| and HINT_STEPS, the poll steps per line interrupt.

| arcade link RAM (same addresses in the C2 program and the MD build)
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
	.equ	L_TH,     0xffa562	| our TH level, 0/1 (kept up to date by the MD only)
	.equ	L_LASTIN, 0xffa563	| last TR level seen
	.equ	L_TIMER,  0xffa564	| word, election only
	.equ	L_PHASE,  0xffa566	| 0-2 send credit/count/body, 4-6 receive, 7 wait turn
	.equ	L_NIB,    0xffa567	| symbol of the current byte (MD: 0/1 nibble, C2: bit 0-7)
	.equ	L_CNT,    0xffa568	| body bytes left
	.equ	L_BYTE,   0xffa569
	.equ	L_CREDIT, 0xffa56a	| peer's free RX space
	.equ	L_PROG,   0xffa56b	| set by poll on progress, cleared per frame
	.equ	L_WAIT,   0xffa56c	| sender waiting for ack
	.equ	L_DROP,   0xffa56d	| link dropped, task runner restarts the tasks
	.equ	L_STALL,  0xffa56e	| word, frames without progress
	.equ	L_SPIN,   0xffa570	| byte, idle-loop counter, backoff entropy
| $ffa571: the MD's copied settings task's done byte (build.py PATCHES)

	.equ	ST_PRESENT, 1
	.equ	ST_MWAIT,   2
	.equ	ST_MACK,    3
	.equ	ST_SLAVE,   4
	.equ	ST_LINK,    5
	.equ	ST_BACKOFF, 6
	.equ	ST_KILL,    7		| stalled or out of step: drop once the poll is out
	.equ	ST_COLLIDE, 8		| both claimed master: hold TH low, then back off

	.equ	STALL_MAX, 240		| 4 s without a symbol = link down
	.equ	QUIET,     STALL_MAX+30	| TH high this long before any re-election
	.equ	VDP_HV,    0xc00008	| HV counter (MD and C2), backoff entropy

| Sample data and strobe together. A release between reads can look like a turn pass.
	.macro	WIRE_SAMPLE data_mask, strobe
	moveq	#(\data_mask)+(1<<\strobe),d0
	and.b	(a0),d0
	lsl.b	#\strobe,d1		| strobe level from IO_TR_A0
	eor.b	d1,d0			| a matching strobe leaves just the data
	btst	#\strobe,d0
	bne	rx_bad
	.endm

| line interrupt (vector $70): poll every HINT_LINES lines, so bytes move
| while the game is busy and not only when both sides idle at once.
| Fast exit while only waiting on the peer (TR unchanged and nothing of ours to
| put on the line): most busy-time interrupts, at about 40% of a link_poll call.
	.macro	WIRE_HINT
hint_hook:
	move.l	d7,-(sp)
	IO_TR	d7
	cmp.b	L_LASTIN,d7
	bne	1f			| TR moved: work to do
	cmpi.b	#4,L_PHASE
	bcc	2f			| receiving or waiting for the turn: nothing new
	tst.b	L_WAIT
	bne	2f			| sender, no ack yet
1:	moveq	#HINT_STEPS,d7
	bsr	link_poll
2:	move.l	(sp)+,d7
	HINT_EXIT
	.endm

	.macro	WIRE_CORE
	.ifdef	IO_CTRL			| Mega Drive EXT port
	.equ	L_PENDING,L_TIMER	| while linked: unpublished RX bytes (word, 0-32)
	.endif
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
	IO_TR	d1
	rts

vbl_present:
	IO_SET_RX			| also undoes a stray write from a dying poll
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
	IO_SET_TX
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
	and.b	VDP_HV+1,d0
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
	IO_SET_RX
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
	IO_TH	0
	rts
th_high:
	move.b	#1,L_TH
	IO_TH	1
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
	LINK_UP_GLUE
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
	IO_POLL_BASE
poll_loop:
	subq.w	#1,d7
	bmi	poll_exit
	cmpi.b	#ST_LINK,L_STATE
	bne	poll_exit
	IO_TR_A0			| d1 = TR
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
	IO_ACKED
2:	IO_SEND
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
	IO_SET_TX_A0			| turn passed to us
	.ifdef	L_PENDING
	move.w	L_PENDING,d0
	add.b	d0,RXHEAD+1
	add.w	d0,RXCOUNT		| publish before start_byte computes credit
	.endif
	clr.b	L_PHASE
	bsr	start_byte
	bra	poll_loop
1:	IO_RECV				| full byte in d0
	move.b	L_PHASE,d2
	subq.b	#5,d2
	bcs	3f
	beq	4f
	lea	RXRING,a1		| phase 6: body byte
	.ifdef	L_PENDING
	move.w	L_PENDING,d2
	add.b	RXHEAD+1,d2		| wrap in the ring without moving the public head
	move.b	d0,(a1,d2.w)
	addq.w	#1,L_PENDING
	.else
	move.w	RXHEAD,d2
	move.b	d0,(a1,d2.w)
	addq.b	#1,RXHEAD+1
	addq.w	#1,RXCOUNT
	.endif
	subq.b	#1,L_CNT
	bne	poll_loop
	bra	5f
3:	move.b	d0,L_CREDIT		| phase 4
	addq.b	#1,L_PHASE
	bra	poll_loop
4:	.ifdef	L_PENDING
	clr.w	L_PENDING		| phase 5, including an empty turn
	.endif
	move.b	d0,L_CNT
	beq	5f
	cmpi.w	#32,d0
	bhi	6f			| over 32: wire out of step
	move.w	#255,d2
	sub.w	RXCOUNT,d2
	cmp.w	d2,d0
	bhi	6f			| more than our free space
	addq.b	#1,L_PHASE
	bra	poll_loop
	.ifdef	L_PENDING
rx_bad:
	.endif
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
	IO_PASS				| body done: pass the turn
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
	.endm
