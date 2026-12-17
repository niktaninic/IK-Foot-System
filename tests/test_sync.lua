-- player settings over the network: a client packs IKFoot.Config.synced (no
-- debug overlay level), the server relays changes to everybody else in one
-- message, hands a new client everybody's settings, ignores other protocol
-- versions and range checks what it relays; the receiving client keeps them
-- by UserID until that player leaves
dofile(ROOT .. "/tests/gmod_mock.lua")
local fails = 0
local function check(name, cond, info) if not cond then fails = fails + 1; print("FAIL", name, info or "") end end

-- the wire: every finished message lands in SENT, a receiver reads one back
local SENT, building, reading, pos = {}, nil, nil, 0
local receivers, hooks = {}, {}
local function write(v) building.data[#building.data + 1] = v end
local function read() pos = pos + 1; return reading[pos] end
local function finish(how, target) building.how, building.target = how, target; SENT[#SENT + 1] = building; building = nil end
net = {
  Start = function(name) building = { name = name, data = {} } end,
  WriteUInt = write, WriteBool = write, WriteFloat = write,
  ReadUInt = read, ReadBool = read, ReadFloat = read,
  SendToServer = function() finish("server") end,
  Send = function(ply) finish("send", ply) end,
  SendOmit = function(ply) finish("omit", ply) end,
  Broadcast = function() finish("all") end,
  Receive = function(name, fn) receivers[name] = fn end,
}
local function deliver(msg, ply) reading, pos = msg.data, 0; receivers[msg.name](0, ply) end
hook = { Add = function(event, name, fn) hooks[event] = fn end }
gameevent = { Listen = function() end }
util = { AddNetworkString = function() end, NetworkStringToID = function() return 1 end }
local now = 0
function CurTime() return now end
function UnPredictedCurTime() return now end
function IsValid(e) return e ~= nil end
local function Player(id) return { UserID = function() return id end, id = id } end
local me = Player(1)
function LocalPlayer() return me end

dofile(ROOT .. "/lua/ik_foot/shared/sh_ik_foot_config.lua")
local synced = IKFoot.Config.synced
local byKey = IKFoot.Config.byKey
local function index(key) for i, e in ipairs(synced) do if e.key == key then return i end end end

check("debug is not synced", #synced == #IKFoot.Config.entries - 1 and index("debug") == nil)

-- client side code (this test plays the client of player 1)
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

-- server side code
SERVER, CLIENT = true, false
dofile(ROOT .. "/lua/ik_foot/server/sv_ik_foot_sync.lua")

-- a client message as another client's code would build it
local function clientMessage(protocol, values)
  local msg = { name = "IKFoot_ConfigUpdate", data = { protocol, #synced } }
  for i, e in ipairs(synced) do
    local v = values[e.key]
    if v == nil then v = e.default end
    msg.data[2 + i] = v
  end
  return msg
end
-- 1. our client sends its settings
now = 1
hooks.Think()
local mine = SENT[#SENT]
check("client sent", mine and mine.how == "server")
check("client: protocol 4", mine.data[1] == 4, mine.data[1])
check("client: field count = synced entries", mine.data[2] == #synced, mine.data[2])
check("client: smoothing packed", mine.data[2 + index("smoothing")] == 33)

-- 2. the server gets it from player 1 (first message, nobody else yet)
local p1, p2, p3 = Player(1), Player(2), Player(3)
SENT = {}
deliver(mine, p1)
check("first player: no snapshot (nobody else)", #SENT == 1, #SENT)
local b = SENT[1]
check("change relayed to everybody else", b and b.name == "IKFoot_ConfigBroadcast" and b.how == "omit" and b.target == p1)
check("relay: protocol, one player, its UserID", b.data[1] == 4 and b.data[2] == 1 and b.data[3] == 1, table.concat({ b.data[1], b.data[2], b.data[3] }, ","))
check("relay: smoothing", b.data[3 + index("smoothing")] == 33)

-- 3. the same settings again (the client repeats them every few seconds)
SENT = {}
now = 2
deliver(mine, p1)
check("unchanged settings are not relayed", #SENT == 0, #SENT)

-- 4. player 2 joins: gets player 1's settings, its own go to the others
SENT = {}
now = 3
deliver(clientMessage(4, { smoothing = 1e9, stair_stepper = false }), p2)
local snapshot, relay
for _, m in ipairs(SENT) do if m.how == "send" then snapshot = m elseif m.how == "omit" then relay = m end end
check("new player gets a snapshot", snapshot and snapshot.target == p2 and snapshot.data[2] == 1 and snapshot.data[3] == 1)
check("snapshot holds player 1's smoothing", snapshot and snapshot.data[3 + index("smoothing")] == 33)
check("player 2's settings relayed", relay and relay.target == p2 and relay.data[3] == 2)
check("relayed values are range checked", relay and relay.data[3 + index("smoothing")] == byKey.smoothing.max, relay and relay.data[3 + index("smoothing")])

-- 5. an old client (protocol 3) is ignored, not misread
SENT = {}
now = 4
deliver(clientMessage(3, {}), p3)
check("old protocol ignored", #SENT == 0, #SENT)

-- 6. our client receives the relays and keeps them by UserID
SERVER, CLIENT = false, true
IKFoot.RemoteConfig = {}
deliver(relay)
deliver(snapshot)
check("client: player 2 known", IKFoot.RemoteConfig[2] and IKFoot.RemoteConfig[2].smoothing == byKey.smoothing.max)
check("client: player 2 bool", IKFoot.RemoteConfig[2] and IKFoot.RemoteConfig[2].stair_stepper == false)
check("client: player 1 known", IKFoot.RemoteConfig[1] and IKFoot.RemoteConfig[1].smoothing == 33)
check("client: no debug level", IKFoot.RemoteConfig[1] and IKFoot.RemoteConfig[1].debug == nil)
hooks.player_disconnect({ userid = 2 })
check("client: player who left is forgotten", IKFoot.RemoteConfig[2] == nil)
local bad = { name = "IKFoot_ConfigBroadcast", data = { 3, 1, 9 } }
deliver(bad)
check("client: old protocol relay ignored", IKFoot.RemoteConfig[9] == nil)

-- 7. player 1 leaves the server: the next newcomer does not hear about it
SERVER, CLIENT = true, false
hooks.PlayerDisconnected(p1)
SENT = {}
now = 5
deliver(clientMessage(4, {}), p3)
local snap3
for _, m in ipairs(SENT) do if m.how == "send" then snap3 = m end end
check("snapshot without the player who left", snap3 and snap3.data[2] == 1 and snap3.data[3] == 2, snap3 and snap3.data[2])

SYNC_FAILS = fails
print("sync test fails:", fails)
