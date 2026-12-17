if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
local Data = RT.Data
RT.Apply = RT.Apply or {}
local Apply = RT.Apply

local function IsFiniteNumber(value)
	return isnumber(value) and value == value and value > -math.huge and value < math.huge
end

local function IsFiniteVector(vec)
	return isvector(vec) and IsFiniteNumber(vec.x) and IsFiniteNumber(vec.y) and IsFiniteNumber(vec.z)
end

local function IsFiniteAngle(ang)
	return isangle(ang) and IsFiniteNumber(ang.p) and IsFiniteNumber(ang.y) and IsFiniteNumber(ang.r)
end

-- maxDist grows with the model scale: a giant's feet are legitimately far
-- from its origin
local function GetBoneWorldTransform(ply, bone, plyPos, maxDist)
	if not bone or bone < 0 then return nil, nil end
	local matrix = ply:GetBoneMatrix(bone)
	if not matrix then return nil, nil end
	local pos = matrix:GetTranslation()
	local ang = matrix:GetAngles()
	maxDist = maxDist or 260
	if IsFiniteVector(pos) and IsFiniteAngle(ang) and pos:DistToSqr(plyPos) <= maxDist * maxDist then
		return pos, ang
	end
	return nil, nil
end
Apply.GetBoneWorldTransform = GetBoneWorldTransform

-- every bone the ik may touch for this bone set. the set is rebuilt from
-- scratch whenever the model changes, so the lists are cached ON it: they
-- used to be built 2-4 times per player per frame, i.e. fresh tables for the
-- garbage collector to chew on at 60+ fps times the player count
local function ManagedBones(bones)
	local list = bones._managedList
	if list then return list end
	list = { bones.lThigh, bones.rThigh, bones.lCalf, bones.rCalf, bones.lFoot, bones.rFoot }
	if bones.leanBone then list[#list + 1] = bones.leanBone end
	for _, f in ipairs(bones.followers or {}) do
		list[#list + 1] = f.bone
	end
	bones._managedList = list
	return list
end

local function PositionBones(bones)
	local list = bones._positionList
	if list then return list end
	list = {}
	if bones.root then list[1] = bones.root end
	for _, aux in ipairs(bones.auxRoots or {}) do
		list[#list + 1] = aux
	end
	for _, f in ipairs(bones.followers or {}) do
		list[#list + 1] = f.bone
	end
	bones._positionList = list
	return list
end

function Apply.StripIKFromBones(ply, bones)
	-- remove our contribution before reading the animated pose. only what we
	-- added is removed, other addons' / pac parts' offsets stay
	if not Data(ply).blend or not bones then return end
	for _, bone in ipairs(PositionBones(bones)) do
		RT.ApplyBlendedBonePosition(ply, bone, vector_origin)
	end
	for _, bone in ipairs(ManagedBones(bones)) do
		RT.ApplyBlendedBoneAngles(ply, bone, angle_zero)
	end
end

function Apply.BuildSkeleton(ply, bones)
	local pd = Data(ply)
	-- reads the animated pose (ik must be stripped and bones set up first)
	local plyPos = ply:GetPos()
	local modelScale = math.max(ply:GetModelScale() or 1, 0.01)
	local maxDist = 260 * math.max(modelScale, 1)
	local legs = {}
	for side, ids in pairs({ left = { bones.lThigh, bones.lCalf, bones.lFoot }, right = { bones.rThigh, bones.rCalf, bones.rFoot } }) do
		local thighPos, thighAng = GetBoneWorldTransform(ply, ids[1], plyPos, maxDist)
		local calfPos, calfAng = GetBoneWorldTransform(ply, ids[2], plyPos, maxDist)
		local footPos, footAng = GetBoneWorldTransform(ply, ids[3], plyPos, maxDist)
		if not (thighPos and calfPos and footPos) then return nil end
		legs[side] = {
			thighPos = thighPos, thighAng = thighAng,
			calfPos = calfPos, calfAng = calfAng,
			footPos = footPos, footAng = footAng,
		}
	end

	-- bone lengths are rigid, measure once per model AND scale (SetModelScale
	-- at runtime changes them). only cache sane values, on the very first
	-- frame the matrices can still be garbage
	local measureKey = bones.model .. "@" .. string.format("%.3f", modelScale)
	if pd.measuredModel ~= measureKey then
		local l, r = legs.left, legs.right
		local measured = (l.thighPos:Distance(l.calfPos) + l.calfPos:Distance(l.footPos)
			+ r.thighPos:Distance(r.calfPos) + r.calfPos:Distance(r.footPos)) * 0.5
		if measured > 8 * math.min(modelScale, 1) then
			pd.measuredLegLength = measured
			pd.measuredModel = measureKey
		end
	end

	local spineAng
	if bones.leanBone then
		local _, ang = GetBoneWorldTransform(ply, bones.leanBone, plyPos, maxDist)
		spineAng = ang
	end

	-- animated transforms of the foot followers and the rotation of the space
	-- their position manipulation lives in (parent bone, or model space)
	local followers = {}
	local entAng = ply.GetRenderAngles and ply:GetRenderAngles() or ply:GetAngles()
	for i, f in ipairs(bones.followers or {}) do
		local pos, ang = GetBoneWorldTransform(ply, f.bone, plyPos, maxDist)
		local parentPos, parentAng
		if f.parent >= 0 then
			parentPos, parentAng = GetBoneWorldTransform(ply, f.parent, plyPos, maxDist)
		else
			parentPos, parentAng = Vector(plyPos), Angle(0, entAng.y, 0)
		end
		if pos and parentAng then
			followers[i] = { pos = pos, ang = ang, parentPos = parentPos, parentAng = parentAng }
		end
	end

	return {
		followers = followers,
		legLength = pd.measuredLegLength or RT.REFERENCE_LEG_LENGTH,
		left = legs.left,
		right = legs.right,
		spineAng = spineAng,
	}
end

function Apply.ResetPlayer(ply, bones)
	-- remove our offsets (keeping other addons' ones) and forget the state
	bones = bones or Data(ply).bones
	if bones and bones.valid then
		for _, bone in ipairs(PositionBones(bones)) do
			RT.ApplyBlendedBonePosition(ply, bone, vector_origin)
		end
		for _, bone in ipairs(ManagedBones(bones)) do
			RT.ApplyBlendedBoneAngles(ply, bone, angle_zero)
		end
	end
	RT.State.Reset(ply)
end

function Apply.HardResetPlayer(ply)
	-- the nuclear reset. bypasses the blend layer and zeros every bone we
	-- could ever have touched, on this model and on the bone set we cached
	local list = {}
	for _, set in ipairs({ Data(ply).bones or {}, RT.GetIKBones(ply) }) do
		if set.valid then
			for _, b in ipairs(PositionBones(set)) do list[#list + 1] = b end
			for _, b in ipairs(ManagedBones(set)) do list[#list + 1] = b end
		end
	end

	for _, bone in ipairs(list) do
		RT.ZeroBone(ply, bone)
	end

	RT.State.HardReset(ply)

	if IsValid(ply) then
		if ply.InvalidateBoneCache then ply:InvalidateBoneCache() end
		ply:SetupBones()
	end
end

local LEG_PREFIX = {
	left = { thigh = "lThigh", calf = "lCalf", foot = "lFoot" },
	right = { thigh = "rThigh", calf = "rCalf", foot = "rFoot" },
}

function Apply.ApplyResult(ply, bones, result)
	local drop = result.bodyDrop
	if not IsFiniteNumber(drop) then drop = 0 end

	-- position manipulation of a root bone is in model space, which is
	-- scaled by the entity's model scale
	local modelScale = math.max(ply:GetModelScale() or 1, 0.01)
	local offset = Vector(0, 0, -drop / modelScale)

	if bones.root then RT.ApplyBlendedBonePosition(ply, bones.root, offset) end
	for _, bone in ipairs(bones.auxRoots or {}) do
		RT.ApplyBlendedBonePosition(ply, bone, offset)
	end
	for i, f in ipairs(bones.followers or {}) do
		local out = result.followers and result.followers[i]
		local pos = out and IsFiniteVector(out.pos) and out.pos or vector_origin
		local ang = out and IsFiniteAngle(out.ang) and out.ang or angle_zero
		RT.ApplyBlendedBonePosition(ply, f.bone, pos)
		RT.ApplyBlendedBoneAngles(ply, f.bone, ang)
	end

	-- a non-finite angle (nan from a degenerate solve) becomes "no ik on this
	-- bone" instead of a leg pointing at the skybox. angle_zero is only read
	for side, prefix in pairs(LEG_PREFIX) do
		local leg = result[side]
		RT.ApplyBlendedBoneAngles(ply, bones[prefix.thigh], IsFiniteAngle(leg.thigh) and leg.thigh or angle_zero)
		RT.ApplyBlendedBoneAngles(ply, bones[prefix.calf], IsFiniteAngle(leg.calf) and leg.calf or angle_zero)
		RT.ApplyBlendedBoneAngles(ply, bones[prefix.foot], IsFiniteAngle(leg.foot) and leg.foot or angle_zero)
	end

	if bones.leanBone then
		local lean = result.leanAng
		RT.ApplyBlendedBoneAngles(ply, bones.leanBone, IsFiniteAngle(lean) and lean or angle_zero)
	end
end
