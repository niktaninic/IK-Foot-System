if SERVER then return end
if not IKFoot or not IKFoot.Config then return end

IKFoot.GUI = IKFoot.GUI or {}
local G = IKFoot.GUI

-- settings menu, part: one builder per page of the menu
-- (window and entry point: lua/autorun/client/cl_ik_foot_gui.lua)

local Runtime = G.Runtime
local NoPaint = G.NoPaint
local Margin = G.Margin
local HoveredWithin = G.HoveredWithin
local Notify = G.Notify
local DefaultValue = G.DefaultValue
local SetValue = G.SetValue
local StyleActive = G.StyleActive
local ApplyStyle = G.ApplyStyle
local LoadPresets = G.LoadPresets
local SavePresets = G.SavePresets
local CurrentSettings = G.CurrentSettings
local ApplySettings = G.ApplySettings
local SortedPresetNames = G.SortedPresetNames
local IKStatus = G.IKStatus
local StatusColor = G.StatusColor
local StatusLines = G.StatusLines
local PRESET_FILE = G.PRESET_FILE
local BY_KEY = G.BY_KEY
local C = G.C
local CLIENT_SPECS = G.CLIENT_SPECS
local PAGES = G.PAGES
local QUICK_KEYS = G.QUICK_KEYS
local STYLES = G.STYLES
local PRESETS = G.PRESETS
local ALL_SPECS = G.ALL_SPECS
local StyleEntry = G.StyleEntry
local FlatButton = G.FlatButton
local SettingRow = G.SettingRow
local Card = G.Card
local FitCard = G.FitCard
local TextLine = G.TextLine
local LiveLines = G.LiveLines
local ButtonGrid = G.ButtonGrid

-- ---------------------------------------------------------------------
-- page builders
-- ---------------------------------------------------------------------

local Build = {}

local function SpecOf(key)
	return BY_KEY[key] or CLIENT_SPECS[key]
end

local function SettingsCard(parent, title, subtitle, keys)
	local card = Card(parent, title, subtitle)
	for _, key in ipairs(keys) do
		local spec = SpecOf(key)
		if spec then SettingRow(card, spec) end
	end
	return FitCard(card)
end

function Build.quick(scroll)
	SettingsCard(scroll, "Essentials", "The switches most people need.", QUICK_KEYS)

	local styles = Card(scroll, "Style", "A starting point for the feel. Only tuning values change, your switches stay.")
	local grid = vgui.Create("DPanel", styles)
	grid:Dock(TOP)
	grid:SetTall(math.ceil(#STYLES / 2) * 70 - 8)
	grid.Paint = NoPaint
	-- which style matches the current values, re-checked four times a second
	grid.active = {}
	grid.nextCheck = 0
	grid.Think = function(self)
		if RealTime() < self.nextCheck then return end
		self.nextCheck = RealTime() + 0.25
		for i, style in ipairs(STYLES) do self.active[i] = StyleActive(style) end
	end
	local tiles = {}
	for i, style in ipairs(STYLES) do
		local tile = vgui.Create("DButton", grid)
		tile:SetText("")
		tile.Paint = function(self, w, h)
			local active = grid.active[i]
			draw.RoundedBox(8, 0, 0, w, h, active and C.accentSoft or (self:IsHovered() and C.rowHover or C.row))
			if active then
				surface.SetDrawColor(C.accent)
				surface.DrawOutlinedRect(0, 0, w, h, 1)
			end
			draw.SimpleText(style.name .. (active and "  (current)" or ""), "IKFoot.Body", 12, 12, C.text)
			draw.SimpleText(style.desc, "IKFoot.Small", 12, 36, C.muted)
			return true
		end
		tile.DoClick = function() ApplyStyle(style) end
		tiles[i] = tile
	end
	grid.PerformLayout = function(_, w)
		local tw = (w - 8) / 2
		for i, tile in ipairs(tiles) do
			local col, r = (i - 1) % 2, math.floor((i - 1) / 2)
			tile:SetPos(math.floor(col * (tw + 8)), r * 70)
			tile:SetSize(math.floor(tw), 62)
		end
	end
	FitCard(styles)

	local status = Card(scroll, "Right now", nil)
	LiveLines(status, StatusLines, 6)
	FitCard(status)
end

local function CategoryPage(page, scroll)
	local keys = {}
	for _, key in ipairs(page.keys or page.client or {}) do keys[#keys + 1] = key end
	SettingsCard(scroll, page.title, page.blurb, keys)
end

function Build.auto(scroll, page)
	CategoryPage(page, scroll)
	local card = Card(scroll, "Your model", "What the addon measured on your current player model.")
	local info = TextLine(card, "Press \"Measure my model\" to see the numbers.", "IKFoot.Small", C.muted, 66)
	ButtonGrid(card, 2, {
		{ "Measure my model", C.line, function()
			local ply = LocalPlayer()
			if not IKFoot.MeasureModel or not IsValid(ply) then return end
			local suggested, err, m = IKFoot.MeasureModel(ply)
			if not suggested then
				info:SetText("Cannot measure this model: " .. tostring(err))
				return
			end
			info:SetText(string.format("%s\nleg %.1f units (%.1f + %.1f), scale %.2f, sole correction %+.2f\n%d bones, %d foot followers, %d extra body roots, root bone %s",
				string.GetFileFromFilename(m.model or "") or "?", m.legLength, m.upperLegLength, m.lowerLegLength, m.scale, m.soleOffset,
				m.boneCount or 0, m.followerCount or 0, m.auxRootCount or 0, tostring(m.rootBone)))
		end, "icon16/magnifier.png", "Measure the legs, feet and extra bones of your model" },
		{ "Re-detect and apply", C.line, function()
			local ply = LocalPlayer()
			if IKFoot.AutoApplyModelSettings and IsValid(ply) then IKFoot.AutoApplyModelSettings(ply) end
		end, "icon16/wand.png", "Measure the model again and apply the automatic settings" },
	})
	FitCard(card)
end

function Build.perf(scroll, page)
	CategoryPage(page, scroll)
	local card = Card(scroll, "Good to know", nil)
	TextLine(card, "Your own character always gets the IK. These settings only change what this computer does for other players; they are not sent to the server.", "IKFoot.Small", C.muted, 40)
	FitCard(card)
end

function Build.presets(scroll)
	LoadPresets()
	local card = Card(scroll, "Save the current settings", "Presets are stored in garrysmod/data/" .. PRESET_FILE .. ".")
	local bar = vgui.Create("DPanel", card)
	bar:Dock(TOP)
	bar:SetTall(32)
	bar.Paint = NoPaint
	local name = vgui.Create("DTextEntry", bar)
	name:Dock(FILL)
	name:DockMargin(0, 0, 8, 0)
	name.placeholder = "Preset name..."
	StyleEntry(name)
	local listCard
	local function Refresh() if IsValid(scroll) and scroll.ikRefresh then scroll.ikRefresh() end end
	local save = FlatButton(bar, "Save", C.accent, function()
		local value = string.Trim(name:GetValue() or "")
		if value == "" then
			Notify("Give the preset a name first", NOTIFY_ERROR)
			return
		end
		local existed = PRESETS[value] ~= nil
		PRESETS[value] = CurrentSettings()
		SavePresets()
		Notify(string.format("Preset \"%s\" %s", value, existed and "updated" or "saved"))
		Refresh()
	end, "icon16/disk.png")
	save:Dock(RIGHT)
	save:SetWide(110)
	name.OnEnter = function() save:DoClick() end
	FitCard(card)

	listCard = Card(scroll, "Saved presets", nil)
	local names = SortedPresetNames()
	if #names == 0 then
		TextLine(listCard, "No presets yet. Save your current setup to create one.", "IKFoot.Small", C.muted, 24)
	end
	for _, presetName in ipairs(names) do
		local row = vgui.Create("DPanel", listCard)
		row:Dock(TOP)
		Margin(row, 0, 0, 0, 6)
		row:SetTall(42)
		row.Paint = function(self, w, h)
			draw.RoundedBox(8, 0, 0, w, h, HoveredWithin(self) and C.rowHover or C.row)
			draw.SimpleText(presetName, "IKFoot.Body", 14, h * 0.5, C.text, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		end
		local del = FlatButton(row, "Delete", C.bad, function()
			PRESETS[presetName] = nil
			SavePresets()
			Notify(string.format("Preset \"%s\" deleted", presetName))
			Refresh()
		end)
		del:Dock(RIGHT)
		del:DockMargin(0, 6, 6, 6)
		del:SetWide(80)
		local load = FlatButton(row, "Load", C.accent, function()
			ApplySettings(PRESETS[presetName] or {})
			Notify(string.format("Preset \"%s\" loaded", presetName))
		end)
		load:Dock(RIGHT)
		load:DockMargin(0, 6, 6, 6)
		load:SetWide(80)
	end
	FitCard(listCard)

	local reset = Card(scroll, "Start over", nil)
	ButtonGrid(reset, 2, {
		{ "Reset all settings to defaults", C.line, function()
			for _, spec in ipairs(ALL_SPECS) do SetValue(spec, DefaultValue(spec)) end
			Notify("All settings back to their defaults")
		end, "icon16/arrow_undo.png" },
	})
	FitCard(reset)
end

function Build.diag(scroll)
	local status = Card(scroll, "Status", nil)
	local headline = vgui.Create("DPanel", status)
	headline:Dock(TOP)
	headline:SetTall(26)
	headline.Paint = function(_, w, h)
		local kind, text = IKStatus()
		draw.RoundedBox(5, 0, 7, 12, 12, StatusColor(kind))
		draw.SimpleText(text, "IKFoot.Body", 20, h * 0.5, C.text, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
	end
	LiveLines(status, function()
		local lines = StatusLines()
		local RT = Runtime()
		local diag = RT and RT.Diag
		if diag then
			local e = diag.events and diag.events[#diag.events]
			lines[#lines + 1] = e and string.format("Last event: %s %s (%.0f s ago)", e.kind, e.side or "", RealTime() - (e.t_last or e.t or 0))
				or "No unusual events recorded"
			if diag.capture then
				lines[#lines + 1] = string.format("Recording: %.0f s left", math.max((diag.capture.stopAt or 0) - RealTime(), 0))
			end
		end
		return lines
	end, 8)
	FitCard(status)

	local overlay = Card(scroll, "Overlay", "Shows what the IK does on your character (third person).")
	SettingRow(overlay, BY_KEY.debug)
	FitCard(overlay)

	local tools = Card(scroll, "Reports", "Files are written to garrysmod/data/ik_foot/ - attach them to a bug report.")
	ButtonGrid(tools, 2, {
		{ "Print report to console", C.line, function() RunConsoleCommand("ik_foot_diag") Notify("Report printed to the console") end,
			"icon16/page_white_text.png", "ik_foot_diag: a short summary with likely causes" },
		{ "Save a dump", C.line, function() RunConsoleCommand("ik_foot_dump") Notify("Dump saved to data/ik_foot/") end,
			"icon16/disk.png", "ik_foot_dump: everything the IK knows right now plus the last ~10 s" },
		{ "Record 10 seconds", C.line, function() RunConsoleCommand("ik_foot_capture", "10") Notify("Recording 10 s") end,
			"icon16/control_play.png", "ik_foot_capture 10: record while you reproduce the problem" },
		{ "Record 10 s in detail", C.line, function() RunConsoleCommand("ik_foot_capture", "10", "detail") Notify("Recording 10 s in detail") end,
			"icon16/control_play_blue.png", "ik_foot_capture 10 detail: also bone angles and every ground trace" },
		{ "Stop recording", C.line, function() RunConsoleCommand("ik_foot_capture_stop") end,
			"icon16/control_stop.png", "ik_foot_capture_stop: save the running recording now" },
		{ "Reset character", C.bad, function()
			local ply = LocalPlayer()
			if IKFoot.HardReset and IsValid(ply) then IKFoot.HardReset(ply) Notify("IK state and model analysis reset") end
		end, "icon16/arrow_refresh.png", "Forget everything about your model and start fresh" },
	})
	FitCard(tools)

	SettingsCard(scroll, "Recording", nil, { "diag_history", "diag_print" })
end

function Build.about(scroll)
	local card = Card(scroll, "IK Foot System", string.format("Version %s, build %s", IKFoot.VERSION or "?", IKFoot.BUILD or "?"))
	TextLine(card, "Places your character's feet on the ground: slopes, curbs, stairs one tread at a time, shoes that stay on the feet.", "IKFoot.Small", C.text, 36)
	TextLine(card, "Created by nikt_ani_nic. Inspired by steamcommunity.com/sharedfiles/filedetails/?id=1605334558", "IKFoot.Small", C.muted, 22)
	FitCard(card)

	local cmds = Card(scroll, "Commands", nil)
	for _, line in ipairs({
		"ik_foot_menu  /  !ikfoot in chat - this menu",
		"ik_foot_debug 0/1/2 - overlay off / basic / detailed",
		"ik_foot_diag - short report in the console",
		"ik_foot_dump - save everything to data/ik_foot/",
		"ik_foot_capture 10 [detail] - record 10 seconds, ik_foot_capture_stop ends early",
		"ik_foot_hard_reset - forget your model and start fresh",
		"ik_foot_profile_model [lod|all] - time the first look at your model",
		"ik_foot_perf 10 - time the ik on every player for 10 seconds",
	}) do
		TextLine(cmds, line, "IKFoot.Mono", C.text, 22)
	end
	FitCard(cmds)
end

-- every setting whose name, explanation or console name contains the query
function Build.search(scroll, _, query)
	local q = string.lower(query)
	local matches = {}
	local function Consider(spec, where)
		local hay = string.lower((spec.label or "") .. " " .. (spec.help or "") .. " " .. spec.cvar .. " " .. where)
		if string.find(hay, q, 1, true) then matches[#matches + 1] = spec end
	end
	local seen = {}
	for _, page in ipairs(PAGES) do
		for _, key in ipairs(page.keys or page.client or {}) do
			local spec = SpecOf(key)
			if spec and not seen[spec] then seen[spec] = true Consider(spec, page.title) end
		end
	end
	for _, key in ipairs(QUICK_KEYS) do
		local spec = SpecOf(key)
		if spec and not seen[spec] then seen[spec] = true Consider(spec, "quick") end
	end
	for _, key in ipairs({ "diag_history", "diag_print" }) do
		local spec = SpecOf(key)
		if not seen[spec] then seen[spec] = true Consider(spec, "diagnostics") end
	end

	local card = Card(scroll, "Search", #matches == 0 and ("Nothing matches \"" .. query .. "\"")
		or string.format("%d setting(s) match \"%s\"", #matches, query))
	for _, spec in ipairs(matches) do SettingRow(card, spec) end
	FitCard(card)
end

-- for the other parts of the menu
G.SpecOf = SpecOf
G.SettingsCard = SettingsCard
G.CategoryPage = CategoryPage
G.Build = Build
