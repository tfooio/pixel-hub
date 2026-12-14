-- Native UI: the hub window drawn with the game's own UI kit (ReplicatedStorage.Client.UIKit: window, tabs, button, box, label, scroll).
-- It implements the part of Obsidian's API the modules use (Window:AddTab, Add{Left,Right}Groupbox, AddToggle/Slider/Dropdown/Input/Button/Label/Divider,
-- Options/Toggles, Library:Notify/Toggle/Show/Hide/Unload/OnUnload). Returns nil, reason when the kit is not as expected; ui.lua then uses Obsidian.
-- Option values are saved to Config/<user>/ui.json the moment they change (see flush/save below). Every widget, spend toggles included, restores its saved value (Spend is only a marker).
local Hub = ...
local Core = Hub.Core
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local LP = Players.LocalPlayer

local TITLE = string.upper(Hub.name or "Pixel Hub")
local W, H, TABS_W = 1000, 600, 200
local CX, CY = TABS_W + 44, 92 -- content area inside the panel
local CW, CH = W - CX - 28, H - CY - 28
local Z = 66 -- window is created at 60; its panel is 61, ribbon and close button 64 and 65

local function identity(n) if setthreadidentity then pcall(setthreadidentity, n) end end
local function gameRequire(inst) -- game modules need identity 2, UI work identity 8
    identity(2)
    local ok, res = pcall(require, inst)
    identity(8)
    if ok then return res end
    return nil, tostring(res)
end

local gui = LP.PlayerGui:WaitForChild("RollBrawl", 30)
local hud = gui and gui:WaitForChild("HUD", 30)
if not hud then return nil, "game HUD not found" end
local kitModule = RS:FindFirstChild("Client") and RS.Client:FindFirstChild("UIKit")
if not kitModule then return nil, "UIKit module not found" end
local UIKit, kitErr = gameRequire(kitModule)
if type(UIKit) ~= "table" then return nil, "UIKit did not load: " .. tostring(kitErr) end
-- Drift check: everything this file calls. A game update that renames one makes this fail visibly (log + Obsidian) instead of half drawing.
for _, n in { "window", "tabs", "button", "box", "label", "scroll", "open", "new", "stroke" } do
    if type(UIKit[n]) ~= "function" then return nil, "UIKit." .. n .. " is missing" end
end
for _, n in { "gold", "grey", "green", "red", "dim", "ink", "edge", "white", "panel2" } do
    if typeof(UIKit.C and UIKit.C[n]) ~= "Color3" then return nil, "UIKit.C." .. n .. " is missing" end
end
local C, new, FONT = UIKit.C, UIKit.new, UIKit.FONT
local hudScale = hud:FindFirstChildOfClass("UIScale")
local function scale() return hudScale and hudScale.Scale > 0 and hudScale.Scale or 1 end

local Library = { Options = {}, Toggles = {}, Unloaded = false, Native = true, ToggleKey = Enum.KeyCode.P }
local unloadFns, conns = {}, {}
local function connect(sig, fn) local c = sig:Connect(fn) table.insert(conns, c) return c end
function Library:OnUnload(fn) table.insert(unloadFns, fn) end

-- Saved option values ------------------------------------------------------------------------------------------------
local cfgPath = Core.paths.config .. "/ui.json"
local saved = {}
local function readJson(path)
    local ok, data = pcall(function() return HttpService:JSONDecode(readfile(path)) end)
    return ok and type(data) == "table" and data or nil
end
if isfile(cfgPath) then
    local data = readJson(cfgPath)
    if data then
        saved = data
        pcall(writefile, cfgPath .. ".bak", readfile(cfgPath)) -- copy of the last file that parsed
    else
        pcall(writefile, ("%s.corrupt-%d"):format(cfgPath, os.time()), readfile(cfgPath))
        saved = isfile(cfgPath .. ".bak") and readJson(cfgPath .. ".bak") or {}
        Core.log("ui.json unreadable, kept as ui.json.corrupt-*; loaded", isfile(cfgPath .. ".bak") and "ui.json.bak" or "defaults")
    end
end
-- Saving: no timer. A change writes the file in the same frame (task.defer coalesces a slider drag to one write per frame).
-- Values of widgets that are not registered this session (feature not loaded) stay in the file.
local writing = false
local function flush()
    for _, kind in { "Toggles", "Options" } do
        for id, o in Library[kind] do if not o.NoSave then saved[id] = o.Value end end
    end
    local ok, err = pcall(function() writefile(cfgPath, HttpService:JSONEncode(saved)) end)
    if not ok then Core.log("ERROR ui.json save:", err) end
end
local function save()
    if writing then return end
    writing = true
    task.defer(function() writing = false flush() end)
end

-- Window -------------------------------------------------------------------------------------------------------------
local overlay, panel = UIKit.window(hud, "PixelHubWindow", W, H, TITLE, nil, 60)
overlay.Visible = false

local pages, tabList, current, setTab, tabRow = {}, {}, nil, nil, nil
local function selectTab(id)
    current = id
    for name, p in pages do p.Visible = name == id end
    if setTab then setTab(id) end
end
local function rebuildTabs() -- UIKit.tabs wants the whole list at once, AddTab arrives one by one: rebuild (a handful of buttons)
    if tabRow then tabRow:Destroy() end
    setTab, tabRow = UIKit.tabs(panel, tabList, {
        Size = UDim2.fromOffset(TABS_W, H - 130), Position = UDim2.fromOffset(28, CY), vertical = true, h = 52, ZIndex = Z, max = 20,
    }, selectTab)
    if current then setTab(current) end
end

-- Popups (dropdown list) live in the overlay above everything ----------------------------------------------------------
local popup
local function closePopup() if popup then popup:Destroy() popup = nil end end
local SEARCH_FROM = 8 -- a list longer than this gets a search box on top (case-insensitive "contains")
local function openPopup(anchor, values, isSel, pick)
    closePopup()
    popup = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 120, Parent = overlay })
    popup.Activated:Connect(closePopup)
    local search = #values > SEARCH_FROM
    local top = search and 52 or 0
    local s, ap, as, o = scale(), anchor.AbsolutePosition, anchor.AbsoluteSize, overlay.AbsolutePosition
    local w, h = as.X / s, math.min(#values * 50 + 28 + top, 330 + top)
    local x, y = (ap.X - o.X) / s, (ap.Y - o.Y + as.Y) / s + 4
    if y + h > overlay.AbsoluteSize.Y / s - 8 then y = (ap.Y - o.Y) / s - h - 4 end
    local card = UIKit.box({ kind = "panel", Size = UDim2.fromOffset(w, h), Position = UDim2.fromOffset(x, y), ZIndex = 121, Parent = popup })
    local list = UIKit.scroll(card, { Size = UDim2.new(1, -24, 1, -24 - top), Position = UDim2.fromOffset(12, 12 + top), ZIndex = 122, gap = 6 })
    local buttons = {}
    for i, v in ipairs(values) do
        local b
        b = UIKit.button({ Text = string.upper(tostring(v)), Size = UDim2.new(1, -8, 0, 44), LayoutOrder = i, color = isSel(v) and C.gold or C.grey, ZIndex = 123, max = 20, Parent = list }, function()
            pick(v)
            if b.Parent then b.ImageColor3 = isSel(v) and C.gold or C.grey end
        end)
        buttons[i] = b
    end
    if search then
        local tb = new("TextBox", {
            BackgroundColor3 = C.ink, BorderSizePixel = 0, Size = UDim2.new(1, -24, 0, 40), Position = UDim2.fromOffset(12, 12), ZIndex = 123,
            Font = FONT, TextSize = 20, TextColor3 = C.white, PlaceholderText = "SEARCH...", PlaceholderColor3 = C.dim, ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Left, Text = "", Parent = card,
        }, { UIKit.stroke(3, C.edge), new("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }) })
        tb:GetPropertyChangedSignal("Text"):Connect(function()
            local q = string.lower(tb.Text)
            for i, v in ipairs(values) do
                buttons[i].Visible = q == "" or string.find(string.lower(tostring(v)), q, 1, true) ~= nil -- plain find: no pattern characters
            end
        end)
    end
end

-- Widgets ------------------------------------------------------------------------------------------------------------
local function title(parent, text, size, h)
    return UIKit.label({ Text = string.upper(text or ""), Size = size or UDim2.new(1, 0, 0, h or 24), TextXAlignment = Enum.TextXAlignment.Left, ZIndex = Z, max = 20, Parent = parent })
end

local function row(box, h)
    return new("Frame", { BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, h), LayoutOrder = box:_order(), ZIndex = Z, Parent = box.Body })
end

local function register(kind, id, o, cfg)
    o.Type, o.NoSave, o._cbs = kind, cfg.NoSave, {}
    function o:OnChanged(fn) table.insert(self._cbs, fn) return self end
    function o:_fire()
        save()
        if cfg.Callback then task.spawn(function() local ok, e = pcall(cfg.Callback, o.Value) if not ok then Core.log("ERROR callback", id, e) end end) end
        for _, fn in self._cbs do task.spawn(function() local ok, e = pcall(fn, o.Value) if not ok then Core.log("ERROR OnChanged", id, e) end end) end
    end
    function o:SetVisible(v) if o._row then o._row.Visible = v and true or false end end
    Library[kind == "Toggle" and "Toggles" or "Options"][id] = o
    return o
end

local function startValue(id, cfg, default)
    if saved[id] == nil or cfg.NoSave then return default end
    return saved[id]
end

local function addToggle(box, id, cfg)
    local o = { Text = cfg.Text }
    local r = row(box, 52)
    o._row = r
    title(r, cfg.Text, UDim2.new(1, -110, 1, 0))
    local btn, lbl
    btn, lbl = UIKit.button({ Text = "OFF", Size = UDim2.fromOffset(100, 46), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), color = C.grey, ZIndex = Z, max = 22, Parent = r }, function() o:SetValue(not o.Value) end)
    local function draw() btn.ImageColor3 = o.Value and C.green or C.grey lbl.Text = o.Value and "ON" or "OFF" end
    o.Value = startValue(id, cfg, cfg.Default == true) == true
    function o:SetValue(v, quiet)
        v = v == true
        if v == o.Value and not quiet then return end
        o.Value = v
        draw()
        if not quiet then o:_fire() end
    end
    draw()
    return register("Toggle", id, o, cfg)
end

local function addSlider(box, id, cfg)
    local o = { Text = cfg.Text, Min = cfg.Min or 0, Max = cfg.Max or 100 }
    local dec = cfg.Rounding or 0
    local r = row(box, 70)
    o._row = r
    title(r, cfg.Text, UDim2.new(0.6, 0, 0, 26))
    local val = UIKit.label({ Text = "", Size = UDim2.new(0.4, 0, 0, 26), Position = UDim2.fromScale(0.6, 0), TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = C.gold, ZIndex = Z, max = 20, Parent = r })
    local track = new("Frame", { BackgroundColor3 = C.ink, BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 20), Position = UDim2.fromOffset(0, 40), ZIndex = Z, Parent = r }, { UIKit.stroke(3, C.edge) })
    local fill = new("Frame", { BackgroundColor3 = C.gold, BorderSizePixel = 0, Size = UDim2.fromScale(0, 1), ZIndex = Z + 1, Parent = track })
    local function round(v)
        local m = 10 ^ dec
        return math.clamp(math.floor(v * m + 0.5) / m, o.Min, o.Max)
    end
    local function draw()
        fill.Size = UDim2.fromScale(o.Max > o.Min and (o.Value - o.Min) / (o.Max - o.Min) or 0, 1)
        val.Text = string.format("%." .. dec .. "f", o.Value) .. (cfg.Suffix or "")
    end
    o.Value = round(tonumber(startValue(id, cfg, cfg.Default or o.Min)) or o.Min)
    function o:SetValue(v, quiet)
        v = round(tonumber(v) or o.Min)
        if v == o.Value and not quiet then return end
        o.Value = v
        draw()
        if not quiet then o:_fire() end
    end
    function o:SetMax(m) o.Max = m o:SetValue(o.Value, true) draw() end
    function o:SetMin(m) o.Min = m o:SetValue(o.Value, true) draw() end
    local dragging = false
    local function fromX(x) o:SetValue(o.Min + math.clamp((x - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X), 0, 1) * (o.Max - o.Min)) end
    connect(track.InputBegan, function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragging = true fromX(i.Position.X) end
    end)
    connect(UIS.InputChanged, function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then fromX(i.Position.X) end
    end)
    connect(UIS.InputEnded, function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragging = false end
    end)
    draw()
    return register("Slider", id, o, cfg)
end

local function addDropdown(box, id, cfg)
    local o = { Text = cfg.Text, Values = cfg.Values or {}, Multi = cfg.Multi == true }
    local r = row(box, 82)
    o._row = r
    title(r, cfg.Text, UDim2.new(1, 0, 0, 26))
    local btn, lbl
    local function summary()
        if not o.Multi then return o.Value and tostring(o.Value) or "-" end
        local n = {}
        for _, v in o.Values do if o.Value[v] then table.insert(n, tostring(v)) end end
        return #n == 0 and "-" or #n <= 2 and table.concat(n, ", ") or (#n .. " Selected")
    end
    local function draw() lbl.Text = string.upper(summary()) end
    local function norm(v) -- single: a value or an index; multi: a list or a set -> set
        if o.Multi then
            local set = {}
            for k, x in (type(v) == "table" and v or {}) do
                if x == true then set[k] = true elseif type(k) == "number" then set[x] = true end
            end
            return set
        end
        if type(v) == "number" and o.Values[v] ~= nil then return o.Values[v] end
        if cfg.Dynamic and type(v) == "string" then return v end -- list is rebuilt at runtime; keep the saved text
        return table.find(o.Values, v) and v or o.Values[1]
    end
    btn, lbl = UIKit.button({ Text = "", Size = UDim2.new(1, 0, 0, 46), Position = UDim2.fromOffset(0, 32), color = C.grey, ZIndex = Z, max = 20, Parent = r }, function()
        openPopup(btn, o.Values, function(v) if o.Multi then return o.Value[v] == true end return o.Value == v end, function(v)
            if o.Multi then
                local s = table.clone(o.Value)
                s[v] = not s[v] or nil
                o:SetValue(s)
            else
                o:SetValue(v)
                closePopup()
            end
        end)
    end)
    o.Value = norm(startValue(id, cfg, cfg.Default))
    function o:SetValue(v, quiet)
        o.Value = norm(v)
        draw()
        if not quiet then o:_fire() end
    end
    function o:SetValues(list) o.Values = list or {} o.Value = norm(o.Value) draw() end
    draw()
    return register("Dropdown", id, o, cfg)
end

-- Unit picker: a popup with the game's own hero cards (portrait, level, stars, element, same look as its Heroes screen). The value is the unit key.
-- cfg.Keys(profile) returns the keys to show, in order. The game's own screen cannot be reused: its tap only highlights, nothing is handed back.
local function addUnitPicker(box, id, cfg)
    local o = { Text = cfg.Text }
    local r = row(box, 82)
    o._row = r
    title(r, cfg.Text, UDim2.new(1, 0, 0, 26))
    local Defs, GameUI = gameRequire(RS.Shared.Defs), gameRequire(RS.Client.UI)
    local btn, lbl
    local function draw()
        local p, k = Hub.Game.profile, o.Value
        local f = k and p and Defs.Form(k, Defs.KitEvo(p, k))
        lbl.Text = string.upper(f and f.name or "-")
    end
    local function card(list, p, k, i)
        local evo, rar = Defs.KitEvo(p, k), Defs.RarityOf(k)
        local picked, inTeam = o.Value == k, table.find(p.team or {}, k) ~= nil
        local c = UIKit.slice("card", {
            LayoutOrder = i, ZIndex = 123, Parent = list, px = 2,
            color = rar.divine and Color3.fromRGB(150, 150, 150) or rar.secret and Color3.fromRGB(64, 56, 84) or inTeam and Color3.fromRGB(170, 255, 190) or C.white,
        }, "ImageButton")
        c.AutoButtonColor = false
        new("Frame", { Name = "Edge", BackgroundTransparency = 1, Size = UDim2.new(1, -6, 1, -6), Position = UDim2.fromOffset(3, 3), ZIndex = 123, Parent = c },
            { UIKit.stroke(picked and 3 or 2, picked and C.gold or inTeam and C.green or rar.color) })
        pcall(GameUI.Sprite, c, k, evo, { Size = UDim2.fromOffset(64, 64), Position = UDim2.fromOffset(5, 5), ZIndex = 124, crop = 0.7 })
        pcall(UIKit.elementBadge, k, { Size = 16, Position = UDim2.fromOffset(4, 4), ZIndex = 126, Parent = c, tap = false })
        UIKit.label({ Text = "Lv." .. Defs.LevelOf(p, k), Size = UDim2.fromOffset(60, 16), Position = UDim2.new(1, -64, 0, 52), max = 13, ZIndex = 126, Parent = c, TextXAlignment = Enum.TextXAlignment.Right })
        identity(2) -- UIKit.stars requires the game's Defs itself
        pcall(function()
            local s = UIKit.stars(c, Defs.StarRank(k, evo), { size = 9, Position = UDim2.fromOffset(4, 76), ZIndex = 125 })
            s.Position = UDim2.new(0.5, -s.Size.X.Offset / 2, 0, 76)
        end)
        identity(8)
        UIKit.label({ Text = string.upper(Defs.Form(k, evo).name), Size = UDim2.new(1, -8, 0, 14), Position = UDim2.fromOffset(4, 92), max = 11, ZIndex = 126, Parent = c })
        if inTeam then pcall(UIKit.icon, "i_check", c, 16, UDim2.new(1, -20, 0, 4), 126) end
        c.Activated:Connect(function() o:SetValue(k) closePopup() end)
    end
    btn, lbl = UIKit.button({ Text = "", Size = UDim2.new(1, 0, 0, 46), Position = UDim2.fromOffset(0, 32), color = C.grey, ZIndex = Z, max = 20, Parent = r }, function()
        local p = Hub.Game.profile
        closePopup()
        popup = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundTransparency = 1, Size = UDim2.fromScale(1, 1), ZIndex = 120, Parent = overlay })
        popup.Activated:Connect(closePopup)
        local panelBox = UIKit.box({ kind = "panel", Size = UDim2.fromOffset(900, 500), Position = UDim2.new(0.5, -450, 0.5, -250), ZIndex = 121, Parent = popup })
        local list = UIKit.scroll(panelBox, { Size = UDim2.new(1, -24, 1, -24), Position = UDim2.fromOffset(12, 12), ZIndex = 122, grid = UDim2.fromOffset(112, 112), align = Enum.HorizontalAlignment.Center })
        for i, k in ipairs(cfg.Keys(p)) do card(list, p, k, i) end
    end)
    local first = cfg.Keys(Hub.Game.profile)[1]
    local start = startValue(id, cfg, cfg.Default or first)
    o.Value = Hub.Game.profile.owned[start] and start or first
    function o:SetValue(v, quiet)
        o.Value = v
        draw()
        if not quiet then o:_fire() end
    end
    draw()
    return register("Unit", id, o, cfg)
end

local function addInput(box, id, cfg)
    local o = { Text = cfg.Text }
    local r = row(box, 82)
    o._row = r
    title(r, cfg.Text, UDim2.new(1, 0, 0, 26))
    local tb = new("TextBox", {
        BackgroundColor3 = C.ink, BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 44), Position = UDim2.fromOffset(0, 32), ZIndex = Z,
        Font = FONT, TextSize = 20, TextColor3 = C.white, PlaceholderText = cfg.Placeholder or "", PlaceholderColor3 = C.dim,
        ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left, Text = "", Parent = r,
    }, { UIKit.stroke(3, C.edge), new("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }) })
    o.Value = tostring(startValue(id, cfg, cfg.Default or ""))
    tb.Text = o.Value
    function o:SetValue(v, quiet)
        v = tostring(v or "")
        if cfg.Numeric then v = v:gsub("[^%d%.%-]", "") end
        o.Value, tb.Text = v, v
        if not quiet then o:_fire() end
    end
    connect(tb.FocusLost, function() if tb.Text ~= o.Value then o:SetValue(tb.Text) end end)
    return register("Input", id, o, cfg)
end

local function addButton(box, a, b)
    local cfg = type(a) == "table" and a or { Text = a, Func = b }
    local o = { Text = cfg.Text }
    local r = row(box, 56)
    o._row = r
    local btn, lbl = UIKit.button({ Text = string.upper(cfg.Text or ""), Size = UDim2.new(1, 0, 0, 48), Position = UDim2.fromOffset(0, 4), color = cfg.Color or C.gold, ZIndex = Z, max = 22, Parent = r }, function()
        if cfg.Func then local ok, e = pcall(cfg.Func) if not ok then Core.log("ERROR button", cfg.Text, e) end end
    end)
    function o:SetText(t) o.Text = t lbl.Text = string.upper(t) end
    function o:SetVisible(v) r.Visible = v and true or false end
    return o
end

local function addLabel(box, text)
    local o = { Text = text }
    local l = new("TextLabel", {
        BackgroundTransparency = 1, Font = FONT, TextSize = 18, TextColor3 = C.dim, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
        Text = string.upper(text or ""), Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, LayoutOrder = box:_order(), ZIndex = Z, Parent = box.Body,
    })
    function o:SetText(t) o.Text = t l.Text = string.upper(t) end
    function o:SetVisible(v) l.Visible = v and true or false end
    return o
end

local function addDivider(box)
    new("Frame", { BackgroundColor3 = C.edge, BorderSizePixel = 0, Size = UDim2.new(1, 0, 0, 2), LayoutOrder = box:_order(), ZIndex = Z, Parent = box.Body })
end

local function newGroupbox(column, name)
    local card = UIKit.box({ kind = "card", Size = UDim2.new(1, -12, 0, 0), ZIndex = Z - 1, Parent = column })
    card.AutomaticSize = Enum.AutomaticSize.Y
    new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder, Parent = card })
    new("UIPadding", { PaddingTop = UDim.new(0, 18), PaddingBottom = UDim.new(0, 18), PaddingLeft = UDim.new(0, 18), PaddingRight = UDim.new(0, 18), Parent = card })
    UIKit.label({ Text = string.upper(name), Size = UDim2.new(1, 0, 0, 30), TextColor3 = C.gold, TextXAlignment = Enum.TextXAlignment.Left, LayoutOrder = 0, ZIndex = Z, max = 24, Parent = card })
    local box = { Body = card, _n = 0 }
    function box:_order() self._n += 1 return self._n end
    function box:AddToggle(id, cfg) return addToggle(self, id, cfg or {}) end
    function box:AddSlider(id, cfg) return addSlider(self, id, cfg or {}) end
    function box:AddDropdown(id, cfg) return addDropdown(self, id, cfg or {}) end
    function box:AddUnitPicker(id, cfg) return addUnitPicker(self, id, cfg or {}) end
    function box:AddInput(id, cfg) return addInput(self, id, cfg or {}) end
    function box:AddButton(a, b) return addButton(self, a, b) end
    function box:AddLabel(text) return addLabel(self, text) end
    function box:AddDivider() return addDivider(self) end
    function box:SetVisible(v) card.Visible = v and true or false end
    return box
end

local Window = {}
function Window:AddTab(name)
    local page = new("Frame", { BackgroundTransparency = 1, Size = UDim2.fromOffset(CW, CH), Position = UDim2.fromOffset(CX, CY), Visible = false, ZIndex = Z, Parent = panel })
    local cw = (CW - 12) / 2
    local cols = {}
    for i = 1, 2 do
        cols[i] = UIKit.scroll(page, { Size = UDim2.fromOffset(cw, CH), Position = UDim2.fromOffset((i - 1) * (cw + 12), 0), ZIndex = Z, gap = 12 })
    end
    pages[name] = page
    table.insert(tabList, { id = name, text = string.upper(name) })
    rebuildTabs()
    if not current then selectTab(name) end
    local tab = { Name = name }
    function tab:AddLeftGroupbox(n) return newGroupbox(cols[1], n) end
    function tab:AddRightGroupbox(n) return newGroupbox(cols[2], n) end
    function tab:Show() selectTab(name) end
    return tab
end

-- Library ------------------------------------------------------------------------------------------------------------
function Library:Show() UIKit.open(overlay) end
function Library:Hide() closePopup() overlay.Visible = false end
function Library:Toggle() if overlay.Visible then Library:Hide() else Library:Show() end end
function Library:Notify(text, secs)
    local card = UIKit.box({ kind = "card", Size = UDim2.fromOffset(460, 70), AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 90), ZIndex = 200, Parent = hud })
    UIKit.label({ Text = string.upper(tostring(text)), Size = UDim2.new(1, -30, 1, -24), Position = UDim2.fromOffset(15, 12), ZIndex = 201, max = 22, Parent = card })
    task.delay(secs or 4, function() card:Destroy() end)
end
function Library:Unload()
    if Library.Unloaded then return end
    Library.Unloaded = true
    flush()
    for _, fn in unloadFns do pcall(fn) end
    for _, c in conns do pcall(function() c:Disconnect() end) end
    closePopup()
    overlay:Destroy()
end

connect(UIS.InputBegan, function(input, processed)
    if processed or UIS:GetFocusedTextBox() then return end
    if input.KeyCode == Library.ToggleKey then Library:Toggle() end
end)

return { Library = Library, Window = Window, UIKit = UIKit }
