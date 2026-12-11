-- Auto World Boss: joins the world boss whenever it is up and fights it again after every result, until your total damage on it
-- reaches "Stop At Damage" (0 = no limit: until he falls or leaves). The fight itself is the game's own auto battle.
-- The cap is checked between fights (a fight is up to WorldBoss.Limit seconds), so the last one can overshoot it.
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Auto
if not tab then return end

local RS = game:GetService("ReplicatedStorage")
local WB = Game.require(RS:WaitForChild("Shared"):WaitForChild("WorldBoss"))
local Defs = Game.require(RS:WaitForChild("Shared"):WaitForChild("Defs"))
local GuildUI = Game.require(RS:WaitForChild("Client"):WaitForChild("GuildUI")) -- InFight() is true in a guild, dummy or world boss fight
if not (WB and Defs and GuildUI and type(GuildUI.InFight) == "function") then Core.log("ERROR worldboss: game modules not found") return end

local box = tab:AddRightGroupbox("World Boss")
local on = box:AddToggle("WbOn", { Text = "Auto Join World Boss", Default = false })
local capBox = box:AddInput("WbCap", { Text = "Stop At Damage (0 = no limit)", Default = "0" })
local line = box:AddLabel("")

-- "5000000", "5m", "35.5b", "1t" -> number; nil when it is not a number
local SUFFIX = { k = 1e3, m = 1e6, b = 1e9, t = 1e12 }
local function parse(s)
    s = tostring(s or ""):lower():gsub("[%s,]", "")
    local n, suf = s:match("^([%d%.]+)([kmbt]?)$")
    n = tonumber(n)
    return n and n * (SUFFIX[suf] or 1)
end

local function say(t) line:SetText(t) end
say("off")

local resultWin -- the game's own "GuildBossResult" window; visible once a fight has ended
local function resultShown()
    if not (resultWin and resultWin.Parent) then
        resultWin = game.Players.LocalPlayer:WaitForChild("PlayerGui"):FindFirstChild("GuildBossResult", true)
    end
    return resultWin ~= nil and resultWin.Visible
end

local function mine(view) return tonumber(view.mine) or 0 end
local function limit() local n = parse(capBox.Value) return n and n > 0 and n or nil end

-- One check. Returns seconds to wait.
local function step()
    if not Game.profile then return 2 end
    if not WB.Up(Defs.ServerNow()) then say("waiting for the boss") return 15 end
    local fighting, result = GuildUI.InFight(), nil
    if fighting then
        result = resultShown()
        if not result then return 2 end -- mid-fight: the game's auto battle does the work
    end

    local view = Net.call("WorldBoss", "view")
    if not view then return 10 end
    local cap = limit()
    local done = view.dead or (cap and mine(view) >= cap)
    say(string.format("%.3g damage%s", mine(view), cap and (" / " .. string.format("%.3g", cap)) or ""))

    if done then
        if fighting then Net.call("WorldBoss", "quit") end -- leave the result screen so Story and the others can carry on
        say(view.dead and "boss defeated" or "damage reached")
        return 15
    end
    if result then
        if Net.call("WorldBoss", "again") then return 3 end
        Net.call("WorldBoss", "quit") -- no retry left: leave and join again next step
        return 2
    end
    local res, msg = Net.call("WorldBoss", "fight")
    if res then Core.log("worldboss: joined, damage so far", mine(view)) return 5 end
    Core.log("worldboss: join refused -", msg)
    return 10
end

local gen = 0
on:OnChanged(function(v)
    gen += 1
    if not v then say("off") return end
    local me = gen
    task.spawn(function()
        while gen == me and getgenv().PixelHub == Hub do
            local ok, wait = pcall(step)
            if not ok then Core.log("ERROR worldboss:", wait) wait = 10 end
            task.wait(wait)
        end
    end)
end)

return { parse = parse }
