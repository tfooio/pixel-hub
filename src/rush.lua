-- Auto Boss Rush: starts the chosen rush, answers the choice after every boss at once (the server waits BossRush.ChoiceTimeout = 15 s for a
-- click): CONTINUE, or QUIT & BANK once "Cash Out After Beast" is reached. Starts it again the moment a lost or banked rush ends. After a full clear the rush rests for BossRush.Cooldown (1 h): the
-- result is left and the mode waits. While on, the game's own Rush Auto is held ON (priority 40) so an unanswered choice still continues.
-- Ranks above Elemental Rush, Raid and Story Highest (Hub.Activity).
local Hub = ...
local UI, Net, Game, Core, Modes, A = Hub.UI, Hub.Net, Hub.Game, Hub.Core, Hub.Modes, Hub.Activity
local tab = UI and UI.Tabs.Auto
if not (tab and Modes and A) then return end

local RS = game:GetService("ReplicatedStorage")
local BR = Game.require(RS:WaitForChild("Shared"):WaitForChild("BossRush"))
if not BR then Core.log("ERROR rush: Shared.BossRush not found") return end

local idOf, names = {}, {}
for _, r in BR.Rushes do idOf[r.name] = r.id table.insert(names, r.name) end

local box = tab:AddLeftGroupbox("Boss Rush")
local toggle = box:AddToggle("RushOn", { Text = "Auto Boss Rush (instant rejoin)", Default = false })
local rushDd = box:AddDropdown("RushPick", { Text = "Rush", Values = names, Default = names[1] })
local cashVals = { "Never" } -- "Never" = go for the full clear; N = quit & bank once N beasts are down
for i = 1, #BR.Rushes[1].bosses - 1 do table.insert(cashVals, tostring(i)) end
local cashDd = box:AddDropdown("RushCash", { Text = "Cash Out After Beast", Values = cashVals, Default = "Never" })
local line = box:AddLabel("off")

local on, runs, clears = false, 0, 0
local function say(t) line:SetText(t) end
local function resting() -- seconds of cooldown left after a full clear
    local p = Game.profile
    return p and BR.RestLeft(p.rushClearAt, Game.now()) or 0
end

local poke = A.runner("Rush", 40, function() return on end, function() return resting() <= 0 end, function(reason)
    local id = idOf[rushDd.Value] or BR.Rushes[1].id
    if Net.call("Rush", "start", id) then
        Core.log("rush: started", id, "-", reason)
        say(string.format("%d runs, %d cleared", runs, clears))
    else
        say("refused, retrying")
    end
end)

table.insert(Hub.connections, RS:WaitForChild("Remotes"):WaitForChild("Battle").OnClientEvent:Connect(function(ev, payload)
    if not on then return end
    if ev == "rushwin" then
        local idx, cash = type(payload) == "table" and tonumber(payload.idx) or 0, tonumber(cashDd.Value)
        task.spawn(function() Net.call("Rush", cash and idx >= cash and "quit" or "continue") end)
    elseif ev == "rushend" then
        runs += 1
        local cleared = type(payload) == "table" and payload.result == "clear"
        if cleared then clears += 1 end
        task.spawn(function()
            if cleared then -- the result's HATCH EGG button: leave, the rush now rests
                Net.call("Rush", "leave")
                say(string.format("%d runs, %d cleared - resting", runs, clears))
            end
            poke("after the result")
        end)
    end
end))

local function apply(v)
    on = v == true
    if on then
        Modes.want("rushAuto", true, "Rush", 40)
        poke("enabled")
    else
        Modes.release("rushAuto", "Rush")
        say("off")
    end
end
toggle:OnChanged(apply)
apply(toggle.Value)
