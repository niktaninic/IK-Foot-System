if SERVER then return end
if not IKFoot or not IKFoot.Runtime then return end

local RT = IKFoot.Runtime
local Data = RT.Data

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
	local pd = Data(ply)
	pd.blend = pd.blend or { pos = {}, ang = {} }
	return pd.blend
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
