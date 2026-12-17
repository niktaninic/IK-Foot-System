if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
local Diag = RT.Diag
local Data = RT.Data

-- diagnostics, part 2: files (ik_foot_dump, ik_foot_capture) and the console
-- report (ik_foot_diag) with its list of likely causes
local R = Diag.lib.R
local V = Diag.lib.V
local Plain = Diag.lib.Plain
local CAPTURE_RATE = Diag.lib.CAPTURE_RATE
local CAPTURE_MAX_SECONDS = Diag.lib.CAPTURE_MAX_SECONDS
local ERR_ENGINE = Diag.lib.ERR_ENGINE
local ERR_FOLLOWER = Diag.lib.ERR_FOLLOWER

-- ---------------------------------------------------------------------
-- files
-- ---------------------------------------------------------------------

local function WriteJSON(prefix, data)
	file.CreateDir("ik_foot")
	local name = string.format("ik_foot/%s_%s.json", prefix, os.date("%Y%m%d_%H%M%S"))
	local json = util.TableToJSON(data, true)
	if not json then
		MsgC(Color(255, 90, 90), "[IK Foot] could not serialise diagnostics\n")
		return nil
	end
	file.Write(name, json)
	return name, #json
end

local function Header(ply)
	return {
		addon = "IK Foot System",
		version = IKFoot.VERSION or "?",
		build = IKFoot.BUILD or "?",
		date = os.date("%Y-%m-%d %H:%M:%S"),
		map = game.GetMap(),
		gamemode = engine.ActiveGamemode and engine.ActiveGamemode() or "?",
		pac = istable(pac) and isfunction(pac.IsEnabled) and pac.IsEnabled() or false,
		pac_has_parts = ply.pac_has_parts and true or false,
		fps = R(1 / math.max(RealFrameTime(), 1e-4), 1),
		stages = "anim = clean pose without ik, solver = computed, engine = read back after draw",
	}
end

local function ParamsTable(ply)
	local out = {}
	for _, entry in ipairs(IKFoot.Config.entries) do
		out[entry.cvar] = entry.type == "bool" and RT.GetIKParamBool(ply, entry.key) or R(RT.GetIKParam(ply, entry.key), 3)
	end
	return out
end

local function BonesTable(ply, bones)
	if not bones then return nil end
	local followers = {}
	for i, f in ipairs(bones.followers or {}) do
		followers[i] = { index = f.bone, name = f.name, parent = f.parentName, side = f.side, kind = f.kind, reason = f.reason }
	end
	local analysis = {}
	for i, a in ipairs(bones.followerAnalysis or {}) do
		analysis[i] = { index = a.bone, name = a.name, verdict = a.verdict, side = a.side, dist = R(a.dist), verts = a.verts, kind = a.kind }
	end
	local aux = {}
	for i, b in ipairs(bones.auxRoots or {}) do aux[i] = ply:GetBoneName(b) or tostring(b) end
	local prof = bones.profile or {}
	local mesh = prof.mesh or {}
	return {
		valid = bones.valid,
		bone_count = bones.boneCount,
		body = bones.body, -- bodygroup mask the analysis used (0 = defaults)
		names = bones.names,
		aux_roots = aux,
		followers = followers,
		follower_radius = R(bones.followerRadius),
		foot_centre = { left = V(bones.footCentre and bones.footCentre.left), right = V(bones.footCentre and bones.footCentre.right) },
		foot_centre_source = bones.footCentreSource,
		candidates = analysis,
		mesh = {
			has_weights = mesh.hasWeights, foot_sole_z = R(mesh.footSoleZ), lowest_z = R(mesh.lowestZ),
			foot_length = R(mesh.footLength), foot_width = R(mesh.footWidth), foot_verts = mesh.footVerts,
		},
		bind_ankle = prof.bindAnkle and { left = R(prof.bindAnkle.left), right = R(prof.bindAnkle.right) } or nil,
		-- how long the first look at this model took and where it came from
		-- this session (analysis / disk). the hitch question in numbers
		analysis_timing = prof.timing,
	}
end

function Diag.Dump(ply)
	ply = ply or LocalPlayer()
	if not IsValid(ply) then return end
	local pd = Data(ply)
	local data = Header(ply)
	data.player = ply:Nick()
	data.params = ParamsTable(ply)
	data.bones = BonesTable(ply, pd.bones)
	data.active = pd.active and true or false
	data.fail_count = pd.failCount or 0
	data.current = Diag.BuildSample(ply, true)
	data.history = Diag.history
	data.incidents = Diag.incidents
	data.events = Diag.events
	data.stats = Plain(Diag.stats)
	local name, size = WriteJSON("dump", data)
	if name then
		MsgC(Color(100, 255, 100), "[IK Foot] ", Color(255, 255, 255),
			string.format("dump written: garrysmod/data/%s (%d KB, %d history samples, %d events)\n", name, math.ceil(size / 1024), #Diag.history, #Diag.events))
	end
	return name
end

function Diag.StartCapture(seconds, detail)
	local ply = LocalPlayer()
	if not IsValid(ply) then return end
	if Diag.capture then Diag.StopCapture("restart") end
	seconds = math.Clamp(tonumber(seconds) or 10, 1, CAPTURE_MAX_SECONDS)
	Diag.capture = {
		startedAt = RealTime(), stopAt = RealTime() + seconds, seconds = seconds,
		samples = {}, events = {}, detail = detail and true or false,
		header = Header(ply), params = ParamsTable(ply), bones = BonesTable(ply, Data(ply).bones),
	}
	MsgC(Color(100, 255, 100), "[IK Foot] ", Color(255, 255, 255),
		string.format("capturing %d s at %d Hz%s... (ik_foot_capture_stop to end early)\n", seconds, CAPTURE_RATE, detail and " with detail" or ""))
end

function Diag.StopCapture(why)
	local cap = Diag.capture
	if not cap then
		MsgC(Color(255, 180, 80), "[IK Foot] no capture running\n")
		return
	end
	Diag.capture = nil
	local data = cap.header
	data.capture_seconds = R(RealTime() - cap.startedAt, 2)
	data.stopped_by = why or "command"
	data.params = cap.params
	data.bones = cap.bones
	data.samples = cap.samples
	data.events = cap.events
	data.stats = Plain(Diag.stats)
	local name, size = WriteJSON("capture", data)
	if name then
		MsgC(Color(100, 255, 100), "[IK Foot] ", Color(255, 255, 255),
			string.format("capture written: garrysmod/data/%s (%d samples, %d events, %d KB)\n", name, #cap.samples, #cap.events, math.ceil(size / 1024)))
	end
	return name
end

-- ---------------------------------------------------------------------
-- report
-- ---------------------------------------------------------------------

local function Line(col, text)
	MsgC(col, text .. "\n")
end

function Diag.Report(ply)
	ply = ply or LocalPlayer()
	if not IsValid(ply) then return end
	local pd = Data(ply)
	local white, grey, warn, good, head = Color(235, 235, 235), Color(160, 160, 160), Color(255, 170, 70), Color(120, 255, 120), Color(110, 190, 255)
	local res, bones = pd.result, pd.bones
	local rb = pd.readback
	local suspects = {}
	local rbAge = rb and pd.resultFrame and (pd.resultFrame - rb.frame) or nil

	Line(head, string.format("==== IK Foot diag  v%s (%s)  %s ====", IKFoot.VERSION or "?", IKFoot.BUILD or "?", os.date("%H:%M:%S")))
	Line(white, string.format("model %s  scale %.2f  seq %s  cycle %.2f  active %s  pac %s",
		ply:GetModel(), ply:GetModelScale(), ply:GetSequenceName(ply:GetSequence()) or "?", ply:GetCycle(),
		tostring(pd.active and true or false), tostring(ply.pac_has_parts and "parts" or (istable(pac) and "loaded" or "no"))))

	if not bones or not bones.valid then
		Line(warn, "bone set INVALID: legs not found or hierarchy rejected - ik is off for this model")
		return
	end
	if not res then
		Line(warn, "no ik result yet (player not drawn? third person needed: the ik runs in PrePlayerDraw)")
		return
	end

	local d = res.debug or {}
	local ri = d.restInfo or {}
	Line(white, string.format("leg %.1f  scale %.2f  drop %.2f (desired %.2f, limiter %s)  ground %s  speed %.0f",
		d.measuredLeg or 0, d.modelScale or 0, res.bodyDrop or 0, d.desiredDrop or 0, tostring(d.dropLimiter), tostring(d.onGround), d.velocity2D or 0))
	Line(white, string.format("REST H %.2f  expected %s  last sample %.2f (%s, %s)",
		ri.value or 0, ri.expected and string.format("%.2f", ri.expected) or "unknown", ri.sample or 0, tostring(ri.reason), ri.used and "used" or "not used"))
	if ri.expected and ri.value and (ri.value < ri.expected * 0.7 or ri.value > ri.expected * 1.4) then
		suspects[#suspects + 1] = string.format("REST H %.2f is far from the model's bind pose ankle height %.2f: planted foot reads are off (see rest samples / foreign writes)", ri.value, ri.expected)
	end
	if not ri.expected then
		suspects[#suspects + 1] = "model gave no bind pose ankle height, REST H is learned from the animation only"
	end

	for _, side in ipairs({ "left", "right" }) do
		local leg = res[side]
		local lrb = rb and rb.legs[side]
		local reach = leg.reach or {}
		Line(white, string.format("%-5s req %6.2f  support %.2f  step %s %.2f (%s%s)  reach %.1f/%.1f%s  contact %s  engine err %s",
			side, leg.requiredDrop or 0, leg.support or 0, leg.procPhase, leg.procT or 0, tostring(leg.stepReason),
			leg.stepBlocked and (", blocked: " .. leg.stepBlocked) or "",
			reach.requested or 0, reach.maxReach or 0, reach.limit and (" " .. reach.limit) or "",
			leg.contact and (leg.contact.hasHit and string.format("%d hits", leg.contact.hitCount) or "NO HIT") or "stepper",
			lrb and lrb.ankleErr and string.format("%.2f", lrb.ankleErr) or "n/a"))
		Line(grey, string.format("      blend: stepper %.2f  ground tilt %.2f   lock age %s",
			leg.stepBlend or 0, leg.alignW or 0, leg.lockAge and string.format("%.2fs", leg.lockAge) or "-"))
		if lrb and lrb.ankleErr and lrb.ankleErr > ERR_ENGINE then
			suspects[#suspects + 1] = string.format("%s foot is drawn %.1fu away from where the solver put it: something else writes leg bones after us (foreign writes: %d)", side, lrb.ankleErr, Diag.stats.foreignWrites or 0)
		end
		if (leg.support or 0) >= 0.5 and leg.ankle and leg.targetPos and leg.ankle:Distance(leg.targetPos) > ERR_ENGINE then
			suspects[#suspects + 1] = string.format("%s supporting foot misses its ground target by %.1fu (%s): body drop limited by %s", side, leg.ankle:Distance(leg.targetPos), tostring(reach.limit), tostring(d.dropLimiter))
		end
	end

	Line(grey, rbAge and string.format("engine read back %d frame(s) before this result", rbAge) or "engine read back: none yet (needs ik_foot_diag_history 1 or ik_foot_debug > 0)")
	Line(white, string.format("stairs %s blend %.2f depth %.1f rise %.1f treads/step %s",
		tostring(d.stairMode), d.stairBlend or 0, d.stairDepth or 0, d.stairRise or 0, tostring(d.treadsPerStep)))

	local fol = bones.followers or {}
	Line(white, string.format("foot followers: %d   foot centre L/R from %s / %s",
		#fol, tostring(bones.footCentreSource and bones.footCentreSource.left), tostring(bones.footCentreSource and bones.footCentreSource.right)))
	for i, f in ipairs(fol) do
		local frb = rb and rb.followers[i]
		Line(grey, string.format("  #%d %s (parent %s, %s, %s foot) engine err %s  - %s",
			f.bone, f.name, f.parentName, f.kind, f.side, frb and string.format("%.2f", frb.err) or "n/a", f.reason))
		if frb and frb.err > ERR_FOLLOWER then
			suspects[#suspects + 1] = string.format("follower %s is drawn %.1fu from its expected spot (kind %s): its manipulation is not applied as computed", f.name, frb.err, f.kind)
		end
	end
	local near = {}
	for _, a in ipairs(bones.followerAnalysis or {}) do
		if a.verdict ~= "follower" and a.verdict ~= "inherits_foot" and a.verdict ~= "chain_bone" and (a.dist or math.huge) < (bones.followerRadius or 7) * 2 then
			near[#near + 1] = string.format("%s:%s(%.1f)", a.name, a.verdict, a.dist or -1)
		end
		if #near >= 5 then break end
	end
	if #near > 0 then Line(grey, "  rejected near the feet: " .. table.concat(near, "  ")) end
	if #fol == 0 and #near > 0 then
		suspects[#suspects + 1] = "no foot followers but bones near the feet were rejected (see above) - if shoes detach, send ik_foot_dump"
	end

	if (Diag.stats.foreignWrites or 0) > 0 then
		local list = {}
		for name, n in pairs(Diag.stats.foreignBones or {}) do list[#list + 1] = name .. "x" .. n end
		suspects[#suspects + 1] = "other code overwrote bones the ik manages: " .. table.concat(list, ", ")
	end

	local recent = {}
	for i = #Diag.events, math.max(1, #Diag.events - 7), -1 do
		local e = Diag.events[i]
		recent[#recent + 1] = string.format("  %.2f%s %s %s %s", e.t, (e.count or 1) > 1 and string.format("-%.2f x%d", e.t_last, e.count) or "", e.kind, e.side or "", util.TableToJSON(e.values or {}) or "")
	end
	if #Diag.incidents > 0 then
		local list = {}
		for _, inc in ipairs(Diag.incidents) do list[#list + 1] = string.format("%.1f %s %s", inc.t, inc.kind, inc.side or "") end
		Line(white, string.format("incidents with history (in ik_foot_dump): %s", table.concat(list, ", ")))
	end
	Line(head, string.format("last events (%d stored):", #Diag.events))
	for _, l in ipairs(recent) do Line(grey, l) end

	Line(head, "likely causes:")
	if #suspects == 0 then
		Line(good, "  nothing suspicious in the current frame")
	else
		for _, s in ipairs(suspects) do Line(warn, "  - " .. s) end
	end
	Line(grey, "full data: ik_foot_dump   recording: ik_foot_capture 10")
end

concommand.Add("ik_foot_diag", function() Diag.Report(LocalPlayer()) end, nil, "IK Foot: print a short diagnostic report")
concommand.Add("ik_foot_dump", function() Diag.Dump(LocalPlayer()) end, nil, "IK Foot: write the full ik state to data/ik_foot/dump_*.json")
concommand.Add("ik_foot_capture", function(_, _, args)
	Diag.StartCapture(args[1], args[2] == "detail")
end, nil, "IK Foot: record ik samples for N seconds (default 10, max 60). add 'detail' for manipulation and trace data")
concommand.Add("ik_foot_capture_stop", function() Diag.StopCapture("command") end, nil, "IK Foot: stop and save the running capture")
