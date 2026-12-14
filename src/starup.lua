-- Auto Star Up: applies a duplicate to its unit (+1 star, the game's "APPLY +1" button) as long as the unit is below the star cap.
-- Dupes have no other use and cost no gems. Runs on every profile update, when switched on, and every 30 s.
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Units
if not tab then return end

local RS = game:GetService("ReplicatedStorage")
local Defs = Game.require(RS:WaitForChild("Shared"):WaitForChild("Defs"))
if not Defs then Core.log("ERROR starup: Defs not found") return end

Net.quiet.Level = true -- one log line per star up would be hundreds; a summary line per run and every refusal are logged

local box = tab:AddLeftGroupbox("Units")
local on = box:AddToggle("StarUpOn", { Text = "Auto Star Up", Default = true })
local scope = box:AddDropdown("StarUpScope", { Text = "Scope", Values = { "All", "Team" }, Default = "All" })
local line = box:AddLabel("")

local stats = { applied = 0 }
local skip = {} -- unit -> os.clock() until which a refused unit is left alone
local function say() line:SetText(stats.applied .. " star ups applied") end
say()

-- Units that can take a dupe now, team first.
local function candidates(p)
    local inTeam = {}
    for _, k in p.team or {} do inTeam[k] = true end
    local out = {}
    for k, d in p.dupes or {} do
        local stars = p.owned and p.owned[k]
        if d > 0 and stars and stars < Defs.MaxStars and (skip[k] or 0) < os.clock() and (scope.Value == "All" or inTeam[k]) then out[#out + 1] = k end
    end
    table.sort(out, function(a, b)
        if (inTeam[a] == true) ~= (inTeam[b] == true) then return inTeam[a] == true end
        return a < b
    end)
    return out
end

local running = false
local function run()
    if running or not on.Value then return end
    running = true
    task.spawn(function()
        local n, refused, stale = 0, 0, 0
        while on.Value and getgenv().PixelHub == Hub and refused < 5 do
            local p = Game.profile
            local k = p and candidates(p)[1]
            if not k then break end
            local res, msg = Net.call("Level", "dupe", k)
            if res then
                -- mirror what the game's own UI does so the next pass sees the new numbers
                p.owned[k] = res.stars
                p.dupes[k] = (res.left or 0) > 0 and res.left or nil
                n += 1
                stats.applied += 1
                say()
            elseif string.find(string.lower(tostring(msg)), "no duplicate", 1, true) then
                -- a profile snapshot sent before our last call arrived and put the unit's dupe back: the server is right, drop it
                p.dupes[k] = nil
                skip[k] = os.clock() + 5
                stale += 1
            else
                refused += 1
                skip[k] = os.clock() + 60
                Core.log("starup: refused", k, "-", msg)
            end
        end
        if n > 0 then Core.log("starup: applied", n, "star ups" .. (stale > 0 and (" (" .. stale .. " stale dupes dropped)") or "")) end
        running = false
    end)
end

on:OnChanged(run)
scope:OnChanged(run)
Game.onData(run)
task.spawn(function()
    while getgenv().PixelHub == Hub do
        task.wait(30)
        run()
    end
end)
run()

return { stats = stats }
