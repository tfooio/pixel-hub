-- Activity: which fight may start next. Features that start runs by themselves (Story Highest, Raid, Boss Rush, Elemental Rush) register
-- here with a priority; a mode does not start while a higher one is on and ready. Nothing is forced: a fight in progress is never cut short.
local Hub = ...
local Core, Game = Hub.Core, Hub.Game
local RS = game:GetService("ReplicatedStorage")

local Activity = { modes = {} }

-- name -> { prio, ready = function() -> true when the mode is on and wants to start now }
function Activity.register(name, prio, ready) Activity.modes[name] = { prio = prio, ready = ready } end

-- true when a registered mode with a higher priority is ready to start (so `name` should wait for it)
function Activity.blocked(name)
    local me = Activity.modes[name]
    for other, m in Activity.modes do
        if other ~= name and (not me or m.prio > me.prio) then
            local ok, ready = pcall(m.ready)
            if ok and ready then return true, other end
        end
    end
    return false
end

-- Is the player inside any run (story, boss rush, raid, secret boss, elemental rush, dungeon, guild/world boss)? The game's own UI modules
-- know. Outside a run the game sits in Infinite, which is where a lost stage ends up.
local lastBattle = os.clock()
table.insert(Hub.connections, RS:WaitForChild("Remotes"):WaitForChild("Battle").OnClientEvent:Connect(function() lastBattle = os.clock() end))
local checks = {}
-- third entry: the src/model/modes.lua mode that fight is scored as (false = no matching mode)
for _, spec in { { "StoryUI", "InStory", "story" }, { "BossRushUI", "InRush", "boss" }, { "RaidUI", "InRaid", "boss" }, { "SecretUI", "InFight", "boss" }, { "ElemRushUI", "InFight", "boss" }, { "DungeonUI", "InFight", false }, { "GuildUI", "InFight", "world" } } do
    local mod = RS:WaitForChild("Client"):WaitForChild(spec[1], 10)
    local m = mod and Game.require(mod)
    if m and type(m[spec[2]]) == "function" then table.insert(checks, { m[spec[2]], spec[3] }) else Core.log("activity: no", spec[1] .. "." .. spec[2]) end
end
function Activity.inRun()
    if #checks == 0 then return os.clock() - lastBattle < 45 end -- no game state available: fall back to "no battle event for 45 s"
    for _, c in checks do
        local ok, res = pcall(c[1])
        if ok and res then return true end
    end
    return false
end

-- The model mode of the fight in progress ("story", "boss", "world"), "infinite" outside a run, nil when unknown (no game state, or a fight with no matching mode).
function Activity.mode()
    if #checks == 0 then return nil end
    for _, c in checks do
        local ok, res = pcall(c[1])
        if ok and res then return c[2] or nil end
    end
    return "infinite"
end

-- Self-starting mode: returns poke(reason). `try(reason)` starts one run (it logs its own refusals). poke runs it when the mode is on and
-- ready, no higher mode is ready and no try is in flight; a poll also pokes every 2 s once 12 s have passed since the last try and nothing runs.
-- Call poke straight from the mode's "result" event to rejoin at once.
function Activity.runner(name, prio, isOn, ready, try)
    local pending, last = false, 0
    Activity.register(name, prio, function() return isOn() and ready() end)
    local function poke(reason)
        if pending or not (isOn() and ready()) or Activity.blocked(name) then return end
        pending = true
        task.spawn(function()
            local ok, err = pcall(try, reason)
            if not ok then Core.log("ERROR " .. name .. ":", err) end
            last, pending = os.clock(), false
        end)
    end
    task.spawn(function()
        while getgenv().PixelHub == Hub do
            task.wait(2)
            if getgenv().PixelHub ~= Hub then break end -- reloaded while waiting: the new copy owns the mode now
            if os.clock() - last > 12 and not Activity.inRun() then poke("not in a run") end
        end
    end)
    return poke
end

return Activity
