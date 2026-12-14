-- Game: the one reader of the live profile (gems, cooldowns, team, switches). Every feature reads state here, never from a copy of its own.
-- We keep the table the game's own PlayerData module holds.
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
-- Since the 2026-12-13 game update the profile no longer comes on a Data remote: the game's Client.PlayerData module holds it (Get / Changed).
local PD
do
    local m = RS:WaitForChild("Client", 30)
    m = m and m:WaitForChild("PlayerData", 30)
    if m then
        if setthreadidentity then pcall(setthreadidentity, 2) end
        local ok, res = pcall(require, m)
        if setthreadidentity then pcall(setthreadidentity, 8) end
        if ok then PD = res else Hub.Core.log("ERROR Game: PlayerData", res) end
    end
end
if PD then
    task.spawn(function()
        PD.WaitUntilLoaded()
        take(PD.Get())
        local h = PD.Changed(function() take(PD.Get()) end)
        table.insert(Hub.connections, { Disconnect = function() if type(h) == "function" then h() elseif type(h) == "table" and h.Disconnect then h:Disconnect() end end })
    end)
else
    Hub.Core.log("ERROR Game: no PlayerData module, profile unavailable")
end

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

-- Server clock (the game dropped Defs.ServerNow; Shared.ServerClock.Now replaces it).
local Clock = Game.require(RS.Shared.ServerClock)
function Game.serverNow() return Clock and Clock.Now() or os.time() end

-- Waits for the first profile (seconds); returns it or nil.
function Game.ready(timeout)
    local t0 = os.clock()
    while not Game.profile and os.clock() - t0 < (timeout or 30) do task.wait(0.1) end
    return Game.profile
end

-- Server time in seconds (epoch).
function Game.now()
    return Game.serverNow() -- the profile no longer carries a clock (2026-12-13 update)
end

return Game
