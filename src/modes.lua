-- Modes: the only code that flips the game's own switches (auto battle, story auto, raid auto, boss rush auto, secret boss auto, speed).
-- A feature does not fire the Setting remote; it says what it wants: Modes.want("storyAuto", true, "Keeper", 10).
-- Several features may want the same switch: the highest priority wins, equal priority = the newest request, and the loser is logged once.
-- Modes compares the want with the profile on every Data event and on every change, and fixes the difference.
local Hub = ...
local Core, Game, Net = Hub.Core, Hub.Game, Hub.Net

local Modes = {}

-- The game's own UI mirrors a changed switch into its profile table right away; we do the same so the next compare sees it.
local function opts(p) p.opts = p.opts or {} return p.opts end
local SW = {
    auto = { get = function(p) return p.auto == true end, fire = function(v, p) p.auto = v Net.fire("Setting", "auto", v) end },
    storyAuto = { -- false = off, true = next stage (a loss sends the game to Infinite), "repeat" = replay the same stage
        get = function(p) if p.storyAuto == "repeat" then return "repeat" end return p.storyAuto == true end, fire = function(v, p) p.storyAuto = v Net.fire("Setting", "storyAuto", v) end,
    },
    raidAuto = { get = function(p) return p.raidAuto == true end, fire = function(v, p) p.raidAuto = v Net.fire("Setting", "raidAuto", v) end },
    rushAuto = { get = function(p) return opts(p).rushAuto == true end, fire = function(v, p) opts(p).rushAuto = v Net.fire("Setting", "opt", { "rushAuto", v }) end },
    sbAuto = { -- the game never has "fight the secret boss" and "ignore the secret boss" on together
        get = function(p) return opts(p).sbAuto == true end,
        fire = function(v, p)
            if v and opts(p).sbIgnore then opts(p).sbIgnore = false Net.fire("Setting", "opt", { "sbIgnore", false }) end
            opts(p).sbAuto = v
            Net.fire("Setting", "opt", { "sbAuto", v })
        end,
    },
    speed = { -- free accounts stop at 2, the speed pass gives 3
        get = function(p) return tonumber(p.speed) or 1 end,
        clamp = function(v, p) return math.clamp(math.floor(v), 1, (p.passOwn and p.passOwn.speed) and 3 or 2) end,
        fire = function(v, p) p.speed = v Net.fire("Setting", "speed", v) end,
    },
}

local wants, seq, logged = {}, 0, {}

local function winner(name)
    local best, who
    for owner, w in wants[name] or {} do
        if not best or w.prio > best.prio or (w.prio == best.prio and w.seq > best.seq) then best, who = w, owner end
    end
    return best and best.value, who
end

local tries = {}
local function reconcile()
    local p = Game.profile
    if not p then return end
    for name, sw in SW do
        local want, who = winner(name)
        if want ~= nil then
            if sw.clamp then want = sw.clamp(want, p) end
            for owner, w in wants[name] do -- one log line per losing request
                local key = name .. owner .. tostring(w.value) .. who
                if owner ~= who and w.value ~= winner(name) and not logged[key] then
                    logged[key] = true
                    Core.log("modes: conflict on", name, "-", who, "wins over", owner)
                end
            end
            if sw.get(p) == want then
                if tries[name] then tries[name].n = 0 end -- keep `last`: a stale Data event right after our call must not look like a refusal
            else
                local t = tries[name]
                if not t or t.value ~= want or os.clock() - t.at > 30 then t = { n = 0, at = os.clock(), last = 0, value = want } tries[name] = t end
                if os.clock() - t.last < 2 then
                    -- the server needs a moment to answer: a Data event that still shows the old value right after our call is not a refusal
                elseif t.n < 3 then
                    t.n += 1
                    t.last = os.clock()
                    sw.fire(want, p)
                elseif not t.warned then
                    t.warned = true
                    Core.log("ERROR modes:", name, "stays at", tostring(sw.get(p)), "after 3 tries, wanted", tostring(want), "- retrying in 30 s")
                end
            end
        end
    end
end

local pending = false
local function schedule() -- one pass per frame, however many changes arrived
    if pending then return end
    pending = true
    task.defer(function() pending = false local ok, err = pcall(reconcile) if not ok then Core.log("ERROR modes:", err) end end)
end

function Modes.want(name, value, owner, prio)
    assert(SW[name], "Modes: unknown switch " .. tostring(name))
    seq += 1
    wants[name] = wants[name] or {}
    wants[name][owner] = { value = value, prio = prio or 0, seq = seq }
    schedule()
end

function Modes.release(name, owner)
    if wants[name] then wants[name][owner] = nil end
    schedule()
end

-- What would be set now (nil = nobody wants it), and by whom.
function Modes.wanted(name) return winner(name) end

Game.onData(schedule)
schedule()

return Modes
