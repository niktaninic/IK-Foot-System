if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
local Data = RT.Data
RT.Controller = RT.Controller or {}
local Controller = RT.Controller
-- shared between the controller files (frame -> feet -> body -> controller)
Controller.lib = Controller.lib or {}
local lib = Controller.lib

-- the controller, part 1: helpers every phase uses, the start of the frame
-- (where the player is, how it moves, pauses, teleports) and the ankle height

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

local function Lerp3(t, a, b)
	return Vector(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t)
end

local function ExpBlend(dt, smoothTime)
	return 1 - math.exp(-dt / math.max(smoothTime, 0.001))
end

local function Event(c, side, kind, values)
	if RT.Diag then RT.Diag.Event(c.ply, kind, side, values) end
end

local function BeginFrame(c)
	local ply, P, State = c.ply, c.P, RT.State
	local state = c.state
	-- every integrator below is stable for large steps, so only guard against
	-- 0 and hitches (a tighter cap would run feet and springs in slow motion
	-- at low fps)
	-- frames: 1, or more when the lod skipped frames for this player. the
	-- springs and the teleport test must see the whole time since the last
	-- update, or a far player would walk in slow motion and every update
	-- would look like a teleport
	local frames = 1 + math.max(Data(ply).lodSkipped or 0, 0)
	local dt = math.Clamp(FrameTime() * frames, 1 / 1000, 0.1)
	local now = RealTime()
	c.dt, c.now = dt, now

	-- after a pause (first person, out of view, ik toggled off, model loading)
	-- the locks, springs and the last origin still describe where the player
	-- was back then. resuming from them sweeps the feet and the body across
	-- the gap, or reads the whole walk as one giant stair pop. start fresh and
	-- keep the calibration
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
		-- respawn nearby, teleporter, admin goto, a big network correction:
		-- whatever it was, the smoothed state refers to a place we're no longer
		-- at. keep only the calibration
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

lib.Lerp3 = Lerp3
lib.ExpBlend = ExpBlend
lib.Event = Event
lib.BeginFrame = BeginFrame
lib.UpdateRestHeight = UpdateRestHeight
lib.UP = UP
lib.SIDES = SIDES
lib.RESUME_GAP = RESUME_GAP
lib.PLANT_BAND = PLANT_BAND
lib.REST_MIN = REST_MIN
lib.REST_MAX = REST_MAX
lib.REST_LEARN_MAX_SPEED = REST_LEARN_MAX_SPEED
