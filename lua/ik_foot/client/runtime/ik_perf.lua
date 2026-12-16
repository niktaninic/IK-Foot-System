if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

-- =====================================================================
-- ik_foot_perf [seconds]: what the ik costs on THIS client right now
-- =====================================================================
-- "two bone setups per player per frame" is a guess until somebody stands
-- on a full server and measures it. this does that: for a few seconds every
-- player the ik touches is timed per stage, then a report goes to the
-- console. off (the default) it costs one boolean check per stage.
--
-- what can not be measured from lua: the engine's own bone setup for the
-- draw. it does the same work as "our bone setup" below, so count that line
-- twice for the full price of a player.

local RT = IKFoot.Runtime
RT.Perf = RT.Perf or {}
local Perf = RT.Perf
Perf.on = false

local STAGES = { "strip", "setup", "solve", "apply" }
local LABELS = {
	strip = "remove our offsets",
	setup = "our bone setup",
	solve = "read pose + solve",
	apply = "apply to the bones",
}

local function Now()
	return (SysTime or os.clock)()
end
Perf.Now = Now

local data

function Perf.Start(seconds)
	seconds = math.Clamp(tonumber(seconds) or 10, 1, 120)
	data = {
		seconds = seconds, untilT = RealTime() + seconds,
		frames = 0, frame = nil, frameMs = 0, worstMs = 0,
		stage = { strip = 0, setup = 0, solve = 0, apply = 0 },
		total = 0, calls = 0, runs = 0, lodSkips = 0,
		players = {},
	}
	Perf.on = true
	MsgC(Color(100, 255, 100), "[IK Foot] ", Color(255, 255, 255),
		string.format("measuring the ik for %d s... stand where it hurts (full server, many players in view)\n", seconds))
end

-- seconds spent in one stage for one player
function Perf.Add(stage, dt)
	data.stage[stage] = data.stage[stage] + dt
end

function Perf.Run() data.runs = data.runs + 1 end
function Perf.LodSkip() data.lodSkips = data.lodSkips + 1 end

local function Report()
	local d = data
	data, Perf.on = nil, false
	local frames = math.max(d.frames, 1)
	local function ms(x) return x * 1000 / frames end
	local white, grey, head = Color(235, 235, 235), Color(160, 160, 160), Color(110, 190, 255)
	MsgC(head, string.format("==== IK Foot perf: %d frames in %d s (%.0f fps) ====\n", d.frames, d.seconds, d.frames / d.seconds))
	MsgC(white, string.format("ik per frame: %.3f ms average, %.3f ms worst frame\n", ms(d.total), d.worstMs))
	MsgC(white, string.format("players per frame: %.1f handled, %.1f solved, %.1f skipped by the lod\n",
		d.calls / frames, d.runs / frames, d.lodSkips / frames))
	for _, stage in ipairs(STAGES) do
		MsgC(grey, string.format("  %-20s %.3f ms per frame  (%.3f ms per solved player)\n",
			LABELS[stage], ms(d.stage[stage]), d.runs > 0 and d.stage[stage] * 1000 / d.runs or 0))
	end
	MsgC(grey, string.format("  + the draw's own bone setup (engine, not measurable here): about another %.3f ms per frame\n", ms(d.stage.setup)))
	local list = {}
	for ply, p in pairs(d.players) do
		if IsValid(ply) and p.runs > 0 then list[#list + 1] = { name = ply:Nick(), avg = p.time * 1000 / p.runs, runs = p.runs } end
	end
	table.sort(list, function(a, b) return a.avg > b.avg end)
	if #list > 0 then MsgC(white, "most expensive players (ms per solve):\n") end
	for i = 1, math.min(5, #list) do
		MsgC(grey, string.format("  %-24s %.3f ms  (%d solves)\n", list[i].name, list[i].avg, list[i].runs))
	end
	Perf.lastReport = d
end

-- one player handled this frame, all paths (inactive, lod skip, full solve)
function Perf.PlayerDone(ply, frame, dt, solved)
	local d = data
	if d.frame ~= frame then
		if d.frame then
			d.frames = d.frames + 1
			if d.frameMs > d.worstMs then d.worstMs = d.frameMs end
		end
		d.frame, d.frameMs = frame, 0
		if RealTime() >= d.untilT then
			Report()
			return
		end
	end
	d.frameMs = d.frameMs + dt * 1000
	d.total = d.total + dt
	d.calls = d.calls + 1
	if solved then
		local p = d.players[ply]
		if not p then
			p = { time = 0, runs = 0 }
			d.players[ply] = p
		end
		p.time, p.runs = p.time + dt, p.runs + 1
	end
end

-- the report also comes when nobody is drawn at all (then it says so)
hook.Add("Think", "IKFoot_PerfTimeout", function()
	if Perf.on and data and RealTime() >= data.untilT then
		if data.frame then
			data.frames = data.frames + 1
			if data.frameMs > data.worstMs then data.worstMs = data.frameMs end
		end
		if data.calls == 0 then
			MsgC(Color(255, 170, 80), "[IK Foot] ", Color(255, 255, 255), "perf: no player was drawn, nothing to measure (third person / other players in view?)\n")
			data, Perf.on = nil, false
			return
		end
		Report()
	end
end)

concommand.Add("ik_foot_perf", function(_, _, args)
	Perf.Start(args and args[1])
end, nil, "IK Foot: time the ik on every player for N seconds (default 10) and print where the time goes")
