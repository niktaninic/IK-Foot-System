if SERVER then return end
if not IKFoot or not IKFoot.Config then return end

IKFoot.GUI = IKFoot.GUI or {}
local G = IKFoot.GUI

-- settings menu, part: the building blocks: toggle, slider, setting row, card, buttons
-- (window and entry point: lua/autorun/client/cl_ik_foot_gui.lua)

local NoPaint = G.NoPaint
local Margin = G.Margin
local HoveredWithin = G.HoveredWithin
local LerpColor = G.LerpColor
local Icon = G.Icon
local DefaultValue = G.DefaultValue
local IsDefault = G.IsDefault
local SetValue = G.SetValue
local FormatValue = G.FormatValue
local Tooltip = G.Tooltip
local C = G.C

-- ---------------------------------------------------------------------
-- controls
-- ---------------------------------------------------------------------

local function StyleEntry(entry)
	entry:SetFont("IKFoot.Small")
	entry.Paint = function(self, w, h)
		draw.RoundedBox(6, 0, 0, w, h, C.input)
		if self:HasFocus() then
			surface.SetDrawColor(C.accent)
			surface.DrawOutlinedRect(0, 0, w, h, 1)
		end
		self:DrawTextEntryText(C.text, C.accent, C.text)
		if self:GetValue() == "" and not self:HasFocus() and self.placeholder then
			draw.SimpleText(self.placeholder, "IKFoot.Small", 10, h * 0.5, C.muted, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		end
	end
end

local function FlatButton(parent, text, color, onClick, icon)
	local b = vgui.Create("DButton", parent)
	b:SetText("")
	b.Paint = function(self, w, h)
		local base = color or C.line
		local col = self:IsHovered() and LerpColor(0.25, base, C.white) or base
		if self:GetDisabled() then col = C.row end
		draw.RoundedBox(7, 0, 0, w, h, col)
		local x = w * 0.5
		if icon then
			surface.SetFont("IKFoot.Small")
			local tw = surface.GetTextSize(text)
			x = (w - tw - 20) * 0.5 + 20
			surface.SetMaterial(Icon(icon))
			surface.SetDrawColor(255, 255, 255, 255)
			surface.DrawTexturedRect(x - 20, h * 0.5 - 8, 16, 16)
			draw.SimpleText(text, "IKFoot.Small", x, h * 0.5, C.text, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		else
			draw.SimpleText(text, "IKFoot.Small", x, h * 0.5, C.text, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
		end
		return true
	end
	b.DoClick = function(self)
		surface.PlaySound("garrysmod/ui_click.wav")
		if onClick then onClick(self) end
	end
	return b
end

local function Toggle(parent, cvarName)
	local b = vgui.Create("DButton", parent)
	b:SetText("")
	local cv = GetConVar(cvarName)
	b.anim = (cv and cv:GetBool()) and 1 or 0
	b.Paint = function(self, w, h)
		local c = GetConVar(cvarName)
		local on = c and c:GetBool()
		self.anim = Lerp(math.min(FrameTime() * 14, 1), self.anim, on and 1 or 0)
		draw.RoundedBox(h * 0.5, 0, 0, w, h, LerpColor(self.anim, self:IsHovered() and C.lineHover or C.line, C.accent))
		local d = h - 6
		draw.RoundedBox(d * 0.5, 3 + (w - d - 6) * self.anim, 3, d, d, C.white)
		return true
	end
	b.DoClick = function()
		local c = GetConVar(cvarName)
		RunConsoleCommand(cvarName, (c and c:GetBool()) and "0" or "1")
		surface.PlaySound("garrysmod/ui_click.wav")
	end
	return b
end

-- one button per value, the current one highlighted
local function Segmented(parent, cvarName, options)
	local p = vgui.Create("DPanel", parent)
	p.Paint = function(_, w, h) draw.RoundedBox(7, 0, 0, w, h, C.line) end
	local buttons = {}
	for i, opt in ipairs(options) do
		local b = vgui.Create("DButton", p)
		b:SetText("")
		b.Paint = function(self, w, h)
			local c = GetConVar(cvarName)
			local selected = c and c:GetInt() == opt.value
			if selected then
				draw.RoundedBox(6, 2, 2, w - 4, h - 4, C.accent)
			elseif self:IsHovered() then
				draw.RoundedBox(6, 2, 2, w - 4, h - 4, C.lineHover)
			end
			draw.SimpleText(opt.label, "IKFoot.Small", w * 0.5, h * 0.5, selected and C.white or C.text, TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
			return true
		end
		b.DoClick = function()
			RunConsoleCommand(cvarName, tostring(opt.value))
			surface.PlaySound("garrysmod/ui_click.wav")
		end
		buttons[i] = b
	end
	p.PerformLayout = function(_, w, h)
		local bw = w / #buttons
		for i, b in ipairs(buttons) do
			b:SetPos(math.floor((i - 1) * bw), 0)
			b:SetSize(math.floor(bw), h)
		end
	end
	return p
end

local function Slider(parent, spec)
	local s = vgui.Create("DNumSlider", parent)
	s:SetText("")
	s:SetMin(spec.min)
	s:SetMax(spec.max)
	s:SetDecimals(spec.decimals or 2)
	s:SetConVar(spec.cvar)
	local cv = GetConVar(spec.cvar)
	if cv then s:SetValue(cv:GetFloat()) end
	-- the row shows the name, the slider only needs its track and number box
	if IsValid(s.Label) then s.Label:SetVisible(false) end
	s.PerformLayout = function(self)
		if IsValid(self.Label) then self.Label:SetWide(0) end
	end
	if IsValid(s.TextArea) then
		s.TextArea:SetWide(62)
		StyleEntry(s.TextArea)
	end
	local track = s.Slider
	if IsValid(track) then
		track.Paint = function(self, w, h)
			local x0, x1 = 7, w - 7
			draw.RoundedBox(2, x0, h * 0.5 - 2, x1 - x0, 4, C.line)
			draw.RoundedBox(2, x0, h * 0.5 - 2, (x1 - x0) * math.Clamp(self:GetSlideX(), 0, 1), 4, C.accent)
		end
		if IsValid(track.Knob) then
			track.Knob:SetSize(14, 14)
			track.Knob.Paint = function(self, w, h)
				draw.RoundedBox(w * 0.5, 0, 0, w, h, (self:IsHovered() or self:IsDown()) and C.white or C.knob)
				return true
			end
		end
	end
	return s
end

local DEBUG_OPTIONS = { { value = 0, label = "Off" }, { value = 1, label = "Basic" }, { value = 2, label = "Detailed" } }

-- one setting: name, explanation, control, "back to default" button. a blue
-- bar on the left marks values that differ from the default
local function SettingRow(parent, spec)
	local isBool = spec.type == "bool"
	local isChoice = spec.key == "debug"
	local row = vgui.Create("DPanel", parent)
	row:Dock(TOP)
	Margin(row, 0, 0, 0, 6)
	row:SetTall((isBool or isChoice) and 64 or 92)
	row:SetTooltip(Tooltip(spec))
	row.Paint = function(self, w, h)
		draw.RoundedBox(8, 0, 0, w, h, HoveredWithin(self) and C.rowHover or C.row)
		if not IsDefault(spec) then draw.RoundedBox(2, 0, 12, 3, h - 24, C.accent) end
	end

	local title = vgui.Create("DLabel", row)
	title:SetFont("IKFoot.Body")
	title:SetTextColor(C.text)
	title:SetText(spec.label or spec.desc or spec.cvar)

	local help = vgui.Create("DLabel", row)
	help:SetFont("IKFoot.Small")
	help:SetTextColor(C.muted)
	help:SetText(spec.help or "")
	help:SetWrap(true)
	help:SetContentAlignment(7)

	local reset = vgui.Create("DButton", row)
	reset:SetText("")
	reset:SetSize(22, 22)
	reset:SetTooltip("Back to the default (" .. FormatValue(spec, DefaultValue(spec)) .. ")")
	reset.Paint = function(self, w, h)
		if self:IsHovered() then draw.RoundedBox(6, 0, 0, w, h, C.lineHover) end
		surface.SetMaterial(Icon("icon16/arrow_undo.png"))
		surface.SetDrawColor(255, 255, 255, self:IsHovered() and 255 or 170)
		surface.DrawTexturedRect(w * 0.5 - 8, h * 0.5 - 8, 16, 16)
		return true
	end
	reset.DoClick = function()
		SetValue(spec, DefaultValue(spec))
		surface.PlaySound("garrysmod/ui_click.wav")
	end
	reset.Think = function(self)
		local show = not IsDefault(spec)
		if self:IsVisible() ~= show then self:SetVisible(show) end
	end

	local control
	if isChoice then
		control = Segmented(row, spec.cvar, DEBUG_OPTIONS)
	elseif isBool then
		control = Toggle(row, spec.cvar)
	else
		control = Slider(row, spec)
	end

	row.PerformLayout = function(_, w, h)
		local pad = 14
		local controlW = (isChoice and 216) or (isBool and 46) or 0
		local textW = w - pad * 2 - controlW - 34
		title:SetPos(pad, 9)
		title:SetSize(textW, 20)
		help:SetPos(pad, 30)
		help:SetSize(textW, 30)
		if isChoice then
			control:SetPos(w - pad - controlW, math.floor((h - 28) * 0.5))
			control:SetSize(controlW, 28)
			reset:SetPos(w - pad - controlW - 30, math.floor((h - 22) * 0.5))
		elseif isBool then
			control:SetPos(w - pad - controlW, math.floor((h - 24) * 0.5))
			control:SetSize(controlW, 24)
			reset:SetPos(w - pad - controlW - 30, math.floor((h - 22) * 0.5))
		else
			control:SetPos(pad - 6, h - 32)
			control:SetSize(w - pad * 2 + 6, 24)
			reset:SetPos(w - pad - 22, 8)
		end
	end
	return row
end

local function Card(parent, title, subtitle)
	local card = vgui.Create("DPanel", parent)
	card:Dock(TOP)
	Margin(card, 0, 0, 0, 12)
	card.ikPad = { 14, title and (subtitle and 58 or 40) or 14, 14, 8 }
	card:DockPadding(card.ikPad[1], card.ikPad[2], card.ikPad[3], card.ikPad[4])
	card.Paint = function(_, w, h)
		draw.RoundedBox(10, 0, 0, w, h, C.card)
		if title then draw.SimpleText(title, "IKFoot.H2", 14, 12, C.text) end
		if subtitle then draw.SimpleText(subtitle, "IKFoot.Small", 14, 34, C.muted) end
	end
	return card
end

-- a card's height from its docked children (they all have fixed heights)
local function FitCard(card)
	local pad = card.ikPad or { 0, 0, 0, 0 }
	local h = pad[2] + pad[4]
	for _, child in ipairs(card:GetChildren()) do
		local m = child.ikMargin or { 0, 0, 0, 0 }
		h = h + child:GetTall() + m[2] + m[4]
	end
	card:SetTall(h)
	return card
end

local function TextLine(parent, text, font, color, tall)
	local l = vgui.Create("DLabel", parent)
	l:Dock(TOP)
	l:SetTall(tall or 20)
	l:SetFont(font or "IKFoot.Small")
	l:SetTextColor(color or C.muted)
	l:SetText(text)
	l:SetWrap(true)
	l:SetContentAlignment(7)
	return l
end

-- a panel that redraws a list of lines from fn() a few times a second
local function LiveLines(parent, fn, count)
	local p = vgui.Create("DPanel", parent)
	p:Dock(TOP)
	p:SetTall(count * 20 + 4)
	p.lines = fn()
	p.nextUpdate = 0
	p.Think = function(self)
		if RealTime() < self.nextUpdate then return end
		self.nextUpdate = RealTime() + 0.3
		self.lines = fn()
	end
	p.Paint = function(self)
		for i, line in ipairs(self.lines) do
			draw.SimpleText(line, "IKFoot.Small", 0, (i - 1) * 20 + 2, C.text)
		end
	end
	return p
end

local function ButtonGrid(parent, columns, buttons)
	local grid = vgui.Create("DPanel", parent)
	grid:Dock(TOP)
	Margin(grid, 0, 4, 0, 4)
	local rows = math.ceil(#buttons / columns)
	grid:SetTall(rows * 40 - 6)
	grid.Paint = NoPaint
	local panels = {}
	for i, def in ipairs(buttons) do
		panels[i] = FlatButton(grid, def[1], def[2], def[3], def[4])
		if def[5] then panels[i]:SetTooltip(def[5]) end
	end
	grid.PerformLayout = function(_, w)
		local bw = (w - (columns - 1) * 8) / columns
		for i, b in ipairs(panels) do
			local col, r = (i - 1) % columns, math.floor((i - 1) / columns)
			b:SetPos(math.floor(col * (bw + 8)), r * 40)
			b:SetSize(math.floor(bw), 34)
		end
	end
	return grid
end

-- for the other parts of the menu
G.StyleEntry = StyleEntry
G.FlatButton = FlatButton
G.Toggle = Toggle
G.Segmented = Segmented
G.Slider = Slider
G.SettingRow = SettingRow
G.Card = Card
G.FitCard = FitCard
G.TextLine = TextLine
G.LiveLines = LiveLines
G.ButtonGrid = ButtonGrid
G.DEBUG_OPTIONS = DEBUG_OPTIONS
