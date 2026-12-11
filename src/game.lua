-- Game: the one reader of the live profile (gems, cooldowns, team, switches). Every feature reads state here, never from a copy of its own.
-- The server sends the whole profile table on the Data remote; the game's own UI keeps the newest one. We keep the same table.
local Hub = ...
local RS = game:GetService("ReplicatedStorage")

local Game = { profile = nil, at = 0 }
local subs = {}

local function isProfile(t) return type(t) == "table" and t.gems ~= nil and t.equip ~= nil end

local function take(t)
    if not isProfile(t) then return end
    Game.profile, Game.at = t, os.clock()
    for _, fn in table.clone(subs) do
        task.spawn(function()
            local ok, err = pcall(fn, t)
            if not ok then Hub.Core.log("ERROR Game.onData:", err) end
        end)
    end
end

-- Profile that arrived before we connected: find the table the game's own UI holds.
if filtergc then
    local ok, t = pcall(filtergc, "table", { Keys = { "gems", "level", "xp", "equip" } }, true)
    if ok then take(t) end
end
local remote = RS:WaitForChild("Remotes"):WaitForChild("Data")
table.insert(Hub.connections, remote.OnClientEvent:Connect(take))

-- Calls fn(profile) on every Data event; returns an unsubscribe function.
function Game.onData(fn)
    table.insert(subs, fn)
    return function() local i = table.find(subs, fn) if i then table.remove(subs, i) end end
end

-- Game modules need thread identity 2, UI work identity 8: require one of the game's own modules (nil + message on failure).
function Game.require(inst)
    if setthreadidentity then pcall(setthreadidentity, 2) end
    local ok, res = pcall(require, inst)
    if setthreadidentity then pcall(setthreadidentity, 8) end
    if ok then return res end
    return nil, tostring(res)
end

-- Waits for the first profile (seconds); returns it or nil.
function Game.ready(timeout)
    local t0 = os.clock()
    while not Game.profile and os.clock() - t0 < (timeout or 30) do task.wait(0.1) end
    return Game.profile
end

-- Server time in seconds: the profile's own clock plus the time since it arrived.
function Game.now()
    return (Game.profile and tonumber(Game.profile.now) or os.time()) + (os.clock() - Game.at)
end

return Game
