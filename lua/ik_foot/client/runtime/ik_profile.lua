if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime

-- =====================================================================
-- model profile (mesh analysis). cached per model path for everybody
-- =====================================================================

IKFoot.ModelAnalysisCache = IKFoot.ModelAnalysisCache or {}

-- wall clock in ms for the timings below (SysTime outside the game: tests)
local function NowMs()
	return ((SysTime or os.clock)()) * 1000
end

-- scans the mesh once: which bones actually deform vertices, and where the
-- soles of the feet are in bind pose. result.timing says where the time went:
-- read = the engine building every vertex as a lua table, scan = our loop
-- over them. every first look at a model records it (see
-- ik_foot_profile_model)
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
-- before it. ik_foot_profile_model prints the vertex counts for mask 0 and
-- for your bodygroups. if the engine returns a mesh without any bone weights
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

-- ---------------------------------------------------------------------
-- what ik_bones.lua uses
-- ---------------------------------------------------------------------

RT.Profile = RT.Profile or {}
local Profile = RT.Profile
Profile.BodyValue = BodyValue
Profile.Key = ProfileKey

-- is the profile for this model / outfit in memory now? (pulls it from disk
-- when it is there: a cached model is no reason to wait in the queue)
function Profile.Preload(model, body, boneCount)
	local key = ProfileKey(model, body)
	if not IKFoot.ModelAnalysisCache[key] then
		IKFoot.ModelAnalysisCache[key] = LoadProfile(model, body, boneCount)
	end
	return IKFoot.ModelAnalysisCache[key] ~= nil
end

-- the profile, whatever it takes: memory, disk, or a full (timed, reported,
-- saved) first look
function Profile.Obtain(model, body, boneCount, footBones, footNames)
	local key = ProfileKey(model, body)
	local profile = IKFoot.ModelAnalysisCache[key] or LoadProfile(model, body, boneCount)
	if not profile then
		profile = AnalyzeProfile(model, footBones, footNames, 0, body)
		ReportAnalysis(key, profile.timing, SaveProfile(model, body, boneCount, profile))
	end
	IKFoot.ModelAnalysisCache[key] = profile
	return profile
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
