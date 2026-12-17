if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
local Data = RT.Data
RT.State = RT.State or {}
local State = RT.State

local IDLE_ACQUIRE_DELAY = 0.14
local CROUCH_TRANSITION_TIME = 0.3

local function IsFiniteNumber(v)
	return isnumber(v) and v == v and v > -math.huge and v < math.huge
end

local function IsFiniteVector(vec)
	return isvector(vec) and IsFiniteNumber(vec.x) and IsFiniteNumber(vec.y) and IsFiniteNumber(vec.z)
end
State.IsFiniteNumber = IsFiniteNumber
State.IsFiniteVector = IsFiniteVector

local function NewFoot()
	return {
		lockPos = nil,     -- world contact point while the foot is planted
		lastRawPos = nil,
		footSpeed = 0,
		planted = false,
		released = false,
		drop = nil,        -- smoothed ground offset (origin z - ground z)
		dropVel = 0,
		normal = Vector(0, 0, 1),
		restLocalAng = nil, -- foot orientation relative to body yaw when flat on the ground
	}
end

local function NewStepperFoot()
	-- idleStarts: steps started while (almost) standing, for the re-step loop check
	return { plant = nil, swing = nil, starts = {}, idleStarts = {}, lastReason = nil, blocked = nil }
end

local function NewState()
	return {
		idle = { active = false, candidateTime = 0 },
		legs = { left = NewFoot(), right = NewFoot() },
		crouch = { crouching = false, transitionTime = 0, inTransition = false },
		body = { drop = nil, vel = 0, lastOriginZ = nil, wasOnGround = false, landDip = 0 },
		stairs = { scan = nil, scanTime = -math.huge, active = false, lastSeen = -math.huge },
		stepper = { blend = 0, feet = { left = NewStepperFoot(), right = NewStepperFoot() } },
		restHeight = nil,
		lean = { roll = 0, pitch = 0, lastVel = nil },
	}
end

function State.Get(ply)
	local s = Data(ply).state
	if not s then
		s = NewState()
		Data(ply).state = s
	end
	return s
end

function State.Reset(ply)
	local pd = Data(ply)
	-- forget everything the ik learned about this player except the bone set
	-- and the model (State.HardReset forgets those too)
	pd.state = nil
	pd.result = nil
	pd.measuredLegLength = nil
	pd.measuredModel = nil
	pd.blend = nil
	pd.failCount = nil
end

function State.HardReset(ply)
	local pd = Data(ply)
	-- nuclear wipe: everything, bone set and model included. the "have you
	-- tried turning it off and on again" of this addon
	State.Reset(ply)
	pd.bones = nil
	pd.lastKnownModel = nil
	pd.active = nil
end

function State.SoftRecover(ply)
	if not IsValid(ply) then return end
	local pd = Data(ply)
	local old = pd.state
	local fresh = NewState()
	-- keep calibration that is still valid for this model
	if old then
		fresh.restHeight = old.restHeight
		fresh.legs.left.restLocalAng = old.legs.left.restLocalAng
		fresh.legs.right.restLocalAng = old.legs.right.restLocalAng
	end
	pd.state = fresh
	pd.softRecoverCount = (pd.softRecoverCount or 0) + 1
end

function State.UpdateCrouch(runtimeState, isCrouching, dt)
	local crouch = runtimeState.crouch
	if crouch.crouching ~= isCrouching then
		crouch.crouching = isCrouching
		crouch.transitionTime = 0
		crouch.inTransition = true
		-- unlock feet during crouch or they get stuck in weird places
		for _, leg in pairs(runtimeState.legs) do
			leg.planted = false
			leg.lockPos = nil
		end
		runtimeState.idle.active = false
		runtimeState.idle.candidateTime = 0
	end
	if crouch.inTransition then
		crouch.transitionTime = crouch.transitionTime + dt
		if crouch.transitionTime >= CROUCH_TRANSITION_TIME then
			crouch.inTransition = false
		end
	end
	return crouch
end

function State.UpdateIdle(runtimeState, onGround, velocity2D, vertVel, idleVelocityThreshold, dt)
	local idle = runtimeState.idle
	local isCandidate = onGround and velocity2D <= idleVelocityThreshold and math.abs(vertVel) <= (idleVelocityThreshold * 0.5)

	if isCandidate then
		idle.candidateTime = idle.candidateTime + dt
	else
		idle.candidateTime = 0
		idle.active = false
	end

	if isCandidate and idle.candidateTime >= IDLE_ACQUIRE_DELAY then
		idle.active = true
	end

	return idle
end

function State.MeasureFootSpeed(footState, rawFootPos, dt)
	if dt > 0 and footState.lastRawPos and IsFiniteVector(rawFootPos) then
		local dx = rawFootPos.x - footState.lastRawPos.x
		local dy = rawFootPos.y - footState.lastRawPos.y
		local speed = math.sqrt(dx * dx + dy * dy) / dt
		footState.footSpeed = IsFiniteNumber(speed) and speed or 0
	else
		footState.footSpeed = 0
	end
	if IsFiniteVector(rawFootPos) then
		footState.lastRawPos = Vector(rawFootPos)
	end
	return footState.footSpeed
end

-- height of the plane through `p` with normal `n` at the horizontal position of `q`
local function PlaneZ(p, n, q)
	n = n or vector_up -- a lock kept across a lua refresh from an older build
	return p.z - (n.x * (q.x - p.x) + n.y * (q.y - p.y)) / math.max(n.z, 0.5)
end
State.PlaneZ = PlaneZ

-- foot lock. while the animated foot is planted we keep using the ground it
-- was planted on instead of re-tracing every frame. this is what stops feet
-- flickering between two heights when they hover over a step edge or a seam
-- in the floor. the lock is the ground plane, not a fixed height: animations
-- let a planted foot slide a few units, and on a slope a fixed height leaves
-- it floating (or sunk) by slide * slope
function State.UpdateFootLock(footState, data)
	footState.released = false
	local contact = data.contact

	if not data.onGround or not contact.hasHit then
		footState.planted = false
		footState.lockPos = nil
		return nil
	end

	local acquireDist = math.max(2, 3.5 * data.lockStrength) * data.scale
	local releaseDist = math.max(acquireDist * 1.5, (3 + data.lockStrength * 4) * data.scale)
	local releaseSpeed = math.max(data.releaseSpeed, 5)

	if footState.lockPos then
		local dx = data.rawFootPos.x - footState.lockPos.x
		local dy = data.rawFootPos.y - footState.lockPos.y
		local dist2D = math.sqrt(dx * dx + dy * dy)
		local heightJump = math.abs(data.groundZ - PlaneZ(footState.lockPos, footState.lockNormal, data.rawFootPos))
		local wantsRelease = dist2D > releaseDist
			or (data.footSpeed > releaseSpeed and not data.idleActive)
			or (data.plantWeight < 0.4 and not data.idleActive)
			-- the ground under a planted foot moved a lot (door, lift, prop): follow it
			or heightJump > 6 * data.scale
		if wantsRelease then
			footState.lockPos = nil
			footState.planted = false
			footState.released = true
		end
	end

	if not footState.lockPos then
		local canAcquire = data.idleActive
			or (data.plantWeight > 0.85 and data.footSpeed <= releaseSpeed * 0.5)
		if canAcquire then
			-- same height the unlocked path uses (anti-clip highest point or the
			-- cluster average), otherwise acquiring the lock pops the foot
			footState.lockPos = Vector(data.rawFootPos.x, data.rawFootPos.y, data.groundZ)
			footState.lockNormal = Vector(contact.normal or vector_up)
			footState.lockTime = data.now
			footState.planted = true
		end
	end
	if not footState.lockPos then return nil end

	local lockZ = PlaneZ(footState.lockPos, footState.lockNormal, data.rawFootPos)
	-- drift guard: if the planted contact is far below/above what the traces
	-- see right under the foot by more than an acquire distance, re-plant
	if math.abs(data.groundZ - lockZ) > acquireDist and data.plantWeight > 0.85 then
		footState.lockPos = Vector(data.rawFootPos.x, data.rawFootPos.y, data.groundZ)
		footState.lockNormal = Vector(contact.normal or vector_up)
		lockZ = data.groundZ
	end
	return lockZ
end

-- source moves the player origin up/down a whole step in ONE tick when it
-- walks over a stair (and snaps down walking off one). feed that straight
-- into the body height and the body pops a full step at a time. these
-- discrete jumps are returned so the smoothed values can be shifted to stay
-- put in world space.
-- velZ must include the velocity of whatever the player stands on, or a fast
-- lift looks like a stair pop every frame.
-- returns the jump and whether the move was a teleport (state must be reset)
function State.ConsumeOriginJump(runtimeState, origin, vel, dt, onGround, scale)
	local body = runtimeState.body
	local jump, teleport = 0, false
	if body.lastOrigin then
		local delta = origin - body.lastOrigin
		local unexplained = delta - vel * dt
		-- further than any step, slope or network correction can explain
		if unexplained:Length() > 48 * scale then
			teleport = true
		elseif onGround and body.wasOnGround and math.abs(unexplained.z) >= 2.5 * scale then
			jump = delta.z
		end
	end
	body.lastOrigin = Vector(origin)
	body.wasOnGround = onGround
	return jump, teleport
end

-- critically damped spring (same formula as unity's SmoothDamp, no point
-- reinventing that wheel at 4 am)
function State.Spring(current, velocity, target, smoothTime, dt)
	if not (IsFiniteNumber(current) and IsFiniteNumber(velocity) and IsFiniteNumber(target)) then
		return IsFiniteNumber(target) and target or 0, 0
	end
	smoothTime = math.max(smoothTime, 0.0001)
	local omega = 2 / smoothTime
	local x = omega * dt
	local exp = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x)
	local change = current - target
	local temp = (velocity + omega * change) * dt
	local newVelocity = (velocity - omega * temp) * exp
	local newValue = target + (change + temp) * exp
	if not IsFiniteNumber(newValue) then return target, 0 end
	if not IsFiniteNumber(newVelocity) then newVelocity = 0 end
	return newValue, newVelocity
end

-- tracks how high the animated foot bone sits above the ground when the foot
-- is planted. converges to the lowest planted height of the animation.
-- `expected` (bind pose ankle height, may be nil) bounds what is believable.
-- returns the new value and whether the sample was used (+ reason)
function State.UpdateRestHeight(runtimeState, footHeight, dt, seed, expected, scale)
	local rest = runtimeState.restHeight or expected or seed
	if not IsFiniteNumber(footHeight) then
		runtimeState.restHeight = rest
		return rest, false, "nan_sample"
	end
	if expected then
		-- a planted ankle far from the model's own ankle height is a bad read
		-- (wrong pose, another addon moving bones), not something to learn
		local lo, hi = expected * 0.5 - 0.5 * scale, expected * 1.6 + 1 * scale
		if footHeight < lo or footHeight > hi then
			runtimeState.restHeight = rest
			return rest, false, "outside_expected"
		end
	end
	-- a planted ankle that suddenly reads far from the learned value is only
	-- believed once it persists: a real change (different idle, crouch walk)
	-- stays, a bad read (pose glitch, another addon for a moment) does not
	if runtimeState.restHeight and math.abs(footHeight - rest) > 1.5 * scale then
		runtimeState.restOutlierTime = (runtimeState.restOutlierTime or 0) + dt
		if runtimeState.restOutlierTime < 1 then
			runtimeState.restHeight = rest
			return rest, false, "outlier_pending"
		end
	else
		runtimeState.restOutlierTime = 0
	end
	local rate = footHeight < rest and 1 / 0.6 or 1 / 3
	rest = rest + (footHeight - rest) * (1 - math.exp(-dt * rate))
	runtimeState.restHeight = rest
	return rest, true, "ok"
end

-- for ik_stairs.lua
State.lib = State.lib or {}
State.lib.NewStepperFoot = NewStepperFoot
