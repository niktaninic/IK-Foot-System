if SERVER then return end

if not IKFoot or not IKFoot.Config then return end

IKFoot.Runtime = IKFoot.Runtime or {}
local RT = IKFoot.Runtime

RT.REFERENCE_LEG_LENGTH = 45

RT.Colors = {
	white = Color(255, 255, 255),
	green = Color(0, 255, 0),
}

RT.CVars = RT.CVars or {}

for _, entry in ipairs(IKFoot.Config.entries) do
	local default = entry.default
	if entry.type == "bool" then default = default and 1 or 0 end
	-- not userinfo: the values reach the server through IKFoot_ConfigUpdate,
	-- as userinfo every change was sent a second time. min/max make the engine
	-- clamp what is typed into the console
	RT.CVars[entry.key] = CreateClientConVar(entry.cvar, tostring(default), true, false, entry.desc, entry.min, entry.max)
end

-- client-only preferences: how this client treats OTHER players. not part of
-- the synced config, they say nothing about your own character
RT.ClientCVars = RT.ClientCVars or {}
RT.ClientCVars.others = CreateClientConVar("ik_foot_others", "1", true, false,
	"Run the foot IK on other players too (0 = only your own character)", 0, 1)
RT.ClientCVars.max_distance = CreateClientConVar("ik_foot_max_distance", "3000", true, false,
	"Other players further away than this keep their plain animation", 300, 10000)
RT.ClientCVars.lod_distance = CreateClientConVar("ik_foot_lod_distance", "1000", true, false,
	"Other players further away than this get the IK every 2nd frame, every 3rd at twice the distance... (0 = always every frame)", 0, 5000)

-- one-time migration. older versions stored model-specific values in cvars
-- (leg length, double-scaled drops etc) that mean something else now
do
	local versionCvar = CreateClientConVar("ik_foot_config_version", "0", true, false, "Internal: IK Foot config layout version")
	if versionCvar:GetInt() < IKFoot.CONFIG_VERSION then
		local resetKeys = { "leg_length", "trace_start_offset", "max_body_drop", "foot_rotation_scale",
			"extra_body_drop", "extra_body_drop_uneven", "sole_offset", "stair_step_min_height", "stair_step_max_height" }
		for _, key in ipairs(resetKeys) do
			local entry = IKFoot.Config.byKey[key]
			if entry then
				local value = entry.default
				if entry.type == "bool" then value = value and 1 or 0 end
				RunConsoleCommand(entry.cvar, tostring(value))
			end
		end
		RunConsoleCommand("ik_foot_config_version", tostring(IKFoot.CONFIG_VERSION))
	end
end

function RT.GetIKParam(ply, key)
	local entry = IKFoot.Config.byKey[key]
	if ply == LocalPlayer() then
		local cvar = RT.CVars[key]
		if not cvar then return entry and tonumber(entry.default) or 0 end
		return entry and IKFoot.Config.ClampNumber(entry, cvar:GetFloat()) or cvar:GetFloat()
	end
	local default = entry and entry.default or 0
	if isbool(default) then default = default and 1 or 0 end
	local value = ply:GetNWFloat(IKFoot.Config.NWName(key), default)
	-- another player's settings come from the server: never trust the range
	return entry and IKFoot.Config.ClampNumber(entry, value) or value
end

function RT.GetIKParamBool(ply, key)
	local entry = IKFoot.Config.byKey[key]
	if ply == LocalPlayer() then
		local cvar = RT.CVars[key]
		if not cvar then return entry and entry.default and true or false end
		return cvar:GetBool()
	end
	-- default to the config default until the server has networked a value
	return ply:GetNWBool(IKFoot.Config.NWName(key), entry and entry.default and true or false)
end

-- all params for one player. reading ~40 cvars / networked floats (each a
-- call into the engine, plus range checks) every frame for every player is
-- wasted work: settings change rarely, a quarter second delay is invisible
local PARAM_REFRESH = 0.25
function RT.GetParams(ply)
	local now = RealTime()
	local cache = ply.IKParamCache
	if cache and cache._time and now >= cache._time and now - cache._time < PARAM_REFRESH then return cache end
	cache = cache or {}
	for _, entry in ipairs(IKFoot.Config.entries) do
		if entry.type == "bool" then
			cache[entry.key] = RT.GetIKParamBool(ply, entry.key)
		else
			cache[entry.key] = RT.GetIKParam(ply, entry.key)
		end
	end
	cache._time = now
	ply.IKParamCache = cache
	return cache
end

-- =====================================================================
-- bone manipulation layer
-- =====================================================================
-- the ik only ever adds/removes its OWN contribution (a delta) on top of
-- whatever else is on a bone, so other addons keep working.
--
-- pac3: while a player wears pac parts, pac.ManipulateBone* does not touch
-- the entity, it only stores the value in ply.pac_boneanim. pac copies that
-- to the entity in PreDrawOpaqueRenderables (pac.ResetBones) and then adds
-- its bone parts on top. going through pac's api meant our "remove ik, read
-- the animated pose" step removed nothing until the next frame, so the ik was
-- computed on top of its own previous result (jittering feet, legs folding,
-- rest height drifting under the floor). so now the delta is applied to the
-- entity directly (effective right away) AND mirrored into pac_boneanim so
-- pac's next reset rebuilds the same state.

local function UsePAC()
	return istable(pac) and isfunction(pac.IsEnabled) and pac.IsEnabled()
end

local function PacStore(ply)
	if not UsePAC() then return nil end
	local store = ply.pac_boneanim
	if not store then
		store = { positions = {}, angles = {} }
		ply.pac_boneanim = store
	end
	store.positions = store.positions or {}
	store.angles = store.angles or {}
	return store
end

local POS_EPS = 0.05
local ANG_EPS = 0.1

local function VecNear(a, b, eps)
	return math.abs(a.x - b.x) <= eps
		and math.abs(a.y - b.y) <= eps
		and math.abs(a.z - b.z) <= eps
end

local function AngNear(a, b, eps)
	return math.abs(math.AngleDifference(a.p, b.p)) <= eps
		and math.abs(math.AngleDifference(a.y, b.y)) <= eps
		and math.abs(math.AngleDifference(a.r, b.r)) <= eps
end

RT.VecNear = VecNear
RT.AngNear = AngNear

function RT.GetIKBlendState(ply)
	ply.IKBlendState = ply.IKBlendState or { pos = {}, ang = {} }
	return ply.IKBlendState
end

-- is our last applied delta still part of the bone? if somebody overwrote
-- the bone in the meantime it is not, and we must not subtract it again
local function StillIncluded(entry, entValue, storeValue, near, eps)
	if not entry then return false end
	if entry.store and storeValue then
		return near(storeValue, entry.store, eps)
	end
	return entry.ent ~= nil and near(entValue, entry.ent, eps)
end

-- copy into an existing vector / angle when there is one. the bookkeeping
-- entry per bone used to be a fresh table plus 2-4 fresh vectors on every
-- call, ~20 calls per player per frame: pure food for the garbage collector
local function SetVec(dst, src)
	if not dst then return Vector(src.x, src.y, src.z) end
	dst.x, dst.y, dst.z = src.x, src.y, src.z
	return dst
end
local function SetAng(dst, src)
	if not dst then return Angle(src.p, src.y, src.r) end
	dst.p, dst.y, dst.r = src.p, src.y, src.r
	return dst
end

-- makes our contribution on `bone` equal to `offset`
function RT.ApplyBlendedBonePosition(ply, bone, offset)
	if bone == nil or bone < 0 then return end
	local state = RT.GetIKBlendState(ply)
	local entry = state.pos[bone]
	local store = PacStore(ply)
	local current = ply:GetManipulateBonePosition(bone) or Vector()
	local storeValue = store and store.positions[bone]

	local included = StillIncluded(entry, current, storeValue, VecNear, POS_EPS)
	if entry and not included and RT.Diag and entry.applied:LengthSqr() > 1e-6 then RT.Diag.ForeignWrite(ply, bone, "pos") end
	local applied = included and entry.applied or vector_origin
	local delta = offset - applied

	local newEnt = current + delta
	ply:ManipulateBonePosition(bone, newEnt)
	local newStore
	if store then
		newStore = (storeValue or vector_origin) + delta
		store.positions[bone] = newStore
	end

	if not entry then
		entry = {}
		state.pos[bone] = entry
	end
	entry.applied = SetVec(entry.applied, offset)
	entry.ent = SetVec(entry.ent, newEnt)
	entry.store = newStore and SetVec(entry.store, newStore) or nil
end

-- rotations are composed, not added per euler component: with another
-- manipulation on the same bone, euler(a) + euler(b) is not the rotation a*b
-- the solver assumed (it computes our offset on top of the pose it read)
local function ComposeAng(a, b)
	local _, r = LocalToWorld(vector_origin, b, vector_origin, a)
	return r
end
local function RemoveAng(c, b)
	-- c * b^-1
	local _, binv = WorldToLocal(vector_origin, angle_zero, vector_origin, b)
	local _, r = LocalToWorld(vector_origin, binv, vector_origin, c)
	return r
end
local function IsZeroAng(a)
	return math.abs(a.p) + math.abs(a.y) + math.abs(a.r) < 1e-6
end

function RT.ApplyBlendedBoneAngles(ply, bone, offset)
	if bone == nil or bone < 0 then return end
	local state = RT.GetIKBlendState(ply)
	local entry = state.ang[bone]
	local store = PacStore(ply)
	local current = ply:GetManipulateBoneAngles(bone) or Angle()
	local storeValue = store and store.angles[bone]

	local included = StillIncluded(entry, current, storeValue, AngNear, ANG_EPS)
	if entry and not included and RT.Diag and not IsZeroAng(entry.applied) then RT.Diag.ForeignWrite(ply, bone, "ang") end
	local applied = included and entry.applied or angle_zero

	if not store then
		-- plain entity: remove our previous rotation, compose the new one
		local base = IsZeroAng(applied) and current or RemoveAng(current, applied)
		local newEnt = IsZeroAng(offset) and base or ComposeAng(base, offset)
		ply:ManipulateBoneAngles(bone, newEnt)
		if not entry then
			entry = {}
			state.ang[bone] = entry
		end
		entry.applied = SetAng(entry.applied, offset)
		entry.ent = SetAng(entry.ent, newEnt)
		entry.store, entry.storeBase = nil, nil
		return
	end

	-- pac: the entity is pac's stored value PLUS its bone parts, added per
	-- euler component by pac itself. recover the parts' share, rebuild the
	-- clean value from pac's own base, compose our rotation on top, and store
	-- exactly what makes pac's next reset reproduce the drawn result
	local sv = storeValue or angle_zero
	local base = (included and entry.storeBase) or sv
	local part = Angle(current.p - sv.p, current.y - sv.y, current.r - sv.r)
	local clean = Angle(base.p + part.p, base.y + part.y, base.r + part.r)
	local newEnt = IsZeroAng(offset) and clean or ComposeAng(clean, offset)
	local newStore = Angle(newEnt.p - part.p, newEnt.y - part.y, newEnt.r - part.r)
	ply:ManipulateBoneAngles(bone, newEnt)
	store.angles[bone] = newStore
	if not entry then
		entry = {}
		state.ang[bone] = entry
	end
	entry.applied = SetAng(entry.applied, offset)
	entry.ent = SetAng(entry.ent, newEnt)
	-- newStore now belongs to pac, we keep a copy of our own
	entry.store = SetAng(entry.store, newStore)
	entry.storeBase = SetAng(entry.storeBase, base)
end

-- nuclear: zero the bone everywhere, ignoring the blend bookkeeping
function RT.ZeroBone(ply, bone)
	if bone == nil or bone < 0 then return end
	ply:ManipulateBonePosition(bone, Vector())
	ply:ManipulateBoneAngles(bone, Angle())
	local store = ply.pac_boneanim
	if istable(store) then
		if store.positions then store.positions[bone] = nil end
		if store.angles then store.angles[bone] = nil end
	end
end

-- =====================================================================
-- bone detection
-- =====================================================================
-- the old version assumed bone 0 is the body root and moved EVERY bone with
-- parent == -1 together with it. on models with extra bones (hair roots,
-- helper/ik/attachment bones, bones merged in from $includemodel) that meant
-- moving things that should never be touched. now:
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

-- =====================================================================
-- model profile (mesh analysis). cached per model path for everybody
-- =====================================================================

IKFoot.ModelAnalysisCache = IKFoot.ModelAnalysisCache or {}

local function IsHelperName(name)
	local lname = string.lower(name or "")
	for _, pattern in ipairs(HELPER_PATTERNS) do
		if string.find(lname, pattern) then return true end
	end
	return false
end

-- wall clock in ms for the timings below (SysTime outside the game: tests)
local function NowMs()
	return ((SysTime or os.clock)()) * 1000
end

-- scans the mesh once: which bones actually deform vertices, and where the
-- soles of the feet are in bind pose. result.timing says where the time went:
-- read = the engine building every vertex as a lua table, scan = our loop
-- over them. nobody had measured which of the two hurts; now every first
-- look at a model records it (see ik_foot_profile_model)
local function AnalyzeMesh(model, footBones, lod, body)
	local result = {
		weighted = {}, hasWeights = false, footSoleZ = nil, lowestZ = nil,
		footLength = 0, footWidth = 0, footVerts = 0,
		centroids = {}, counts = {}, minZ = {}, maxZ = {}, lowRegion = {},
		timing = { read = 0, scan = 0, verts = 0, lod = lod or 0, body = body or 0 },
	}
	local sums, counts, minZ, maxZ = {}, result.counts, result.minZ, result.maxZ
	local t0 = NowMs()
	local meshes = util.GetModelMeshes(model, lod or 0, body or 0)
	local t1 = NowMs()
	result.timing.read = t1 - t0
	if not meshes then return result end
	local vertCount = 0

	local lowestZ = math.huge
	local footMinZ = math.huge
	local footMinX, footMaxX, footMinY, footMaxY = math.huge, -math.huge, math.huge, -math.huge
	local footVerts = 0
	-- candidates for the lowest few units of the mesh. it used to keep a copy
	-- of EVERY vertex position for a second pass (tens of thousands on a
	-- detailed playermodel); only the ones that can still end up within
	-- LOW_BAND of the bottom are kept, the rest is pruned as the bottom drops
	local LOW_BAND = 4
	local low, lowCount = {}, 0

	for _, group in ipairs(meshes) do
		for _, v in ipairs(group.verticies or group.triangles or {}) do
			local pos = v.pos
			if pos then
				vertCount = vertCount + 1
				if pos.z < lowestZ then
					lowestZ = pos.z
					if lowCount > 256 then
						-- the bottom moved: drop what is no longer near it
						local kept = {}
						for _, q in ipairs(low) do
							if q.z <= lowestZ + LOW_BAND then kept[#kept + 1] = q end
						end
						low, lowCount = kept, #kept
					end
				end
				if pos.z <= lowestZ + LOW_BAND then
					lowCount = lowCount + 1
					low[lowCount] = pos
				end
				local onFoot = false
				for _, w in ipairs(v.weights or {}) do
					local bone = w.bone
					local weight = w.weight or 0
					if bone and weight > 0.01 then
						result.weighted[bone] = true
						result.hasWeights = true
						if weight >= 0.3 then
							if footBones[bone] then onFoot = true end
							local sum = sums[bone]
							if sum then sum:Add(pos) else sums[bone] = Vector(pos) end
							counts[bone] = (counts[bone] or 0) + 1
							if not minZ[bone] or pos.z < minZ[bone] then minZ[bone] = pos.z end
							if not maxZ[bone] or pos.z > maxZ[bone] then maxZ[bone] = pos.z end
						end
					end
				end
				if onFoot then
					footVerts = footVerts + 1
					if pos.z < footMinZ then footMinZ = pos.z end
					if pos.x < footMinX then footMinX = pos.x end
					if pos.x > footMaxX then footMaxX = pos.x end
					if pos.y < footMinY then footMinY = pos.y end
					if pos.y > footMaxY then footMaxY = pos.y end
				end
			end
		end
	end

	-- bind pose centre of the geometry each bone mainly drives
	for bone, sum in pairs(sums) do
		result.centroids[bone] = sum / counts[bone]
	end

	if lowestZ < math.huge then
		result.lowestZ = lowestZ
		-- the lowest few units of the mesh, split left (+Y) / right (-Y): a
		-- foot position estimate that needs no weights on the foot bone at all
		local sideSum, sideCount = { left = Vector(), right = Vector() }, { left = 0, right = 0 }
		for _, pos in ipairs(low) do
			if pos.z <= lowestZ + LOW_BAND then
				local side = pos.y >= 0 and "left" or "right"
				sideSum[side]:Add(pos)
				sideCount[side] = sideCount[side] + 1
			end
		end
		for side, n in pairs(sideCount) do
			if n >= 4 then result.lowRegion[side] = sideSum[side] / n end
		end
	end
	if footVerts >= 8 then
		result.footSoleZ = footMinZ
		result.footVerts = footVerts
		-- playermodels face +X in model space. Y spans both feet
		result.footLength = footMaxX - footMinX
		result.footWidth = footMaxY - footMinY
	end
	result.timing.scan = NowMs() - t1
	result.timing.verts = vertCount
	return result
end

-- bind (reference) pose ankle height above the model origin, per side. the
-- planted foot in an animation sits about this high, so it is the expected
-- value for the learned REST H. read once per model from a hidden
-- clientside model; nil when the engine gives us nothing sane
local function ReadBindAnkles(model, footNames)
	if not isfunction(ClientsideModel) then return nil end
	local mdl
	local ok, res = pcall(function()
		mdl = ClientsideModel(model, RENDERGROUP_OTHER)
		if not IsValid(mdl) then return nil end
		mdl:SetNoDraw(true)
		for _, seqName in ipairs({ "reference", "ragdoll" }) do
			local seq = mdl:LookupSequence(seqName)
			if seq and seq >= 0 then
				mdl:ResetSequence(seq)
				break
			end
		end
		mdl:SetCycle(0)
		mdl:SetupBones()
		local out = {}
		for side, name in pairs(footNames) do
			local bone = mdl:LookupBone(name)
			local m = bone and mdl:GetBoneMatrix(bone)
			if m then out[side] = m:GetTranslation().z - mdl:GetPos().z end
		end
		return out
	end)
	-- outside the pcall: an error half way must not leak the model
	if IsValid(mdl) then mdl:Remove() end
	if not ok or not res or not res.left or not res.right then return nil end
	return res
end

-- =====================================================================
-- bodygroups
-- =====================================================================
-- the mesh read above used to ask for the model with every bodygroup on its
-- first option. shoes, boots or long coats that live in a bodygroup (common
-- on playermodels with outfit choices) were simply not in the analysis: their
-- bones were never found as foot followers and the shoes stayed behind when
-- the ik moved the feet. now the player's own bodygroups are analysed.
--
-- gmod has no getter for an entity's combined "body" value and the wiki does
-- not say how util.GetModelMeshes' bodygroupMask is built, so this is the
-- source engine's own encoding (studio.cpp, m_nBody): every bodygroup adds
-- value * base, where base is the product of the option counts of the groups
-- before it. NOT confirmed in game yet: ik_foot_profile_model prints the
-- vertex counts for mask 0 and for your bodygroups, switch an outfit and see
-- whether they change. if the engine returns a mesh without any bone weights
-- for a mask, the analysis falls back to mask 0, i.e. to the old behaviour
local function BodyValue(ply)
	if not (isfunction(ply.GetNumBodyGroups) and isfunction(ply.GetBodygroup) and isfunction(ply.GetBodygroupCount)) then
		return 0
	end
	local body, base = 0, 1
	for i = 0, (ply:GetNumBodyGroups() or 0) - 1 do
		local count = ply:GetBodygroupCount(i) or 1
		if count > 1 then
			body = body + math.Clamp(ply:GetBodygroup(i) or 0, 0, count - 1) * base
			base = base * count
		end
	end
	return body
end
RT.BodyValue = BodyValue

-- the analysis cache key: the model, plus its bodygroups when not default
local function ProfileKey(model, body)
	if not body or body == 0 then return model end
	return model .. "#" .. body
end
RT.ProfileKey = ProfileKey

-- =====================================================================
-- model profile cache on disk (data/ik_foot/models/*.json)
-- =====================================================================
-- the mesh read above is paid once per model per SESSION otherwise: every
-- map change and every rejoin a full server's worth of playermodels is
-- chewed through again. the result is small (a few numbers per bone), so it
-- is kept on disk, keyed by the model path, the .mdl file's size (a workshop
-- update changes it) and the model's bone count. bump ANALYSIS_VERSION
-- whenever AnalyzeMesh / ReadBindAnkles start to compute something else.
-- everything is stored as plain numbers and arrays: no trust in how vectors
-- or numeric keys survive the json round trip

-- 2: one file per model AND bodygroup combination
local ANALYSIS_VERSION = 2
local CACHE_DIR = "ik_foot/models"
-- a first look slower than this is printed (debug on: every first look)
local SLOW_ANALYSIS_MS = 50

local function DiskCacheAvailable()
	return istable(file) and isfunction(file.Exists) and isfunction(file.Read) and isfunction(file.Write)
		and isfunction(file.Size) and istable(util) and isfunction(util.TableToJSON) and isfunction(util.JSONToTable)
end

local function CacheName(model)
	return (string.gsub(string.lower(model), "[^%w]", "_"))
end

local function CachePath(model, body)
	local name = CacheName(model)
	if body and body ~= 0 then name = name .. "_b" .. body end
	return CACHE_DIR .. "/" .. name .. ".json"
end

-- without a size we could not tell a changed model from the old one: no cache
local function ModelStamp(model)
	local size = file.Size(model, "GAME")
	return isnumber(size) and size > 0 and size or nil
end

local function Num(v) return isnumber(v) and v == v and v > -math.huge and v < math.huge end

local function EncodeProfile(model, body, stamp, boneCount, profile)
	local mesh = profile.mesh
	local weighted, boneRows = {}, {}
	for bone in pairs(mesh.weighted) do weighted[#weighted + 1] = bone end
	table.sort(weighted)
	for bone, c in pairs(mesh.centroids) do
		boneRows[#boneRows + 1] = { bone, c.x, c.y, c.z, mesh.counts[bone] or 0, mesh.minZ[bone] or c.z, mesh.maxZ[bone] or c.z }
	end
	table.sort(boneRows, function(a, b) return a[1] < b[1] end)
	local low = {}
	for side, v in pairs(mesh.lowRegion or {}) do low[side] = { v.x, v.y, v.z } end
	return {
		version = ANALYSIS_VERSION, model = model, body = body, stamp = stamp, bone_count = boneCount,
		mesh = {
			has_weights = mesh.hasWeights, foot_sole_z = mesh.footSoleZ, lowest_z = mesh.lowestZ,
			foot_length = mesh.footLength, foot_width = mesh.footWidth, foot_verts = mesh.footVerts,
			weighted = weighted, bones = boneRows, low = low,
		},
		bind = profile.bindAnkle and { left = profile.bindAnkle.left, right = profile.bindAnkle.right } or nil,
		timing = profile.timing,
	}
end

-- nil on anything unexpected: then the model is simply analysed again
local function DecodeProfile(data, model, body, stamp, boneCount)
	if not istable(data) or data.version ~= ANALYSIS_VERSION or data.model ~= model or data.body ~= body
		or data.stamp ~= stamp or data.bone_count ~= boneCount or not istable(data.mesh) then
		return nil
	end
	local m = data.mesh
	local mesh = {
		weighted = {}, hasWeights = m.has_weights == true,
		footSoleZ = Num(m.foot_sole_z) and m.foot_sole_z or nil,
		lowestZ = Num(m.lowest_z) and m.lowest_z or nil,
		footLength = Num(m.foot_length) and m.foot_length or 0,
		footWidth = Num(m.foot_width) and m.foot_width or 0,
		footVerts = Num(m.foot_verts) and m.foot_verts or 0,
		centroids = {}, counts = {}, minZ = {}, maxZ = {}, lowRegion = {},
	}
	for _, bone in ipairs(istable(m.weighted) and m.weighted or {}) do
		if not Num(bone) or bone < 0 or bone >= boneCount then return nil end
		mesh.weighted[bone] = true
	end
	for _, row in ipairs(istable(m.bones) and m.bones or {}) do
		if not istable(row) then return nil end
		for i = 1, 7 do if not Num(row[i]) then return nil end end
		local bone = row[1]
		if bone < 0 or bone >= boneCount then return nil end
		mesh.centroids[bone] = Vector(row[2], row[3], row[4])
		mesh.counts[bone], mesh.minZ[bone], mesh.maxZ[bone] = row[5], row[6], row[7]
	end
	for _, side in ipairs({ "left", "right" }) do
		local v = istable(m.low) and m.low[side]
		if istable(v) and Num(v[1]) and Num(v[2]) and Num(v[3]) then mesh.lowRegion[side] = Vector(v[1], v[2], v[3]) end
	end
	local bind
	if istable(data.bind) and Num(data.bind.left) and Num(data.bind.right) then
		bind = { left = data.bind.left, right = data.bind.right }
	end
	return { mesh = mesh, bindAnkle = bind, timing = { source = "disk", first = istable(data.timing) and data.timing or nil } }
end

local function LoadProfile(model, body, boneCount)
	if not DiskCacheAvailable() then return nil end
	local path = CachePath(model, body)
	if not file.Exists(path, "DATA") then return nil end
	local stamp = ModelStamp(model)
	if not stamp then return nil end
	local t0 = NowMs()
	local ok, data = pcall(util.JSONToTable, file.Read(path, "DATA") or "")
	local profile = ok and DecodeProfile(data, model, body, stamp, boneCount) or nil
	if profile then profile.timing.load = NowMs() - t0 end
	return profile
end

-- true when the profile is on disk now
local function SaveProfile(model, body, boneCount, profile)
	if not DiskCacheAvailable() then return false end
	-- a failed bind pose read may be a fluke (model not loaded yet): only
	-- what worked goes to disk, the rest is tried again next session
	if not profile.bindAnkle then return false end
	local stamp = ModelStamp(model)
	if not stamp then return false end
	local json = util.TableToJSON(EncodeProfile(model, body, stamp, boneCount, profile))
	if not json then return false end
	if isfunction(file.CreateDir) then file.CreateDir(CACHE_DIR) end
	file.Write(CachePath(model, body), json)
	return file.Exists(CachePath(model, body), "DATA")
end

-- one model: every bodygroup combination of it. nil: everything
local function DeleteProfile(model)
	if not DiskCacheAvailable() or not isfunction(file.Delete) then return end
	if model then file.Delete(CachePath(model)) end
	if not isfunction(file.Find) then return end
	local base = model and CacheName(model)
	for _, name in ipairs(file.Find(CACHE_DIR .. "/*.json", "DATA") or {}) do
		if not base or string.match(name, "^(.-)_b%d+%.json$") == base then
			file.Delete(CACHE_DIR .. "/" .. name)
		end
	end
end

-- the full first look at a model, timed. nothing cached here
local function AnalyzeProfile(model, footBones, footNames, lod, body)
	local mesh = AnalyzeMesh(model, footBones, lod, body)
	local fellBack = false
	if (body or 0) ~= 0 and not mesh.hasWeights then
		-- the engine gave nothing usable for this mask (see BodyValue)
		local plain = AnalyzeMesh(model, footBones, lod, 0)
		plain.timing.read = plain.timing.read + mesh.timing.read
		plain.timing.scan = plain.timing.scan + mesh.timing.scan
		mesh, fellBack = plain, true
	end
	local t0 = NowMs()
	local bind = ReadBindAnkles(model, footNames)
	local timing = {
		source = "analysis", lod = lod or 0, body = body or 0, body_fallback = fellBack or nil,
		read = mesh.timing.read, scan = mesh.timing.scan, verts = mesh.timing.verts,
		bind = NowMs() - t0,
	}
	timing.total = timing.read + timing.scan + timing.bind
	mesh.timing = nil
	return { mesh = mesh, bindAnkle = bind, timing = timing }
end

local function ReportAnalysis(model, timing, saved)
	local debugOn = RT.CVars and RT.CVars.debug and RT.CVars.debug:GetInt() > 0
	if timing.total < SLOW_ANALYSIS_MS and not debugOn then return end
	MsgC(Color(255, 170, 80), "[IK Foot] ", Color(255, 255, 255), string.format(
		"first look at %s took %.0f ms (mesh read %.0f, scan %.0f, bind pose %.0f; %d vertices). %s\n",
		model, timing.total, timing.read, timing.scan, timing.bind, timing.verts,
		saved and "kept on disk, next time it is free" or "not kept on disk, it will be measured again next session"))
end

local function BuildBoneSet(ply, model, body)
	-- boneCount first: GetIKBones keeps a set while model and bone count match,
	-- also a set for a model without usable legs. it was only filled in for
	-- valid sets, so those were rebuilt (all bones searched by name) every frame
	local bones = { model = model, body = body or 0, valid = false, boneCount = ply:GetBoneCount() or 0 }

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
		return bones
	end

	-- reject garbage chains (e.g. a name match on an unrelated bone)
	if not (IsAncestor(ply, bones.lThigh, bones.lCalf, 3) and IsAncestor(ply, bones.lCalf, bones.lFoot, 3)
		and IsAncestor(ply, bones.rThigh, bones.rCalf, 3) and IsAncestor(ply, bones.rCalf, bones.rFoot, 3)) then
		return bones
	end

	bones.lToe = LookupFirst(ply, BONE_NAMES.lToe)
	bones.rToe = LookupFirst(ply, BONE_NAMES.rToe)
	bones.pelvis = LookupFirst(ply, BONE_NAMES.pelvis)
	bones.leanBone = LookupFirst(ply, BONE_NAMES.spine)

	-- body root = topmost ancestor of the legs. NOT blindly bone 0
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

	local footBones = { [bones.lFoot] = true, [bones.rFoot] = true }
	if bones.lToe then footBones[bones.lToe] = true end
	if bones.rToe then footBones[bones.rToe] = true end

	local key = ProfileKey(model, bones.body)
	local profile = IKFoot.ModelAnalysisCache[key] or LoadProfile(model, bones.body, bones.boneCount)
	if not profile then
		profile = AnalyzeProfile(model, footBones, { left = ply:GetBoneName(bones.lFoot), right = ply:GetBoneName(bones.rFoot) }, 0, bones.body)
		ReportAnalysis(key, profile.timing, SaveProfile(model, bones.body, bones.boneCount, profile))
	end
	IKFoot.ModelAnalysisCache[key] = profile
	bones.profile = profile

	-- extra root bones that must follow the body drop
	local count = ply:GetBoneCount() or 0
	local auxRoots = {}
	local mesh = profile.mesh
	if mesh.hasWeights then
		-- a root counts as "visible" if it or any bone under it is skinned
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
	end
	-- without weight data we cant tell hair from helpers, so we leave them alone

	-- foot followers: geometry skinned around a foot (shoes, socks, heels,
	-- anklets) to bones that do NOT inherit the foot's motion. some models hang
	-- those bones off the pelvis or the calf; the animation keeps them on the
	-- foot, but when the ik moves the foot they would be left behind (shoes
	-- floating under the stairs). they get the same transform the foot gets.
	-- every candidate gets a recorded verdict so it can be inspected in game.
	local followers = {}
	local analysis = {}
	local centroids = mesh.centroids or {}
	local counts = mesh.counts or {}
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
	bones.footCentre, bones.footCentreSource = footCentre, footCentreSource

	local function Ancestry(bone)
		-- the bone and all its ancestors, topmost last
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

	if mesh.hasWeights and (footCentre.left or footCentre.right) then
		local radius = mesh.footLength and mesh.footLength > 0 and math.Clamp(mesh.footLength * 0.8, 4, 14) or 7
		bones.followerRadius = radius
		local auxSet = {}
		for _, b in ipairs(auxRoots) do auxSet[b] = true end
		local chainOf = {
			[bones.lThigh] = { "left", "thigh" }, [bones.lCalf] = { "left", "calf" }, [bones.lFoot] = { "left", "foot" },
			[bones.rThigh] = { "right", "thigh" }, [bones.rCalf] = { "right", "calf" }, [bones.rFoot] = { "right", "foot" },
		}

		local candidates = {}
		for bone, centre in pairs(centroids) do
			local entry = { bone = bone, name = ply:GetBoneName(bone) or tostring(bone), verts = counts[bone] or 0 }
			analysis[#analysis + 1] = entry
			local d = { left = footCentre.left and centre:Distance(footCentre.left) or math.huge,
				right = footCentre.right and centre:Distance(footCentre.right) or math.huge }
			local side = d.left <= d.right and "left" or "right"
			local other = side == "left" and "right" or "left"
			entry.side, entry.dist = side, d[side]

			-- what this bone already inherits: walk up to the first leg chain bone
			local anchor, anchorSide, underLean = nil, nil, false
			local chain = Ancestry(bone)
			for i = 2, #chain do
				local b = chain[i]
				if b == bones.leanBone then underLean = true end
				if chainOf[b] and not anchor then anchor, anchorSide = chainOf[b][2], chainOf[b][1] end
			end
			local top = chain[#chain]

			if bone >= count then
				entry.verdict = "out_of_range"
			elseif chainOf[bone] or bone == root then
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
				-- about as close to both feet: skirt hem, coat tail, hair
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
				entry.top = top
				candidates[bone] = entry
			end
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
				local kind
				if not parent or parent < 0 then
					kind = "model"        -- root level: lives in model space
				elseif entry.anchor then
					kind = entry.anchor   -- "thigh" / "calf": parent moves with that leg bone
				elseif entry.top == root or auxSet[entry.top] then
					kind = "body"         -- parent moves down with the body drop
				else
					kind = "static"       -- parent is never moved by the ik
				end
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
	end
	bones.followerAnalysis = analysis
	bones.followers = followers
	bones.auxRoots = auxRoots
	bones.names = {}
	for _, key in ipairs({ "root", "pelvis", "leanBone", "lThigh", "lCalf", "lFoot", "lToe", "rThigh", "rCalf", "rFoot", "rToe" }) do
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
-- already on disk (see above) costs a small json read and does not count.
-- how long a first look really takes is in the dump and in
-- ik_foot_profile_model; nobody has measured it in game yet
local ANALYSIS_GAP = 0.3
local nextAnalysis = 0
local PENDING = { valid = false, pending = true }
RT.PENDING_BONES = PENDING

function RT.GetIKBones(ply)
	local model = ply:GetModel()
	local body = BodyValue(ply)
	local bones = ply.IKBones
	-- an outfit change (bodygroups) counts like a model change: other shoes
	-- may hang on other bones
	if bones and bones.model == model and bones.body == body and bones.boneCount == (ply:GetBoneCount() or 0) then return bones end

	-- the disk is checked first: a cached model is no reason to wait
	local key = ProfileKey(model, body)
	if not IKFoot.ModelAnalysisCache[key] then
		IKFoot.ModelAnalysisCache[key] = LoadProfile(model, body, ply:GetBoneCount() or 0)
	end
	local fresh = not IKFoot.ModelAnalysisCache[key]
	if fresh and ply ~= LocalPlayer() and RealTime() < nextAnalysis then
		-- its turn comes later. the old set's offsets still have to go now
		if bones and RT.Apply and RT.Apply.StripIKFromBones then RT.Apply.StripIKFromBones(ply, bones) end
		if bones then
			ply.IKBones = nil
			ply.IKBlendState = nil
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
		ply.IKBlendState = nil
		if RT.State then RT.State.Reset(ply) end
	end

	bones = BuildBoneSet(ply, model, body)
	ply.IKBones = bones
	if fresh and IKFoot.ModelAnalysisCache[key] then nextAnalysis = RealTime() + ANALYSIS_GAP end
	return bones
end

function RT.CanManipulateBones(ply)
	if ply:InVehicle() then return false end
	if ply:GetMoveType() == MOVETYPE_NOCLIP or ply:GetMoveType() == MOVETYPE_LADDER then return false end
	if isfunction(ply.IsDive) and ply:IsDive() then return false end
	if isfunction(ply.IsProne) and ply:IsProne() then return false end
	return true
end

function IKFoot.InvalidateModelCache(model)
	if model then
		-- the model with every outfit it was seen in
		local prefix = model .. "#"
		for key in pairs(IKFoot.ModelAnalysisCache) do
			if key == model or string.sub(key, 1, #prefix) == prefix then IKFoot.ModelAnalysisCache[key] = nil end
		end
	else
		IKFoot.ModelAnalysisCache = {}
	end
	-- a hard reset means "measure it again", the disk copy included
	DeleteProfile(model)
end

-- measures the first look at your model, nothing cached or changed: the
-- numbers the "can it hitch" question needs. with a lod (or "all") the
-- lower detail meshes are timed too, with the values that matter here, to
-- see whether analysing a cheaper lod would give the same answers
concommand.Add("ik_foot_profile_model", function(_, _, args)
	local ply = LocalPlayer()
	if not IsValid(ply) then return end
	local bones = RT.GetIKBones(ply)
	if not bones.valid then
		MsgC(Color(255, 170, 80), "[IK Foot] ", Color(255, 255, 255), "this model has no usable leg bones\n")
		return
	end
	local model = ply:GetModel()
	local body = BodyValue(ply)
	local footBones = { [bones.lFoot] = true, [bones.rFoot] = true }
	if bones.lToe then footBones[bones.lToe] = true end
	if bones.rToe then footBones[bones.rToe] = true end
	local footNames = { left = ply:GetBoneName(bones.lFoot), right = ply:GetBoneName(bones.rFoot) }

	local lods = { 0 }
	local arg = args and args[1]
	if arg == "all" then
		lods = { 0, 1, 2, 3 }
	elseif tonumber(arg) and tonumber(arg) > 0 then
		lods = { 0, math.floor(tonumber(arg)) }
	end

	local p = AnalyzeProfile(model, footBones, footNames, 0, body)
	local t = p.timing
	MsgC(Color(100, 255, 100), "[IK Foot] ", Color(255, 255, 255), string.format(
		"%s: first look %.1f ms = mesh read %.1f + scan %.1f + bind pose %.1f (%d vertices)\n",
		model, t.total, t.read, t.scan, t.bind, t.verts))
	local cached = IKFoot.ModelAnalysisCache[ProfileKey(model, body)]
	if cached and cached.timing then
		local ct = cached.timing
		print(string.format("  this session it came from: %s%s", ct.source or "?",
			ct.load and string.format(" (%.1f ms)", ct.load) or ""))
	end

	-- bodygroups: what was asked for, and whether the engine answered with a
	-- different mesh. same vertex count and bones for mask 0 and yours while
	-- wearing a non-default outfit = the mask encoding is wrong (see BodyValue)
	local groups = {}
	if isfunction(ply.GetNumBodyGroups) then
		for i = 0, (ply:GetNumBodyGroups() or 0) - 1 do
			local count = ply:GetBodygroupCount(i) or 1
			if count > 1 then
				groups[#groups + 1] = string.format("%s=%d/%d", ply:GetBodygroupName(i) or tostring(i), ply:GetBodygroup(i) or 0, count)
			end
		end
	end
	print(string.format("  bodygroups: %s  (mask %d)%s", #groups > 0 and table.concat(groups, " ") or "none",
		body, t.body_fallback and "  NO WEIGHTS FOR THIS MASK, analysed with mask 0" or ""))
	if body ~= 0 then
		local plain, mine = AnalyzeMesh(model, footBones, 0, 0), AnalyzeMesh(model, footBones, 0, body)
		local only = {}
		for bone in pairs(mine.centroids) do
			if not plain.centroids[bone] then only[#only + 1] = ply:GetBoneName(bone) or tostring(bone) end
		end
		table.sort(only)
		print(string.format("  mask 0: %d vertices   mask %d: %d vertices   bones only in your outfit: %s",
			plain.timing.verts, body, mine.timing.verts, #only > 0 and table.concat(only, ", ") or "none"))
	end

	if #lods > 1 then
		print("  lod   read ms  scan ms  vertices  sole z  foot len  lowest z  bones")
		for _, lod in ipairs(lods) do
			local m = AnalyzeMesh(model, footBones, lod, body)
			local n = 0
			for _ in pairs(m.centroids) do n = n + 1 end
			print(string.format("  %3d  %8.1f %8.1f  %8d  %6s  %8.2f  %8s  %5d", lod, m.timing.read, m.timing.scan, m.timing.verts,
				m.footSoleZ and string.format("%.2f", m.footSoleZ) or "-", m.footLength or 0,
				m.lowestZ and string.format("%.2f", m.lowestZ) or "-", n))
		end
		print("  (a model may have fewer lods: the same vertex count twice means the engine gave the same mesh)")
	end
end)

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

	-- every model-specific value is derived at runtime now, so the
	-- suggestion is simply "auto" for those cvars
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

-- expected REST H (animated ankle height above the ground when planted) for
-- this model at its current scale, from the bind pose. nil when unknown
function RT.GetExpectedRestHeight(profile, modelScale)
	local bind = profile and profile.bindAnkle
	if not bind then return nil end
	local h = (bind.left + bind.right) * 0.5 * (modelScale or 1)
	if h <= 0.05 or h ~= h then return nil end
	return h
end

-- how much the feet must be raised (+) or lowered (-) so the mesh soles,
-- not the foot bones, touch the ground. derived from bind pose foot vertices
function RT.GetSoleCorrection(profile, modelScale)
	if not profile or not profile.mesh then return 0 end
	local soleZ = profile.mesh.footSoleZ
	if not soleZ then return 0 end
	return math.Clamp(-soleZ * (modelScale or 1), -3, 4)
end

-- auto applies settings on model change. without this everything looks wrong after playermodel swap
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
	ply.IKGaveUpModel = nil
	ply.IKHardResets = nil
	ply.IKFailCount = nil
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
