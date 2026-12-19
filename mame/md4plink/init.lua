-- md4plink: links two MAME instances running the Puyo Puyo 2 (Mega Drive)
-- 4-player link build, as if their EXT ports were cabled together.
--
-- Each instance plays the remote console's side of the wire protocol
-- (src/link.s) against its own 68000: memory taps on the EXT data/control
-- registers see the local console's TH/D writes and answer on TR/D at once,
-- so nibbles move at local CPU speed. The bytes themselves travel between
-- the instances through generation-tagged journals (transport.lua, from
-- puyo2link). Election is played from the local driver's own state byte,
-- so side A always ends up master ($81) and B slave ($82).
--
-- Tap and notifier handles live at file scope: MAME unsubscribes them when
-- the userdata is garbage collected.
--
-- env: MD4PLINK_SIDE = A | B, MD4PLINK_DIR = fresh folder shared by both.

local exports = {
	name = 'md4plink',
	version = '0.1.0',
	description = 'Puyo Puyo 2 (Mega Drive) EXT-port link between two instances',
	license = 'CC0',
	author = { name = 'puyo2mdlink' } }

local transport_factory = require('md4plink.transport')

local IO_DATA, IO_CTRL = 0xa10006, 0xa1000c      -- word bases; we use the odd byte
local L_STATE = 0xffa560
local ST_MWAIT, ST_MACK, ST_SLAVE, ST_LINK = 2, 3, 4, 5

local side, link, logf, space
local write_tap, ctrl_tap, read_tap, prestart_sub, frame_sub, stop_sub
local started = false

-- local console's EXT latches, and the virtual peer
local ctrl, data = 0, 0
local v = {}

local function log(msg)
	if logf then logf:write(os.date('%H:%M:%S ') .. msg .. '\n'); logf:flush() end
end

local function peer_reset(state)
	v = { state = state, th = 1, drive = false, dval = 0, lastin = 1, phase = 4,
		nib = 0, byte = 0, cnt = 0, credit = 0, outq = {}, inbuf = {}, ready = 0,
		frames = 0, deferred = false, idle_in = false, silent = 0 }
end

local function local_th() return (data >> 6) & 1 end

-- ---- peer as sender ----
local function send_nibble()
	v.dval = (v.nib == 0) and (v.byte >> 4) or (v.byte & 15)
	v.drive = true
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
	send_nibble()
end

local function next_byte()
	if v.phase == 2 and v.cnt == 0 then   -- release D, pass the turn
		v.drive = false
		v.th = v.th ~ 1
		v.phase, v.nib = 4, 0
		return
	end
	if v.phase < 2 then v.phase = v.phase + 1 end
	start_byte()
	send_nibble()
end

-- ---- local TH edge: the whole peer reacts here ----
local function on_th_edge(th)
	v.lastin = th
	if v.phase < 4 then                    -- our nibble was acked
		if v.nib == 0 then
			v.nib = 1
			send_nibble()
		else
			v.nib = 0
			next_byte()
		end
		return
	end
	if v.phase == 7 then                   -- turn passed to us
		v.ready = #v.inbuf                 -- only completed turns may reach the journal
		-- nothing to say and the console had nothing either: answer at the
		-- next frame so idle ping-pong costs one exchange per frame
		if #v.outq == 0 and v.idle_in then v.deferred = true else take_turn() end
		return
	end
	local nib = data & 15
	v.th = v.th ~ 1                        -- ack
	if v.nib == 0 then
		v.byte, v.nib = nib << 4, 1
		return
	end
	local byte = v.byte | nib
	v.nib = 0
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

local function on_data_write(offset, value, mask)
	if mask & 0xff == 0 then return end
	data = value & 0xff
	if v.state == 'link' and ctrl & 0x40 ~= 0 then
		local th = local_th()
		if th ~= v.lastin then on_th_edge(th) end
	elseif v.state == 'elect' and side == 'B' and ctrl & 0x40 ~= 0 and local_th() == 1
		and space:read_u8(L_STATE) == ST_SLAVE then
		-- the slave's ack: we are master and own the bus
		v.state, v.lastin = 'link', 1
		log('link up as slave console')
		take_turn()
	end
end

local function on_ctrl_write(offset, value, mask)
	if mask & 0xff ~= 0 then ctrl = value & 0xff end
end

local function on_read(offset, value, mask)
	if mask & 0xff == 0 then return value end
	local pins = 0x7f
	if v.drive then pins = (pins & ~15) | v.dval end
	if v.th == 0 then pins = pins & ~0x20 end
	pins = (pins & ~ctrl) | (data & ctrl)
	return (value & ~0xff) | (pins & 0x7f)
end

-- ---- per frame: journals, election, liveness ----
local function do_frame()
	if not started then return end
	link:poll()
	local ok = link:handshake()
	local st = space:read_u8(L_STATE)
	if v.state == 'link' then
		-- ST_MACK: our ack is out but the console has not had its VBlank yet
		if (st ~= ST_LINK and st ~= ST_MACK) or not link:valid() then
			log(string.format('link down (console state %d, journal %s)', st, tostring(link:valid())))
			link:reset()
			peer_reset('absent')
			return
		end
		-- the arcade heartbeat arrives every 30 frames; silence = the other
		-- instance is gone, so stop answering like an unplugged cable. Counted from
		-- the first peer data: after a one-sided drop the other console links up to
		-- ~4 s later (its stall, then its quiet); its own watchdog bounds that wait.
		if #link.queue > 0 then v.heard, v.silent = true, 0
		elseif v.heard then v.silent = v.silent + 1 end
		if v.silent > 240 then
			log('peer silent for 4 s: cable unplugged')
			link:reset()
			peer_reset('absent')
			return
		end
		for _, b in ipairs(link.queue) do v.outq[#v.outq + 1] = b end
		link.queue = {}
		while v.ready > 0 do
			local n = math.min(v.ready, 255)
			local chunk = string.char(table.unpack(v.inbuf, 1, n))
			if link:send(chunk) ~= n then break end
			v.ready = v.ready - n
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
		-- console must go present first, then we show up and ack
		if v.th == 1 and st == ST_MWAIT then
			v.th, v.frames = 0, 0
		elseif v.th == 0 and st == ST_MACK and v.frames >= 2 then
			v.th, v.state, v.lastin, v.phase, v.nib = 1, 'link', 0, 4, 0
			log('link up as master console')
		end
	else
		v.th = 0                           -- present before the console looks
	end
end

local function do_prestart()
	for _, tap in ipairs({ write_tap, ctrl_tap, read_tap }) do tap:remove() end
	if emu.romname() ~= 'megadrij' and emu.romname() ~= 'genesis' and emu.romname() ~= 'megadriv' then
		return
	end
	side = os.getenv('MD4PLINK_SIDE') or 'A'
	assert(side == 'A' or side == 'B', 'MD4PLINK_SIDE must be A or B')
	local peer = (side == 'A') and 'B' or 'A'
	local dir = os.getenv('MD4PLINK_DIR') or (lfs.currentdir() .. '/md4plink')
	pcall(lfs.mkdir, dir)
	if not logf then logf = io.open(dir .. '/' .. side .. '.log', 'a') end
	if not link then
		local err
		link, err = transport_factory.new(dir .. '/' .. side .. '_to_' .. peer .. '.bin',
			dir .. '/' .. peer .. '_to_' .. side .. '.bin', log)
		if not link then
			-- journals are never reused: each pair of instances needs a fresh folder
			log('[transport-error] ' .. tostring(err) .. ' (set MD4PLINK_DIR to a new folder, or use mame/link2.ps1)')
			return
		end
	end
	log('=== start side ' .. side .. ' (' .. emu.romname() .. ') ===')
	link:reset()                           -- also runs on F3 resets
	ctrl, data = 0, 0
	peer_reset('absent')
	space = manager.machine.devices[':maincpu'].spaces['program']
	write_tap = space:install_write_tap(IO_DATA, IO_DATA + 1, 'md4plink_d', on_data_write)
	ctrl_tap = space:install_write_tap(IO_CTRL, IO_CTRL + 1, 'md4plink_c', on_ctrl_write)
	read_tap = space:install_read_tap(IO_DATA, IO_DATA + 1, 'md4plink_r', on_read)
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
