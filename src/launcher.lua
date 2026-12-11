-- Launcher: a button in the game's left menu (HUD.Menu), built with the game's own UIKit.button/icon/label like its Tab_* buttons,
-- one slot under SHOP. A 1 s watcher rebuilds it if the game redraws its HUD. Needs the native window kit; with Obsidian the menu key opens the window.
local Hub = ...
local UI = Hub.UI
local Core = Hub.Core
if not (UI and UI.UIKit) then return {} end
local UIKit = UI.UIKit
local C = UIKit.C

local ICON = "i_auto" -- an icon the game already uses (MoreUI); UNVERIFIED that it fits, swap by looking at it
local running, btn = true, nil

local function build()
    local menu = game.Players.LocalPlayer.PlayerGui.RollBrawl.HUD:FindFirstChild("Menu")
    if not menu then return end
    local slots = 0
    for _, c in menu:GetChildren() do if c.Name:match("^Tab_") then slots += 1 end end
    -- One slot under SHOP; on a window too short for the 8th slot, a second column beside PLAY instead.
    local y = slots * 80 + 14
    local pos = UDim2.fromOffset(0, y)
    if menu.AbsolutePosition.Y + (y + 76) * menu.AbsoluteSize.X / 76 > workspace.CurrentCamera.ViewportSize.Y then pos = UDim2.fromOffset(84, 0) end
    btn = UIKit.button({
        Name = "Tab_pixelhub", Text = "", Size = UDim2.fromOffset(76, 76), Position = pos,
        color = C.purple, Parent = menu, ZIndex = 8,
    }, function() UI.Library:Toggle() end)
    UIKit.icon(ICON, btn, 42, UDim2.new(0.5, -21, 0, 4), 9)
    UIKit.label({ Text = "HUB", Size = UDim2.new(1, -8, 0, 16), Position = UDim2.new(0, 4, 1, -28), max = 14, ZIndex = 9, Parent = btn })
end

task.spawn(function()
    while running and not UI.Library.Unloaded do
        local ok, err = xpcall(function()
            if not (btn and btn:IsDescendantOf(game)) then build() end
        end, debug.traceback)
        if not ok then Core.log("ERROR launcher", err) task.wait(5) end
        task.wait(1)
    end
    if btn then btn:Destroy() end
end)

return { stop = function() running = false end }
