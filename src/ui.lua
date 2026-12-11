-- UI shell: the game-style window (src/native_ui.lua); Obsidian is the fallback when the game's kit is not as expected.
-- Feature modules add their section to a tab from Hub.UI.Tabs and use the same widget calls on either window.
local Hub = ...
local Core = Hub.Core

-- Add a tab here only when the feature that owns it is built (no empty tabs).
local TAB_LIST = { "Auto", "Summon", "Units", "Team", "Gear", "Pets", "Auction", "Settings" }

local function makeTabs(Window)
    local Tabs = {}
    for _, name in TAB_LIST do Tabs[name] = Window:AddTab(name) end
    return Tabs
end

if not getgenv().PixelNoNative then -- set getgenv().PixelNoNative = true before running to test the Obsidian path
    local ok, res, reason = xpcall(Hub.require, debug.traceback, "native_ui")
    if ok and type(res) == "table" and res.Library then
        local ok2, tabs = xpcall(makeTabs, debug.traceback, res.Window)
        if ok2 then
            Core.log("ui: game-style window")
            return { Library = res.Library, Window = res.Window, Tabs = tabs, UIKit = res.UIKit, Native = true }
        end
        res = tabs
    end
    Core.log("ERROR ui: game-style window failed, using Obsidian:", tostring(ok and reason or res))
    local old = game:GetService("Players").LocalPlayer.PlayerGui:FindFirstChild("RollBrawl")
    old = old and old:FindFirstChild("HUD") and old.HUD:FindFirstChild("PixelHubWindow")
    if old then old:Destroy() end
end

-- Obsidian, pinned to the commit the AA hub was tested on (MIT, deividcomsono/Obsidian). Three tries, then the copy saved by the first good fetch.
local REPO = "https://raw.githubusercontent.com/deividcomsono/Obsidian/67c9cde7647456d60eec215257e938fbbe8688be/"
local CACHE = Core.paths.root .. "/Cache"
if not isfolder(CACHE) then makefolder(CACHE) end
local function fetch(file)
    local cache = CACHE .. "/obsidian_" .. (file:gsub("/", "_"))
    for try = 1, 3 do
        local ok, src = pcall(game.HttpGet, game, REPO .. file)
        local fn = ok and type(src) == "string" and loadstring(src)
        if fn then
            if not isfile(cache) then pcall(writefile, cache, src) end
            return fn
        end
        if try < 3 then task.wait(try * 2) end
    end
    Core.log("ui: could not fetch", file, isfile(cache) and "(using the saved copy)" or "(no saved copy)")
    return assert(loadstring(readfile(cache)))
end
local Library = fetch("Library.lua")()
local SaveManager = fetch("addons/SaveManager.lua")()
local Window = Library:CreateWindow({
    Title = Hub.name, Footer = "Anime Pixel Legends", ToggleKeybind = Enum.KeyCode.P, Center = true, AutoShow = true,
    Size = UDim2.fromOffset(820, 560), CornerRadius = 12,
})
local Tabs = makeTabs(Window)
SaveManager:SetLibrary(Library)
SaveManager:IgnoreThemeSettings()
SaveManager:SetFolder(Core.paths.config)
SaveManager:LoadAutoloadConfig()
Library:OnUnload(function() Core.log("ui unloaded") end)
Core.log("ui: Obsidian")
return { Library = Library, Window = Window, Tabs = Tabs }
