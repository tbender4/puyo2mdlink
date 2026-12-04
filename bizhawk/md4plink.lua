-- md4plink for BizHawk: links two EmuHawk instances running the Puyo Puyo 2
-- 4-player link build, either the Mega Drive one (Genesis core gpgx) or the Sega
-- C2 one (MAME core, out/c2/puyopuy2.zip from build_c2.py). Both builds share
-- the driver (src/wire.s), its RAM and its election, so one bridge serves both.
--
-- BizHawk Lua cannot change what the CPU reads from the EXT port (C2: CN2), so
-- unlike the MAME plugins this bridge skips the wire. It finishes the console's own
-- election (an empty port reads TR high: ST_MACK -> link_up $81; ST_SLAVE
-- with the timer at 1 -> link_up $82), parks the driver in state 0 (no poll,
-- no stall watchdog) and moves whole bytes between the TX/RX rings once per
-- frame, through the same journals as the MAME plugin (transport.lua).
-- Side A is master (players 1/2), side B slave (players 3/4).
--
-- env: MD4PLINK_SIDE = A | B, MD4PLINK_DIR = fresh folder shared by both.

local here = debug.getinfo(1, 'S').source:sub(2):match('^(.*)[/\\]') or '.'
local transport = dofile(here .. '/../mame/md4plink/transport.lua')

local LINKFLAG, TXTAIL, TXCOUNT = 0xffa500, 0xffa522, 0xffa524
local RXHEAD, RXCOUNT = 0xffa528, 0xffa52c
local TXRING, RXRING = 0xffa800, 0xffa900
local L_STATE, L_TIMER = 0xffa560, 0xffa564
local ST_IDLE, ST_MWAIT, ST_MACK, ST_SLAVE, ST_LINK, ST_KILL = 0, 2, 3, 4, 5, 7

while emu.getsystemid() ~= 'GEN' and emu.getsystemid() ~= 'Arcade' do emu.frameadvance() end
local arcade = emu.getsystemid() == 'Arcade'
-- the 68000's 64 KB of work RAM ($ff0000; the C2 mirrors it at $e00000)
local RAM = mainmemory.getname()
if arcade then
	for _, d in pairs(memory.getmemorydomainlist()) do   -- 0-indexed table
		if d:find(': ram :', 1, true) then RAM = d end
	end
	assert(RAM ~= mainmemory.getname(), 'no C2 work RAM domain')
	-- the link build's entry table (bra) at build_c2.py BASE
	assert(memory.read_u16_be(0x2ea90, mainmemory.getname()) == 0x6000,
		'stock C2 program: load out/c2/puyopuy2.zip from build_c2.py')
end
local function rd8(a) return memory.read_u8(a & 0xffff, RAM) end
local function wr8(a, v) memory.write_u8(a & 0xffff, v, RAM) end
local function rd16(a) return memory.read_u16_be(a & 0xffff, RAM) end
local function wr16(a, v) memory.write_u16_be(a & 0xffff, v, RAM) end

local side = os.getenv('MD4PLINK_SIDE') or 'A'
assert(side == 'A' or side == 'B', 'MD4PLINK_SIDE must be A or B')
local peer = (side == 'A') and 'B' or 'A'
local dir = os.getenv('MD4PLINK_DIR') or (here .. '/session')
local logf = io.open(dir .. '/' .. side .. '.log', 'a')
local function log(msg)
	console.log(msg)
	if logf then logf:write(os.date('%H:%M:%S ') .. msg .. '\n'); logf:flush() end
end

local link, err = transport.new(dir .. '/' .. side .. '_to_' .. peer .. '.bin',
	dir .. '/' .. peer .. '_to_' .. side .. '.bin', log)
assert(link, tostring(err) .. ' (set MD4PLINK_DIR to a new folder, or use bizhawk/link2.ps1)')
log('=== start side ' .. side .. (arcade and ' (C2)' or ' (MD)') .. ' ===')
link:reset()

local linked, silent, heard = false, 0, false

local function drop(why)
	log('link down: ' .. why)
	linked = false
	link:reset()
end

local function frame()
	link:poll()
	local ok = link:handshake()
	local st = rd8(L_STATE)
	if not linked then
		if st == ST_LINK then             -- our link_up ran: park the driver
			wr8(L_STATE, ST_IDLE)
			linked, silent, heard = true, 0, false
			log('link up as ' .. (side == 'A' and 'master' or 'slave'))
		elseif ok and st == ST_MWAIT then
			if side == 'A' then
				wr8(L_STATE, ST_MACK)
			else
				wr16(L_TIMER, 1)
				wr8(L_STATE, ST_SLAVE)
			end
		end
		return
	end
	-- console dropped (parser gave up, reset, power cycle) or the journal broke
	if rd8(LINKFLAG) < 0x80 or st ~= ST_IDLE then return drop('console state ' .. st) end
	if not link:valid() then
		wr8(L_STATE, ST_KILL)              -- vbl_kill: wire_drop, quiet, re-elect
		return drop('journal')
	end
	-- the arcade heartbeat comes every 30 frames: 4 s of silence = unplugged,
	-- counted from the first peer data (as the MAME plugins)
	if #link.queue > 0 then heard, silent = true, 0 elseif heard then silent = silent + 1 end
	if silent > 240 then
		wr8(L_STATE, ST_KILL)
		return drop('peer silent for 4 s')
	end
	-- peer -> RX ring, as much as fits
	local n = math.min(#link.queue, 255 - rd16(RXCOUNT))
	if n > 0 then
		local head = rd8(RXHEAD + 1)
		for i = 1, n do wr8(RXRING + ((head + i - 1) & 255), link.queue[i]) end
		wr8(RXHEAD + 1, (head + n) & 255)
		wr16(RXCOUNT, rd16(RXCOUNT) + n)
		link.queue = { table.unpack(link.queue, n + 1) }
	end
	-- TX ring -> peer
	n = rd16(TXCOUNT)
	if n > 0 then
		local tail, bytes = rd8(TXTAIL + 1), {}
		for i = 0, n - 1 do bytes[#bytes + 1] = rd8(TXRING + ((tail + i) & 255)) end
		if link:send(string.char(table.unpack(bytes))) == n then
			wr8(TXTAIL + 1, (tail + n) & 255)
			wr16(TXCOUNT, 0)
		end
	end
end

if MD4PLINK_LIB then return frame end   -- a script that runs its own frame loop calls frame() once per frame

while true do
	frame()
	emu.frameadvance()
end
