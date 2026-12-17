if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
RT.Controller = RT.Controller or {}
local Controller = RT.Controller
-- shared between the controller files (frame -> feet -> body -> controller)
Controller.lib = Controller.lib or {}
local lib = Controller.lib

-- the controller, part 2: the ground under each foot, the stair stepper and
-- the per-foot height the body has to reach

local Lerp3 = lib.Lerp3
local ExpBlend = lib.ExpBlend
local Event = lib.Event
local UP = lib.UP
local SIDES = lib.SIDES

-- stepper sub steps: big frames are split into steps of at most 1/30 s
local STEPPER_RATE = 30
local STEPPER_MAX_SUBSTEPS = 4
-- an origin jump larger than this is a teleport, not a path to walk
local STEPPER_MAX_PATH = 48

-- =====================================================================
-- ground queries (plain functions on the context, no per-frame closures)
-- =====================================================================

local function GroundZ(c, x, y)
	return RT.Ground.TraceZ(x, y, c.traceStartZ, c.groundDist, c.sole)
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

lib.GroundZ = GroundZ
lib.GroundAt = GroundAt
lib.SteppedDown = SteppedDown
lib.IsDropOff = IsDropOff
lib.UpdateStairs = UpdateStairs
lib.UpdateFoot = UpdateFoot
lib.UpdateFeet = UpdateFeet
lib.STEPPER_RATE = STEPPER_RATE
lib.STEPPER_MAX_SUBSTEPS = STEPPER_MAX_SUBSTEPS
lib.STEPPER_MAX_PATH = STEPPER_MAX_PATH
lib.HULL_CORNERS = HULL_CORNERS
