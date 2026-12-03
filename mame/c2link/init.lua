-- c2link: links two MAME instances running Puyo Puyo 2 (Sega C2, puyopuy2) with
-- the CN2 link build (build_c2.py), as if their CN2 headers were cabled together.
--
-- At machine start it patches the stock program in memory from out/c2/patch.lua
-- (no ROM checksum warning; the ROM files stay stock). Then, like md4plink, each
-- instance plays the remote board's side of the wire protocol (src/wire.s, one bit
-- per handshake) against its own 68000: a write tap on port D sees the local
-- board's data/strobe pins, a read tap on port C answers with the virtual peer's,
-- so bits move at local CPU speed. Bytes travel between the instances through
-- md4plink's journals. Side A always ends up master ($81), B slave ($82).
--
-- env: C2LINK_SIDE = A | B, C2LINK_DIR = fresh folder shared by both,
--      C2LINK_PATCH = patch.lua (default ../../out/c2/patch.lua from this plugin;
--      it also carries the build's output polarity, OUT_INV).

local exports = {
	name = 'c2link',
	version = '0.1.0',
	description = 'Puyo Puyo 2 (Sega C2) CN2 link between two instances',
	license = 'CC0',
	author = { name = 'puyo2mdlink' } }

local transport_factory = require('md4plink.transport')

local PORTC, PORTD = 0x840004, 0x840006     -- word bases; the ports are the odd bytes
local L_STATE = 0xffa560
local ST_MWAIT, ST_MACK, ST_SLAVE, ST_LINK = 2, 3, 4, 5
local DOUT, SOUT = 5, 4                      -- port D bits: CN2 pins 10 / 11
local plugin_dir = debug.getinfo(1, 'S').source:sub(2):match('(.*[/\\])') or './'

local side, link, logf, space, out_inv
local write_tap, read_tap, prestart_sub, frame_sub, stop_sub
local started = false
local portd = 0                             -- set by every port D write before it is read
local v = {}

local function log(msg)
	if logf then logf:write(os.date('%H:%M:%S ') .. msg .. '\n'); logf:flush() end
end

local function peer_reset(state)
	v = { state = state, th = 1, dval = 1, lastin = 1, phase = 4,
		nib = 0, byte = 0, cnt = 0, credit = 0, outq = {}, inbuf = {},
		frames = 0, deferred = false, idle_in = false }
end

-- the local board's output pin levels
local function pin(bit) return ((portd >> bit) & 1) ~ out_inv end

-- ---- peer as sender ----
local function send_bit()
	v.dval = (v.byte >> (7 - v.nib)) & 1
	v.th = v.th ~ 1
end

local function start_byte()
	if v.phase == 0 then
		v.byte = 255                       -- our journal never fills
	elseif v.phase == 1 then
		local n = math.min(#v.outq, 32, v.credit)
		v.byte, v.cnt = n, n
		if n == 0 then v.phase = 2 end
	else
		v.byte = table.remove(v.outq, 1)
		v.cnt = v.cnt - 1
	end
end

local function take_turn()
	v.phase, v.nib, v.deferred = 0, 0, false
	start_byte()
	send_bit()
end

local function next_byte()
	if v.phase == 2 and v.cnt == 0 then   -- pass the turn
		v.th = v.th ~ 1
		v.phase, v.nib = 4, 0
		return
	end
	if v.phase < 2 then v.phase = v.phase + 1 end
	start_byte()
	send_bit()
end

-- ---- local strobe edge: the whole peer reacts here ----
local function on_th_edge(th)
	v.lastin = th
	if v.phase < 4 then                    -- our bit was acked
		if v.nib < 7 then
			v.nib = v.nib + 1
			send_bit()
		else
			v.nib = 0
			next_byte()
		end
		return
	end
	if v.phase == 7 then                   -- turn passed to us
		-- nothing to say and the board had nothing either: answer at the
		-- next frame so idle ping-pong costs one exchange per frame
		if #v.outq == 0 and v.idle_in then v.deferred = true else take_turn() end
		return
	end
	v.th = v.th ~ 1                        -- ack
	v.byte = ((v.byte << 1) | pin(DOUT)) & 0xff
	if v.nib < 7 then v.nib = v.nib + 1; return end
	v.nib = 0
	local byte = v.byte
	if v.phase == 4 then
		v.credit, v.phase = byte, 5
	elseif v.phase == 5 then
		v.cnt = byte
		v.idle_in = byte == 0
		v.phase = (byte == 0) and 7 or 6
	else
		v.inbuf[#v.inbuf + 1] = byte
		v.cnt = v.cnt - 1
		if v.cnt == 0 then v.phase = 7 end
	end
end

local function on_portd_write(offset, value, mask)
	if mask & 0xff == 0 then return end
	portd = value & 0xff
	local th = pin(SOUT)
	if v.state == 'link' then
		if th ~= v.lastin then on_th_edge(th) end
	elseif v.state == 'elect' and side == 'B' and th == 1 and space:read_u8(L_STATE) == ST_SLAVE then
		-- the slave's ack: we are master and own the turn
		v.state, v.lastin = 'link', 1
		log('link up as slave board')
		take_turn()
	end
end

local function on_portc_read(offset, value, mask)
	if mask & 0xff == 0 then return value end
	return (value & ~3) | v.dval | (v.th << 1)  -- CN2 pin 2 = peer data, pin 3 = peer strobe
end

-- ---- per frame: journals, election, liveness ----
local function do_frame()
	if not started then return end
	link:poll()
	local ok = link:handshake()
	local st = space:read_u8(L_STATE)
	if v.state == 'link' then
		if (st ~= ST_LINK and st ~= ST_MACK) or not link:valid() then
			log(string.format('link down (board state %d, journal %s)', st, tostring(link:valid())))
			link:reset()
			peer_reset('absent')
			return
		end
		-- the arcade heartbeat arrives every 30 frames; silence = the other
		-- instance is gone, so stop answering like an unplugged cable
		v.silent = (#link.queue > 0) and 0 or (v.silent or 0) + 1
		if v.silent > 240 then
			log('peer silent for 4 s: cable unplugged')
			link:reset()
			peer_reset('absent')
			return
		end
		for _, b in ipairs(link.queue) do v.outq[#v.outq + 1] = b end
		link.queue = {}
		while #v.inbuf > 0 do
			local n = math.min(#v.inbuf, 255)
			local chunk = string.char(table.unpack(v.inbuf, 1, n))
			if link:send(chunk) ~= n then break end
			v.inbuf = { table.unpack(v.inbuf, n + 1) }
		end
		if v.deferred then take_turn() end
		return
	end
	if not ok then
		peer_reset('absent')
		return
	end
	if v.state == 'absent' then
		peer_reset('elect')
		log('peer instance ready, electing')
	end
	v.frames = v.frames + 1
	if side == 'A' then
		-- board must go present first, then we show up and ack
		if v.th == 1 and st == ST_MWAIT then
			v.th, v.frames = 0, 0
		elseif v.th == 0 and st == ST_MACK and v.frames >= 2 then
			v.th, v.state, v.lastin, v.phase, v.nib = 1, 'link', 0, 4, 0
			log('link up as master board')
		end
	else
		v.th = 0                           -- present before the board looks
	end
end

local function apply_patch()
	local path = os.getenv('C2LINK_PATCH') or (plugin_dir .. '../../out/c2/patch.lua')
	local patch = dofile(path)
	local ranges = patch.ranges
	out_inv = patch.out_inv                -- OUT_INV of the build (output polarity)
	local rom = manager.machine.memory.regions[':maincpu']
	for _, r in ipairs(ranges) do
		local at, hex = r[1], r[2]
		for i = 0, #hex // 2 - 1 do
			-- the region holds host-order 16-bit words: patch bytes inside their word
			local a, b = at + i, tonumber(hex:sub(2 * i + 1, 2 * i + 2), 16)
			local w = rom:read_u16(a & ~1)
			if a & 1 == 0 then w = (w & 0x00ff) | (b << 8) else w = (w & 0xff00) | b end
			rom:write_u16(a & ~1, w)
		end
	end
	-- check through the CPU's view
	for _, r in ipairs(ranges) do
		local at, hex = r[1], r[2]
		for i = 0, #hex // 2 - 1 do
			assert(space:read_u8(at + i) == tonumber(hex:sub(2 * i + 1, 2 * i + 2), 16),
				string.format('c2link: patch readback at %x', at + i))
		end
	end
	log(string.format('patched %d ranges from %s', #ranges, path))
end

local function do_prestart()
	for _, tap in ipairs({ write_tap, read_tap }) do tap:remove() end
	if emu.romname() ~= 'puyopuy2' then return end
	side = os.getenv('C2LINK_SIDE') or 'A'
	assert(side == 'A' or side == 'B', 'C2LINK_SIDE must be A or B')
	local peer = (side == 'A') and 'B' or 'A'
	local dir = os.getenv('C2LINK_DIR') or (lfs.currentdir() .. '/c2link')
	pcall(lfs.mkdir, dir)
	if not logf then logf = io.open(dir .. '/' .. side .. '.log', 'a') end
	space = manager.machine.devices[':maincpu'].spaces['program']
	apply_patch()
	if not link then
		local err
		link, err = transport_factory.new(dir .. '/' .. side .. '_to_' .. peer .. '.bin',
			dir .. '/' .. peer .. '_to_' .. side .. '.bin', log)
		if not link then
			log('[transport-error] ' .. tostring(err) .. ' (set C2LINK_DIR to a new folder)')
			return
		end
	end
	log('=== start side ' .. side .. ' ===')
	link:reset()
	peer_reset('absent')
	write_tap = space:install_write_tap(PORTD, PORTD + 1, 'c2link_d', on_portd_write)
	read_tap = space:install_read_tap(PORTC, PORTC + 1, 'c2link_c', on_portc_read)
	started = true
end

local function do_stop()
	if logf then log('=== stop ==='); logf:close(); logf = nil end
	started = false
end

function exports.startplugin()
	prestart_sub = emu.register_prestart(do_prestart)
	frame_sub = emu.add_machine_frame_notifier(do_frame)
	stop_sub = emu.add_machine_stop_notifier(do_stop)
end

return exports
