if SERVER then return end

if not IKFoot or not IKFoot.Config then return end

-- the runtime's shared table, its cvars and the per-player settings. the
-- rest of the runtime, by job:
--   ik_blend.lua    adding / removing our share on a bone (pac included)
--   ik_profile.lua  what a model looks like: mesh, bind pose, bodygroups,
--                   the disk cache, ik_foot_profile_model
--   ik_bones.lua    which bones are the legs, feet, followers; the bone set
--                   per player, measuring the model, the resets

IKFoot.Runtime = IKFoot.Runtime or {}
local RT = IKFoot.Runtime

-- everything the ik keeps per player lives in ONE field on the entity,
-- ply.IKFoot. one name to collide with instead of twenty, and you can dump
-- the whole thing from the console when it misbehaves
function RT.Data(ply)
	local d = ply.IKFoot
	if not d then
		d = {}
		ply.IKFoot = d
	end
	return d
end
local Data = RT.Data

RT.REFERENCE_LEG_LENGTH = 45

RT.Colors = {
	white = Color(255, 255, 255),
	green = Color(0, 255, 0),
}

RT.CVars = RT.CVars or {}

for _, entry in ipairs(IKFoot.Config.entries) do
	local default = entry.default
	if entry.type == "bool" then default = default and 1 or 0 end
	-- not userinfo: the values already reach the server via IKFoot_ConfigUpdate,
	-- userinfo would just ship every change twice for fun. min/max make the
	-- engine clamp whatever gets typed into the console at 3 am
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
-- (leg length, double-scaled drops etc) that mean something else now. reset
-- them once and never speak of it again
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

-- what the server relayed for another player (cl_ik_foot_sync.lua), or nil
local function RemoteValue(ply, key)
	local remote = IKFoot.RemoteConfig
	local config = remote and isfunction(ply.UserID) and remote[ply:UserID()]
	if config == nil then return nil end
	return config[key]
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
	-- not networked (see IKFoot.Config.synced): another player's is the default
	if entry and entry.localOnly then return default end
	local value = RemoteValue(ply, key)
	if value == nil then return default end
	if isbool(value) then value = value and 1 or 0 end
	-- another player's settings come over the network: never trust the range
	return entry and IKFoot.Config.ClampNumber(entry, value) or value
end

function RT.GetIKParamBool(ply, key)
	local entry = IKFoot.Config.byKey[key]
	if ply == LocalPlayer() then
		local cvar = RT.CVars[key]
		if not cvar then return entry and entry.default and true or false end
		return cvar:GetBool()
	end
	-- the config default until the server has relayed this player's settings
	local value = RemoteValue(ply, key)
	if isbool(value) then return value end
	return entry and entry.default and true or false
end

-- all params for one player, cached. ~40 cvars (engine calls, range checks)
-- per player per frame is a lot of work for values that change roughly
-- never. nobody notices a slider taking a quarter second to kick in
local PARAM_REFRESH = 0.25
function RT.GetParams(ply)
	local now = RealTime()
	local cache = Data(ply).params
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
	Data(ply).params = cache
	return cache
end
