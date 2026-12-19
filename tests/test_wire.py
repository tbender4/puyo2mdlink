#!/usr/bin/env python3
"""Two Mega Drives on one EXT cable (or, with --c2, two Sega C2 boards on one
CN2 cable): runs the link driver of the built ROM on two Unicorn 68000 cores,
interleaved a few instructions at a time, with the cable modelled pin by pin
(MD: D0-D3 straight, TH/TR crossed, pull-ups; C2: data and strobe out to the
peer's data and strobe in, pull-ups, output polarity from c2link.s).

Checks election, both byte streams in order, VBlank and line-interrupt polls
interrupting the idle poll, busy frames moved by line interrupts alone, unplug/replug,
last-nibble disconnects on MD, a console reset and a count above the credit or above 32.
Needs: pip install unicorn.
usage: test_wire.py [--md ROM] [--arcade puyopuy2.zip] [--c2]
"""
import json, os, random, struct, sys
from unicorn import Uc, UC_ARCH_M68K, UC_MODE_BIG_ENDIAN
from unicorn.m68k_const import UC_CPU_M68K_M68000, UC_M68K_REG_PC, UC_M68K_REG_A7, UC_M68K_REG_D7, UC_M68K_REG_SR

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
import build, build_c2

STOP = 0x3ffff0
TXRING, RXRING = 0xffa800, 0xffa900


class Console:
    def __init__(self, rom, syms, name, cable):
        self.name, self.cable, self.s = name, cable, syms
        self.ctrl, self.data = 0, 0
        uc = self.uc = Uc(UC_ARCH_M68K, UC_MODE_BIG_ENDIAN, UC_CPU_M68K_M68000)
        uc.mem_map(0, 0x400000)
        uc.mem_write(0, rom)
        uc.mem_write(STOP, b'\x4e\x71' * 4)
        uc.mem_map(0xff0000, 0x10000)
        uc.mmio_map(0xa10000, 0x1000, self.io_r, None, self.io_w, None)
        uc.mmio_map(0xc00000, 0x1000, lambda uc, off, size, d: random.getrandbits(16), None,
                    lambda *a: None, None)
        self.main = None      # saved main-loop context (None = idle, start a poll)
        self.sent, self.got = bytearray(), bytearray()
        self.drops = 0
        self.HINTS = 224 // syms['HINT_LINES']   # line interrupts per frame

    # cable: what this console reads on its EXT data register
    def pins(self):
        peer = self.cable.peer(self)
        v = 0xff
        if peer is not None:
            if peer.ctrl & 0x0f == 0x0f:
                v = (v & ~0x0f) | (peer.data & 0x0f)
            if peer.ctrl & 0x40:
                v = (v & ~0x20) | ((peer.data >> 1) & 0x20)   # peer TH -> our TR
        return (v & ~self.ctrl) | (self.data & self.ctrl)

    def io_r(self, uc, off, size, d):
        if off in (6, 7):
            return self.pins() & 0x7f
        return 0xff

    def io_w(self, uc, off, size, value, d):
        if off in (6, 7):
            self.data = value & 0xff
        elif off in (0xc, 0xd):
            self.ctrl = value & 0xff
            peer = self.cable.peer(self)
            assert not (peer and self.ctrl & 0x0f and peer.ctrl & 0x0f), 'both consoles drive D'

    def u8(self, a): return self.uc.mem_read(a, 1)[0]
    def u16(self, a): return struct.unpack('>H', self.uc.mem_read(a, 2))[0]
    def w8(self, a, v): self.uc.mem_write(a, bytes([v & 0xff]))
    def w16(self, a, v): self.uc.mem_write(a, struct.pack('>H', v & 0xffff))

    def call(self, sym, d7=None, sp=0xfff000, rte=False):
        """Run a routine to completion (an interrupt or a fresh call). rte: an
        interrupt handler; Unicorn cannot run rte, so it stops there and checks
        the stack is back at the exception frame and d7 is kept."""
        uc = self.uc
        saved = uc.context_save()
        if d7 is not None:
            uc.reg_write(UC_M68K_REG_D7, d7)
        uc.reg_write(UC_M68K_REG_SR, 0x2700)    # supervisor; SR before A7 (stack swap)
        frame = struct.pack('>HI', 0x2000, STOP) if rte else struct.pack('>I', STOP)
        uc.reg_write(UC_M68K_REG_A7, sp - len(frame))
        uc.mem_write(sp - len(frame), frame)
        d7_in = uc.reg_read(UC_M68K_REG_D7)
        start = self.s[sym] if isinstance(sym, str) else sym
        until = start + bytes(uc.mem_read(start, 64)).index(b'\x4e\x73') if rte else STOP
        uc.emu_start(start, until, count=200000)
        assert uc.reg_read(UC_M68K_REG_PC) == until, '%s: %s did not return' % (self.name, sym)
        if rte:
            assert uc.reg_read(UC_M68K_REG_A7) == sp - len(frame), '%s: %s stack off' % (self.name, sym)
            assert uc.reg_read(UC_M68K_REG_D7) == d7_in, '%s: %s lost d7' % (self.name, sym)
        uc.context_restore(saved)

    def step_main(self, n):
        """Advance the idle loop poll by up to n instructions."""
        uc = self.uc
        if not self.main:
            uc.reg_write(UC_M68K_REG_D7, 64)
            uc.reg_write(UC_M68K_REG_SR, 0x2000)
            uc.reg_write(UC_M68K_REG_A7, 0xffe000 - 4)
            uc.mem_write(0xffe000 - 4, struct.pack('>I', STOP))
            uc.reg_write(UC_M68K_REG_PC, self.s['link_poll'])
        uc.emu_start(uc.reg_read(UC_M68K_REG_PC), STOP, count=n)
        self.main = uc.reg_read(UC_M68K_REG_PC) != STOP

    def vblank(self):
        # the ISR uses its own stack area so it can interrupt step_main
        self.call('link_vbl', sp=0xffd800)
        self.call('link_poll', d7=8, sp=0xffd800)

    def hint(self):
        self.call('hint_hook', sp=0xffd400, rte=True)

    def reset(self):
        self.uc.mem_write(0xff0000, b'\0' * 0x10000)
        self.main = None
        self.call('link_init')

    # game side: enqueue like C2 $18676, consume like $186ba
    def enqueue(self, data):
        for b in data:
            if self.u16(0xffa524) >= 255:
                return
            head = self.u16(0xffa520)
            self.w8(TXRING + head, b)
            self.w16(0xffa520, (head + 1) & 0xff)
            self.w16(0xffa524, self.u16(0xffa524) + 1)
            self.sent.append(b)

    def consume(self):
        n = self.u16(0xffa52c)
        tail = self.u16(0xffa52a)
        for _ in range(n):
            self.got.append(self.u8(RXRING + tail))
            tail = (tail + 1) & 0xff
        self.w16(0xffa52a, tail)
        self.w16(0xffa52c, 0)

    @property
    def flag(self): return self.u8(0xffa500)


class C2Console(Console):
    """Sega C2: CN2 port C bits 0/1 in (peer data/strobe), port D bits 5/4 out."""

    def __init__(self, rom, syms, name, cable):
        super().__init__(rom, syms, name, cable)
        self.inv = syms['OUT_INV']
        self.portd = 0xa0 | (1 ^ self.inv) << 4   # the patched boot value ($8fc): strobe released
        self.uc.mmio_map(0x840000, 0x1000, self.io_r, None, self.io_w, None)

    def out(self, bit):               # level on our CN2 output pin
        return ((self.portd >> bit) & 1) ^ self.inv

    def io_r(self, uc, off, size, d):
        if off == 5:
            peer = self.cable.peer(self)
            if peer is None:
                return 0xff           # pull-ups
            return 0xfc | peer.out(5) | (peer.out(4) << 1)
        return self.portd if off == 7 else 0xff

    def io_w(self, uc, off, size, value, d):
        if off == 7:
            self.portd = value & 0xff


class Cable:
    def __init__(self): self.a = self.b = None; self.plugged = True
    def peer(self, c):
        if not self.plugged: return None
        return self.b if c is self.a else self.a


def frames(a, b, n, traffic=True, rng=random, busy=False):
    """busy: no idle poll at all, only line interrupts (HINTS a frame each)"""
    for _ in range(n):
        for c in (a, b):
            other = b if c is a else a
            # shortcut: outside LINK (5) and KILL (7, a poll may still hold the lock)
            # every poll returns at once, so draw the same numbers and skip the
            # emulation; emulate always if the poll ever does work while unlinked
            live = a.u8(0xffa560) in (5, 7) or b.u8(0xffa560) in (5, 7)
            budget = 0 if busy else rng.randint(200, 3000)   # idle time this frame
            while busy and c.main:
                c.step_main(50)                       # the main loop ends its idle poll first
            for _ in range(c.HINTS // 2 if busy and live else 0):
                c.hint(); other.hint()
            while budget > 0:
                k = rng.randint(1, 7)
                hint = rng.random() < 0.1             # lands mid-poll: must back off
                k2 = rng.randint(1, 7)
                if live:
                    c.step_main(k)
                    if hint:
                        c.hint()
                    other.step_main(k2)
                budget -= k
            c.vblank()                                # often lands mid-poll
            if c.u8(0xffa56d):
                c.drops += 1
                c.w8(0xffa56d, 0)                     # task runner restarts tasks
            if traffic and c.flag & 0x80:
                if rng.random() < 0.3:
                    c.enqueue(bytes(rng.getrandbits(8) for _ in range(rng.randint(1, 40))))
                c.consume()


def vblank_lockstep(a, b):
    """Both VBlank handlers at once, one instruction each in turn."""
    ctx = []
    for c in (a, b):
        uc = c.uc
        ctx.append(uc.context_save())
        uc.reg_write(UC_M68K_REG_SR, 0x2700)
        uc.reg_write(UC_M68K_REG_A7, 0xffd800 - 4)
        uc.mem_write(0xffd800 - 4, struct.pack('>I', STOP))
        uc.reg_write(UC_M68K_REG_PC, c.s['link_vbl'])
    while any(c.uc.reg_read(UC_M68K_REG_PC) != STOP for c in (a, b)):
        for c in (a, b):
            if c.uc.reg_read(UC_M68K_REG_PC) != STOP:
                c.uc.emu_start(c.uc.reg_read(UC_M68K_REG_PC), STOP, count=1)
    for c, saved in zip((a, b), ctx):
        c.uc.context_restore(saved)


def wait_link(a, b, limit=1200):
    """Run frames until both are linked; a master never links without a slave."""
    prev = {a: a.u8(0xffa560), b: b.u8(0xffa560)}
    for i in range(limit):
        frames(a, b, 1, traffic=False)
        for x, y in ((a, b), (b, a)):
            # on entering the link, a master's peer must be a slave (acking) or
            # linked; a slave may be a frame ahead of its master
            ok = (4, 5, 7) if x.flag == 0x81 else (3, 4, 5, 7)
            st = x.u8(0xffa560)
            assert st != 5 or prev[x] == 5 or y.u8(0xffa560) in ok, \
                '%s linked with no peer (states %d %d)' % (x.name, st, y.u8(0xffa560))
        prev = {a: a.u8(0xffa560), b: b.u8(0xffa560)}
        if a.flag & 0x80 and b.flag & 0x80 and a.u8(0xffa560) == 5 == b.u8(0xffa560):
            return i
    raise AssertionError('no link: a=%02x b=%02x states %d %d' % (
        a.flag, b.flag, a.u8(0xffa560), b.u8(0xffa560)))


def check_streams(a, b):
    for x, y in ((a, b), (b, a)):
        assert x.sent[:len(y.got)] == y.got, '%s->%s stream corrupt' % (x.name, y.name)


def drain(a, b, n=120):
    # A full TX ring plus a turn in flight can exceed the 255-byte RX limit.
    for i in range(n):
        frames(a, b, 1, traffic=False)
        for c in (a, b):
            if c.u16(0xffa52c) == 255 or i == n - 1:
                c.consume()
    check_streams(a, b)
    assert len(a.got) == len(b.sent) and len(b.got) == len(a.sent), 'bytes still in flight'


def check_turn_commit(a, b):
    s = a.s
    body = b'\x00\x00\x52'

    def before_last_symbol():
        b.enqueue(body)
        for _ in range(256):
            a.call('link_poll', d7=1)
            if (a.u8(s['L_PHASE']) == 6 and a.u8(s['L_NIB']) == 1
                    and not b.u8(s['L_CNT']) and not b.u8(s['L_WAIT'])):
                return  # B has processed the previous ack, last symbol still unsent
            b.call('link_poll', d7=1)
        raise AssertionError('missed final symbol')

    for end in ('unplug', 'reset', 'pass'):
        a.cable.plugged = True
        a.reset(); b.reset()
        for _ in range(300):
            a.call('link_vbl'); b.call('link_vbl')
            if (a.flag, b.flag) == (0x81, 0x82):
                break
        else:
            raise AssertionError('failed to elect A as master')
        a.w16(s['RXHEAD'], 254); a.w16(s['RXTAIL'], 254)  # body wraps the ring
        before_last_symbol()
        assert a.u8(s['L_LASTIN']) == 0  # release can mimic the last rising edge
        if end == 'unplug':
            a.cable.plugged = False
        elif end == 'reset':
            b.reset()
        else:
            b.call('link_poll', d7=1)
        a.call('link_poll', d7=1)
        assert a.u8(s['L_PHASE']) == 7, 'last edge did not complete the body'
        assert (a.u16(s['RXHEAD']), a.u16(s['RXCOUNT'])) == (254, 0), end + ': body visible before turn pass'
        if end != 'pass':
            for _ in range(s['STALL_MAX'] + 2):
                a.vblank()
            assert a.flag == 0 and a.u16(s['RXCOUNT']) == 0, 'drop published a partial turn'
            continue

        b.call('link_poll', d7=1)
        a.call('link_poll', d7=1)
        assert (a.u16(s['RXHEAD']), a.u16(s['RXCOUNT'])) == (1, 3)
        assert a.u8(s['L_BYTE']) == 252, 'credit must include the new body'

        # The next turn ends on a falling edge. Unplug between the strobe and data reads.
        before_last_symbol()
        assert a.u8(s['L_LASTIN']) == 1
        b.call('link_poll', d7=1)
        for _ in range(100):
            a.step_main(1)
            if not a.u8(s['L_LASTIN']):
                break
        else:
            raise AssertionError('missed falling edge')
        a.cable.plugged = False
        a.step_main(500)
        assert not a.main and (a.u16(s['RXHEAD']), a.u16(s['RXCOUNT'])) == (1, 3)
        a.consume()
        assert a.got[-3:] == body
        a.vblank()
        assert a.flag == 0, 'strobe changed before ack without a drop'


def main():
    random.seed(1)
    md = sys.argv[sys.argv.index('--md') + 1] if '--md' in sys.argv else build.MD_ROM
    arc = sys.argv[sys.argv.index('--arcade') + 1] if '--arcade' in sys.argv else build.ARCADE_ZIP
    c2 = '--c2' in sys.argv
    if c2:
        rom = bytes(build_c2.build_c2(build.arcade_program(arc))[0])
        syms = json.load(open(build_c2.C2_SYMS))
    else:
        rom, syms = build.build(open(md, 'rb').read(), build.arcade_program(arc))
    cable = Cable()
    kind = C2Console if c2 else Console
    a, b = kind(rom, syms, 'A', cable), kind(rom, syms, 'B', cable)
    cable.a, cable.b = a, b

    # nothing connected: never links, never stalls the game
    cable.plugged = False
    a.reset()
    for _ in range(100):
        a.vblank(); a.step_main(500)
    assert not a.flag & 0x80
    cable.plugged = True

    # A comes up first: A master
    b.reset()
    t = wait_link(a, b)
    assert (a.flag, b.flag) == (0x81, 0x82), (hex(a.flag), hex(b.flag))
    print('linked after %d frames: A=%02x B=%02x' % (t, a.flag, b.flag))
    frames(a, b, 300)
    drain(a, b)
    print('streams ok: A->B %d bytes, B->A %d bytes' % (len(a.sent), len(b.sent)))

    # game busy all frame: line interrupts alone keep both streams moving
    got = len(a.got) + len(b.got)
    frames(a, b, 300, busy=True)
    for c in (a, b):
        c.consume()
    check_streams(a, b)
    moved = len(a.got) + len(b.got) - got
    assert moved > 300, 'line interrupts moved too little'
    drain(a, b)
    print('busy frames ok: %d bytes moved by line interrupts alone' % moved)

    # unplug: both drop within the stall timeout, replug relinks
    cable.plugged = False
    frames(a, b, 260, traffic=False)
    assert not a.flag & 0x80 and not b.flag & 0x80, 'no drop on unplug'
    assert a.drops and b.drops, 'L_DROP not raised'
    cable.plugged = True
    for c in (a, b):
        c.sent, c.got = bytearray(), bytearray()
    t = wait_link(a, b)
    print('relinked %d frames after replug: A=%02x B=%02x' % (t, a.flag, b.flag))
    frames(a, b, 200)
    drain(a, b)

    # B resets mid-game: both recover
    b.reset()
    frames(a, b, 300, traffic=False)      # A notices and drops, then both re-elect
    wait_link(a, b, 900)
    for c in (a, b):
        c.consume()
        c.sent, c.got = bytearray(), bytearray()
    frames(a, b, 200)
    drain(a, b)
    print('recovered from reset: A=%02x B=%02x' % (a.flag, b.flag))

    # wire out of step: a count over B's free space, or over 32, makes B drop
    def bad_count(poke):
        a.enqueue(bytes(100))
        for _ in range(100000):
            a.step_main(3); b.step_main(3)
            # B has the high nibble of A's count 32 (phase 5); A has not sent the low one
            # (C2: B has the first bit of it)
            if (b.u8(0xffa566), b.u8(0xffa567), a.u8(0xffa568)) == (5, 1, 32) and (c2 or a.u8(0xffa567) == 0):
                break
        else:
            raise AssertionError('A never sent a count of 32')
        poke()
        drops = b.drops
        frames(a, b, 5, traffic=False)
        assert b.drops > drops, 'oversized count accepted'
    bad_count(lambda: b.w16(0xffa52c, 250))       # B offered room for 32, now has 5
    wait_link(a, b)                               # only B dropped: A must stall out, both relink
    bad_count(lambda: (a.w8(0xffa569, 0x21), a.w8(0xffa568, 0x21)))  # low nibble 1: 33
    print('oversized count drops the link')

    # simultaneous power-on (same frame): election still resolves
    for seed in range(5):
        random.seed(100 + seed)
        a.reset(); b.reset()
        for c in (a, b):
            c.sent, c.got = bytearray(), bytearray()
        wait_link(a, b, 1200)
        assert {a.flag, b.flag} == {0x81, 0x82}
    print('simultaneous start resolves')

    # both read TR before either drives TH low: two masters, still one link
    for seed in range(3):
        random.seed(200 + seed)
        a.reset(); b.reset()
        while a.u8(0xffa560) != 1:
            for c in (a, b):
                c.vblank()
        vblank_lockstep(a, b)
        assert a.u8(0xffa560) == b.u8(0xffa560) == 2, 'no collision staged'
        wait_link(a, b)
        assert {a.flag, b.flag} == {0x81, 0x82}
    print('master collision resolves')
    if not c2:
        check_turn_commit(a, b)
        print('turn pass commits a wrapped body, unplug and reset discard it')
    print('ok')


if __name__ == '__main__':
    main()
