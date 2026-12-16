if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
RT.Controller = RT.Controller or {}
local Controller = RT.Controller

-- one frame of foot ik, top to bottom:
--   BeginFrame       where the player is, how it moves, pauses and teleports
--   UpdateRestHeight how high the animated ankle sits on a planted foot
--   UpdateStairs     stair scan + the procedural stepper
--   UpdateFeet       ground under each foot, locks, smoothed drop per foot
--   UpdateBodyDrop   how far the pelvis goes down so both feet reach
--   SolveLegs        two bone ik per leg
--   SolveFollowers   shoes & co. that do not inherit the foot's motion
--   UpdateLean       optional upper body lean
-- all of them share one per-frame context table `c`. it used to be a single
-- 700 line function with ten closures built per player per frame; this is
-- the same maths, just in pieces a human can scroll through without crying

local UP = Vector(0, 0, 1)
local SIDES = { "left", "right" }

-- the ik only runs while the player is drawn. a pause longer than this means
-- the state refers to a pose and place that are gone
local RESUME_GAP = 0.25

-- rest height: a foot whose ankle is more than this (ref units) above its
-- rest height counts as fully lifted, plant weight 0
local PLANT_BAND = 3
-- an ankle above the sole: never closer than this, never higher than that
local REST_MIN, REST_MAX = 0.3, 10
-- a foot slower than this (ref units/s) counts as planted for learning
local REST_LEARN_MAX_SPEED = 25

-- stepper sub steps: big frames are split into steps of at most 1/30 s
local STEPPER_RATE = 30
local STEPPER_MAX_SUBSTEPS = 4
-- an origin jump larger than this is a teleport, not a path to walk
local STEPPER_MAX_PATH = 48

-- body drop
local UNEVEN_REF = 6          -- foot height difference that counts as fully uneven
local AIR_FOOT_RELAX = 12     -- how far an unsupported foot may stay short
local REACH_SLACK = 0.6       -- keep the knee from locking dead straight
local REACH_RELEASE_TIME = 0.2
local STAIR_CROUCH_FORGET = 1.5
local MAX_DROP_LEG_SHARE = 0.6   -- never drop more than this much of the leg
local MIN_DROP = -6             -- how far the body may RISE (negative drop)
local CATCHUP_TIME = 0.025       -- a hanging supporting foot is fixed this fast

-- landing: the knees absorb a fall faster than this
local LAND_MIN_SPEED = 160
local LAND_DIP_GAIN = 0.025
local LAND_DIP_MAX = 7
local LAND_DIP_DECAY = 7

-- stair climbing: the body may lag a steady climb by at most this much
local CLIMB_MAX_LAG = 9
local CLIMB_RATE_SMOOTH = 0.3

-- lean (degrees)
local LEAN_MAX_ROLL = 8
local LEAN_MAX_PITCH = 9
local LEAN_SMOOTH = 0.18

-- kept for api compatibility (old builds had a separate sole feedback loop,
-- its job is now done by the rest height calibration in State)
function Controller.ResetDynSole(ply)
	if not IsValid(ply) or not ply.IKRuntimeState then return end
	ply.IKRuntimeState.restHeight = nil
end

local function Lerp3(t, a, b)
	return Vector(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
end

local function ExpBlend(dt, smoothTime)
	return 1 - math.exp(-dt / math.max(smoothTime, 0.001))
end

-- orientation of a foot aligned to a ground normal, `weight` 0..1
local function AlignToNormal(ang, normal, weight)
	if weight <= 0.001 then return Angle(ang.p, ang.y, ang.r) end
	local axis, deg = RT.Solver.RotationBetween(UP, normal)
	if not axis then return Angle(ang.p, ang.y, ang.r) end
	return RT.Solver.RotateAngle(ang, axis, deg * weight)
end

local function Event(c, side, kind, values)
	if RT.Diag then RT.Diag.Event(c.ply, kind, side, values) end
end

-- =====================================================================
-- ground queries (plain functions on the context, no per-frame closures)
-- =====================================================================

local function GroundZ(c, x, y)
	local s = RT.Ground.TraceSample(Vector(x, y, c.traceStartZ), c.groundDist, c.sole, c.maxSurfaceSpeed, false)
	return s.hit and s.hitPos.z or nil
end

-- ground height under a stepper placement and whether heel, centre and toe
-- (along the body's facing) rest on the same surface. the stepper calls this
-- as data.groundAt(data.ctx, pos)
local function GroundAt(c, pos)
	local zc = GroundZ(c, pos.x, pos.y)
	if not zc then return nil, false end
	local fwd, scale = c.bodyFwd, c.scale
	local zt = GroundZ(c, pos.x + fwd.x * 4 * scale, pos.y + fwd.y * 4 * scale)
	local zh = GroundZ(c, pos.x - fwd.x * 3 * scale, pos.y - fwd.y * 3 * scale)
	local tol = 1 * scale
	return zc, zt ~= nil and zh ~= nil and math.abs(zt - zc) <= tol and math.abs(zh - zc) <= tol
end

local HULL_CORNERS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }

-- can the player walk from where it stands down to footZ in steps it could
-- take? the hull rests on the highest ground under it, which is an edge or a
-- corner when the ground falls away (going down stairs, standing on a
-- ledge). the hull is axis aligned: start the walk at its highest corner
local function SteppedDown(c, footPos, footZ)
	local origin, inset = c.origin, c.hullHalf - 1
	local fromX, fromY, prevZ
	for _, corner in ipairs(HULL_CORNERS) do
		local x, y = origin.x + corner[1] * inset, origin.y + corner[2] * inset
		local z = GroundZ(c, x, y)
		if z and (not prevZ or z > prevZ) then fromX, fromY, prevZ = x, y, z end
	end
	if not prevZ then return false end
	local dx, dy = footPos.x - fromX, footPos.y - fromY
	local n = math.max(1, math.ceil(math.sqrt(dx * dx + dy * dy) / 6))
	for k = 1, n - 1 do
		local z = GroundZ(c, fromX + dx * k / n, fromY + dy * k / n)
		if not z or prevZ - z > c.stepSize then return false end
		prevZ = z
	end
	return prevZ - footZ <= c.stepSize
end

-- standing at a ledge asks the same question every frame: keep the answer
-- while the player and the foot stay where they were
local function IsDropOff(c, leg, footPos, footZ)
	local origin = c.origin
	local cache = leg.dropOffCache
	if cache and math.abs(cache.x - origin.x) + math.abs(cache.y - origin.y) + math.abs(cache.z - origin.z) < 1
		and math.abs(cache.fx - footPos.x) + math.abs(cache.fy - footPos.y) < 1 and math.abs(cache.fz - footZ) < 1 then
		return cache.result
	end
	local result = not SteppedDown(c, footPos, footZ)
	cache = cache or {}
	cache.x, cache.y, cache.z = origin.x, origin.y, origin.z
	cache.fx, cache.fy, cache.fz = footPos.x, footPos.y, footZ
	cache.result = result
	leg.dropOffCache = cache
	return result
end

-- =====================================================================
-- phases
-- =====================================================================

local function BeginFrame(c)
	local ply, P, State = c.ply, c.P, RT.State
	local state = c.state
	-- every integrator below is stable for large steps, so only guard against
	-- 0 and hitches. the old 1/20 cap made feet and springs run in slow motion
	-- below 20 fps
	-- frames: 1, or more when the lod skipped frames for this player. the
	-- springs and the teleport test must see the whole time since the last
	-- update, or a far player would walk in slow motion and every update
	-- would look like a teleport
	local frames = 1 + math.max(ply.IKLodSkipped or 0, 0)
	local dt = math.Clamp(FrameTime() * frames, 1 / 1000, 0.1)
	local now = RealTime()
	c.dt, c.now = dt, now

	-- after a pause (first person, out of view, ik toggled off, model loading)
	-- the locks, springs and the last origin still describe where the player
	-- was back then. resuming from them sweeps the feet and the body across
	-- the gap, or reads the whole walk as one stair pop. start fresh instead
	-- and keep the calibration
	local frameNo = FrameNumber()
	if state.lastFrame and frameNo - state.lastFrame > frames and now - (state.lastTime or now) > RESUME_GAP then
		Event(c, nil, "resume_after_gap", { frames = frameNo - state.lastFrame, seconds = now - state.lastTime })
		State.SoftRecover(ply)
		state = State.Get(ply)
	end
	state.lastFrame, state.lastTime = frameNo, now

	local legLength = P.leg_length > 0 and P.leg_length or c.sk.legLength
	local scale = math.Clamp(legLength / RT.REFERENCE_LEG_LENGTH, 0.4, 2.5)
	c.legLength, c.scale = legLength, scale
	c.modelScale = math.max(ply:GetModelScale() or 1, 0.01)
	c.soleCorr = P.auto_model_detect and RT.GetSoleCorrection(c.bones.profile, ply:GetModelScale()) or 0
	P.soleCorrection = c.soleCorr
	c.sole = P.sole_offset + c.soleCorr

	local origin = ply:GetPos()
	local vel = ply:GetVelocity()
	c.origin, c.vel = origin, vel
	c.vel2D, c.velZ = vel:Length2D(), vel.z
	local onGround = ply:OnGround() and ply:WaterLevel() < 2
	c.onGround = onGround
	local groundEnt = ply:GetGroundEntity()
	local groundVel = IsValid(groundEnt) and groundEnt:GetVelocity() or vector_origin
	c.groundVel = groundVel

	-- the teleport test needs the real frame time: after a hitch (loading, alt
	-- tab) the capped dt would make normal movement look like a teleport
	local frameDt = math.max(FrameTime(), 1 / 1000) * frames
	local prevOrigin = state.body.lastOrigin
	-- vertical motion of the origin relative to the ground it stands on
	-- (walking up a slope, a stair pop; not a lift carrying the player)
	local originRise = prevOrigin and (origin.z - prevOrigin.z - groundVel.z * frameDt) or 0
	local jump, teleport = State.ConsumeOriginJump(state, origin, vel + groundVel, frameDt, onGround, scale)
	if teleport then
		-- respawn nearby, teleporter, admin goto, big network correction: all
		-- smoothed state refers to the old place. keep only the calibration
		Event(c, nil, "teleport", { origin = origin })
		State.SoftRecover(ply)
		state = State.Get(ply)
		State.ConsumeOriginJump(state, origin, vel + groundVel, frameDt, onGround, scale)
		jump, originRise = 0, 0
	end
	c.jump, c.teleport, c.originRise = jump, teleport, originRise
	c.state = state

	c.crouch = State.UpdateCrouch(state, ply:Crouching(), dt)
	local body = state.body
	c.body = body
	c.wasOnGround = body.prevOnGround
	body.prevOnGround = onGround

	c.smoothTime = 1.2 / math.max(P.smoothing, 1)
	c.rotSmoothTime = 1.2 / math.max(P.rotation_smoothing, 1)
	c.traceStartZ = origin.z + P.trace_start_offset * scale
	c.groundDist = P.ground_distance * scale
	c.maxSurfaceSpeed = P.moving_surface_max_speed > 0 and P.moving_surface_max_speed or 45

	local renderAng = ply.GetRenderAngles and ply:GetRenderAngles() or ply:GetAngles()
	local yawAng = Angle(0, renderAng.y, 0)
	c.yawAng = yawAng
	c.bodyFwd = yawAng:Forward()
	c.bodyRight = yawAng:Right()

	local moveDir
	if c.vel2D > 5 then
		moveDir = Vector(vel.x / c.vel2D, vel.y / c.vel2D, 0)
	else
		moveDir = Vector(c.bodyFwd.x, c.bodyFwd.y, 0)
	end
	c.moveDir = moveDir
	c.moveRight = Vector(moveDir.y, -moveDir.x, 0)

	-- a drop of more than one step below the player is a staircase going
	-- down or a ledge (see UpdateFeet). step size is in world units, the
	-- model's size does not change the map
	c.stepSize = (ply.GetStepSize and ply:GetStepSize() or 18) + 1
	c.hullHalf = 16
	if ply.GetHull then
		local _, maxs = ply:GetHull()
		if maxs then c.hullHalf = math.max(maxs.x, 1) end
	end
end

-- how high the animated ankle sits when the foot is down
local function UpdateRestHeight(c)
	local State, state, sk, origin, scale = RT.State, c.state, c.sk, c.origin, c.scale
	local footH = {
		left = sk.left.footPos.z - origin.z,
		right = sk.right.footPos.z - origin.z,
	}
	local seed = math.Clamp(math.min(footH.left, footH.right), 0.5 * scale, REST_MAX * scale)
	local expectedRest = RT.GetExpectedRestHeight(c.bones.profile, c.modelScale)
	local prevRest = state.restHeight
	-- learn only from a foot that is really planted in the animation (barely
	-- moving in the world), never from transitions or a foot mid-swing
	local lowSide = footH.left <= footH.right and "left" or "right"
	local lowPlanted = (state.legs[lowSide].footSpeed or math.huge) < REST_LEARN_MAX_SPEED * scale
	local restH, restUsed, restReason = nil, false, nil
	if not c.P.dynamic_sole then
		restReason = "dynamic_sole_off"
	elseif not c.onGround then
		restReason = "in_air"
	elseif not lowPlanted then
		restReason = "foot_not_planted"
	elseif c.crouch.inTransition then
		restReason = "crouch_transition"
	elseif state.stepper.blend >= 0.01 then
		restReason = "stair_stepper_active"
	end
	if restReason then
		-- without runtime calibration the model's own ankle height is the best
		-- answer, the per-frame seed only when the model gave us nothing
		restH = state.restHeight or expectedRest or seed
	else
		restH, restUsed, restReason = State.UpdateRestHeight(state, footH[lowSide], c.dt, seed, expectedRest, scale)
	end
	-- an ankle can't physically sit under the floor or at knee height. keeps a
	-- bad read (another addon moving bones behind our back) from poisoning it
	if expectedRest then
		restH = math.Clamp(restH, expectedRest * 0.5, expectedRest * 1.6 + scale)
	end
	restH = math.Clamp(restH, REST_MIN * scale, REST_MAX * scale)
	state.restHeight = restH
	-- learning is rate limited (0.6 s / 3 s time constants); anything faster
	-- than ~1 unit per 0.1 s came from somewhere else
	if prevRest and math.abs(restH - prevRest) > (10 * c.dt + 0.25) * scale then
		Event(c, lowSide, "rest_jump", { from = prevRest, to = restH, sample = footH[lowSide], reason = restReason })
	end
	c.restH = restH
	c.restInfo = { value = restH, expected = expectedRest, sample = footH[lowSide], sampleSide = lowSide,
		used = restUsed, reason = restReason, seed = seed }

	c.plantW = {}
	for _, side in ipairs(SIDES) do
		c.plantW[side] = math.Clamp(1 - (footH[side] - restH) / (PLANT_BAND * scale), 0, 1)
	end
end

local function UpdateStairs(c)
	local State, state, P, scale, origin = RT.State, c.state, c.P, c.scale, c.origin
	local groundMoving = c.groundVel:Length() > c.maxSurfaceSpeed
	local stairsAllowed = P.stair_stepper and c.onGround and not groundMoving and not c.crouch.inTransition
	local scan = State.UpdateStairScan(state, c.now, origin, c.moveDir, scale, P, stairsAllowed, c.vel2D)
	c.scan = scan

	-- how far to the side of the walking line each foot goes
	local lateral = {}
	local facingSign = c.bodyRight:Dot(c.moveRight) >= 0 and 1 or -1
	for _, side in ipairs(SIDES) do
		local f = c.sk[side].footPos
		local lat = (f.x - origin.x) * c.moveRight.x + (f.y - origin.y) * c.moveRight.y
		local defaultSign = (side == "left" and -1 or 1) * facingSign
		if math.abs(lat) < 1.5 * scale then lat = defaultSign * 2.5 * scale end
		lateral[side] = math.Clamp(lat, -8 * scale, 8 * scale)
	end

	-- the stepper can start or finish at most one step per call. at low frame
	-- rates that is slower than the gait needs and the feet fall behind, so
	-- big frames are split into sub steps along the origin's path
	local prevStepOrigin = state.stepperOrigin or origin
	state.stepperOrigin = Vector(origin)
	local subSteps = math.Clamp(math.ceil(c.dt * STEPPER_RATE - 0.001), 1, STEPPER_MAX_SUBSTEPS)
	if prevStepOrigin:DistToSqr(origin) > (STEPPER_MAX_PATH * scale) ^ 2 then prevStepOrigin = origin end

	-- one argument table per state, refilled every call (it used to be a
	-- new table plus two closures per sub step)
	local data = state.stepperData
	if not data then
		local ply = c.ply
		data = {
			animFeet = {}, animLifted = {},
			groundAt = GroundAt,
			onEvent = function(side, kind, values)
				if RT.Diag then RT.Diag.Event(ply, kind, side, values) end
			end,
		}
		state.stepperData = data
	end
	data.ctx = c
	data.active = stairsAllowed and state.stairs.active
	data.scan = scan
	data.right = c.moveRight
	data.speed = c.vel2D
	data.idleSpeed = math.max(P.idle_velocity, 2)
	data.dt = c.dt / subSteps
	data.scale = scale
	data.legLength = c.legLength
	data.treadsPerStep = math.floor(P.stair_treads_per_step + 0.5)
	data.maxCadence = P.stair_max_cadence
	data.lift = P.stair_step_lift * scale
	data.animFeet.left, data.animFeet.right = c.sk.left.footPos, c.sk.right.footPos
	data.animLifted.left, data.animLifted.right = c.plantW.left < 0.6, c.plantW.right < 0.6
	data.lateral = lateral
	data.now = c.now

	local proc, procBlend, treadsPerStep
	for k = 1, subSteps do
		data.origin = subSteps > 1 and Lerp3(k / subSteps, prevStepOrigin, origin) or origin
		proc, procBlend, treadsPerStep = State.UpdateStepper(state, data)
	end
	data.ctx = nil -- don't keep the whole frame alive until the next one
	c.proc, c.procBlend, c.treadsPerStep = proc, procBlend, treadsPerStep
end

-- ground offset per foot. ground more than a stair step below the player is
-- either the way down a staircase or a drop-off: a foot over a ledge or a
-- gap. reaching for a drop-off crouched the body to its limit with the leg
-- still dangling in the air; such a foot keeps its animated height instead,
-- like the player standing on the edge it physically stands on. the two are
-- told apart by walking the ground from where the player stands to the foot
-- (SteppedDown above)
local function UpdateFoot(c, side, skipAnimSampling)
	local State, P, scale, dt, origin = RT.State, c.P, c.scale, c.dt, c.origin
	local onGround, restH = c.onGround, c.restH
	local leg = c.state.legs[side]
	local F = c.sk[side].footPos
	local plantW = c.plantW[side]
	local foot = { contact = nil, plantW = plantW }

	local speed = State.MeasureFootSpeed(leg, F, dt)
	local dRaw, slide = 0, 0
	if not skipAnimSampling then
		local samples = RT.Ground.SampleFoot(F, c.bodyFwd, c.traceStartZ, c.groundDist, side == "left", scale, c.sole, c.maxSurfaceSpeed)
		-- the sole gets turned toward the ground normal by about this much
		-- (see the foot angle in SolveLegs): heights are compared along that plane
		local soleNormal = Lerp3(onGround and P.foot_rotation_scale * plantW or 0, UP, leg.normal)
		if soleNormal:LengthSqr() > 0.001 then soleNormal:Normalize() else soleNormal = Vector(UP) end
		local contact = RT.Ground.ResolveContact(samples, F, soleNormal)
		local depth = origin.z - contact.highestZ
		if contact.hasHit and onGround and depth > c.stepSize and IsDropOff(c, leg, F, contact.highestZ) then
			contact.hasHit = false
			contact.dropOff = depth
		end
		foot.contact = contact

		local groundZ = P.anti_clip and contact.highestZ or contact.position.z
		-- the ankle sits restH above the sole along the sole's normal, so
		-- above a tilted sole it is restH / cos(tilt) high
		groundZ = groundZ + restH * (1 / math.max(soleNormal.z, 0.7) - 1)
		if leg.hadContact and not contact.hasHit and onGround then
			Event(c, side, "contact_lost", { foot = F, samples = contact.hitCount, drop_off = contact.dropOff })
		end
		leg.hadContact = contact.hasHit
		local lockZ = State.UpdateFootLock(leg, {
			onGround = onGround and not c.crouch.inTransition,
			contact = contact,
			groundZ = groundZ,
			now = c.now,
			rawFootPos = F,
			footSpeed = speed,
			plantWeight = plantW,
			idleActive = c.idle.active,
			lockStrength = P.lock_strength,
			releaseSpeed = P.release_speed,
			scale = scale,
		})
		if lockZ then groundZ = lockZ end
		-- the ground under a foot moving along the plane it stood on last
		-- frame (a slope; a planted foot the animation slides a little)
		-- changes continuously and is carried over as it is: smoothing it
		-- only made the foot lag behind the slope. what that plane does not
		-- explain (an edge, a seam, a new lock) is what gets smoothed
		if onGround and contact.hasHit then
			if leg.lastGround then
				slide = State.PlaneZ(leg.lastGround, leg.lastGroundNormal, F) - leg.lastGround.z
			end
			leg.lastGround = Vector(F.x, F.y, groundZ)
			leg.lastGroundNormal = Vector(lockZ and leg.lockNormal or contact.normal)
			dRaw = origin.z - groundZ
		else
			leg.lastGround = nil
		end

		local nTarget = (onGround and contact.hasHit) and contact.normal or UP
		leg.normal = Lerp3(ExpBlend(dt, c.rotSmoothTime), leg.normal, nTarget)
		if leg.normal:LengthSqr() > 0.001 then leg.normal:Normalize() else leg.normal = Vector(UP) end
	else
		-- the stepper places this foot: the ground plane it remembers goes stale
		leg.lastGround = nil
	end

	-- the smoothing is for the ground (seams, edges), not for the player
	-- moving. while this foot stands on the ground the smoothed value moves
	-- with the origin, so a planted foot stays put in world space: on a
	-- slope the origin climbs every frame and the lagging value used to
	-- lift the foot ~2 units walking up (and sink it walking down). in the
	-- air only the discrete pops (stairs) are carried over
	local grounded = not skipAnimSampling and onGround and foot.contact ~= nil and foot.contact.hasHit
	if leg.drop then
		leg.drop = leg.drop + ((grounded and leg.wasGrounded) and (c.originRise - slide) or c.jump)
	end
	leg.wasGrounded = grounded
	leg.drop, leg.dropVel = State.Spring(leg.drop or dRaw, leg.dropVel or 0, dRaw, c.smoothTime * 0.6, dt)

	foot.dAnim = leg.drop
	foot.targetAnim = Vector(F.x, F.y, F.z - leg.drop)
	foot.speed = speed

	local p, procBlend = c.proc[side], c.procBlend
	if p and procBlend > 0 then
		foot.proc = p
		foot.targetProc = Vector(p.ground.x, p.ground.y, p.ground.z + restH + (p.lift or 0))
		foot.dProc = origin.z - (p.supportZ or p.ground.z)
		foot.target = Lerp3(procBlend, foot.targetAnim, foot.targetProc)
		foot.d = Lerp(procBlend, foot.dAnim, foot.dProc)
		-- a stepping foot is in the air and carries no weight
		local procSupport = p.phase == "swinging" and math.Clamp(math.abs(p.t - 0.5) * 6 - 2, 0, 1) or 1
		foot.support = Lerp(procBlend, plantW, procSupport)
	else
		foot.target = foot.targetAnim
		foot.d = foot.dAnim
		foot.support = plantW
	end
	return foot
end

local function UpdateFeet(c)
	c.idle = RT.State.UpdateIdle(c.state, c.onGround and c.P.stabilize_idle, c.vel2D, c.velZ, c.P.idle_velocity, c.dt)

	local skipAnimSampling = c.procBlend >= 0.999 and c.proc.left and c.proc.right
	c.feet = {}
	for _, side in ipairs(SIDES) do
		c.feet[side] = UpdateFoot(c, side, skipAnimSampling)
	end

	-- remember a "flat" foot orientation (relative to body yaw) for the stepper
	if c.onGround and c.procBlend < 0.01 then
		for _, side in ipairs(SIDES) do
			local leg = c.state.legs[side]
			if c.plantW[side] > 0.95 and leg.normal.z > 0.97 then
				local _, localAng = WorldToLocal(vector_origin, c.sk[side].footAng, vector_origin, c.yawAng)
				leg.restLocalAng = localAng
			end
		end
	end
end

-- stairs: the body follows the staircase itself, not the feet. the foot
-- requirements change in jumps whenever a foot lifts off or lands, so the
-- body went up and down stairs in bursts (3 units in a frame walking down, 7
-- running). the profile under the hips averaged over one tread depth is a
-- straight ramp through the tread centres; the body rides that ramp, crouched
-- as far as the feet turned out to need (taken at once, forgotten slowly, so
-- after the first step the reach limit stops kicking in). the foot
-- requirements stay a floor. returns the new desired drop, the limiter name
-- and the rate the target moves at (drop units / s), or nil off the stairs
local function StairBodyTarget(c, desired, extra, reachDrop)
	local scan, scale, procBlend, origin, body = c.scan, c.scale, c.procBlend, c.origin, c.body
	local depth = scan.depth > 0 and scan.depth or 12 * scale
	local half = depth * 0.5
	local sBody = RT.Ground.ScanCoord(scan, origin)
	local lineZ = RT.Ground.ProfileAverage(scan, sBody - half, sBody + half)
	if not lineZ then return nil end

	local lineDrop = origin.z - lineZ + extra
	local need = math.max(reachDrop - lineDrop, 0)
	-- peak hold: going down the need shows for a frame or two as each foot
	-- lands, a smoothed learner hardly noticed it. it starts from what the
	-- geometry suggests (a foot half a step's rise below the ramp) so the
	-- very first step is covered too
	local crouch = body.stairCrouch or math.max(need, 0.5 * (c.treadsPerStep or 1) * (scan.rise or 0))
	crouch = math.max(need, crouch + (need - crouch) * ExpBlend(c.dt, STAIR_CROUCH_FORGET))
	body.stairCrouch = crouch
	local stairDesired = math.max(lineDrop + crouch, reachDrop)
	local limiter = stairDesired > reachDrop + 0.1 and "stair_line" or "reach"

	-- the ramp moves under a walking body: aim ahead by what the spring would
	-- lag behind it (slope * speed along the stairs, minus whatever the
	-- origin itself climbs smoothly, e.g. on a clip ramp; stair pops are
	-- absorbed separately)
	local lead = 0
	local q = depth * 0.25
	local zBack = RT.Ground.ProfileAverage(scan, sBody - half - q, sBody + half - q)
	local zFront = RT.Ground.ProfileAverage(scan, sBody - half + q, sBody + half + q)
	if zBack and zFront then
		local along = c.vel.x * scan.dir.x + c.vel.y * scan.dir.y
		lead = procBlend * ((c.originRise - c.jump) / c.dt - (zFront - zBack) / (2 * q) * along)
	end
	return Lerp(procBlend, desired, stairDesired), limiter, lead
end

local function UpdateBodyDrop(c)
	local Solver, State, P = RT.Solver, RT.State, c.P
	local scale, dt, onGround, body, feet, procBlend = c.scale, c.dt, c.onGround, c.body, c.feet, c.procBlend

	-- only feet that carry weight decide how low the body goes. a foot in the
	-- air that cant reach its target simply stays a bit more bent, it must not
	-- yank the whole body down for a frame or two
	local minL, maxL = Solver.DropLimits(c.sk.left, feet.left.target)
	local minR, maxR = Solver.DropLimits(c.sk.right, feet.right.target)
	c.dropLimits = { left = { min = minL, max = maxL }, right = { min = minR, max = maxR } }
	-- everything is weighted continuously by support so nothing pops when a
	-- foot lifts off or lands
	local sL, sR = feet.left.support, feet.right.support
	local dL = Lerp(sL, feet.right.d, feet.left.d)
	local dR = Lerp(sR, feet.left.d, feet.right.d)
	local dLow, dHigh = math.min(dL, dR), math.max(dL, dR)
	-- lowest body position at which the supporting feet still reach their
	-- ground, with a little slack so the leg isnt locked dead straight.
	-- unsupported feet are relaxed
	local relax = AIR_FOOT_RELAX * scale
	local reachDrop = math.max(minL - (1 - sL) * relax, minR - (1 - sR) * relax) + REACH_SLACK * scale
	-- a supporting foot that lifts off drops its reach limit within a couple
	-- of frames, and the body shot up by all that foot had held it down: 10
	-- units per step walking up a steep slope. the limit is let go of
	-- gradually instead; tightening (a foot that needs the body lower) still
	-- applies at once. kept in world space across origin motion. only for the
	-- animation's own feet: with the stair stepper fully in charge it held the
	-- body low into the next stair pop and made climbing jerkier
	local reachHeld = reachDrop
	if onGround and body.reachHold and procBlend < 0.999 then
		local held = body.reachHold + c.originRise
		reachHeld = math.max(reachDrop, held + (reachDrop - held) * ExpBlend(dt, REACH_RELEASE_TIME * (1 - procBlend)))
	end
	body.reachHold = onGround and reachHeld or nil

	local desired = 0
	local dropLimiter = "in_air"
	local stairLead = 0
	if onGround then
		local diff = dHigh - dLow
		local unevenFactor = math.Clamp(diff / (UNEVEN_REF * scale), 0, 1)
		local terrainNeed = math.Clamp(dHigh / (2 * scale), 0, 1)
		local extra = Lerp(unevenFactor, P.extra_body_drop, P.extra_body_drop_uneven) * scale * terrainNeed
			+ diff * P.uneven_drop_scale * 0.2

		desired = math.max(reachHeld, dLow) + extra
		dropLimiter = reachHeld >= dLow and (reachHeld > reachDrop + 0.1 and "reach_release" or "reach") or "lowest_foot"

		local stairDesired, stairLimiter, lead
		if procBlend > 0 and c.scan and c.scan.samples then
			stairDesired, stairLimiter, lead = StairBodyTarget(c, desired, extra, reachDrop)
		else
			body.stairCrouch = nil
		end
		if stairDesired then
			desired, dropLimiter, stairLead = stairDesired, stairLimiter, lead
		end

		-- dont crouch so low that the higher foot's knee would have to fold
		-- shut. when both cant be satisfied the supporting (lower) foot wins
		local foldLimit = math.min(maxL, maxR)
		if desired > math.max(foldLimit, reachDrop) then
			desired = math.max(foldLimit, reachDrop)
			dropLimiter = "knee_fold"
		end

		local cap = math.min(P.max_body_drop * scale, c.legLength * MAX_DROP_LEG_SHARE)
		local floor = math.max(math.min(dLow, 0), MIN_DROP * scale)
		if desired > math.max(cap, floor) then dropLimiter = "max_body_drop" end
		if desired < floor then dropLimiter = "floor" end
		desired = math.Clamp(desired, floor, math.max(cap, floor))

		-- landing: absorb the impact in the knees
		if not c.wasOnGround and (body.fallSpeed or 0) > LAND_MIN_SPEED then
			body.landDip = math.min((body.fallSpeed - LAND_MIN_SPEED) * LAND_DIP_GAIN, LAND_DIP_MAX) * scale
		end
		body.fallSpeed = 0
	else
		body.fallSpeed = math.max(body.fallSpeed or 0, -c.velZ)
	end
	body.landDip = (body.landDip or 0) * math.exp(-dt * LAND_DIP_DECAY)
	desired = desired + body.landDip

	-- how fast the origin is climbing through discrete pops (stairs). a fixed
	-- smoothing time lags behind a steady climb by about rate * smoothTime,
	-- so shorten it on fast climbs to keep the lag below one step
	local maxLag = CLIMB_MAX_LAG * scale
	body.climbRate = (body.climbRate or 0) + (c.jump / dt - (body.climbRate or 0)) * ExpBlend(dt, CLIMB_RATE_SMOOTH)
	local bodySmooth = math.min(c.smoothTime, 0.35 * maxLag / math.max(math.abs(body.climbRate), 1))

	if body.drop then
		-- absorb the origin pop so the body stays put in world space. the
		-- adaptive smoothing above keeps the lag bounded on long climbs, this
		-- clamp is only a safety net
		body.drop = math.Clamp(body.drop + c.jump, desired - 2 * maxLag, desired + 2 * maxLag)
	end
	-- leading the moving stair target never aims above what the feet reach
	local springTarget = desired
	if stairLead ~= 0 then
		springTarget = desired + stairLead * bodySmooth
		if onGround then springTarget = math.max(springTarget, reachDrop) end
	end
	body.drop, body.vel = State.Spring(body.drop or desired, body.vel or 0, springTarget, bodySmooth, dt)
	-- a lagging body must never leave a supporting foot hanging: if the lower
	-- foot is out of reach, catch up much faster than the normal smoothing
	if onGround and body.drop < reachDrop then
		body.drop = body.drop + (reachDrop - body.drop) * ExpBlend(dt, CATCHUP_TIME)
		dropLimiter = dropLimiter .. "+reach_catchup"
	end
	body.drop = math.Clamp(body.drop, -8 * scale, c.legLength * 0.8)

	c.drop, c.desired, c.reachDrop, c.dropLimiter = body.drop, desired, reachDrop, dropLimiter
end

local function SolveLegs(c)
	local Solver, P, sk, state, drop, procBlend = RT.Solver, c.P, c.sk, c.state, c.drop, c.procBlend
	c.legsOut = {}
	for _, side in ipairs(SIDES) do
		local foot = c.feet[side]
		local skLeg = sk[side]
		local leg = state.legs[side]

		local alignW = P.foot_rotation_scale * foot.plantW * (c.onGround and 1 or 0)
		local animFootAng = AlignToNormal(skLeg.footAng, leg.normal, alignW)
		local footAng = animFootAng
		if foot.proc then
			local procAng = skLeg.footAng
			if leg.restLocalAng then
				local _, a = LocalToWorld(vector_origin, leg.restLocalAng, vector_origin, c.yawAng)
				procAng = a
			end
			-- toes up a little while a foot swings up a stair, so it does not
			-- drag its tip over the edge
			if foot.proc.phase == "swinging" and foot.proc.ascending then
				procAng = Solver.RotateAngle(procAng, c.bodyRight, 12 * math.sin(foot.proc.t * math.pi))
			end
			footAng = LerpAngle(procBlend, animFootAng, procAng)
		end

		local solved = Solver.SolveLeg(skLeg, drop, foot.target, footAng, c.bodyFwd)
		if not solved then Event(c, side, "solver_failed", { target = foot.target, drop = drop }) end
		local stepFoot = state.stepper.feet[side]
		c.legsOut[side] = {
			solved = solved,
			animFoot = skLeg.footPos,
			animAng = skLeg.footAng,
			hip = solved and solved.hip or (skLeg.thighPos - Vector(0, 0, drop)),
			reach = solved and solved.reach,
			support = foot.support,
			plantW = foot.plantW,
			dropLimits = c.dropLimits[side],
			lockAge = leg.lockPos and leg.lockTime and (c.now - leg.lockTime) or nil,
			stepReason = stepFoot and stepFoot.lastReason,
			stepBlocked = stepFoot and stepFoot.blocked,
			stepStarts = stepFoot and stepFoot.starts,
			stepIdleStarts = stepFoot and stepFoot.idleStarts,
			footWorld = solved and footAng or skLeg.footAng,
			footFinal = solved and solved.ankle or (skLeg.footPos - Vector(0, 0, drop)),
			thigh = solved and solved.thigh or Angle(),
			calf = solved and solved.calf or Angle(),
			foot = solved and solved.foot or Angle(),
			knee = solved and solved.knee,
			ankle = solved and solved.ankle,
			reached = solved and solved.reached or false,
			targetPos = foot.target,
			targetAnim = foot.targetAnim,
			targetProc = foot.targetProc,
			stepBlend = foot.proc and procBlend or 0,
			alignW = alignW,
			groundNormal = leg.normal,
			contact = foot.contact,
			lockPos = leg.lockPos and Vector(leg.lockPos) or nil,
			planted = leg.planted,
			released = leg.released,
			footSpeed = foot.speed,
			requiredDrop = foot.d,
			procPhase = foot.proc and foot.proc.phase or "off",
			procT = foot.proc and foot.proc.t or 0,
		}
	end
end

-- the same rigid motion the solver gave the thigh (about the hip) and, for
-- a calf follower, the extra rotation about the new knee
local function MoveWithLeg(Solver, sol, kind, pos, dropVec)
	local p = sol.hip + Solver.RotateVector(pos + dropVec - sol.hip, sol.thighAxis, sol.thighDeg)
	if kind == "calf" then
		p = sol.knee + Solver.RotateVector(p - sol.knee, sol.calfAxis, sol.calfDeg)
	end
	return p
end

local function TurnWithLeg(Solver, sol, kind, ang)
	local a = Solver.RotateAngle(ang, sol.thighAxis, sol.thighDeg)
	if kind == "calf" then a = Solver.RotateAngle(a, sol.calfAxis, sol.calfDeg) end
	return a
end

-- foot followers (shoes etc. that do not inherit the foot's motion).
-- desired: keep each one where it sits relative to the animated foot, but
-- relative to the solved foot. what it inherits without help depends on its
-- parent: nothing (model / static), the body drop (body), or the thigh /
-- calf rotation of its leg. the manipulation is the difference, expressed in
-- the parent's ik frame (position) and its own frame (angle)
local function SolveFollowers(c)
	local Solver, sk = RT.Solver, c.sk
	c.followersOut = {}
	local dropVec = Vector(0, 0, -c.drop)
	for i, f in ipairs(c.bones.followers or {}) do
		local fsk = sk.followers and sk.followers[i]
		local leg = c.legsOut[f.side]
		if fsk and leg then
			local skLeg = sk[f.side]
			local relPos, relAng = WorldToLocal(fsk.pos, fsk.ang, skLeg.footPos, skLeg.footAng)
			local ikPos, ikAng = LocalToWorld(relPos, relAng, leg.footFinal, leg.footWorld)

			local inheritedPos, inheritedAng, parentIKAng = fsk.pos, fsk.ang, fsk.parentAng
			local sol = leg.solved
			local onLeg = f.kind == "thigh" or f.kind == "calf"
			if f.kind == "body" or (onLeg and not sol) then
				inheritedPos = fsk.pos + dropVec
			elseif onLeg then
				inheritedPos = MoveWithLeg(Solver, sol, f.kind, fsk.pos, dropVec)
				inheritedAng = TurnWithLeg(Solver, sol, f.kind, fsk.ang)
				parentIKAng = TurnWithLeg(Solver, sol, f.kind, fsk.parentAng)
			end

			local localDelta = WorldToLocal(ikPos - inheritedPos, angle_zero, vector_origin, parentIKAng)
			c.followersOut[i] = {
				pos = localDelta / c.modelScale,
				ang = Solver.LocalDelta(inheritedAng, ikAng),
				expectedPos = ikPos,
				expectedAng = ikAng,
			}
		end
	end
end

local function UpdateLean(c)
	local P, sk, lean = c.P, c.sk, c.state.lean
	if not P.lean_enabled then lean.lastVel = nil end
	if not (P.lean_enabled and c.bones.leanBone and sk.spineAng) then return end

	local vel, dt, bodyFwd, bodyRight = c.vel, c.dt, c.bodyFwd, c.bodyRight
	local accel = lean.lastVel and (vel - lean.lastVel) / dt or vector_origin
	lean.lastVel = Vector(vel)
	local latAccel = accel.x * bodyRight.x + accel.y * bodyRight.y
	local fwdAccel = accel.x * bodyFwd.x + accel.y * bodyFwd.y
	local fwdSpeed = vel.x * bodyFwd.x + vel.y * bodyFwd.y

	-- lean into turns / sideways acceleration, slightly forward when running
	-- and when climbing stairs
	local rollTarget = math.Clamp(latAccel * 0.01, -LEAN_MAX_ROLL, LEAN_MAX_ROLL)
	local pitchTarget = fwdSpeed / 400 * 4 + fwdAccel * 0.004
	if c.procBlend > 0 and c.scan and c.scan.ascending then pitchTarget = pitchTarget + 4 * c.procBlend end
	if not c.onGround then rollTarget, pitchTarget = 0, 0 end
	pitchTarget = math.Clamp(pitchTarget, -LEAN_MAX_PITCH * 0.5, LEAN_MAX_PITCH)

	local k = ExpBlend(dt, LEAN_SMOOTH)
	lean.roll = lean.roll + (rollTarget - lean.roll) * k
	lean.pitch = lean.pitch + (pitchTarget - lean.pitch) * k

	local desiredSpine = RT.Solver.RotateAngle(sk.spineAng, bodyFwd, lean.roll)
	desiredSpine = RT.Solver.RotateAngle(desiredSpine, bodyRight, -lean.pitch)
	c.leanManip = RT.Solver.LocalDelta(sk.spineAng, desiredSpine)
end

local function BuildResult(c)
	local feet, scan, body, state = c.feet, c.scan, c.body, c.state
	local leftC, rightC = feet.left.contact, feet.right.contact
	return {
		bodyDrop = c.drop,
		leanAng = c.leanManip,
		lRequiredDrop = feet.left.d,
		rRequiredDrop = feet.right.d,
		left = c.legsOut.left,
		right = c.legsOut.right,
		followers = c.followersOut,
		scan = scan,
		debug = {
			velocity2D = c.vel2D, vertVel = c.velZ,
			lHitCount = leftC and leftC.hitCount or -1, rHitCount = rightC and rightC.hitCount or -1,
			idleActive = c.idle.active, idleCandidateTime = c.idle.candidateTime or 0,
			-- yes, "modelScale" holds the leg scale. the diag reads it under
			-- that name, renaming it breaks old dumps. sorry
			modelScale = c.scale, measuredLeg = c.legLength,
			restHeight = c.restH, soleCorrection = c.soleCorr,
			stairMode = state.stairs.active, stairBlend = c.procBlend,
			stairDepth = scan and scan.depth or 0, stairRise = scan and scan.rise or 0,
			stairAscending = scan and scan.ascending or false,
			treadsPerStep = c.treadsPerStep or 0,
			originJump = c.jump, landDip = body.landDip,
			auxRoots = #c.bones.auxRoots,
			followers = #(c.bones.followers or {}),
			dropLimiter = c.dropLimiter,
			stairCrouch = body.stairCrouch,
			desiredDrop = c.desired,
			reachDrop = c.reachDrop,
			onGround = c.onGround,
			crouching = c.crouch.crouching,
			teleport = c.teleport,
			restInfo = c.restInfo,
			dt = c.dt,
		},
	}
end

function Controller.Calculate(ply, sk, bones, P)
	local c = { ply = ply, sk = sk, bones = bones, P = P, state = RT.State.Get(ply) }
	BeginFrame(c)
	UpdateRestHeight(c)
	UpdateStairs(c)
	UpdateFeet(c)
	UpdateBodyDrop(c)
	SolveLegs(c)
	SolveFollowers(c)
	UpdateLean(c)
	return BuildResult(c)
end

-- =====================================================================
-- debug (drawing lives in ik_diag.lua, kept here for api compatibility)
-- =====================================================================

function Controller.DrawDebug(ply, result)
	if RT.Diag and RT.Diag.DrawDebug then RT.Diag.DrawDebug(ply, result) end
end
