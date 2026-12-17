if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
RT.Controller = RT.Controller or {}
local Controller = RT.Controller
-- shared between the controller files (frame -> feet -> body -> controller)
Controller.lib = Controller.lib or {}
local lib = Controller.lib

-- one frame of foot ik, top to bottom (all phases fill one per-frame context
-- table `c`, each reads what the ones before it wrote):
--   BeginFrame       where the player is, how it moves, pauses and teleports   ik_frame.lua
--   UpdateRestHeight how high the animated ankle sits on a planted foot       ik_frame.lua
--   UpdateStairs     stair scan + the procedural stepper                      ik_feet.lua
--   UpdateFeet       ground under each foot, locks, smoothed drop per foot    ik_feet.lua
--   UpdateBodyDrop   how far the pelvis goes down so both feet reach          ik_body.lua
--   SolveLegs        two bone ik per leg                                      ik_body.lua
--   SolveFollowers   shoes & co. that do not inherit the foot's motion        ik_body.lua
--   UpdateLean       optional upper body lean                                 ik_body.lua

local BeginFrame = lib.BeginFrame
local UpdateRestHeight = lib.UpdateRestHeight
local UpdateStairs = lib.UpdateStairs
local UpdateFeet = lib.UpdateFeet
local UpdateBodyDrop = lib.UpdateBodyDrop
local SolveLegs = lib.SolveLegs
local SolveFollowers = lib.SolveFollowers
local UpdateLean = lib.UpdateLean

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
			-- "modelScale" holds the leg scale. yes, the name is a lie. the
			-- diagnostics and existing dumps read it under that name, so it stays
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
