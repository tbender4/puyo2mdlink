| Puyo Puyo 2 (Sega C2 arcade) 4-player link over the CN2 header, no
| daughterboard: the shared wire layer (wire.s) sent one bit per handshake.
|
| CN2 lines (MacDonald's C2 notes; cable crosses them, see docs):
|  pin 10 = port D bit 5 out (data), pin 11 = port D bit 4 out (strobe, "TH")
|  pin 2  = port C bit 0 in (peer data), pin 3 = port C bit 1 in (peer strobe, "TR")
| Replaces the daughterboard handshake task ($18236) and the per-frame mailbox
| pump ($186e0); the C2's own parser, builder, lobby and join-in stay as they are.
| Hooks and the EPROM checksums: build_c2.py.

	.include "wire.s"

	.equ	PORTC, 0x840005		| inputs
	.equ	PORTD, 0x840007		| outputs, shared with the coin meters (bits 0-3)
	.equ	DIN,  0			| PC0, CN2 pin 2
	.equ	SIN,  1			| PC1, CN2 pin 3
	.equ	DOUT, 5			| PD5, CN2 pin 10
	.equ	SOUT, 4			| PD4, CN2 pin 11
| Output polarity: 1 = a written 1 pulls the pin low (open-collector driver, the
| "A1603C"). Unverified: set it from a measurement of a real board's CN2.
	.equ	OUT_INV, 1
	.equ	HINT_LINES, 8		| line interrupt poll interval: real 4P traffic peaks at 80 of 255 ring bytes
	.equ	HINT_STEPS, 2		| poll steps per line interrupt

| C2 game routines
	.equ	C2_INSTALL, 0xa46e	| a1 = TCB, a2 = routine
	.equ	C2_BUILDER, 0x1853c	| packet builder task
	.equ	C2_PARSER,  0x18386	| RX parser loop (handshake success path continues here)

| C2 I/O for wire.s. Port D is written only with single bit instructions, so
| neither the driver nor the game's coin meter code loses the other's bits.
	.macro	OUT_BIT bit, level, ea
	.if	(\level) ^ OUT_INV
	bset	#\bit,\ea
	.else
	bclr	#\bit,\ea
	.endif
	.endm
	.macro	IO_TR reg
	moveq	#1<<SIN,\reg
	and.b	PORTC,\reg
	lsr.b	#SIN,\reg
	.endm
	.macro	IO_POLL_BASE
	lea	PORTC,a0		| port D is 2(a0)
	.endm
	.macro	IO_TR_A0
	moveq	#1<<SIN,d1
	and.b	(a0),d1
	lsr.b	#SIN,d1
	.endm
	.macro	IO_TH level
	OUT_BIT	SOUT, \level, PORTD
	.endm
	.macro	IO_SET_RX
	.endm
	.macro	IO_SET_TX
	.endm
	.macro	IO_SET_TX_A0
	.endm
	.macro	IO_ACKED
	addq.b	#1,L_NIB
	cmpi.b	#8,L_NIB
	bne	poll_loop
	clr.b	L_NIB
	bsr	next_byte
	bra	poll_loop
	.endm
	.macro	IO_SEND
	moveq	#7,d0
	sub.b	L_NIB,d0
	btst	d0,L_BYTE		| the bit to send, most significant first
	beq	.Lzero\@
	OUT_BIT	DOUT, 1, 2(a0)
	bra	.Lout\@
.Lzero\@:
	OUT_BIT	DOUT, 0, 2(a0)
.Lout\@:
	bchg	#SOUT,2(a0)		| then the strobe
	.endm
	.macro	IO_RECV
	moveq	#1<<DIN,d0
	and.b	(a0),d0			| re-read: data settled before the strobe
	bchg	#SOUT,2(a0)		| ack
	move.b	L_BYTE,d2
	add.b	d2,d2
	or.b	d2,d0
	move.b	d0,L_BYTE
	addq.b	#1,L_NIB
	cmpi.b	#8,L_NIB
	bne	poll_loop
	clr.b	L_NIB
	.endm
	.macro	IO_PASS
	bchg	#SOUT,PORTD
	.endm
	.macro	LINK_UP_GLUE
	.endm
	.macro	HINT_EXIT
	ori.w	#0x0300,(sp)		| mask 3: levels 1-3 stay off, as the game's rtr stubs left them
	rte
	.endm

	.text
| fixed entry table, build_c2.py patches the game to call these
	bra.w	waitvbl_hook		| +0  $280: the main loop's VBlank wait
	bra.w	vbl_hook		| +4  $5d4: jsr $186e0 (mailbox pump) in the VBlank ISR
	bra.w	tasks_pre		| +8  $a38e: lea $ffa580,a0 (scheduler, before TCB_RX)
	bra.w	link_restart		| +12 $181ea: link restart (boot, test mode entry, comm check retry, parser gave up)
	bra.w	link_task		| +16 $18236: TCB_RX routine (was the daughterboard handshake)
	bra.w	hint_hook		| +20 vector $70 (was rtr at $682)
	bra.w	link_init		| +24 $3e6: boot's jsr $18196 (link entry)

| boot: the C2 does not clear this RAM, and the poll lock must start free
link_init:
	clr.b	L_LOCK
	clr.b	L_DROP
	clr.b	0xffa509		| test menu link check: 0 = OK (the daughterboard's $FD reply)
	jmp	0x18196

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

| VBlank ISR (registers saved by the ISR)
vbl_hook:
	tst.b	0xfff060		| main loop mid VDP access: the ISR skips its register
	bne	1f			| writes then ($564), and so must we
	move.w	#0x8a00+HINT_LINES-1,0xc00004	| the game's VDP setup ($c04) sets reg 10 = 0 (every line)
1:	bsr	link_vbl
	moveq	#8,d7
	bra	link_poll

	WIRE_HINT

| scheduler, before it runs TCB_RX: restart the link task after a drop
tasks_pre:
	tst.b	L_DROP
	beq	1f
	clr.b	L_DROP
	bsr	tasks_reset
1:	lea	TCB_RX,a0
	rts

| C2 $1820e-$18230: clear both TCBs, start TCB_RX
tasks_reset:
	lea	TCB_RX,a0
	moveq	#31,d0
1:	clr.l	(a0)+
	dbra	d0,1b
	lea	TCB_RX,a1
	lea	link_task,a2
	jmp	C2_INSTALL

| $181ea: from the link entry $18196 (boot; test mode entry and its comm check
| retry, both an operator stepping out of the game) after it clears the link
| RAM, and from the parser giving up: drop the wire and wait for a new
| election. The peer sees an unplugged cable and relinks. The rings are reset
| by link_up.
link_restart:
	move.w	sr,-(sp)
	ori.w	#0x700,sr
	bsr	wire_drop
	move.w	(sp)+,sr
	bra	tasks_reset

| TCB_RX routine: wait for the wire, then continue as the handshake's success
| path ($18374): start the builder, run the parser loop.
link_task:
	tst.b	LINKFLAG
	bpl	1f
	lea	TCB_TX,a1
	lea	C2_BUILDER,a2
	jsr	C2_INSTALL
	jmp	C2_PARSER
1:	rts

	WIRE_CORE
