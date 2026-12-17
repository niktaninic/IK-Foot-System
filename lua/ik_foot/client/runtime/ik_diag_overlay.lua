if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
local Diag = RT.Diag
local Data = RT.Data

-- diagnostics, part 3: the 3d overlay and the hud lines (ik_foot_debug 1 / 2)
local Level = Diag.lib.Level

-- ---------------------------------------------------------------------
-- overlay
-- ---------------------------------------------------------------------

local COL = {
	anim = Color(170, 170, 170),     -- foot from the animation
	target = Color(255, 220, 60),    -- requested target
	ik = Color(60, 255, 90),         -- solver result
	engine = Color(255, 60, 255),    -- engine read back
	contact = Color(60, 220, 255),   -- ground contact
	knee = Color(255, 140, 40),      -- knee bend direction
	follower = Color(255, 120, 120),
	miss = Color(255, 50, 50),
}
Diag.Colors = COL

local function Box(pos, size, col)
	if not pos then return end
	render.DrawWireframeBox(pos, angle_zero, Vector(-size, -size, -size), Vector(size, size, size), col, true)
end

function Diag.DrawDebug(ply, res)
	local pd = Data(ply)
	local level = Level()
	if level <= 0 or not res then return end
	local rb = pd.readback
	if rb and rb.frame ~= pd.resultFrame then rb = nil end

	for _, side in ipairs({ "left", "right" }) do
		local leg = res[side]
		if leg then
			Box(leg.animFoot, 0.8, COL.anim)
			Box(leg.targetPos, 1.2, COL.target)
			Box(leg.ankle, 1.6, COL.ik)
			if leg.hip and leg.knee and leg.ankle then
				render.DrawLine(leg.hip, leg.knee, COL.ik, true)
				render.DrawLine(leg.knee, leg.ankle, COL.ik, true)
				-- knee bend direction: from the hip-ankle line out through the knee
				local hf = leg.ankle - leg.hip
				local len = hf:Length()
				if len > 0.01 then
					local u = hf / len
					local kh = leg.knee - leg.hip
					local mid = leg.hip + u * kh:Dot(u)
					local dir = leg.knee - mid
					if dir:LengthSqr() > 1e-4 then
						render.DrawLine(leg.knee, leg.knee + dir:GetNormalized() * 6, COL.knee, true)
					end
				end
			end
			if leg.contact and leg.contact.hasHit then
				render.DrawWireframeBox(leg.contact.position, angle_zero, Vector(-2, -2, -0.1), Vector(2, 2, 0.1), COL.contact, true)
				render.DrawLine(leg.contact.position, leg.contact.position + leg.contact.normal * 6, COL.contact, true)
			end
			local lrb = rb and rb.legs[side]
			if lrb and lrb.ankle then
				Box(lrb.ankle, 0.6, COL.engine)
			end
			if level > 1 then
				if leg.contact then RT.Ground.DrawSamples(leg.contact.samples, RT.Ground.DebugColors(side == "left"), COL.contact, level) end
				if leg.lockPos then
					render.DrawWireframeBox(leg.lockPos, angle_zero, Vector(-1, -1, -0.25), Vector(1, 1, 0.25), RT.Colors.white, true)
				end
				if not leg.reached and leg.targetPos and leg.ankle then
					render.DrawLine(leg.ankle, leg.targetPos, COL.miss, true)
				end
			end
		end
	end

	if level > 1 then
		RT.Ground.DrawScan(res.scan)
		local bones = pd.bones
		for i, f in ipairs(bones and bones.followers or {}) do
			local out = res.followers and res.followers[i]
			if out and out.expectedPos then
				Box(out.expectedPos, 0.7, COL.follower)
				local frb = rb and rb.followers[i]
				if frb and frb.pos then
					Box(frb.pos, 0.4, COL.engine)
					render.DrawLine(out.expectedPos, frb.pos, COL.miss, true)
				end
			end
		end
		local bottom, top
		if ply:Crouching() then bottom, top = ply:GetHullDuck() else bottom, top = ply:GetHull() end
		render.DrawWireframeBox(ply:GetPos(), angle_zero, bottom, top, RT.Colors.white, true)
	end

	if ply == LocalPlayer() then Diag.BuildHUD(ply, res, level) end
end

function Diag.BuildHUD(ply, res, level)
	local d = res.debug or {}
	local l, r = res.left, res.right
	local ri = d.restInfo or {}
	local rb = Data(ply).readback
	if rb and rb.frame ~= Data(ply).resultFrame then rb = nil end
	local function eng(side)
		local e = rb and rb.legs[side]
		return e and e.ankleErr and string.format("%.2f", e.ankleErr) or "--"
	end
	RT.Debug2D = RT.Debug2D or {}
	RT.Debug2D.expireAt = CurTime() + 0.2
	local lines = {
		string.format("IK DEBUG %d  v%s  [%s]", level, IKFoot.VERSION or "?", ply:Nick()),
		string.format("VEL2D %.0f  GROUND %s  DROP %.1f -> %.1f (%s)", d.velocity2D or 0, d.onGround and "Y" or "N", d.desiredDrop or 0, res.bodyDrop or 0, tostring(d.dropLimiter)),
		string.format("REQ L/R %.1f / %.1f   SUPPORT %.2f / %.2f", res.lRequiredDrop or 0, res.rRequiredDrop or 0, l.support or 0, r.support or 0),
		string.format("REST H %.2f (exp %s) sample %.2f %s", ri.value or 0, ri.expected and string.format("%.2f", ri.expected) or "?", ri.sample or 0, ri.used and "USED" or ("skip: " .. tostring(ri.reason))),
		string.format("STEP L %s %.2f %s   R %s %.2f %s", l.procPhase, l.procT or 0, tostring(l.stepBlocked or l.stepReason or ""), r.procPhase, r.procT or 0, tostring(r.stepBlocked or r.stepReason or "")),
		string.format("STAIRS %s %.0f%%  DEPTH %.1f RISE %.1f  T/STEP %s", d.stairMode and "ON" or "OFF", (d.stairBlend or 0) * 100, d.stairDepth or 0, d.stairRise or 0, tostring(d.treadsPerStep)),
		string.format("ENGINE ERR L/R %s / %s   FOLLOWERS %d   EVENTS %d", eng("left"), eng("right"), d.followers or 0, #Diag.events),
	}
	if level > 1 then
		local lr, rr = l.reach or {}, r.reach or {}
		lines[#lines + 1] = string.format("REACH L %.1f/%.1f %s  R %.1f/%.1f %s", lr.requested or 0, lr.maxReach or 0, lr.limit or "", rr.requested or 0, rr.maxReach or 0, rr.limit or "")
		lines[#lines + 1] = string.format("SCALE %.2f LEG %.1f SOLE %+.2f ROOTS %d  dt %.4f", d.modelScale or 1, d.measuredLeg or 0, d.soleCorrection or 0, d.auxRoots or 0, d.dt or 0)
		local e = Diag.events[#Diag.events]
		if e then lines[#lines + 1] = string.format("LAST EVENT %.1fs ago: %s %s", RealTime() - e.t, e.kind, e.side or "") end
		lines[#lines + 1] = "gray=anim yellow=target green=ik magenta=engine cyan=contact orange=knee"
	end
	RT.Debug2D.lines = lines

	-- labels next to the feet (drawn in HUDPaint)
	RT.Debug2D.labels = {}
	for _, side in ipairs({ "left", "right" }) do
		local leg = res[side]
		if leg and leg.ankle then
			RT.Debug2D.labels[#RT.Debug2D.labels + 1] = {
				pos = Vector(leg.ankle),
				text = string.format("%s %s%s", side == "left" and "L" or "R", leg.procPhase ~= "off" and leg.procPhase or (leg.planted and "locked" or "free"),
					leg.reached and "" or " MISS"),
			}
		end
	end
end
