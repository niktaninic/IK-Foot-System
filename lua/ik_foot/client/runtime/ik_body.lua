if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
RT.Controller = RT.Controller or {}
local Controller = RT.Controller
-- shared between the controller files (frame -> feet -> body -> controller)
Controller.lib = Controller.lib or {}
local lib = Controller.lib

-- the controller, part 3: how far the body goes down, the leg solve, foot
-- followers (shoes on odd bones) and the upper body lean

local ExpBlend = lib.ExpBlend
local Event = lib.Event
local UP = lib.UP
local SIDES = lib.SIDES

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

-- orientation of a foot aligned to a ground normal, `weight` 0..1
local function AlignToNormal(ang, normal, weight)
	if weight <= 0.001 then return Angle(ang.p, ang.y, ang.r) end
	local axis, deg = RT.Solver.RotationBetween(UP, normal)
	if not axis then return Angle(ang.p, ang.y, ang.r) end
	return RT.Solver.RotateAngle(ang, axis, deg * weight)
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

lib.AlignToNormal = AlignToNormal
lib.StairBodyTarget = StairBodyTarget
lib.UpdateBodyDrop = UpdateBodyDrop
lib.SolveLegs = SolveLegs
lib.MoveWithLeg = MoveWithLeg
lib.TurnWithLeg = TurnWithLeg
lib.SolveFollowers = SolveFollowers
lib.UpdateLean = UpdateLean
lib.UNEVEN_REF = UNEVEN_REF
lib.AIR_FOOT_RELAX = AIR_FOOT_RELAX
lib.REACH_SLACK = REACH_SLACK
lib.REACH_RELEASE_TIME = REACH_RELEASE_TIME
lib.STAIR_CROUCH_FORGET = STAIR_CROUCH_FORGET
lib.MAX_DROP_LEG_SHARE = MAX_DROP_LEG_SHARE
lib.MIN_DROP = MIN_DROP
lib.CATCHUP_TIME = CATCHUP_TIME
lib.LAND_MIN_SPEED = LAND_MIN_SPEED
lib.LAND_DIP_GAIN = LAND_DIP_GAIN
lib.LAND_DIP_MAX = LAND_DIP_MAX
lib.LAND_DIP_DECAY = LAND_DIP_DECAY
lib.CLIMB_MAX_LAG = CLIMB_MAX_LAG
lib.CLIMB_RATE_SMOOTH = CLIMB_RATE_SMOOTH
lib.LEAN_MAX_ROLL = LEAN_MAX_ROLL
lib.LEAN_MAX_PITCH = LEAN_MAX_PITCH
lib.LEAN_SMOOTH = LEAN_SMOOTH
