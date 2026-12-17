if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
local Data = RT.Data

-- =====================================================================
-- bone detection
-- =====================================================================
-- bone 0 is not always the body root, and not every bone with parent == -1
-- belongs to the body: models ship hair roots, helper / ik / attachment
-- bones, stuff merged in from $includemodel and god knows what else. so:
--   * the body root is the topmost ancestor of the thigh bones
--   * extra roots only follow the body if mesh vertices are actually skinned
--     to them (or their children) and they are not obvious helper bones

local BONE_NAMES = {
	pelvis = { "ValveBiped.Bip01_Pelvis", "Bip01 Pelvis", "bip_pelvis", "mixamorig:Hips", "Hips", "pelvis" },
	lThigh = { "ValveBiped.Bip01_L_Thigh", "Bip01 L Thigh", "bip_hip_L", "mixamorig:LeftUpLeg", "LeftUpLeg", "thigh_l", "L_Thigh" },
	rThigh = { "ValveBiped.Bip01_R_Thigh", "Bip01 R Thigh", "bip_hip_R", "mixamorig:RightUpLeg", "RightUpLeg", "thigh_r", "R_Thigh" },
	lCalf  = { "ValveBiped.Bip01_L_Calf", "Bip01 L Calf", "bip_knee_L", "mixamorig:LeftLeg", "LeftLeg", "calf_l", "L_Calf" },
	rCalf  = { "ValveBiped.Bip01_R_Calf", "Bip01 R Calf", "bip_knee_R", "mixamorig:RightLeg", "RightLeg", "calf_r", "R_Calf" },
	lFoot  = { "ValveBiped.Bip01_L_Foot", "Bip01 L Foot", "bip_foot_L", "mixamorig:LeftFoot", "LeftFoot", "foot_l", "L_Foot" },
	rFoot  = { "ValveBiped.Bip01_R_Foot", "Bip01 R Foot", "bip_foot_R", "mixamorig:RightFoot", "RightFoot", "foot_r", "R_Foot" },
	lToe   = { "ValveBiped.Bip01_L_Toe0", "Bip01 L Toe0", "bip_toe_L", "mixamorig:LeftToeBase", "LeftToeBase", "ball_l" },
	rToe   = { "ValveBiped.Bip01_R_Toe0", "Bip01 R Toe0", "bip_toe_R", "mixamorig:RightToeBase", "RightToeBase", "ball_r" },
	spine  = { "ValveBiped.Bip01_Spine1", "ValveBiped.Bip01_Spine", "Bip01 Spine1", "bip_spine_1", "mixamorig:Spine1", "spine_01" },
}

-- names of bones that never carry visible body geometry worth moving
local HELPER_PATTERNS = { "attach", "weapon", "wpn", "^ik", "_ik", "camera", "cam_", "prop", "helper", "dummy", "null", "nub", "lock", "target", "forward", "physics" }

local function LookupFirst(ply, names)
	for _, name in ipairs(names) do
		local bone = ply:LookupBone(name)
		if bone and bone >= 0 then return bone end
	end
	return nil
end

local function IsAncestor(ply, ancestor, bone, maxDepth)
	local cur = bone
	for _ = 1, maxDepth do
		cur = ply:GetBoneParent(cur)
		if not cur or cur < 0 then return false end
		if cur == ancestor then return true end
	end
	return false
end

local function SideOf(lname)
	if string.find(lname, "left", 1, true) then return "l" end
	if string.find(lname, "right", 1, true) then return "r" end
	local padded = "_" .. string.gsub(lname, "[%s%.:]", "_") .. "_"
	if string.find(padded, "_l_", 1, true) then return "l" end
	if string.find(padded, "_r_", 1, true) then return "r" end
	return nil
end

local function IsTwistBone(lname)
	return string.find(lname, "twist", 1, true) or string.find(lname, "roll", 1, true)
		or string.find(lname, "helper", 1, true) or string.find(lname, "jiggle", 1, true)
end

-- fallback for rigs with unusual names: find a "foot" bone per side and walk up
-- the hierarchy (skipping twist helpers) to get calf and thigh
local function DetectLegChainByHierarchy(ply, side)
	local count = ply:GetBoneCount() or 0
	for i = 0, count - 1 do
		local lname = string.lower(ply:GetBoneName(i) or "")
		if (string.find(lname, "foot", 1, true) or string.find(lname, "ankle", 1, true)) and SideOf(lname) == side and not IsTwistBone(lname) then
			local calf = ply:GetBoneParent(i)
			while calf and calf >= 0 and IsTwistBone(string.lower(ply:GetBoneName(calf) or "")) do
				calf = ply:GetBoneParent(calf)
			end
			local thigh = calf and calf >= 0 and ply:GetBoneParent(calf) or nil
			while thigh and thigh >= 0 and IsTwistBone(string.lower(ply:GetBoneName(thigh) or "")) do
				thigh = ply:GetBoneParent(thigh)
			end
			if calf and calf >= 0 and thigh and thigh >= 0 then
				return thigh, calf, i
			end
		end
	end
	return nil
end

local function IsHelperName(name)
	local lname = string.lower(name or "")
	for _, pattern in ipairs(HELPER_PATTERNS) do
		if string.find(lname, pattern) then return true end
	end
	return false
end

-- =====================================================================
-- the bone set of one player: BuildBoneSet and its steps
-- =====================================================================

-- the six leg bones, by name or else by walking up from a "foot" bone.
-- false when they are missing or do not form two chains
local function FindLegChains(ply, bones)
	bones.lThigh = LookupFirst(ply, BONE_NAMES.lThigh)
	bones.rThigh = LookupFirst(ply, BONE_NAMES.rThigh)
	bones.lCalf  = LookupFirst(ply, BONE_NAMES.lCalf)
	bones.rCalf  = LookupFirst(ply, BONE_NAMES.rCalf)
	bones.lFoot  = LookupFirst(ply, BONE_NAMES.lFoot)
	bones.rFoot  = LookupFirst(ply, BONE_NAMES.rFoot)

	if not (bones.lThigh and bones.lCalf and bones.lFoot) then
		bones.lThigh, bones.lCalf, bones.lFoot = DetectLegChainByHierarchy(ply, "l")
	end
	if not (bones.rThigh and bones.rCalf and bones.rFoot) then
		bones.rThigh, bones.rCalf, bones.rFoot = DetectLegChainByHierarchy(ply, "r")
	end

	if not (bones.lThigh and bones.lCalf and bones.lFoot and bones.rThigh and bones.rCalf and bones.rFoot) then
		return false
	end
	-- reject garbage chains (e.g. a name match on an unrelated bone)
	return IsAncestor(ply, bones.lThigh, bones.lCalf, 3) and IsAncestor(ply, bones.lCalf, bones.lFoot, 3)
		and IsAncestor(ply, bones.rThigh, bones.rCalf, 3) and IsAncestor(ply, bones.rCalf, bones.rFoot, 3)
end

-- toes, pelvis, the lean bone and the body root
local function FindBodyBones(ply, bones)
	bones.lToe = LookupFirst(ply, BONE_NAMES.lToe)
	bones.rToe = LookupFirst(ply, BONE_NAMES.rToe)
	bones.pelvis = LookupFirst(ply, BONE_NAMES.pelvis)
	bones.leanBone = LookupFirst(ply, BONE_NAMES.spine)

	-- body root = topmost ancestor of the legs. NOT blindly bone 0, bone 0 lies
	local root = bones.lThigh
	for _ = 1, 256 do
		local parent = ply:GetBoneParent(root)
		if not parent or parent < 0 then break end
		root = parent
	end
	bones.root = root

	-- lean bone must sit between the root and the head, never inside a leg chain
	if bones.leanBone and (bones.leanBone == bones.lThigh or bones.leanBone == bones.rThigh) then
		bones.leanBone = nil
	end
end

-- extra root bones that must follow the body drop: a root counts as
-- "visible" if it or any bone under it is skinned. without weight data we
-- can't tell hair from helpers, so they are left alone. when in doubt,
-- don't move it
local function FindAuxRoots(ply, root, mesh, count)
	local auxRoots = {}
	if not mesh.hasWeights then return auxRoots end
	local visibleRoot = {}
	for bone in pairs(mesh.weighted) do
		local cur, guard = bone, 0
		while cur and cur >= 0 and guard < 256 do
			local parent = ply:GetBoneParent(cur)
			if not parent or parent < 0 then
				visibleRoot[cur] = true
				break
			end
			cur = parent
			guard = guard + 1
		end
	end
	for i = 0, count - 1 do
		if i ~= root and ply:GetBoneParent(i) == -1 and visibleRoot[i] and not IsHelperName(ply:GetBoneName(i)) then
			auxRoots[#auxRoots + 1] = i
		end
	end
	return auxRoots
end

-- where each foot sits in the bind pose mesh, and what that is based on
local function FindFootCentres(bones, mesh)
	local centroids, counts = mesh.centroids or {}, mesh.counts or {}
	local footCentre, footCentreSource = {}, {}
	for side, ids in pairs({ left = { bones.lFoot, bones.lToe }, right = { bones.rFoot, bones.rToe } }) do
		local foot, toe = ids[1], ids[2]
		if centroids[foot] and (counts[foot] or 0) >= 3 then
			footCentre[side], footCentreSource[side] = centroids[foot], "foot_verts:" .. counts[foot]
		elseif toe and centroids[toe] and (counts[toe] or 0) >= 3 then
			footCentre[side], footCentreSource[side] = centroids[toe], "toe_verts:" .. counts[toe]
		elseif mesh.lowRegion and mesh.lowRegion[side] then
			-- nothing skinned to the foot: lowest part of the mesh on that side
			footCentre[side], footCentreSource[side] = mesh.lowRegion[side], "mesh_low_region"
		else
			footCentreSource[side] = "none"
		end
	end
	return footCentre, footCentreSource
end

-- the bone and all its ancestors, topmost last
local function Ancestry(ply, bone)
	local chain = {}
	local cur = bone
	for _ = 1, 256 do
		chain[#chain + 1] = cur
		local parent = ply:GetBoneParent(cur)
		if not parent or parent < 0 then break end
		cur = parent
	end
	return chain
end

-- the verdict for one skinned bone: could it be a foot follower? every bone
-- gets one, so the decision can be inspected in game (ik_foot_diag / dump)
local function JudgeCandidate(ply, f, bone, centre)
	local bones, mesh, footCentre, radius = f.bones, f.mesh, f.footCentre, f.radius
	local entry = { bone = bone, name = ply:GetBoneName(bone) or tostring(bone), verts = f.counts[bone] or 0 }
	local d = { left = footCentre.left and centre:Distance(footCentre.left) or math.huge,
		right = footCentre.right and centre:Distance(footCentre.right) or math.huge }
	local side = d.left <= d.right and "left" or "right"
	local other = side == "left" and "right" or "left"
	entry.side, entry.dist = side, d[side]

	-- what this bone already inherits: walk up to the first leg chain bone
	local anchor, anchorSide, underLean = nil, nil, false
	local chain = Ancestry(ply, bone)
	for i = 2, #chain do
		local b = chain[i]
		if b == bones.leanBone then underLean = true end
		if f.chainOf[b] and not anchor then anchor, anchorSide = f.chainOf[b][2], f.chainOf[b][1] end
	end

	if bone >= f.count then
		entry.verdict = "out_of_range"
	elseif f.chainOf[bone] or bone == bones.root then
		entry.verdict = "chain_bone"
	elseif anchor == "foot" then
		entry.verdict = "inherits_foot"
	elseif underLean or bone == bones.leanBone then
		entry.verdict = "under_lean_bone"
	elseif IsHelperName(entry.name) then
		entry.verdict = "helper_name"
	elseif d[side] >= radius then
		entry.verdict = "too_far"
	elseif d[other] < math.huge and d[side] > 0.6 * d[other] then
		-- about as close to both feet: skirt hem, coat tail, hair. whatever it
		-- is, it's not a shoe
		entry.verdict = "ambiguous_side"
	elseif anchor and anchorSide ~= side then
		entry.verdict = "other_leg"
	elseif anchor and d[side] >= 0.6 * radius then
		-- inside a leg chain only bones right at the foot (ankle bits)
		entry.verdict = "chain_child_far"
	elseif (mesh.maxZ[bone] or centre.z) > footCentre[side].z + 1.5 * radius then
		entry.verdict = "too_tall"
	else
		entry.verdict = "candidate"
		entry.anchor = anchor
		entry.top = chain[#chain]
	end
	return entry
end

-- what a follower inherits without help, from where its parent hangs
local function FollowerKind(entry, parent, root, auxSet)
	if not parent or parent < 0 then return "model" end      -- root level: lives in model space
	if entry.anchor then return entry.anchor end            -- "thigh" / "calf": moves with that leg bone
	if entry.top == root or auxSet[entry.top] then return "body" end -- moves down with the body drop
	return "static"                                         -- never moved by the ik
end

-- foot followers: geometry skinned around a foot (shoes, socks, heels,
-- anklets) to bones that do NOT inherit the foot's motion. some models hang
-- those bones off the pelvis or the calf; the animation keeps them on the
-- foot, but when the ik moves the foot they are left behind (shoes hovering
-- under the stairs on their own, very spooky). they get the same transform
-- the foot gets.
-- a model-level follower that was taken for an extra root leaves auxRoots
local function FindFollowers(ply, bones, mesh, auxRoots, count)
	local followers, analysis = {}, {}
	local footCentre, footCentreSource = bones.footCentre, bones.footCentreSource
	if not (mesh.hasWeights and (footCentre.left or footCentre.right)) then return followers, analysis end

	local radius = mesh.footLength and mesh.footLength > 0 and math.Clamp(mesh.footLength * 0.8, 4, 14) or 7
	bones.followerRadius = radius
	local auxSet = {}
	for _, b in ipairs(auxRoots) do auxSet[b] = true end
	local f = {
		bones = bones, mesh = mesh, footCentre = footCentre, radius = radius, count = count,
		counts = mesh.counts or {},
		chainOf = {
			[bones.lThigh] = { "left", "thigh" }, [bones.lCalf] = { "left", "calf" }, [bones.lFoot] = { "left", "foot" },
			[bones.rThigh] = { "right", "thigh" }, [bones.rCalf] = { "right", "calf" }, [bones.rFoot] = { "right", "foot" },
		},
	}

	local candidates = {}
	for bone, centre in pairs(mesh.centroids or {}) do
		local entry = JudgeCandidate(ply, f, bone, centre)
		analysis[#analysis + 1] = entry
		if entry.verdict == "candidate" then candidates[bone] = entry end
	end

	for bone, entry in pairs(candidates) do
		-- only the topmost bone of a follower chain, its children come along
		local nested = false
		local cur = ply:GetBoneParent(bone)
		while cur and cur >= 0 do
			if candidates[cur] then nested = true break end
			cur = ply:GetBoneParent(cur)
		end
		if nested then
			entry.verdict = "nested_follower"
		else
			local parent = ply:GetBoneParent(bone)
			local kind = FollowerKind(entry, parent, bones.root, auxSet)
			entry.verdict = "follower"
			entry.kind = kind
			followers[#followers + 1] = {
				bone = bone,
				name = entry.name,
				side = entry.side,
				parent = (parent and parent >= 0) and parent or -1,
				parentName = (parent and parent >= 0) and ply:GetBoneName(parent) or "<model>",
				kind = kind,
				reason = string.format("%.1fu from %s foot centre (%s), %d verts", entry.dist, entry.side, footCentreSource[entry.side], entry.verts),
			}
			if kind == "model" and auxSet[bone] then
				auxSet[bone] = nil
				for i = #auxRoots, 1, -1 do
					if auxRoots[i] == bone then table.remove(auxRoots, i) end
				end
			end
		end
	end
	table.sort(analysis, function(a, b) return (a.dist or math.huge) < (b.dist or math.huge) end)
	return followers, analysis
end

local NAMED_KEYS = { "root", "pelvis", "leanBone", "lThigh", "lCalf", "lFoot", "lToe", "rThigh", "rCalf", "rFoot", "rToe" }

local function BuildBoneSet(ply, model, body)
	-- boneCount first: GetIKBones keeps a set while model and bone count match,
	-- also the (invalid) set of a model without usable legs, which would
	-- otherwise be searched for by name every frame
	local bones = { model = model, body = body or 0, valid = false, boneCount = ply:GetBoneCount() or 0 }
	if not FindLegChains(ply, bones) then return bones end
	FindBodyBones(ply, bones)

	local footBones = { [bones.lFoot] = true, [bones.rFoot] = true }
	if bones.lToe then footBones[bones.lToe] = true end
	if bones.rToe then footBones[bones.rToe] = true end
	bones.profile = RT.Profile.Obtain(model, bones.body, bones.boneCount, footBones,
		{ left = ply:GetBoneName(bones.lFoot), right = ply:GetBoneName(bones.rFoot) })
	local mesh = bones.profile.mesh

	local count = ply:GetBoneCount() or 0
	local auxRoots = FindAuxRoots(ply, bones.root, mesh, count)
	bones.footCentre, bones.footCentreSource = FindFootCentres(bones, mesh)
	bones.followers, bones.followerAnalysis = FindFollowers(ply, bones, mesh, auxRoots, count)
	bones.auxRoots = auxRoots

	bones.names = {}
	for _, key in ipairs(NAMED_KEYS) do
		if bones[key] then bones.names[key] = ply:GetBoneName(bones[key]) end
	end
	bones.boneCount = count
	bones.valid = true
	return bones
end

-- the first time a model is seen its whole mesh is read (util.GetModelMeshes
-- builds every vertex with its weights) and a hidden copy is spawned for the
-- bind pose. on a detailed playermodel that can be a visible hitch, and a
-- full server joining brings many new models at once. so for OTHER players
-- at most one new model is analysed per ANALYSIS_GAP; the rest keep their
-- plain animation a moment longer. your own character never waits. a model
-- already on disk (ik_profile.lua) costs a small json read and does not count.
-- how long a first look really takes is in the dump and in
-- ik_foot_profile_model
local ANALYSIS_GAP = 0.3
local nextAnalysis = 0
local PENDING = { valid = false, pending = true }
RT.PENDING_BONES = PENDING

function RT.GetIKBones(ply)
	local pd = Data(ply)
	local model = ply:GetModel()
	local body = RT.Profile.BodyValue(ply)
	local bones = pd.bones
	-- an outfit change (bodygroups) counts like a model change: other shoes
	-- may hang on other bones
	if bones and bones.model == model and bones.body == body and bones.boneCount == (ply:GetBoneCount() or 0) then return bones end

	local fresh = not RT.Profile.Preload(model, body, ply:GetBoneCount() or 0)
	if fresh and ply ~= LocalPlayer() and RealTime() < nextAnalysis then
		-- its turn comes later. the old set's offsets still have to go now
		if bones and RT.Apply and RT.Apply.StripIKFromBones then RT.Apply.StripIKFromBones(ply, bones) end
		if bones then
			pd.bones = nil
			pd.blend = nil
			if RT.State then RT.State.Reset(ply) end
		end
		return PENDING
	end

	-- model changed: undo whatever we did to the OLD bone indices before forgetting them,
	-- manipulations are stored per index and would otherwise corrupt the new model
	if bones and RT.Apply and RT.Apply.StripIKFromBones then
		RT.Apply.StripIKFromBones(ply, bones)
	end
	if bones then
		pd.blend = nil
		if RT.State then RT.State.Reset(ply) end
	end

	bones = BuildBoneSet(ply, model, body)
	pd.bones = bones
	if fresh and RT.Profile.Preload(model, body, bones.boneCount) then nextAnalysis = RealTime() + ANALYSIS_GAP end
	return bones
end

function RT.CanManipulateBones(ply)
	if ply:InVehicle() then return false end
	if ply:GetMoveType() == MOVETYPE_NOCLIP or ply:GetMoveType() == MOVETYPE_LADDER then return false end
	if isfunction(ply.IsDive) and ply:IsDive() then return false end
	if isfunction(ply.IsProne) and ply:IsProne() then return false end
	return true
end

-- describes the current model. used by auto-detect and the "suggest" button
function IKFoot.MeasureModel(ply)
	if not IsValid(ply) then return nil, "Invalid player" end
	local model = ply:GetModel()
	if not model or model == "" then return nil, "No model" end

	local bones = RT.GetIKBones(ply)
	if not bones.valid then return nil, "Model has no usable leg bones" end

	ply:SetupBones()
	local function Pos(bone)
		local m = bone and ply:GetBoneMatrix(bone)
		return m and m:GetTranslation()
	end
	local lThigh, lCalf, lFoot = Pos(bones.lThigh), Pos(bones.lCalf), Pos(bones.lFoot)
	local rThigh, rCalf, rFoot = Pos(bones.rThigh), Pos(bones.rCalf), Pos(bones.rFoot)
	if not (lThigh and lCalf and lFoot and rThigh and rCalf and rFoot) then
		return nil, "Could not read bone positions"
	end

	local upper = (lThigh:Distance(lCalf) + rThigh:Distance(rCalf)) * 0.5
	local lower = (lCalf:Distance(lFoot) + rCalf:Distance(rFoot)) * 0.5
	local legLength = upper + lower
	local modelScale = math.max(ply:GetModelScale() or 1, 0.01)
	local mesh = bones.profile.mesh
	local soleCorrection = RT.GetSoleCorrection(bones.profile, modelScale)

	-- every model-specific value is derived at runtime, so the suggestion is
	-- simply "auto" for those cvars
	local suggested = {
		leg_length = 0,
		sole_offset = 0,
	}

	local info = {
		model = model,
		legLength = legLength,
		upperLegLength = upper,
		lowerLegLength = lower,
		scale = math.Clamp(legLength / RT.REFERENCE_LEG_LENGTH, 0.4, 2.5),
		soleOffset = soleCorrection,
		meshBottomZ = mesh.footSoleZ or mesh.lowestZ or 0,
		meshFootLength = mesh.footLength or 0,
		meshFootWidth = mesh.footWidth or 0,
		meshFootVertCount = mesh.footVerts or 0,
		auxRootCount = #bones.auxRoots,
		followerCount = #bones.followers,
		boneCount = bones.boneCount,
		rootBone = ply:GetBoneName(bones.root) or tostring(bones.root),
	}
	bones.profile.info = info
	return suggested, nil, info
end

-- auto applies settings on model change: every playermodel is a special
-- snowflake and the previous one's numbers are wrong for it
function IKFoot.AutoApplyModelSettings(ply)
	if not IsValid(ply) or ply ~= LocalPlayer() then return end

	local suggested, _, info = IKFoot.MeasureModel(ply)
	if not suggested then return end

	local byKey = IKFoot.Config.byKey
	for key, value in pairs(suggested) do
		local entry = byKey[key]
		local cvar = entry and RT.CVars[key]
		if cvar and cvar:GetFloat() ~= value then
			RunConsoleCommand(entry.cvar, tostring(value))
		end
	end

	if RT.State then RT.State.SoftRecover(ply) end

	local modelShort = string.GetFileFromFilename(info.model or "unknown") or "model"
	chat.AddText(
		Color(100, 255, 100), "[IK Foot] ",
		Color(255, 255, 255), "Auto-configured for ",
		Color(100, 200, 255), modelShort,
		Color(255, 255, 255), string.format(" (leg=%.0f, sole=%+.2f, scale=%.2f, extra roots=%d, foot followers=%d)", info.legLength, info.soleOffset, info.scale, info.auxRootCount, info.followerCount)
	)
end

-- by hand: also a second chance for a player the ik gave up on
local function ForgetGiveUp(ply)
	local pd = Data(ply)
	pd.gaveUpModel = nil
	pd.hardResets = nil
	pd.failCount = nil
end

function IKFoot.HardReset(ply)
	if not IsValid(ply) then return end
	IKFoot.InvalidateModelCache(ply:GetModel())
	ForgetGiveUp(ply)
	RT.Apply.HardResetPlayer(ply)
end

function IKFoot.HardResetAll()
	IKFoot.InvalidateModelCache()
	for _, ply in ipairs(player.GetAll()) do
		if IsValid(ply) then
			ForgetGiveUp(ply)
			RT.Apply.HardResetPlayer(ply)
		end
	end
end

concommand.Add("ik_foot_hard_reset", function()
	local ply = LocalPlayer()
	if IsValid(ply) then
		IKFoot.HardReset(ply)
		chat.AddText(Color(100, 255, 100), "[IK Foot] ", Color(255, 255, 255), "Hard reset complete - all IK state cleared")
	end
end)
