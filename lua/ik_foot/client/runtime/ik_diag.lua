if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

-- =====================================================================
-- diagnostics
-- =====================================================================
-- everything here observes, nothing changes the ik state, so running any of
-- the commands keeps the problem being investigated intact.
--
-- stages in the recorded data:
--   anim   : bone transforms read after removing our manipulations (clean pose)
--   solver : what the solver computed and asked the engine to show
--   engine : bone transforms read back AFTER the model was drawn with our
--            manipulations (PostPlayerDraw). solver vs engine differences mean
--            something between our manipulation and the final bones did not
--            behave as assumed (another addon, pac, manipulation space)
--
-- commands:
--   ik_foot_diag                 short report + likely causes
--   ik_foot_dump                 full state to data/ik_foot/dump_*.json
--   ik_foot_capture [seconds]    record samples (30 Hz) to data/ik_foot/capture_*.json
--   ik_foot_capture_stop         stop and save the running capture
--   ik_foot_debug 0/1/2          overlay off / basic / detailed

local RT = IKFoot.Runtime
local Data = RT.Data
RT.Diag = RT.Diag or {}
local Diag = RT.Diag

local HISTORY_RATE = 15          -- Hz, always-on cheap history for the local player
local HISTORY_SIZE = 150         -- ~10 s
local EVENT_SIZE = 300
local PRINT_INTERVAL = 2         -- s, per event kind+side+bone
local CAPTURE_RATE = 30          -- Hz
local CAPTURE_MAX_SECONDS = 60
local CAPTURE_MAX_SAMPLES = CAPTURE_RATE * CAPTURE_MAX_SECONDS
local ERR_ENGINE = 1.5           -- units: solver vs engine mismatch worth an event
local ERR_FOLLOWER = 1.5

local cvHistory = CreateClientConVar("ik_foot_diag_history", "1", true, false, "Keep ~10 s of IK samples for ik_foot_dump (cheap, local player only)")
local cvPrint = CreateClientConVar("ik_foot_diag_print", "1", true, false, "Print rate-limited IK events to the console while ik_foot_debug > 0 or a capture runs")

Diag.events = Diag.events or {}
Diag.history = Diag.history or {}
-- the history around serious events, kept for later dumps: the 10 s ring
-- buffer only shows the last moments before the dump, usually calm ones
Diag.incidents = Diag.incidents or {}
local INCIDENT_SIZE = 4
local INCIDENT_AFTER = 2   -- s of history recorded after the event
local INCIDENT_GAP = 5     -- s between two incidents
local function IsIncident(kind, values)
	if kind == "solver_miss" then return (values and values.miss or 0) > 4 end
	return kind == "replant" or kind == "restep_loop" or kind == "engine_mismatch" or kind == "follower_error"
		or kind == "rest_jump" or kind == "nan" or kind == "process_error"
end
Diag.stats = Diag.stats or {}
Diag.lastPrint = Diag.lastPrint or {}
Diag.suppressed = Diag.suppressed or {}

local function Level()
	local cv = RT.CVars and RT.CVars.debug
	return cv and cv:GetInt() or 0
end
Diag.Level = Level

local function IsTarget(ply)
	return IsValid(ply) and ply == LocalPlayer()
end
Diag.IsTarget = IsTarget

-- ---------------------------------------------------------------------
-- json friendly conversion
-- ---------------------------------------------------------------------

local function R(x, d)
	if not isnumber(x) then return x end
	if x ~= x then return "nan" end
	if x == math.huge then return "inf" end
	if x == -math.huge then return "-inf" end
	local m = 10 ^ (d or 2)
	return math.floor(x * m + 0.5) / m
end

local function V(v, d)
	if not isvector(v) then return nil end
	return { R(v.x, d), R(v.y, d), R(v.z, d) }
end

local function A(a, d)
	if not isangle(a) then return nil end
	return { R(a.p, d), R(a.y, d), R(a.r, d) }
end

-- converts arbitrary values (vectors, angles, entities, nested tables) into
-- plain json data. bounded depth so a stray reference can't explode a dump
local function Plain(value, depth)
	depth = depth or 0
	local t = type(value)
	if t == "number" then return R(value, 3) end
	if t == "string" or t == "boolean" then return value end
	if isvector(value) then return V(value, 3) end
	if isangle(value) then return A(value, 3) end
	if t == "table" and depth < 6 then
		local out = {}
		for k, v in pairs(value) do
			if type(v) ~= "function" then
				out[isnumber(k) and k or tostring(k)] = Plain(v, depth + 1)
			end
		end
		return out
	end
	if IsEntity and IsEntity(value) then return IsValid(value) and tostring(value) or "NULL" end
	return tostring(value)
end
Diag.Plain = Plain

local function Finite(x)
	return isnumber(x) and x == x and x > -math.huge and x < math.huge
end

local function FiniteVec(v)
	return isvector(v) and Finite(v.x) and Finite(v.y) and Finite(v.z)
end

-- ---------------------------------------------------------------------
-- events
-- ---------------------------------------------------------------------

local function PushRing(list, item, size)
	list[#list + 1] = item
	if #list > size then table.remove(list, 1) end
end

local function ValuesText(values)
	if not values then return "" end
	local parts = {}
	for k, v in SortedPairs(values) do
		local s
		if isvector(v) then
			s = string.format("(%.1f %.1f %.1f)", v.x, v.y, v.z)
		elseif isnumber(v) then
			s = string.format("%.2f", v)
		else
			s = tostring(v)
		end
		parts[#parts + 1] = k .. "=" .. s
	end
	return table.concat(parts, " ")
end

Diag.openEvents = Diag.openEvents or {}

function Diag.Event(ply, kind, side, values, key)
	if not IsTarget(ply) then return end
	local now = RealTime()
	key = kind .. ":" .. tostring(side or "-") .. ":" .. tostring(key or "")
	Diag.stats["event_" .. kind] = (Diag.stats["event_" .. kind] or 0) + 1

	-- a condition that holds for many frames is one event with a count and
	-- first/last time, not hundreds of entries pushing everything else out
	local open = Diag.openEvents[key]
	if open and now - open.t_last <= 1 then
		open.count = open.count + 1
		open.t_last = R(now, 3)
		open.frame_last = FrameNumber()
		open.values = Plain(values)
	else
		local e = {
			t = R(now, 3), t_last = R(now, 3), curtime = R(CurTime(), 3), frame = FrameNumber(), frame_last = FrameNumber(),
			kind = kind, side = side, count = 1, values = Plain(values),
		}
		Diag.openEvents[key] = e
		PushRing(Diag.events, e, EVENT_SIZE)
		if IsIncident(kind, values) and now - (Diag.lastIncident or -math.huge) >= INCIDENT_GAP then
			Diag.lastIncident = now
			local before = {}
			for i, s in ipairs(Diag.history) do before[i] = s end
			local incident = { t = e.t, kind = kind, side = side, values = e.values, before = before, after = {} }
			Diag.openIncident = { record = incident, untilT = now + INCIDENT_AFTER }
			PushRing(Diag.incidents, incident, INCIDENT_SIZE)
		end
		if Diag.capture then
			local ev = Diag.capture.events
			if #ev < 2000 then ev[#ev + 1] = e end
		end
	end

	if cvPrint:GetBool() and (Level() > 0 or Diag.capture) then
		if now - (Diag.lastPrint[key] or -math.huge) >= PRINT_INTERVAL then
			local extra = Diag.suppressed[key] and Diag.suppressed[key] > 0 and string.format(" (+%d similar)", Diag.suppressed[key]) or ""
			MsgC(Color(255, 180, 80), "[IK Foot] ", Color(220, 220, 220),
				string.format("%.2f %s%s %s%s\n", now, kind, side and (" " .. side) or "", ValuesText(values), extra))
			Diag.lastPrint[key] = now
			Diag.suppressed[key] = 0
		else
			Diag.suppressed[key] = (Diag.suppressed[key] or 0) + 1
		end
	end
end

-- called by the bone layer when a value we wrote was changed by someone else
function Diag.ForeignWrite(ply, bone, what)
	if not IsTarget(ply) then return end
	local name = ply:GetBoneName(bone) or tostring(bone)
	Diag.stats.foreignWrites = (Diag.stats.foreignWrites or 0) + 1
	Diag.stats.foreignBones = Diag.stats.foreignBones or {}
	Diag.stats.foreignBones[name] = (Diag.stats.foreignBones[name] or 0) + 1
	Diag.Event(ply, "foreign_write", nil, { bone = name, channel = what }, name .. what)
end

-- ---------------------------------------------------------------------
-- samples
-- ---------------------------------------------------------------------

local function ContactSample(c)
	if not c then return nil end
	return {
		hit = c.hasHit, hits = c.hitCount, pos = V(c.position), highestZ = R(c.highestZ),
		drop_off = R(c.dropOff), -- ground found, but down a ledge / gap: not used
		normal = V(c.normal, 3), surface = c.surfaceType, stable = c.surfaceStable,
	}
end

local function LegSample(leg, readback, detail)
	if not leg then return nil end
	local reach = leg.reach
	local out = {
		anim_foot = V(leg.animFoot),
		target = V(leg.targetPos),                 -- requested by contacts / stepper
		target_anim = V(leg.targetAnim),           -- what the animation + ground alone asks for
		target_step = V(leg.targetProc),           -- what the stair stepper asks for
		blend = { step = R(leg.stepBlend), align = R(leg.alignW) }, -- stepper share of target, foot-to-ground tilt weight
		ground_normal = V(leg.groundNormal, 3),    -- smoothed normal the foot is tilted to
		solver_ankle = V(leg.ankle),               -- after reach limits
		solver_knee = V(leg.knee),
		hip = V(leg.hip),
		target_miss = leg.ankle and leg.targetPos and R(leg.ankle:Distance(leg.targetPos)) or nil,
		reached = leg.reached,
		reach = reach and {
			upper = R(reach.upper), lower = R(reach.lower), requested = R(reach.requested),
			min = R(reach.minReach), max = R(reach.maxReach), limit = reach.limit,
		} or nil,
		req = R(leg.requiredDrop),
		support = R(leg.support), plant_w = R(leg.plantW),
		drop_limits = leg.dropLimits and { min = R(leg.dropLimits.min), max = R(leg.dropLimits.max) } or nil,
		contact = ContactSample(leg.contact),
		lock = leg.lockPos and { pos = V(leg.lockPos), age = R(leg.lockAge) } or nil,
		foot_speed = R(leg.footSpeed),
		step = { phase = leg.procPhase, t = R(leg.procT), reason = leg.stepReason, blocked = leg.stepBlocked },
	}
	if readback then
		out.engine_ankle = V(readback.ankle)
		out.engine_knee = V(readback.knee)
		out.engine_ankle_err = R(readback.ankleErr)
		out.engine_knee_err = R(readback.kneeErr)
	end
	if detail then
		out.anim_ang = A(leg.animAng)
		out.foot_world_ang = A(leg.footWorld)
		out.manip = { thigh = A(leg.thigh), calf = A(leg.calf), foot = A(leg.foot) }
		if leg.contact and leg.contact.samples then
			local samples = {}
			for name, s in pairs(leg.contact.samples) do
				if istable(s) and s.hitPos then
					samples[name] = { hit = s.hit, pos = V(s.hitPos), normal = V(s.normal, 3), surface = s.surfaceType }
				end
			end
			out.contact_samples = samples
		end
	end
	return out
end

function Diag.BuildSample(ply, detail)
	local pd = Data(ply)
	local res = pd.result
	if not res then return nil end
	local d = res.debug or {}
	-- the latest engine read back may be a few frames older than the result
	-- (it runs at the history rate); its errors were computed against the
	-- result of its own frame, so they stay valid and are reported with age
	local rb = pd.readback
	local seq = ply:GetSequence()
	local sample = {
		t = R(RealTime(), 3), curtime = R(CurTime(), 3), frame = FrameNumber(),
		result_frame = pd.resultFrame, readback_frame = rb and rb.frame or nil,
		readback_age_frames = rb and pd.resultFrame and (pd.resultFrame - rb.frame) or nil,
		model = ply:GetModel(), model_scale = R(ply:GetModelScale(), 3),
		seq = seq, seq_name = ply:GetSequenceName(seq), cycle = R(ply:GetCycle(), 3), playback = R(ply:GetPlaybackRate(), 2),
		pos = V(ply:GetPos()), vel = V(ply:GetVelocity()), speed2d = R(d.velocity2D),
		on_ground = d.onGround, crouching = d.crouching, movetype = ply:GetMoveType(), dt = R(d.dt, 4),
		drop = {
			applied = R(res.bodyDrop), desired = R(d.desiredDrop), reach = R(d.reachDrop),
			limiter = d.dropLimiter, land_dip = R(d.landDip), origin_jump = R(d.originJump),
			stair_crouch = R(d.stairCrouch), -- learned crouch below the stair line (stairs only)
		},
		rest = d.restInfo and {
			value = R(d.restInfo.value), expected = R(d.restInfo.expected), sample = R(d.restInfo.sample),
			side = d.restInfo.sampleSide, used = d.restInfo.used, reason = d.restInfo.reason,
		} or nil,
		idle = d.idleActive,
		stairs = {
			active = d.stairMode, blend = R(d.stairBlend), depth = R(d.stairDepth), rise = R(d.stairRise),
			ascending = d.stairAscending, treads_per_step = d.treadsPerStep,
		},
		legs = {
			left = LegSample(res.left, rb and rb.legs.left, detail),
			right = LegSample(res.right, rb and rb.legs.right, detail),
		},
	}
	local bones = pd.bones
	if bones and bones.followers and #bones.followers > 0 then
		local list = {}
		for i, f in ipairs(bones.followers) do
			local out = res.followers and res.followers[i]
			local frb = rb and rb.followers and rb.followers[i]
			list[#list + 1] = {
				i = i, name = f.name, side = f.side, kind = f.kind,
				expected = out and V(out.expectedPos) or nil,
				engine = frb and V(frb.pos) or nil,
				engine_err = frb and R(frb.err) or nil,
				engine_ang_err = frb and R(frb.angErr) or nil,
				manip_pos = detail and out and V(out.pos) or nil,
				manip_ang = detail and out and A(out.ang) or nil,
			}
		end
		sample.followers = list
	end
	return sample
end

-- ---------------------------------------------------------------------
-- per frame hooks (called from cl_ik_foot_hooks.lua)
-- ---------------------------------------------------------------------

local function CheckNaN(ply, res)
	local bad = nil
	if not Finite(res.bodyDrop) then bad = "bodyDrop" end
	for _, side in ipairs({ "left", "right" }) do
		local leg = res[side]
		if leg then
			for _, key in ipairs({ "targetPos", "ankle", "knee" }) do
				if leg[key] ~= nil and not FiniteVec(leg[key]) then bad = side .. "." .. key end
			end
		end
	end
	if bad then Diag.Event(ply, "nan", nil, { field = bad }, bad) end
end

function Diag.OnResult(ply, res)
	if not IsTarget(ply) then return end
	local now = RealTime()
	CheckNaN(ply, res)

	local d = res.debug or {}
	local ri = d.restInfo
	if ri then
		local st = Diag.stats
		st.restSamples = st.restSamples or {}
		st.restSamples[ri.reason or "?"] = (st.restSamples[ri.reason or "?"] or 0) + 1
	end

	for _, side in ipairs({ "left", "right" }) do
		local leg = res[side]
		if leg then
			-- a supporting foot the solver could not put where it was asked
			if leg.ankle and leg.targetPos and (leg.support or 0) >= 0.5 then
				local miss = leg.ankle:Distance(leg.targetPos)
				if miss > ERR_ENGINE then
					Diag.Event(ply, "solver_miss", side, {
						miss = miss, limit = leg.reach and leg.reach.limit or "?",
						requested = leg.reach and leg.reach.requested, max = leg.reach and leg.reach.maxReach,
						drop = res.bodyDrop, limiter = d.dropLimiter,
					})
				end
			end
			-- the same foot starting steps over and over while standing. only
			-- steps started while standing count: the last steps of a walk
			-- used to set this off for two seconds after every stop
			local starts = leg.stepIdleStarts
			if starts and #starts >= 3 and (d.velocity2D or 0) < 10 then
				local recent = 0
				for _, t in ipairs(starts) do
					if now - t < 2 then recent = recent + 1 end
				end
				if recent >= 3 then
					Diag.Event(ply, "restep_loop", side, { steps_2s = recent, reason = leg.stepReason, blocked = leg.stepBlocked })
				end
			end
		end
	end

	Diag.needReadback = false
	if cvHistory:GetBool() and now - (Diag.lastHistory or -math.huge) >= 1 / HISTORY_RATE then
		Diag.lastHistory = now
		Diag.needReadback = true
		Diag.pendingHistory = true
	end
	local cap = Diag.capture
	if cap then
		if now >= cap.stopAt or #cap.samples >= CAPTURE_MAX_SAMPLES then
			Diag.StopCapture("time")
		elseif now - (cap.last or -math.huge) >= 1 / CAPTURE_RATE then
			cap.last = now
			Diag.needReadback = true
			Diag.pendingCapture = true
		end
	end
	if Level() > 0 then Diag.needReadback = true end
end

local function AngleError(a, b)
	local fa, fb, ua, ub = a:Forward(), b:Forward(), a:Up(), b:Up()
	return math.deg(math.acos(math.Clamp(fa:Dot(fb), -1, 1))) + math.deg(math.acos(math.Clamp(ua:Dot(ub), -1, 1)))
end

-- PostPlayerDraw: bones now hold the transforms the engine actually drew
function Diag.Readback(ply)
	if not IsTarget(ply) or not Diag.needReadback then return end
	local pd = Data(ply)
	local frame = FrameNumber()
	if pd.resultFrame ~= frame then return end
	if Diag.readbackFrame == frame then return end
	Diag.readbackFrame = frame

	local res, bones = pd.result, pd.bones
	if not res or not bones or not bones.valid then return end
	local get = RT.Apply.GetBoneWorldTransform
	local plyPos = ply:GetPos()
	local maxDist = 260 * math.max(ply:GetModelScale() or 1, 1)
	local rb = { frame = frame, legs = {}, followers = {} }

	for side, ids in pairs({ left = { bones.lCalf, bones.lFoot }, right = { bones.rCalf, bones.rFoot } }) do
		local leg = res[side]
		local knee = get(ply, ids[1], plyPos, maxDist)
		local ankle = get(ply, ids[2], plyPos, maxDist)
		local entry = { knee = knee, ankle = ankle }
		if ankle and leg.ankle then entry.ankleErr = ankle:Distance(leg.ankle) end
		if knee and leg.knee then entry.kneeErr = knee:Distance(leg.knee) end
		rb.legs[side] = entry
		if entry.ankleErr and entry.ankleErr > ERR_ENGINE then
			Diag.Event(ply, "engine_mismatch", side, { bone = "foot", err = entry.ankleErr, solver = leg.ankle, engine = ankle })
		end
	end

	for i, f in ipairs(bones.followers or {}) do
		local out = res.followers and res.followers[i]
		local pos, ang = get(ply, f.bone, plyPos, maxDist)
		if out and pos then
			local entry = { pos = pos, err = pos:Distance(out.expectedPos) }
			if ang and out.expectedAng then entry.angErr = AngleError(ang, out.expectedAng) end
			rb.followers[i] = entry
			if entry.err > ERR_FOLLOWER then
				Diag.Event(ply, "follower_error", f.side, { follower = f.name, kind = f.kind, err = entry.err, ang_err = entry.angErr }, f.name)
			end
		end
	end
	pd.readback = rb

	if Diag.pendingHistory then
		Diag.pendingHistory = false
		local s = Diag.BuildSample(ply, false)
		if s then
			PushRing(Diag.history, s, HISTORY_SIZE)
			local open = Diag.openIncident
			if open then
				if RealTime() <= open.untilT then
					open.record.after[#open.record.after + 1] = s
				else
					Diag.openIncident = nil
				end
			end
		end
	end
	if Diag.pendingCapture and Diag.capture then
		Diag.pendingCapture = false
		local s = Diag.BuildSample(ply, Level() >= 2 or Diag.capture.detail)
		if s then Diag.capture.samples[#Diag.capture.samples + 1] = s end
	end
end

-- for ik_diag_report.lua and ik_diag_overlay.lua
Diag.lib = Diag.lib or {}
Diag.lib.Level = Level
Diag.lib.R = R
Diag.lib.V = V
Diag.lib.Plain = Plain
Diag.lib.CAPTURE_RATE = CAPTURE_RATE
Diag.lib.CAPTURE_MAX_SECONDS = CAPTURE_MAX_SECONDS
Diag.lib.ERR_ENGINE = ERR_ENGINE
Diag.lib.ERR_FOLLOWER = ERR_FOLLOWER
