if SERVER then return end

if not IKFoot or not IKFoot.Config then
	include("ik_foot/shared/sh_ik_foot_config.lua")
end

if not IKFoot or not IKFoot.Config then return end

-- =====================================================================
-- settings menu: ik_foot_menu, !ikfoot / /ikfoot, spawn menu > Utilities
-- =====================================================================
-- this file is the window and the ways to open it. the rest lives in
-- lua/ik_foot/client/gui/: base (look, settings, styles, presets, status),
-- controls (rows, sliders, cards) and pages (one builder per page)

include("ik_foot/client/gui/cl_gui_base.lua")
include("ik_foot/client/gui/cl_gui_controls.lua")
include("ik_foot/client/gui/cl_gui_pages.lua")

local G = IKFoot.GUI
local NoPaint = G.NoPaint
local Icon = G.Icon
local IKStatus = G.IKStatus
local StatusColor = G.StatusColor
local OPEN_MENU_NET = G.OPEN_MENU_NET
local C = G.C
local PAGES = G.PAGES
local StyleEntry = G.StyleEntry
local CategoryPage = G.CategoryPage
local Build = G.Build

-- ---------------------------------------------------------------------
-- window
-- ---------------------------------------------------------------------

local PANEL
local lastPage = "quick"

local function NewFrame()
	local w = math.min(980, ScrW() - 40)
	local h = math.min(680, ScrH() - 40)
	local frame = vgui.Create("DFrame")
	frame:SetSize(w, h)
	frame:Center()
	frame:SetTitle("")
	frame:ShowCloseButton(false)
	frame:SetDraggable(true)
	frame:SetSizable(false)
	frame:DockPadding(0, 0, 0, 0)
	frame:MakePopup()
	frame.Paint = function(_, pw, ph)
		draw.RoundedBox(10, 0, 0, pw, ph, C.bg)
	end
	return frame
end

-- header: title, version, live status pill, close button. it also drags the
-- window: it covers the frame's own drag strip
local function BuildHeader(frame)
	local header = vgui.Create("DPanel", frame)
	header:Dock(TOP)
	header:SetTall(58)
	header.status, header.statusText = IKStatus()
	header.nextUpdate = 0
	header.Think = function(self)
		if self.dragX then
			local x = math.Clamp(gui.MouseX() - self.dragX, 0, ScrW() - frame:GetWide())
			local y = math.Clamp(gui.MouseY() - self.dragY, 0, ScrH() - frame:GetTall())
			frame:SetPos(x, y)
		end
		if RealTime() < self.nextUpdate then return end
		self.nextUpdate = RealTime() + 0.25
		self.status, self.statusText = IKStatus()
	end
	header.OnMousePressed = function(self, code)
		if code ~= MOUSE_LEFT then return end
		local fx, fy = frame:GetPos()
		self.dragX, self.dragY = gui.MouseX() - fx, gui.MouseY() - fy
		self:MouseCapture(true)
	end
	header.OnMouseReleased = function(self)
		self.dragX, self.dragY = nil, nil
		self:MouseCapture(false)
	end
	header.Paint = function(self, pw, ph)
		draw.RoundedBoxEx(10, 0, 0, pw, ph, C.header, true, true, false, false)
		surface.SetMaterial(Icon("icon16/user_go.png"))
		surface.SetDrawColor(255, 255, 255, 255)
		surface.DrawTexturedRect(20, ph * 0.5 - 8, 16, 16)
		draw.SimpleText("IK Foot System", "IKFoot.Title", 46, ph * 0.5 - 1, C.text, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		surface.SetFont("IKFoot.Title")
		local tw = surface.GetTextSize("IK Foot System")
		draw.SimpleText("v" .. (IKFoot.VERSION or "?") .. "  " .. (IKFoot.BUILD or ""), "IKFoot.Small", 56 + tw, ph * 0.5 + 2, C.muted, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		-- status pill
		surface.SetFont("IKFoot.Small")
		local sw = surface.GetTextSize(self.statusText)
		local px = pw - 60 - sw - 34
		draw.RoundedBox(13, px, ph * 0.5 - 13, sw + 34, 26, C.row)
		draw.RoundedBox(5, px + 12, ph * 0.5 - 5, 10, 10, StatusColor(self.status))
		draw.SimpleText(self.statusText, "IKFoot.Small", px + 28, ph * 0.5, C.text, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		surface.SetDrawColor(C.line)
		surface.DrawLine(0, ph - 1, pw, ph - 1)
	end

	local close = vgui.Create("DButton", header)
	close:SetText("")
	close:Dock(RIGHT)
	close:DockMargin(0, 14, 14, 14)
	close:SetWide(30)
	close.Paint = function(self, pw, ph)
		if self:IsHovered() then draw.RoundedBox(6, 0, 0, pw, ph, C.bad) end
		surface.SetDrawColor(C.text)
		local m = 10
		surface.DrawLine(m, m, pw - m, ph - m)
		surface.DrawLine(pw - m, m, m, ph - m)
		return true
	end
	close.DoClick = function() frame:Close() end
	return header
end

local function BuildSidebar(frame)
	local side = vgui.Create("DPanel", frame)
	side:Dock(LEFT)
	side:SetWide(196)
	side:DockPadding(10, 12, 10, 12)
	side.Paint = function(_, pw, ph)
		draw.RoundedBoxEx(10, 0, 0, pw, ph, C.side, false, false, true, false)
	end
	return side
end

local function StyleScrollBar(scroll)
	local bar = scroll:GetVBar()
	if not IsValid(bar) then return end
	bar:SetWide(8)
	bar.Paint = NoPaint
	if IsValid(bar.btnUp) then bar.btnUp.Paint = function() return true end end
	if IsValid(bar.btnDown) then bar.btnDown.Paint = function() return true end end
	if IsValid(bar.btnGrip) then
		bar.btnGrip.Paint = function(_, pw, ph)
			draw.RoundedBox(4, 0, 0, pw, ph, C.line)
			return true
		end
	end
end

-- content: search on top, the page below
local function BuildBody(frame)
	local body = vgui.Create("DPanel", frame)
	body:Dock(FILL)
	body:DockPadding(16, 12, 16, 12)
	body.Paint = NoPaint

	local search = vgui.Create("DTextEntry", body)
	search:Dock(TOP)
	search:SetTall(32)
	search:DockMargin(0, 0, 0, 12)
	search.placeholder = "Search settings..."
	search:SetUpdateOnType(true)
	StyleEntry(search)

	local scroll = vgui.Create("DScrollPanel", body)
	scroll:Dock(FILL)
	StyleScrollBar(scroll)
	return search, scroll
end

local function SearchQuery(search)
	return string.Trim(search:GetValue() or "")
end

-- a broken page says so (and how to report it) instead of staying blank
local function ShowPageError(scroll, id, err)
	ErrorNoHalt("[IK Foot] menu page '" .. tostring(id) .. "' failed: " .. tostring(err) .. "\n")
	scroll:Clear()
	local msg = vgui.Create("DLabel", scroll)
	msg:Dock(TOP)
	msg:SetTall(260)
	msg:SetWrap(true)
	msg:SetContentAlignment(7)
	msg:SetFont("IKFoot.Small")
	msg:SetTextColor(C.bad)
	msg:SetText("This page could not be built. Please send this text (also in the console) to the addon author:\n\n"
		.. string.sub(tostring(err), 1, 900))
end

-- view = { current = page id, search = text entry, scroll = scroll panel }
local function ShowPage(view, id)
	view.current = id
	lastPage = id
	local scroll = view.scroll
	scroll:Clear()
	local query = SearchQuery(view.search)
	local ok, err = xpcall(function()
		if query ~= "" then
			Build.search(scroll, nil, query)
			return
		end
		for _, page in ipairs(PAGES) do
			if page.id == id then
				local builder = Build[id] or CategoryPage
				if builder == CategoryPage then CategoryPage(page, scroll) else builder(scroll, page) end
			end
		end
	end, debug.traceback)
	if not ok then ShowPageError(scroll, id, err) end
	scroll:InvalidateLayout()
end

local function AddNavButton(side, view, page)
	local nav = vgui.Create("DButton", side)
	nav:Dock(TOP)
	nav:DockMargin(0, 0, 0, 4)
	nav:SetTall(34)
	nav:SetText("")
	nav.Paint = function(self, pw, ph)
		local active = view.current == page.id and SearchQuery(view.search) == ""
		if active then
			draw.RoundedBox(7, 0, 0, pw, ph, C.accentSoft)
			draw.RoundedBox(2, 0, 8, 3, ph - 16, C.accent)
		elseif self:IsHovered() then
			draw.RoundedBox(7, 0, 0, pw, ph, C.row)
		end
		surface.SetMaterial(Icon(page.icon))
		surface.SetDrawColor(255, 255, 255, active and 255 or 200)
		surface.DrawTexturedRect(12, ph * 0.5 - 8, 16, 16)
		draw.SimpleText(page.title, "IKFoot.Body", 38, ph * 0.5, active and C.text or C.muted, TEXT_ALIGN_LEFT, TEXT_ALIGN_CENTER)
		return true
	end
	nav.DoClick = function()
		if SearchQuery(view.search) ~= "" then
			-- SetValue does nothing while the box has keyboard focus. derma being derma
			view.search:KillFocus()
			view.search:SetValue("")
		end
		ShowPage(view, page.id)
		surface.PlaySound("garrysmod/ui_click.wav")
	end
	return nav
end

local function CreateGUI()
	if IsValid(PANEL) then PANEL:Remove() end
	local frame = NewFrame()
	PANEL = frame
	BuildHeader(frame)
	local side = BuildSidebar(frame)
	local search, scroll = BuildBody(frame)

	local view = { current = lastPage, search = search, scroll = scroll }
	-- not "Rebuild": DScrollPanel already has one and it's the thing that sizes
	-- the canvas to the content. override it and every page is 24 px tall. ask
	-- me how I know
	scroll.ikRefresh = function() ShowPage(view, view.current) end
	search.OnValueChange = function() ShowPage(view, view.current) end
	for _, page in ipairs(PAGES) do AddNavButton(side, view, page) end

	ShowPage(view, view.current)
	return frame
end

IKFoot.OpenMenu = CreateGUI

net.Receive(OPEN_MENU_NET, function()
	if IKFoot and IKFoot.OpenMenu then IKFoot.OpenMenu() end
end)

concommand.Add("ik_foot_menu", function()
	IKFoot.OpenMenu()
end, nil, "IK Foot: open the settings menu")

hook.Add("PopulateToolMenu", "IKFoot_Menu", function()
	spawnmenu.AddToolMenuOption("Utilities", "User", "IKFoot", "IK Foot", "", "", function(panel)
		panel:ClearControls()
		panel:Help("Puts your character's feet on the ground: slopes, curbs and stairs one tread at a time.")
		panel:Button("Open the IK Foot menu", "ik_foot_menu")
		panel:CheckBox("Foot IK", "ik_foot")
		panel:CheckBox("Stair stepping", "ik_foot_stair_stepper")
		panel:CheckBox("Body lean", "ik_foot_lean")
		panel:CheckBox("IK on other players", "ik_foot_others")
		panel:NumSlider("Debug overlay (0 off, 1 basic, 2 detailed)", "ik_foot_debug", 0, 2, 0)
		panel:Help("Chat: !ikfoot or /ikfoot    Console: ik_foot_menu")
	end)
end)
