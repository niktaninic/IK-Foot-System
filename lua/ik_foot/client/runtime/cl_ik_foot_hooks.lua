if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
local Data = RT.Data
local Perf = RT.Perf -- ik_foot_perf: Perf.on is false unless a measurement runs
local RESET_COOLDOWN = 0.5

-- lod for other players: up to this distance every frame, then every 2nd,
-- 3rd, 4th frame per further step of the same size. never longer than
-- LOD_MAX_INTERVAL between updates, so at low fps nobody turns into a
-- slideshow (and the controller's pause detection, 0.25 s, never kicks in)
local LOD_MAX_STRIDE = 4
local LOD_MAX_INTERVAL = 0.1

local function LodStride(distSqr)
	local lodDist = RT.ClientCVars.lod_distance and RT.ClientCVars.lod_distance:GetFloat() or 0
	if lodDist <= 0 then return 1 end
	return math.Clamp(math.floor(math.sqrt(distSqr) / lodDist) + 1, 1, LOD_MAX_STRIDE)
end

local function Deactivate(ply, bones)
	local pd = Data(ply)
	-- only reset on the active -> inactive transition instead of every frame
	if pd.active then
		RT.Apply.ResetPlayer(ply, bones)
		pd.active = nil
	end
	-- frames the lod skipped belong to the old run, not to the next one
	pd.lodSkipped = nil
end

-- escalation ladder: soft recover -> reset through the blend layer -> the
-- nuclear option. the count is put back after the reset on purpose:
-- ResetPlayer calls State.Reset, which wipes IKFailCount. above ~20 fps
-- nobody noticed, the count kept growing during the reset cooldown anyway.
-- below that the cooldown ran out first, the count restarted at 1 every
-- time and the hard reset never came: exactly the players with a slow pc
-- and a broken model got stuck in a loop
--
-- and the ladder has a top. a model that breaks the ik every time used to
-- go round it forever: ~10-20 hard resets per 10 s, each one zeroing other
-- addons' manipulations on those bones too. after MAX_HARD_RESETS the ik is
-- switched off for that player until its model changes (or
-- ik_foot_hard_reset). a hard reset counts for HARD_RESET_MEMORY seconds
local MAX_HARD_RESETS = 3
local HARD_RESET_MEMORY = 30

local function GiveUp(ply)
	local pd = Data(ply)
	pd.gaveUpModel = ply:GetModel() or ""
	pd.hardResets = nil
	local who = ply == LocalPlayer() and "your character" or tostring(ply:Nick())
	MsgC(Color(255, 170, 80), "[IK Foot] ", Color(255, 255, 255), string.format(
		"gave up on %s (%s): %d hard resets did not help. the ik stays off until the model changes or ik_foot_hard_reset\n",
		who, pd.gaveUpModel, MAX_HARD_RESETS))
	if RT.Diag then RT.Diag.Event(ply, "gave_up", nil, { model = pd.gaveUpModel }) end
end

-- hardReset: only for real errors. "no skeleton" is a state, not a crash: a
-- model still loading, a sit-anywhere addon moving the player away from its
-- bones. it used to climb the same ladder, i.e. zero other addons' bone
-- manipulations every couple of seconds, and with the give up below it would
-- have switched the ik off for good over a player sitting on a chair. now it
-- stops at the harmless reset and just keeps checking
local function HandleFailure(ply, bones, threshold, hardReset)
	local pd = Data(ply)
	local fails = (pd.failCount or 0) + 1
	pd.failCount = fails
	if fails == threshold then
		RT.State.SoftRecover(ply)
	elseif fails >= threshold * 2 then
		if (pd.lastResetTime or 0) + RESET_COOLDOWN <= CurTime() then
			if hardReset and fails >= threshold * 3 then
				local now = RealTime()
				if now - (pd.lastHardReset or -math.huge) > HARD_RESET_MEMORY then pd.hardResets = 0 end
				if (pd.hardResets or 0) >= MAX_HARD_RESETS then
					-- the zeroing below already happened MAX times: one more
					-- would only wipe the other addons' bones again
					RT.Apply.ResetPlayer(ply, bones)
					pd.active = nil
					GiveUp(ply)
					return
				end
				pd.hardResets = (pd.hardResets or 0) + 1
				pd.lastHardReset = now
				RT.Apply.HardResetPlayer(ply)
				fails = 0
			else
				RT.Apply.ResetPlayer(ply, bones)
			end
			pd.lastResetTime = CurTime()
		end
		-- whatever the reset wiped, the count carries on
		pd.failCount = fails
	end
end

-- errors used to print only with ik_foot_debug on, so for a normal player the
-- feet just quietly stopped working and nobody knew why. now: every new
-- message is printed once (with a hint), repeats of the same one stay quiet
-- for a minute, and with debug on it is every 5 s like before
local ERROR_REPEAT = 60
local ERROR_REPEAT_DEBUG = 5
local errorSeen, errorKinds = {}, 0
local function ReportError(ply, err)
	local msg = tostring(err)
	local now = RealTime()
	local debugOn = RT.CVars.debug and RT.CVars.debug:GetInt() > 0
	local last = errorSeen[msg]
	if last and now - last < (debugOn and ERROR_REPEAT_DEBUG or ERROR_REPEAT) then return end
	local first = last == nil
	-- a message with an entity index or a number in it is "new" every time;
	-- keep the table from growing forever on a long session
	if first then
		errorKinds = errorKinds + 1
		if errorKinds > 64 then errorSeen, errorKinds = {}, 1 end
	end
	errorSeen[msg] = now
	local who = IsValid(ply) and (ply == LocalPlayer() and "you" or tostring(ply:Nick())) or "?"
	ErrorNoHalt("[IK Foot] error on " .. who .. ": " .. msg .. "\n"
		.. (first and "[IK Foot] the ik for that player is off until it recovers. ik_foot_dump writes a report for a bug ticket\n" or ""))
end

-- read the pose, solve, apply. a plain function for pcall: an inline closure
-- was a new garbage object per player per frame
local function RunIK(ply, bones, params)
	local t0 = Perf.on and Perf.Now()
	local skeleton = RT.Apply.BuildSkeleton(ply, bones)
	if not skeleton then return nil end
	local result = RT.Controller.Calculate(ply, skeleton, bones, params)
	if not result then return nil end
	local t1 = Perf.on and Perf.Now()
	RT.Apply.ApplyResult(ply, bones, result)
	if t0 and Perf.on then
		Perf.Add("solve", t1 - t0)
		Perf.Add("apply", Perf.Now() - t1)
	end
	return result
end

-- respawned: remove our offsets through the blend layer and start the ik
-- state fresh. the old hard reset zeroed every leg bone outright (other
-- addons' manipulations too) and forgot the model, which re-ran the auto
-- configuration and its chat message on every respawn. false: not this frame
local function CheckAlive(ply)
	local pd = Data(ply)
	local alive = ply:Alive()
	if pd.wasAlive == false and alive then
		RT.Apply.ResetPlayer(ply)
		pd.wasAlive = alive
		return false
	end
	pd.wasAlive = alive
	if not alive then
		Deactivate(ply)
		return false
	end
	return true
end

-- other players: skipped entirely (not even their bone set is built) when
-- this client turned that off or they are too far away to see the feet.
-- returns the lod stride, nil when the player gets no ik
local function CheckDistance(ply)
	if ply == LocalPlayer() then return 1 end
	local cv = RT.ClientCVars
	local maxDist = cv.max_distance:GetFloat()
	local distSqr = ply:GetPos():DistToSqr(EyePos())
	if not cv.others:GetBool() or distSqr > maxDist * maxDist then
		Deactivate(ply)
		return nil
	end
	return LodStride(distSqr)
end

-- lod: a far player keeps last frame's offsets on its bones (they stay on
-- the entity until we change them, on top of the new animation) and skips
-- the whole read-solve-apply, both bone setups included. nobody counts
-- toes at 40 metres. true: skip this frame
local function LodSkips(ply, lodStride)
	local pd = Data(ply)
	if lodStride <= 1 or not pd.active then return false end
	local skipped = pd.lodSkipped or 0
	if skipped + 1 >= lodStride or RealTime() - (pd.lodLastRun or 0) >= LOD_MAX_INTERVAL then return false end
	pd.lodSkipped = skipped + 1
	if Perf.on then Perf.LodSkip() end
	return true
end

-- your model changed: measure it and announce the auto configuration
local function WatchModelSwap(ply, params)
	if ply ~= LocalPlayer() then return end
	local pd = Data(ply)
	local currentModel = ply:GetModel()
	if pd.lastKnownModel == currentModel then return end
	local hadModel = pd.lastKnownModel ~= nil
	pd.lastKnownModel = currentModel
	if not params.auto_model_detect then return end
	timer.Simple(hadModel and 0.15 or 1, function()
		if IsValid(ply) and ply:GetModel() == currentModel then
			IKFoot.AutoApplyModelSettings(ply)
		end
	end)
end

-- read the clean animated pose: remove our offsets and rebuild the bones.
-- yes, that makes two bone setups per player per frame (this one and the
-- draw's). it is the price of reading the pose without our own ik in it:
-- reading it WITH the ik and subtracting is what the pac bug in
-- ik_blend.lua looked like (ik computed on top of itself, jittering feet).
-- ik_foot_perf shows what it costs on a real server
local function ReadCleanPose(ply, bones)
	local t0 = Perf.on and Perf.Now()
	RT.Apply.StripIKFromBones(ply, bones)
	local t1 = Perf.on and Perf.Now()
	if ply.InvalidateBoneCache then ply:InvalidateBoneCache() end
	ply:SetupBones()
	if t0 and Perf.on then
		Perf.Add("strip", t1 - t0)
		Perf.Add("setup", Perf.Now() - t1)
		Perf.Run()
	end
end

local function OnError(ply, bones, err)
	ReportError(ply, err)
	if RT.Diag then RT.Diag.Event(ply, "process_error", nil, { error = tostring(err), fails = (Data(ply).failCount or 0) + 1 }) end
	-- same as "no skeleton" below: no offsets on the bones, so say so, or a
	-- lod player would "keep" offsets that are not there. the error may have
	-- come half way through ApplyResult with some bones already set: those
	-- come off first, a flag of nil must mean nothing is left
	pcall(RT.Apply.StripIKFromBones, ply, bones)
	Data(ply).active = nil
	HandleFailure(ply, bones, 5, true)
end

local function OnNoSkeleton(ply, bones)
	-- skeleton came back empty. probably still loading
	if RT.Diag then RT.Diag.Event(ply, "no_skeleton", nil, { fails = (Data(ply).failCount or 0) + 1 }) end
	HandleFailure(ply, bones, 6, false)
	-- the strip above already took our offsets off and nothing was put
	-- back: say so, or the lod would "keep" offsets that are not there
	Data(ply).active = nil
end

local function OnResult(ply, result)
	local pd = Data(ply)
	pd.active = true
	pd.failCount = 0
	pd.lodLastRun = RealTime()
	pd.result = result
	pd.resultFrame = FrameNumber()
	if RT.Diag then RT.Diag.OnResult(ply, result) end
end

local function ProcessPlayer(ply)
	if not CheckAlive(ply) then return end
	local pd = Data(ply)
	local lodStride = CheckDistance(ply)
	if not lodStride then return end

	-- gave up on this model (see HandleFailure): plain animation until the
	-- model changes. our offsets were already removed when it gave up
	if pd.gaveUpModel then
		if pd.gaveUpModel == ply:GetModel() then return end
		pd.gaveUpModel = nil
	end

	local bones = RT.GetIKBones(ply)
	local params = RT.GetParams(ply)
	if not params.enabled or not bones.valid or not RT.CanManipulateBones(ply) then
		Deactivate(ply, bones)
		return
	end
	if LodSkips(ply, lodStride) then return end
	WatchModelSwap(ply, params)

	ReadCleanPose(ply, bones)
	local ok, errOrResult = pcall(RunIK, ply, bones, params)
	-- Calculate has read it by now: the frames it has to cover in one go
	pd.lodSkipped = 0
	-- the bones were set up without our manipulations; force the draw that
	-- follows this hook to set them up again so the ik shows up THIS frame
	if ply.InvalidateBoneCache then ply:InvalidateBoneCache() end

	if not ok then
		OnError(ply, bones, errOrResult)
	elseif not errOrResult then
		OnNoSkeleton(ply, bones)
	else
		OnResult(ply, errOrResult)
	end
end

-- PrePlayerDraw instead of PostPlayerDraw: the old hook computed the ik after
-- the model was drawn, so every pose was shown one frame late (visible as
-- feet trailing the ground at speed). runs once per frame even when the
-- player is drawn several times (mirrors, water reflections)
hook.Add("PrePlayerDraw", "IKFoot_PrePlayerDraw", function(ply)
	if not IsValid(ply) then return end
	local frame = FrameNumber()
	if Data(ply).lastFrame == frame then return end
	Data(ply).lastFrame = frame
	if not Perf.on then
		ProcessPlayer(ply)
		return
	end
	local t0 = Perf.Now()
	local solvedBefore = Data(ply).resultFrame
	ProcessPlayer(ply)
	if Perf.on then Perf.PlayerDone(ply, frame, Perf.Now() - t0, Data(ply).resultFrame == frame and solvedBefore ~= frame) end
end)

-- after the draw the bone cache holds what the engine actually rendered:
-- diagnostics compare it with what the solver asked for
hook.Add("PostPlayerDraw", "IKFoot_DiagReadback", function(ply)
	if RT.Diag and IsValid(ply) then RT.Diag.Readback(ply) end
end)

hook.Add("PostDrawTranslucentRenderables", "IKFoot_Debug3D", function(depth, skybox)
	if depth or skybox then return end
	local debugCvar = RT.CVars and RT.CVars.debug
	if not RT.Diag or not debugCvar or debugCvar:GetInt() <= 0 then return end
	local frame = FrameNumber()
	for _, ply in ipairs(player.GetAll()) do
		local pd = IsValid(ply) and ply.IKFoot
		-- a lod player is solved every few frames: its result stays drawn
		if pd and pd.result and pd.active and (pd.resultFrame or 0) >= frame - LOD_MAX_STRIDE then
			RT.Diag.DrawDebug(ply, pd.result)
		end
	end
end)

hook.Add("HUDPaint", "IKFoot_Debug2D", function()
	local debugCvar = RT.CVars and RT.CVars.debug
	if not debugCvar or debugCvar:GetInt() <= 0 then return end

	local debug2D = RT.Debug2D
	if not debug2D or not debug2D.lines then return end
	if (debug2D.expireAt or 0) < CurTime() then return end

	local x, y = 24, 92
	local lineH = 18
	local width = 0
	surface.SetFont("DermaDefaultBold")

	for _, line in ipairs(debug2D.lines) do
		local tw = surface.GetTextSize(line)
		width = math.max(width, tw)
	end

	local height = (#debug2D.lines * lineH) + 16
	draw.RoundedBox(6, x - 10, y - 8, width + 20, height, Color(15, 18, 24, 210))

	for idx, line in ipairs(debug2D.lines) do
		draw.SimpleText(line, "DermaDefaultBold", x, y + (idx - 1) * lineH, Color(220, 230, 245), TEXT_ALIGN_LEFT, TEXT_ALIGN_TOP)
	end

	for _, label in ipairs(debug2D.labels or {}) do
		local scr = label.pos:ToScreen()
		if scr.visible then
			draw.SimpleTextOutlined(label.text, "DermaDefaultBold", scr.x + 12, scr.y, Color(255, 255, 255), TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER, 1, Color(0, 0, 0, 200))
		end
	end
end)
