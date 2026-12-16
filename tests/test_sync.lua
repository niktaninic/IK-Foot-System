-- the config round trip client -> server: the client packs IKFoot.Config.synced
-- (no debug overlay level), the server reads exactly that, sets the networked
-- values and ignores messages of another protocol version
dofile(ROOT .. "/tests/gmod_mock.lua")
local fails = 0
local function check(name, cond, info) if not cond then fails = fails + 1; print("FAIL", name, info or "") end end

-- one shared "wire": what the client writes, the server reads
local wire, pos = {}, 0
local receivers, hooks = {}, {}
net = {
  Start = function() wire, pos = {}, 0 end,
  WriteUInt = function(v) wire[#wire + 1] = v end, WriteBool = function(v) wire[#wire + 1] = v end,
  WriteFloat = function(v) wire[#wire + 1] = v end,
  SendToServer = function() SENT = (SENT or 0) + 1 end,
  ReadUInt = function() pos = pos + 1; return wire[pos] end, ReadBool = function() pos = pos + 1; return wire[pos] end,
  ReadFloat = function() pos = pos + 1; return wire[pos] end,
  Receive = function(name, fn) receivers[name] = fn end,
  Send = function() end,
}
hook = { Add = function(event, name, fn) hooks[event] = fn end }
util = { AddNetworkString = function() end, NetworkStringToID = function() return 1 end }
local now = 0
function CurTime() return now end
function UnPredictedCurTime() return now end
function IsValid(e) return e ~= nil end
local me = {}
function LocalPlayer() return me end

dofile(ROOT .. "/lua/ik_foot/shared/sh_ik_foot_config.lua")

-- client side
local cvars = {}
for _, e in ipairs(IKFoot.Config.entries) do cvars[e.cvar] = e.type == "bool" and (e.default and 1 or 0) or e.default end
cvars.ik_foot_debug = 2
cvars.ik_foot_smoothing = 33
function GetConVar(name)
  if cvars[name] == nil then return nil end
  return { GetBool = function() return cvars[name] ~= 0 end, GetFloat = function() return cvars[name] end }
end
SERVER, CLIENT = false, true
dofile(ROOT .. "/lua/ik_foot/client/cl_ik_foot_sync.lua")
now = 1
hooks.Think()
check("client sent", SENT == 1, SENT)
check("protocol 3", wire[1] == 3, wire[1])
check("field count = synced entries", wire[2] == #IKFoot.Config.synced, wire[2])
check("debug is not synced", #IKFoot.Config.synced == #IKFoot.Config.entries - 1)
for _, e in ipairs(IKFoot.Config.synced) do check("synced entry " .. e.key, e.key ~= "debug") end

-- server side
SERVER, CLIENT = true, false
local nw = {}
local ply = {
  SetNWBool = function(_, k, v) nw[k] = v end,
  SetNWFloat = function(_, k, v) nw[k] = v end,
}
dofile(ROOT .. "/lua/ik_foot/server/sv_ik_foot_sync.lua")
receivers.IKFoot_ConfigUpdate(0, ply)
check("server applied smoothing", nw[IKFoot.Config.NWName("smoothing")] == 33, nw[IKFoot.Config.NWName("smoothing")])
check("server read every field", pos == #wire, pos .. "/" .. #wire)
check("no debug level on the server", nw[IKFoot.Config.NWName("debug")] == nil, nw[IKFoot.Config.NWName("debug")])

-- an old client (protocol 2, debug included) is ignored, not misread
nw = {}
now = 5
wire = { 2, #IKFoot.Config.entries }
for _ = 1, #IKFoot.Config.entries do wire[#wire + 1] = 1 end
pos = 0
receivers.IKFoot_ConfigUpdate(0, ply)
check("old protocol ignored", next(nw) == nil)

-- new players start with the defaults of the synced entries only
nw = {}
hooks.PlayerInitialSpawn(ply)
check("defaults for synced entries", nw[IKFoot.Config.NWName("smoothing")] == 17, nw[IKFoot.Config.NWName("smoothing")])
check("no default debug level networked", nw[IKFoot.Config.NWName("debug")] == nil)

SYNC_FAILS = fails
print("sync test fails:", fails)
