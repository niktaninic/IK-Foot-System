if SERVER then return end
if not IKFoot or not IKFoot.Config then return end

local lastConfigSync = 0
local lastSignature = nil
local lastSendTime = 0
-- the server drops updates that come in too fast and tells nobody, so resend
-- every few seconds anyway. cheap insurance against both sides quietly
-- believing different things
local RESEND_INTERVAL = 5
local configUpdateMessageName = "IKFoot_ConfigUpdate"
local broadcastMessageName = "IKFoot_ConfigBroadcast"
local configProtocolVersion = 4 -- must match sv_ik_foot_sync.lua

-- other players' settings as the server relays them, keyed by UserID: their
-- entity may not even exist on this client yet when the packet shows up.
-- source networking, everybody. read by RT.GetIKParam; a player not in here
-- gets the defaults
IKFoot.RemoteConfig = IKFoot.RemoteConfig or {}

local function ReadEntryValue(entry)
	local cvar = GetConVar(entry.cvar)
	if not cvar then
		return entry.default
	end

	if entry.type == "bool" then
		return cvar:GetBool()
	end

	return IKFoot.Config.ClampNumber(entry, cvar:GetFloat())
end

local function BuildSyncPayload()
	local payload = {}
	local signatureParts = {}

	for _, entry in ipairs(IKFoot.Config.synced) do
		local value = ReadEntryValue(entry)
		payload[#payload + 1] = {
			entry = entry,
			value = value,
		}

		signatureParts[#signatureParts + 1] = string.format("%s=%s", entry.key, tostring(value))
	end

	return payload, table.concat(signatureParts, "|")
end

hook.Add("Think", "IKFoot_SyncConfigToServer", function()
	local now = UnPredictedCurTime()
	if now - lastConfigSync < 0.5 then return end
	lastConfigSync = now

	local ply = LocalPlayer()
	if not IsValid(ply) then return end
	if util.NetworkStringToID(configUpdateMessageName) == 0 then return end

	local payload, signature = BuildSyncPayload()
	if signature == lastSignature and now - lastSendTime < RESEND_INTERVAL then return end

	net.Start(configUpdateMessageName)
	net.WriteUInt(configProtocolVersion, 8)
	net.WriteUInt(#payload, 8)
	for _, item in ipairs(payload) do
		if item.entry.type == "bool" then
			net.WriteBool(item.value and true or false)
		else
			net.WriteFloat(item.value)
		end
	end
	net.SendToServer()

	lastSignature = signature
	lastSendTime = now
end)

net.Receive(broadcastMessageName, function()
	if net.ReadUInt(8) ~= configProtocolVersion then return end
	local synced = IKFoot.Config.synced
	for _ = 1, net.ReadUInt(8) do
		local id = net.ReadUInt(32)
		local config = {}
		for _, entry in ipairs(synced) do
			if entry.type == "bool" then
				config[entry.key] = net.ReadBool()
			else
				config[entry.key] = IKFoot.Config.ClampNumber(entry, net.ReadFloat())
			end
		end
		IKFoot.RemoteConfig[id] = config
	end
end)

if gameevent and isfunction(gameevent.Listen) then
	gameevent.Listen("player_disconnect")
	hook.Add("player_disconnect", "IKFoot_ForgetConfig", function(data)
		if data and data.userid then IKFoot.RemoteConfig[data.userid] = nil end
	end)
end
