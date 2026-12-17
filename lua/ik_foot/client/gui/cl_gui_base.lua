if SERVER then return end
if not IKFoot or not IKFoot.Config then return end

IKFoot.GUI = IKFoot.GUI or {}
local G = IKFoot.GUI
-- the ik's per-player data, read only here (the runtime owns it)
local NO_DATA = {}
local function Data(ply) return ply.IKFoot or NO_DATA end

-- settings menu, part: the look (colours, fonts), every setting the menu shows, styles, presets, status
-- (window and entry point: lua/autorun/client/cl_ik_foot_gui.lua)

-- =====================================================================
-- settings menu: ik_foot_menu, !ikfoot / /ikfoot, spawn menu > Utilities
-- =====================================================================
-- every control reads its cvar when it's drawn, so the menu always shows
-- what is actually set (console, presets, auto config) and nobody has to
-- remember to refresh anything. nobody including me

local OPEN_MENU_NET = "IKFoot_OpenMenu"
local PRESET_FILE = "ik_foot_presets.txt"
local ENTRIES = IKFoot.Config.entries
local BY_KEY = IKFoot.Config.byKey

local C = {
	bg = Color(17, 19, 24),
	header = Color(22, 25, 31),
	side = Color(22, 25, 31),
	card = Color(28, 32, 40),
	row = Color(34, 39, 48),
	rowHover = Color(40, 46, 57),
	line = Color(54, 61, 75),
	lineHover = Color(66, 74, 90),
	input = Color(22, 25, 31),
	text = Color(233, 237, 243),
	muted = Color(146, 156, 173),
	accent = Color(86, 164, 255),
	accentSoft = Color(86, 164, 255, 38),
	white = Color(255, 255, 255),
	knob = Color(222, 228, 238),
	good = Color(78, 201, 120),
	warn = Color(240, 172, 64),
	bad = Color(232, 84, 84),
	off = Color(120, 128, 142),
}

surface.CreateFont("IKFoot.Title", { font = "Roboto", size = 22, weight = 700, extended = true })
surface.CreateFont("IKFoot.H2", { font = "Roboto", size = 17, weight = 700, extended = true })
surface.CreateFont("IKFoot.Body", { font = "Roboto", size = 15, weight = 600, extended = true })
surface.CreateFont("IKFoot.Small", { font = "Roboto", size = 13, weight = 500, extended = true })
surface.CreateFont("IKFoot.Mono", { font = "Courier New", size = 14, weight = 600, extended = true })

local function Runtime() return IKFoot.Runtime end

-- invisible container. Paint = nil does NOT mean invisible, it means "draw
-- the skin's background". thanks, derma
local function NoPaint() end

-- docking with the numbers remembered: card heights are added up from them
-- instead of being read back from the engine
local function Margin(p, l, t, r, b)
	p:DockMargin(l, t, r, b)
	p.ikMargin = { l, t, r, b }
end

-- the panel or anything inside it is under the mouse
local function HoveredWithin(p)
	local hovered = vgui.GetHoveredPanel()
	return IsValid(hovered) and (hovered == p or hovered:HasParent(p))
end

local function LerpColor(t, a, b)
	return Color(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t)
end

local materials = {}
local function Icon(path)
	materials[path] = materials[path] or Material(path)
	return materials[path]
end

local function Notify(text, kind)
	notification.AddLegacy("[IK Foot] " .. text, kind or NOTIFY_GENERIC, 3)
	surface.PlaySound("garrysmod/ui_click.wav")
end

-- ---------------------------------------------------------------------
-- settings: config entries plus a few client-only preferences
-- ---------------------------------------------------------------------

local CLIENT_SPECS = {
	others = { cvar = "ik_foot_others", type = "bool", default = true,
		label = "IK on other players", help = "Run the foot IK on other players too. Off saves the most time on full servers." },
	max_distance = { cvar = "ik_foot_max_distance", type = "float", default = 3000, min = 300, max = 10000, decimals = 0,
		label = "IK distance for other players", help = "Players further away than this keep their plain animation." },
	lod_distance = { cvar = "ik_foot_lod_distance", type = "float", default = 1000, min = 0, max = 5000, decimals = 0,
		label = "Full rate distance", help = "Other players further away get the IK every 2nd frame, every 3rd at twice this distance and so on. 0 = every frame." },
	diag_history = { cvar = "ik_foot_diag_history", type = "bool", default = true,
		label = "Keep diagnostic history", help = "Keeps the last ~10 s of your IK data for ik_foot_dump. Cheap, your character only." },
	diag_print = { cvar = "ik_foot_diag_print", type = "bool", default = true,
		label = "Print events to the console", help = "While the overlay is on, unusual events are printed (rate limited)." },
}

local function CvarValue(spec)
	local cv = GetConVar(spec.cvar)
	if not cv then return nil end
	if spec.type == "bool" then return cv:GetBool() and 1 or 0 end
	return cv:GetFloat()
end

local function DefaultValue(spec)
	if spec.type == "bool" then return spec.default and 1 or 0 end
	return tonumber(spec.default) or 0
end

local function IsDefault(spec)
	local value = CvarValue(spec)
	if value == nil then return true end
	return math.abs(value - DefaultValue(spec)) <= 0.5 * 10 ^ -(spec.decimals or 2)
end

local function SetValue(spec, value)
	if spec.type == "bool" then
		RunConsoleCommand(spec.cvar, value ~= 0 and "1" or "0")
	else
		RunConsoleCommand(spec.cvar, tostring(value))
	end
end

local function FormatValue(spec, value)
	if spec.type == "bool" then return value ~= 0 and "on" or "off" end
	return string.format("%." .. (spec.decimals or 2) .. "f", value)
end

local function Tooltip(spec)
	local lines = { spec.help or "" }
	lines[#lines + 1] = string.format("Default: %s   Console: %s", FormatValue(spec, DefaultValue(spec)), spec.cvar)
	if spec.scaled then lines[#lines + 1] = "Measured for a 45 unit leg, scaled with your model's legs." end
	return table.concat(lines, "\n")
end

-- ---------------------------------------------------------------------
-- pages
-- ---------------------------------------------------------------------

local PAGES = {
	{ id = "quick", title = "Quick setup", icon = "icon16/lightning.png" },
	{ id = "ground", title = "Ground", icon = "icon16/world.png",
		blurb = "How the feet find the ground under them.",
		keys = { "ground_distance", "trace_start_offset", "sole_offset", "anti_clip" } },
	{ id = "legs", title = "Legs & feet", icon = "icon16/user.png",
		blurb = "How planted feet hold on and how they turn to the ground.",
		keys = { "foot_rotation_scale", "rotation_smoothing", "lock_strength", "release_speed", "stabilize_idle", "idle_velocity", "leg_length" } },
	{ id = "stairs", title = "Stairs", icon = "icon16/arrow_up.png",
		blurb = "One foot per tread, the way people walk up and down stairs.",
		keys = { "stair_stepper", "stair_treads_per_step", "stair_max_cadence", "stair_step_lift", "stair_step_min_height", "stair_step_max_height", "moving_surface_max_speed" } },
	{ id = "body", title = "Body", icon = "icon16/user_go.png",
		blurb = "How low the body goes to keep both feet on the ground.",
		keys = { "smoothing", "lean_enabled", "uneven_drop_scale", "extra_body_drop", "extra_body_drop_uneven", "max_body_drop" } },
	{ id = "auto", title = "Automation", icon = "icon16/wand.png",
		blurb = "What the addon works out on its own for each model.",
		keys = { "auto_model_detect", "dynamic_sole" } },
	{ id = "perf", title = "Performance", icon = "icon16/computer.png",
		blurb = "Only on this computer: how much work goes into other players.",
		client = { "others", "max_distance", "lod_distance" } },
	{ id = "presets", title = "Presets", icon = "icon16/disk.png" },
	{ id = "diag", title = "Diagnostics", icon = "icon16/bug.png" },
	{ id = "about", title = "About", icon = "icon16/information.png" },
}
IKFoot.MenuPages = PAGES

local QUICK_KEYS = { "enabled", "stair_stepper", "lean_enabled", "auto_model_detect", "debug" }

-- style presets: absolute, every tunable goes back to its default first.
-- on/off switches, the debug overlay and model specific values stay as they are
local STYLE_KEYS = {}
for _, entry in ipairs(ENTRIES) do
	if entry.type ~= "bool" and entry.key ~= "debug" and entry.key ~= "leg_length" and entry.key ~= "sole_offset" then
		STYLE_KEYS[#STYLE_KEYS + 1] = entry.key
	end
end

local STYLES = {
	{ name = "Default", desc = "The balanced setup the addon ships with.", values = {} },
	{ name = "Subtle", desc = "Less crouch and foot tilt, softer motion.",
		values = { foot_rotation_scale = 0.5, extra_body_drop = 0.2, extra_body_drop_uneven = 0.8, uneven_drop_scale = 0.1, smoothing = 12, stair_step_lift = 2 } },
	{ name = "Responsive", desc = "Quicker reactions, feet stick harder.",
		values = { smoothing = 26, rotation_smoothing = 32, lock_strength = 1.1, release_speed = 80 } },
	{ name = "Grounded", desc = "Feet flat on slopes, deeper knees on rough ground.",
		values = { foot_rotation_scale = 1, extra_body_drop_uneven = 1.8, uneven_drop_scale = 0.25, stair_step_lift = 3.5 } },
}
IKFoot.MenuStyles = STYLES

local function StyleValue(style, key)
	local v = style.values[key]
	if v ~= nil then return v end
	return DefaultValue(BY_KEY[key])
end

local function StyleActive(style)
	for _, key in ipairs(STYLE_KEYS) do
		local entry = BY_KEY[key]
		local current = CvarValue(entry)
		if current == nil or math.abs(current - StyleValue(style, key)) > 0.5 * 10 ^ -(entry.decimals or 2) then
			return false
		end
	end
	return true
end

local function ApplyStyle(style)
	for _, key in ipairs(STYLE_KEYS) do
		SetValue(BY_KEY[key], StyleValue(style, key))
	end
	Notify("Style \"" .. style.name .. "\" applied")
end

-- ---------------------------------------------------------------------
-- saved presets (data/ik_foot_presets.txt: { name = { cvar = value } })
-- ---------------------------------------------------------------------

local PRESETS = {}

-- every setting the menu shows: the synced config AND this client's own
-- preferences (performance, diagnostics). "reset all" and the presets walk
-- this list, so the client-only settings are reset and saved too
local ALL_SPECS = {}
for _, entry in ipairs(ENTRIES) do ALL_SPECS[#ALL_SPECS + 1] = entry end
do
	local keys = {}
	for key in pairs(CLIENT_SPECS) do keys[#keys + 1] = key end
	table.sort(keys) -- pairs order is random, a reset should not be
	for _, key in ipairs(keys) do ALL_SPECS[#ALL_SPECS + 1] = CLIENT_SPECS[key] end
end

local OWN_CVARS = {}
for _, spec in ipairs(ALL_SPECS) do OWN_CVARS[spec.cvar] = spec end

-- refilled in place, never replaced: the pages hold this exact table. hand
-- them a new one and they keep showing the old presets forever
local function LoadPresets()
	local json = file.Exists(PRESET_FILE, "DATA") and file.Read(PRESET_FILE, "DATA")
	local decoded = json and util.JSONToTable(json)
	local fresh = {}
	if istable(decoded) then
		for name, preset in pairs(decoded) do fresh[name] = preset end
	end
	for name in pairs(PRESETS) do PRESETS[name] = nil end
	for name, preset in pairs(fresh) do PRESETS[name] = preset end
end

local function SavePresets()
	file.Write(PRESET_FILE, util.TableToJSON(PRESETS, true))
end

local function CurrentSettings()
	local settings = {}
	for _, spec in ipairs(ALL_SPECS) do
		local value = CvarValue(spec)
		if value ~= nil then settings[spec.cvar] = value end
	end
	return settings
end

-- only the addon's own cvars. a preset is a json file anybody can edit, it
-- does not get to run sv_cheats 1 on your behalf
local function ApplySettings(settings)
	for name, value in pairs(settings) do
		local entry = OWN_CVARS[name]
		if entry and GetConVar(name) and (isnumber(value) or isbool(value) or isstring(value)) then
			if entry.type == "bool" then
				RunConsoleCommand(name, tobool(value) and "1" or "0")
			else
				RunConsoleCommand(name, tostring(IKFoot.Config.ClampNumber(entry, value)))
			end
		end
	end
end

local function SortedPresetNames()
	local names = {}
	for name in pairs(PRESETS) do names[#names + 1] = name end
	table.sort(names, function(a, b) return string.lower(a) < string.lower(b) end)
	return names
end

-- ---------------------------------------------------------------------
-- live status
-- ---------------------------------------------------------------------

-- "good" / "warn" / "bad" / "off", text
local function IKStatus()
	local ply = LocalPlayer()
	local RT = Runtime()
	if not IsValid(ply) or not RT then return "warn", "Waiting for your player" end
	local cv = GetConVar("ik_foot")
	if cv and not cv:GetBool() then return "off", "Turned off" end
	if not ply:Alive() then return "warn", "Paused while dead" end
	-- the ik gave up on this model (the console has the gory details). checked
	-- before "not drawn", or that's what you'd see and go hunt the wrong bug
	if Data(ply).gaveUpModel and Data(ply).gaveUpModel == ply:GetModel() then
		return "bad", "Stopped after repeated errors - Reset character to retry"
	end
	local bones = Data(ply).bones
	if bones and not bones.valid then return "bad", "This model has no usable leg bones" end
	if RT.CanManipulateBones and not RT.CanManipulateBones(ply) then return "warn", "Paused (vehicle, noclip or ladder)" end
	if not Data(ply).result or FrameNumber() - (Data(ply).resultFrame or 0) > 2 then
		return "warn", "Waiting: your model is not drawn (first person?)"
	end
	return "good", "Active"
end

local function StatusColor(kind)
	return (kind == "good" and C.good) or (kind == "bad" and C.bad) or (kind == "off" and C.off) or C.warn
end

-- a few readable lines about what the ik is doing right now
local function StatusLines()
	local ply = LocalPlayer()
	if not IsValid(ply) then return {} end
	local lines = {}
	local bones = Data(ply).bones
	lines[#lines + 1] = "Model: " .. (string.GetFileFromFilename(ply:GetModel() or "") or "?")
	if bones and bones.valid then
		lines[#lines + 1] = string.format("Bones: %d   foot followers (shoes): %d   extra body roots: %d",
			bones.boneCount or 0, #(bones.followers or {}), #(bones.auxRoots or {}))
	end
	local res = Data(ply).result
	local d = res and res.debug
	if d then
		local ri = d.restInfo or {}
		lines[#lines + 1] = string.format("Ankle height (REST H): %.2f   model: %s", ri.value or 0,
			ri.expected and string.format("%.2f", ri.expected) or "unknown")
		lines[#lines + 1] = string.format("Body lowered by %.1f   limited by: %s", res.bodyDrop or 0, tostring(d.dropLimiter))
		lines[#lines + 1] = string.format("Stairs: %s   %d%% stepping   %s tread(s) per step",
			d.stairMode and "yes" or "no", math.floor((d.stairBlend or 0) * 100 + 0.5), tostring(d.treadsPerStep or 0))
		lines[#lines + 1] = string.format("Leg %.1f units, scale %.2f, speed %.0f", d.measuredLeg or 0, d.modelScale or 1, d.velocity2D or 0)
	end
	return lines
end

-- for the other parts of the menu
G.Runtime = Runtime
G.NoPaint = NoPaint
G.Margin = Margin
G.HoveredWithin = HoveredWithin
G.LerpColor = LerpColor
G.Icon = Icon
G.Notify = Notify
G.CvarValue = CvarValue
G.DefaultValue = DefaultValue
G.IsDefault = IsDefault
G.SetValue = SetValue
G.FormatValue = FormatValue
G.Tooltip = Tooltip
G.StyleValue = StyleValue
G.StyleActive = StyleActive
G.ApplyStyle = ApplyStyle
G.LoadPresets = LoadPresets
G.SavePresets = SavePresets
G.CurrentSettings = CurrentSettings
G.ApplySettings = ApplySettings
G.SortedPresetNames = SortedPresetNames
G.IKStatus = IKStatus
G.StatusColor = StatusColor
G.StatusLines = StatusLines
G.OPEN_MENU_NET = OPEN_MENU_NET
G.PRESET_FILE = PRESET_FILE
G.ENTRIES = ENTRIES
G.BY_KEY = BY_KEY
G.C = C
G.materials = materials
G.CLIENT_SPECS = CLIENT_SPECS
G.PAGES = PAGES
G.QUICK_KEYS = QUICK_KEYS
G.STYLE_KEYS = STYLE_KEYS
G.STYLES = STYLES
G.PRESETS = PRESETS
G.ALL_SPECS = ALL_SPECS
G.OWN_CVARS = OWN_CVARS
