-- Misc pack (Settings tab): Anti AFK, Black Screen, FPS cap, Reduce Battle Effects, Block Duel and Trade requests, Stop Everything.
-- A toggle OFF means "leave it alone" (nothing is forced back). Game options go out through Setting("opt", {key, value}) only when the profile differs.
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Settings
if not tab then return end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local box = tab:AddRightGroupbox("Misc")
local afk = box:AddToggle("MiscAntiAfk", { Text = "Anti AFK", Default = true })
local black = box:AddToggle("MiscBlack", { Text = "Black Screen (3D off)", Default = false })
local fps = box:AddDropdown("MiscFps", { Text = "FPS Cap", Values = { "Off", "15", "30", "60", "144" }, Default = "Off" })
local fx = box:AddToggle("MiscFx", { Text = "Reduce Battle Effects", Default = false })
local block = box:AddToggle("MiscBlock", { Text = "Block Duel And Trade Requests", Default = false })

-- Anti AFK: the Roblox 20 minute idle kick. The game's own AFK rejoin (18 min) still runs and the loader survives it.
table.insert(Hub.connections, Players.LocalPlayer.Idled:Connect(function()
    if not afk.Value then return end
    local ok, VU = pcall(game.GetService, game, "VirtualUser")
    if ok and VU then
        VU:CaptureController()
        VU:ClickButton2(Vector2.new())
    end
end))

local function render(v) pcall(RunService.Set3dRenderingEnabled, RunService, not v) end
black:OnChanged(render)
render(black.Value)
if UI.Library and UI.Library.OnUnload then UI.Library:OnUnload(function() render(false) end) end -- never leave the player's 3D off after unload

local function cap(v)
    if setfpscap and v ~= "Off" then pcall(setfpscap, tonumber(v)) end
end
fps:OnChanged(cap)
cap(fps.Value)

-- Game options: key -> wanted value. Sent only when the live profile says otherwise (fx: 1 = effects off, 2 = on).
local FX = { fx = 1, shake = false, nums = false, flash = false, cutin = false }
local BLOCK = { duels = false, trades = false }
local function apply()
    local p = Game.profile
    if not p then return end
    local opts = p.opts or {}
    for _, want in { fx.Value and FX or {}, block.Value and BLOCK or {} } do
        for k, v in want do
            if opts[k] ~= v then
                opts[k] = v -- the server echoes the new profile; this keeps the next check from sending it twice
                Net.fire("Setting", "opt", { k, v })
            end
        end
    end
end
fx:OnChanged(apply)
block:OnChanged(apply)
Game.onData(apply)
task.spawn(function() Game.ready(60) apply() end)

box:AddButton({ Text = "Stop Everything", Func = function()
    for id, t in UI.Library.Toggles do
        if t.Value and id ~= "MiscAntiAfk" then t:SetValue(false) end
    end
    Core.log("misc: Stop Everything - every toggle but Anti AFK set OFF")
end })
