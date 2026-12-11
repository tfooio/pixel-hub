-- Auto Elemental Rush: fights the chosen boss (or the first boss with daily wins left) and starts the next fight the moment the result
-- arrives, until the day's wins (ElemRush.DailyWins = 3 per boss) are used. It does not use Elemental Keys and does not change your team:
-- the whole team must be the element that beats the boss (ElemRush.TeamOk), else that boss is skipped. Ranks below Boss Rush, above Raid.
local Hub = ...
local UI, Net, Game, Core, A = Hub.UI, Hub.Net, Hub.Game, Hub.Core, Hub.Activity
local tab = UI and UI.Tabs.Auto
if not (tab and A) then return end

local RS = game:GetService("ReplicatedStorage")
local ER = Game.require(RS:WaitForChild("Shared"):WaitForChild("ElemRush"))
local Elements = Game.require(RS:WaitForChild("Shared"):WaitForChild("Elements"))
if not (ER and Elements) then Core.log("ERROR elem: Shared.ElemRush / Elements not found") return end

local keyOf, names = {}, { "Any" }
for _, key in ER.List do keyOf[ER.Bosses[key].name] = key table.insert(names, ER.Bosses[key].name) end

local box = tab:AddLeftGroupbox("Elemental Rush")
local toggle = box:AddToggle("ElemOn", { Text = "Auto Elemental Rush (instant rejoin)", Default = false })
local bossDd = box:AddDropdown("ElemPick", { Text = "Boss", Values = names, Default = "Any" })
local line = box:AddLabel("off")

local on, runs, wins = false, 0, 0
local function say(t) line:SetText(t) end

-- first boss of the pick that still has wins today and that the current team may enter
local function candidate()
    local p = Game.profile
    if not p then return end
    local keys = keyOf[bossDd.Value] and { keyOf[bossDd.Value] } or ER.List
    for _, key in keys do
        if ER.WinsLeft(p, key, p.day) > 0 and ER.TeamOk(p, key, Elements, ER.TeamOf(p, key)) then return key end
    end
end

local poke = A.runner("Elem", 30, function() return on end, function() return candidate() ~= nil end, function(reason)
    local key = candidate()
    if not key then return end
    if Net.call("Elem", "start", key) then
        Core.log("elem: started", key, "-", reason)
        say(string.format("%d runs, %d won", runs, wins))
    end
end)

table.insert(Hub.connections, RS:WaitForChild("Remotes"):WaitForChild("Battle").OnClientEvent:Connect(function(ev, payload)
    if ev ~= "erushend" then return end
    runs += 1
    local won = type(payload) == "table" and payload.result == "win"
    if won then wins += 1 end
    if not on then return end
    task.spawn(function()
        if won then -- the day's win count arrives with the next Data event: wait for it (up to 1.5 s) before counting what is left
            local at, t0 = Game.at, os.clock()
            while Game.at == at and os.clock() - t0 < 1.5 do task.wait(0.1) end
        end
        if candidate() then
            poke("after the result")
        else -- nothing left to fight: close the result (the INFINITE button)
            Net.call("Elem", "leave")
            say(string.format("%d runs, %d won - no wins or team left", runs, wins))
        end
    end)
end))

toggle:OnChanged(function(v)
    on = v == true
    if on then poke("enabled") else say("off") end
end)
on = toggle.Value == true
if on then poke("enabled") end
