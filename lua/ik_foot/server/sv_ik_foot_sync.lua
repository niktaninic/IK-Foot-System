if CLIENT then return end
if not IKFoot or not IKFoot.Config then return end

-- every player's ik settings, relayed to everybody else: one message per
-- change with all values (IKFoot.Config.synced, in order), not a networked
-- variable per setting and player
local CONFIG_MESSAGE = "IKFoot_ConfigUpdate"       -- client -> server: my settings
local BROADCAST_MESSAGE = "IKFoot_ConfigBroadcast" -- server -> clients: players' settings
local OPEN_MENU_NET = "IKFoot_OpenMenu"
local CONFIG_PROTOCOL_VERSION = 4 -- must match cl_ik_foot_sync.lua
local CONFIG_UPDATE_INTERVAL = 0.1

util.AddNetworkString(CONFIG_MESSAGE)
util.AddNetworkString(BROADCAST_MESSAGE)
util.AddNetworkString(OPEN_MENU_NET)

local synced = IKFoot.Config.synced
local configs = {}                 -- [ply] = values, in the order of synced
local nextAllowedConfigUpdate = {} -- [ply] = CurTime

local function ReadValues()
	local values = {}
	for i, entry in ipairs(synced) do
		if entry.type == "bool" then
			values[i] = net.ReadBool()
		else
			-- the server forwards these to every client: never relay nan or a
			-- value outside the setting's range
			values[i] = IKFoot.Config.ClampNumber(entry, net.ReadFloat())
		end
	end
	return values
end

local function SameValues(a, b)
	for i = 1, #synced do
		if a[i] ~= b[i] then return false end
	end
	return true
end

local function WritePlayer(ply, values)
	net.WriteUInt(ply:UserID(), 32)
	for i, entry in ipairs(synced) do
		if entry.type == "bool" then
			net.WriteBool(values[i])
		else
			net.WriteFloat(values[i])
		end
	end
end

-- everybody else's settings for a client that just started talking to us
local function SendSnapshot(target)
	local list = {}
	for ply, values in pairs(configs) do
		if ply ~= target and IsValid(ply) then list[#list + 1] = { ply = ply, values = values } end
	end
	if #list == 0 then return end
	net.Start(BROADCAST_MESSAGE)
	net.WriteUInt(CONFIG_PROTOCOL_VERSION, 8)
	net.WriteUInt(#list, 8)
	for _, item in ipairs(list) do WritePlayer(item.ply, item.values) end
	net.Send(target)
end

net.Receive(CONFIG_MESSAGE, function(_, ply)
	if not IsValid(ply) then return end
	local now = CurTime()
	if now < (nextAllowedConfigUpdate[ply] or 0) then return end
	nextAllowedConfigUpdate[ply] = now + CONFIG_UPDATE_INTERVAL

	if net.ReadUInt(8) ~= CONFIG_PROTOCOL_VERSION then return end
	if net.ReadUInt(8) ~= #synced then return end
	local values = ReadValues()

	local known = configs[ply]
	configs[ply] = values
	-- the first message means this client's lua is running and listening:
	-- the moment to hand it everybody else's settings
	if not known then SendSnapshot(ply) end
	-- the client repeats its settings every few seconds; only changes travel on
	if known and SameValues(known, values) then return end

	net.Start(BROADCAST_MESSAGE)
	net.WriteUInt(CONFIG_PROTOCOL_VERSION, 8)
	net.WriteUInt(1, 8)
	WritePlayer(ply, values)
	net.SendOmit(ply)
end)

hook.Add("PlayerDisconnected", "IKFoot_ForgetConfig", function(ply)
	configs[ply] = nil
	nextAllowedConfigUpdate[ply] = nil
end)

hook.Add("PlayerSay", "IKFoot_ChatOpenMenu", function(ply, text)
	if not IsValid(ply) or not isstring(text) then return end

	local normalized = string.Trim(string.lower(text))
	if normalized ~= "!ikfoot" and normalized ~= "/ikfoot" then return end

	net.Start(OPEN_MENU_NET)
	net.Send(ply)

	return ""
end)
