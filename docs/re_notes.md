# Reverse-engineering notes (C2 arcade vs Mega Drive)

Addresses: C2 = merged `puyopuy2` program (`epr-17241` even, `epr-17240` odd);
MD = `Puyo Puyo 2 (Japan) (v1.1).md`. Found by aligning the two instruction
streams (difflib over capstone output with ROM addresses masked).

## RAM (same in both)
- `$ffa142` player count / mode: 2 = VS, 3, 4 = linked 4P (no `#4` check survives in MD).
- `$ffa13f` bits 2/3: remote players 3P/4P present (used by the C2 centre-panel drawing).
- `$ffa500-$ffa55f` link state, `$ffa580`/`$ffa5c0` link TCBs, `$ffa600`/`$ffa628` local
  field summaries (3 parts x 12 bytes, dirty bits at +$24, `$88` at +$25 = topped out),
  `$ffa650`/`$ffa6a0` remote summaries, `$ffa7e0-$ffa7ff` garbage per source (kept in MD).

## Code the MD build dropped (link markers inside)
Deletion = C2 range between two aligned blocks whose MD images are shorter.

| C2 range | bytes | MD range | bytes | markers |
|---|---|---|---|---|
| `0035cc-003760` | 404 | `002fca-00301c` | 82 | $18196.l $ffa500 $ffa509 $ffa511 $ffa515 |
| `003d50-004982` | 3122 | `00325a-00325a` | 0 | $ffa142 |
| `004a12-004a4c` | 58 | `0032ea-0032f6` | 12 | $ffa142 |
| `004a5e-004ae8` | 138 | `003308-003374` | 108 | $ffa142 |
| `00532e-005374` | 70 | `003b78-003b8e` | 22 | $ffa142 $ffa502 $ffa530 $ffa531 |
| `0053fa-005436` | 60 | `003c14-003c22` | 14 | $ffa142 $ffa502 $ffa531 |
| `00627e-0062fa` | 124 | `004a70-004a98` | 40 | $ffa500 $ffa517 |
| `006334-006396` | 98 | `004ad2-004b00` | 46 | $ffa142 $ffa500 |
| `0064ae-0065e6` | 312 | `004c26-004c28` | 2 | $ffa500 $ffa502 $ffa530 $ffa531 $ffa537 |
| `007f0e-007f3a` | 44 | `006546-006560` | 26 | $ffa142 |
| `007f54-007f98` | 68 | `00657a-0065a8` | 46 | $ffa142 |
| `007fa8-00802e` | 134 | `0065b8-006614` | 92 | $ffa502 $ffa530 |
| `00a372-00a3b2` | 64 | `008996-0089c8` | 50 | $ffa580 |
| `00a3dc-00a434` | 88 | `0089f2-008a1a` | 40 | $ffa5c0 |
| `00c026-00c036` | 16 | `00a3c0-00a3c0` | 0 | $ffa502 $ffa530 |
| `00c32a-00c352` | 40 | `00a6b4-00a6b4` | 0 | $ffa142 $ffa600 $ffa628 |
| `00c5b0-00c65c` | 172 | `00a8ea-00a930` | 70 | $ffa142 |
| `00d42c-00da7e` | 1618 | `00b6f4-00b6fe` | 10 | $191c2.l $192b2.l $ffa142 $ffa502 $ffa506 $ffa518 $ffa519 $ffa530 $ffa532 $ffa53 |
| `00db24-00db98` | 116 | `00b79a-00b7e2` | 72 | $ffa502 $ffa506 $ffa530 $ffa531 |
| `00dc82-00dd28` | 166 | `00b8cc-00b8cc` | 0 | $ffa142 $ffa502 $ffa530 $ffa537 $ffa538 $ffa53c $ffa540 $ffa550 $ffa554 $ffa558 |
| `00de7c-00df02` | 134 | `00ba10-00ba2a` | 26 | $ffa142 $ffa500 $ffa502 $ffa530 |
| `00df10-00df36` | 38 | `00ba38-00ba48` | 16 | $ffa502 $ffa530 |
| `00e02c-00e0e0` | 180 | `00bade-00baec` | 14 | $ffa142 $ffa502 $ffa530 |
| `00e100-00e110` | 16 | `00bb0c-00bb0c` | 0 | $ffa502 $ffa530 |
| `00e186-00e196` | 16 | `00bb70-00bb70` | 0 | $ffa502 $ffa530 |
| `00eb0a-00eb1c` | 18 | `00c4e4-00c4e8` | 4 | $ffa500 |
| `017338-017352` | 26 | `014ff4-014ffe` | 10 | $ffa500 |
| `018196-019316` | 4480 | `015e32-015e38` | 6 | $18236.l $1853c.l $ffa142 $ffa500 $ffa502 $ffa503 $ffa504 $ffa506 $ffa507 $ffa50 |
| `019324-019476` | 338 | `015e46-015e64` | 30 | $ffa500 $ffa502 $ffa513 $ffa517 |
| `019484-01960c` | 392 | `015e72-015ee0` | 110 | $ffa500 $ffa513 $ffa517 |
| `019632-019aaa` | 1144 | `015f06-015f46` | 64 | $19ab8.l $ffa500 $ffa502 $ffa507 $ffa513 $ffa517 $ffa530 $ffa531 |
| `019d9c-019e5a` | 190 | `016058-016070` | 24 | $ffa513 |
| `01a87c-01a8d0` | 84 | `0166dc-0166f0` | 20 | $18fba.l |
| `01afc2-01b5b8` | 1526 | `016e28-016e72` | 74 | $182a4.l $19318.l $ffa500 $ffa502 $ffa513 $ffa517 |
| `01fdca-020b04` | 3386 | `01e114-01e1f6` | 226 | $ffa500 |
| `0237b8-02437e` | 3014 | `020f10-020f10` | 0 | $ffa142 $ffa500 $ffa502 $ffa530 $ffa531 |

## Calls into the cut comm region from kept code
- `$1911a` field-summary producer: C2 `$4f26`, `$5038`, `$5078` (gameplay).
- `$191c2` / `$192b2` draw remote summaries (centre panel, VRAM `$7b00-$7fe2`): from `$d706-$d844`.
- `$19318` / `$19336`: boot and `$254e`, `$1b1b2`.

## In-match link loop (C2 `$d66a-$d8e2`)
Per frame: send the 4-byte attack packet (`$da1e`) unless pending, draw the
remote summaries that changed (dirty bits at +$24 of `$ffa650`/`$ffa6a0`),
then queue one dirty local summary part as the 14-byte bit-4 packet
(round robin over 6 parts with `$ffa518`).

## Link messages, observed (two arcade cabinets via puyo2link, `capture/md4p/arcade_pair.ps1`)
Bit-2 packet = `$ffa530` (message) + `$ffa531` (argument). Low nibble = slot,
high nibble = state; the peer's copy lands at `$ffa7a0 + 2 * slot`. Master side,
frames from boot (one linked match with the input exerciser):

| frame | sent (writer PC) | received | meaning so far |
|---|---|---|---|
| 246-723 | slot 3: `$03` `$13` `$33` `$73` `$83` `$93` (`$188d8-$18d36`, lobby task `$188fc`) | peer's slot 3 in step | lobby: join, `$ffa13e/$ffa13f` = player count / present mask (ends 4 / `$0f`) |
| 723-811 | slot 4: `$04`, `$84` (`$18d6e`, `$2429a`) | `$04`/`$84` | rule select (C2 `$241ac`): one shared cursor over 3 rules, owned by the master. The slave sends its stick each frame (`$04`, `+$10` left, `+$20` right; `$84` = button); the master moves the cursor with both cabinets' sticks and sends `$44` + cursor; either cabinet's button, or the timer, confirms (`$84` + cursor). The slave's screen mirrors the master's cursor. |
| 928-966 | slot 6: `$26` arg `$ffa118` (`$6530`), slot 8: `$28` arg (`$5340`) | `$16`, `$28` | match settings, round setup |
| 1027 | slot 8: `$38` (`$d470`, task `$d42c`) | `$38` | round start |
| 1081-1085 | slot 8: `$78` (`$7ffa`); local `$f8` (`$8022`); slot b: `$0b` (`$d49c`) | `$78` | both pressed / ready; `$ffa506` = `$0b` = match running |
| 4657-6836 | slot b: `$1b`, `$9b` (`$c030`, `$e190`) | `$2b`, `$3b` | players topping out (`$ffa143` counts survivors) |
| 6837-6850 | slot d: `$1d` arg, `$0d` (`$db3c`, `$dccc`) | `$1d`, `$0d` | round result |
| 7000-7647 | slot c: `$4c`, `$6c` (`$de98`, `$e108`) | `$4c`, `$6c` | match end / continue, then back to the lobby (`$03`) |

So the round flow needs the gameplay gaps (`$532e`, `$627e-$65e6`, `$7f0e-$802e`,
`$c026`, `$c32a`, `$c5b0`, `$d42c-$da74`, `$db24`, `$dc82`, `$de7c-$e196`, `$eb0a`);
the lobby (`$188fc`) and rule select (`$237b8` gap, horizontal 3-rule carousel) are arcade screens the
MD needs its own small replacement for (end state: slot 3 at `$93`, slot 4 at `$84`,
`$ffa13e` = 4, `$ffa13f` = `$0f`).

## Wire: known limits (from the PC bridge review)
- **Watchdog, MD:** `$ffa504` rises 1 per frame and the heartbeat clears it about every
  30 frames (MAME `megadrij`, two linked instances, 2026-12-03). The limit is the copied
  C2 parser's `cmpi.w #$4b0` at `$18398`: no peer packet for 1200 frames (20 s NTSC,
  24 s PAL) drops the link, as on the C2 (watchdog at 1200 about 19.6 s after the peer reset,
  puyo2link `COMM_PROTOCOL_SPEC.md:1271-1273`).
- **Disconnect during a transfer.** In the old driver, unplugging just before the
  last symbol of `0x52` exposed `0x53` on C2 and `0x5f` on MD in the Unicorn model.
  The parser checks the sequence byte only (`$183ee-$183f8`).
  Both builds check that the strobe still matches when sampling data. A mismatch
  drops the link. They advance `RXHEAD` and `RXCOUNT` only on the turn-pass edge.
  The MAME plugins wait for the same edge before forwarding bytes.
  One stray edge cannot both finish a byte and pass the turn. Multiple edges
  during a power cycle and the actual pin levels on disconnect remain untested.
- **Peer switched off (untested):** an off console or board may hold the strobe input low,
  which the election reads as present: link, stall drop, quiet, repeat, about every 9 s.
  Not tested on the MD consoles either (dropped from `docs/cable.md` on 2026-12-10).
  Check for backfeeding before attempting any powered-off peer test.
