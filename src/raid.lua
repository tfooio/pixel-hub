-- Auto Raid (solo): creates and starts a raid of the chosen boss and difficulty, and starts the next one the moment the result arrives
-- (the game waits Raid.AutoDelay = 5 s and only if its own Raid Auto is on). While this is on the game's own raidAuto is held OFF through
-- Modes (priority 20), so only this module starts raids. Boss Rush and Elemental Rush rank above it (Hub.Activity).
local Hub = ...
local UI, Net, Game, Core, Modes, A = Hub.UI, Hub.Net, Hub.Game, Hub.Core, Hub.Modes, Hub.Activity
local tab = UI and UI.Tabs.Auto
if not (tab and Modes and A) then return end

local RS = game:GetService("ReplicatedStorage")
local Raid = Game.require(RS:WaitForChild("Shared"):WaitForChild("Raid"))
if not Raid then Core.log("ERROR raid: Shared.Raid not found") return end

-- Boss names come from the game's own list (it changes with the raid rotation), difficulties from Raid.Diffs.
local keyOf, names, diffNames = {}, {}, {}
Raid.Refresh()
for _, key in Raid.List do keyOf[Raid.Bosses[key].name] = key table.insert(names, Raid.Bosses[key].name) end
for _, d in Raid.Diffs do table.insert(diffNames, d.name) end

local box = tab:AddLeftGroupbox("Raid")
local toggle = box:AddToggle("RaidOn", { Text = "Auto Raid (instant rejoin)", Default = false })
local bossDd = box:AddDropdown("RaidBoss", { Text = "Raid Boss", Values = names, Default = names[1] })
local diffDd = box:AddDropdown("RaidDiff", { Text = "Raid Difficulty", Values = diffNames, Default = diffNames[1] })
local line = box:AddLabel("off")

local on, runs, wins = false, 0, 0
local function say(t) line:SetText(t) end

local function pick() -- boss key and difficulty index of the current dropdowns
    Raid.Refresh()
    local key = keyOf[bossDd.Value]
    if not (key and table.find(Raid.List, key)) then key = Raid.List[1] end -- rotation changed: first boss of the new list
    return key, math.max(1, table.find(diffNames, diffDd.Value) or 1)
end

local poke = A.runner("Raid", 20, function() return on end, function() return true end, function(reason)
    local key, diff = pick()
    local res, msg = Net.call("Raid", "create", diff, key)
    if not res then
        Core.log("raid: create refused -", msg)
        say("refused: " .. tostring(msg))
    elseif Net.call("Raid", "start") then
        Core.log("raid: started", key, "difficulty", diff, "-", reason)
        say(string.format("%d runs, %d won", runs, wins))
    else
        Net.call("Raid", "leave") -- lobby that did not start: do not leave it open
        Core.log("raid: start refused")
    end
end)

-- The result: leave the result screen ("back", what the BACK button calls) and start again at once.
table.insert(Hub.connections, RS:WaitForChild("Remotes"):WaitForChild("Battle").OnClientEvent:Connect(function(ev, payload)
    if ev == "rvoffer" then -- "YOUR TEAM FELL!" (8 s window): TRY AGAIN restarts the raid at once. Never the R$ revive or a token.
        local me = game.Players.LocalPlayer.UserId
        if on and type(payload) == "table" and payload.op == "offer" and payload.raid and (payload.leader == nil or payload.leader == me) then
            task.spawn(function() Net.call("Revive", "again") end)
        end
        return
    end
    if ev ~= "raidend" then return end
    runs += 1
    if type(payload) == "table" and payload.result == "win" then wins += 1 end
    if not on then return end
    task.spawn(function()
        Net.call("Raid", "back")
        poke("after the result")
    end)
end))

local function apply(v)
    on = v == true
    if on then
        Modes.want("raidAuto", false, "Raid", 20)
        poke("enabled")
    else
        Modes.release("raidAuto", "Raid")
        say("off")
    end
end
toggle:OnChanged(apply)
apply(toggle.Value)
