-- Auto Tavern + Auto Food. Tavern quests are weekly (board = f(userId, week, reroll), each quest sendable once), so this sends every quest the
-- moment the week starts and collects each slot when it is back. Parties come from `plan`, a pure function over the profile (benched units only).
-- Reroll (1 free per week) is used only when the computed second board pays more. `recall` is never called. Details: docs/features/tavern.md.
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Auto
if not tab then return end

local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local T = Game.require(Shared:WaitForChild("Tavern"))
local Defs = Game.require(Shared:WaitForChild("Defs"))
local Elements = Game.require(Shared:WaitForChild("Elements"))
local Ramen = Game.require(Shared:WaitForChild("Ramen"))
if not (T and Defs and Elements and Ramen) then Core.log("ERROR tavern: game modules not found") return end

-- ===== planner (pure: no remotes, no UI) =====

local function score(p, key)
    local c = Defs.Chars[key]
    return 0.04 * (tonumber(p.owned[key]) or 0) + (c.rarity == 1 and 0.1 or 0) + Defs.LevelOf(p, key) / 1e5
end

-- Units that may be sent: owned, real, not on the team, not already away. Sorted best first.
local function pool(p, now)
    local onTeam = {}
    for _, k in ipairs(type(p.team) == "table" and p.team or {}) do onTeam[k] = true end
    local out = {}
    for key in pairs(p.owned or {}) do
        local c = Defs.Chars[key]
        if c and not c.test and not onTeam[key] and not T.IsAway(p, key, now) then out[#out + 1] = { key = key, s = score(p, key), class = c.class } end
    end
    table.sort(out, function(a, b) if a.s ~= b.s then return a.s > b.s end return a.key < b.key end)
    return out
end

-- Fill one party from `units` (best first): meet every req, then top up to the size. nil if the pool cannot.
local function build(units, mission, force, distinct)
    local party, inP, classes = {}, {}, {}
    local function add(u)
        if inP[u.key] or #party >= mission.size or (distinct and classes[u.class]) then return end
        inP[u.key], classes[u.class] = true, true
        party[#party + 1] = u.key
    end
    if force then add(force) end
    local reqs = table.clone(mission.reqs)
    local fitN = {}
    for _, r in ipairs(reqs) do
        local n = 0
        for _, u in ipairs(units) do if T.Fits(r, u.key) then n += 1 end end
        fitN[r] = n
    end
    table.sort(reqs, function(a, b) return fitN[a] < fitN[b] end) -- scarcest requirement first
    for _, r in ipairs(reqs) do
        local have = 0
        for _, k in ipairs(party) do if T.Fits(r, k) then have += 1 end end
        for _, u in ipairs(units) do
            if have >= r.n then break end
            if not inP[u.key] and T.Fits(r, u.key) and not (distinct and classes[u.class]) then add(u) have += 1 end
        end
    end
    for _, u in ipairs(units) do add(u) end
    return #party == mission.size and party or nil
end

local function subset(units, keep)
    local out = {}
    for _, u in ipairs(units) do if keep(u) then out[#out + 1] = u end end
    return out
end

-- Best party for one mission: the plain best-first party, then one variant per bonus condition; highest multiplier wins, ties keep the plain one.
local function best(p, mission, units)
    local tries = { build(units, mission) }
    local function try(party) if party then tries[#tries + 1] = party end end
    if not tries[1] or T.Met(p, mission, tries[1]).mult < T.MaxMult then
        local b = mission.bonus
        if b == "sameEl" then
            local seen = {}
            for _, u in ipairs(units) do
                local el = Elements.Of(u.key)
                if el and not seen[el] then seen[el] = true try(build(subset(units, function(x) return Elements.Of(x.key) == el end), mission)) end
            end
        elseif b == "level" then try(build(subset(units, function(u) return Defs.LevelOf(p, u.key) >= T.BonusLevel end), mission))
        elseif b == "grade5" then
            for _, u in ipairs(units) do
                if (tonumber(p.owned[u.key]) or 0) >= Defs.MaxStars then try(build(units, mission, u)) break end
            end
        elseif b == "awake" then try(build(subset(units, function(u) return (p.evo and p.evo[u.key] == true) or Defs.IsSecret(u.key) end), mission))
        elseif b == "classes" then try(build(units, mission, nil, true)) end
    end
    local bestParty, bestRes
    for _, party in ipairs(tries) do
        local m = T.Met(p, mission, party)
        if m.all and m.full and (not bestRes or m.mult > bestRes.mult) then bestParty, bestRes = party, m end
    end
    return bestParty, bestRes
end

-- Plan the quests in `idxs` (highest pay first, so the best units go to the best quest). Returns { {idx, party, mult}, ... } and the gem value.
local function plan(p, board, idxs, now)
    local units = pool(p, now)
    local order = table.clone(idxs)
    table.sort(order, function(a, b) return a > b end)
    local out, value = {}, 0
    for _, idx in ipairs(order) do
        local party, res = best(p, board[idx], units)
        if party then
            out[#out + 1] = { idx = idx, party = party, mult = res.mult }
            value += T.Pay.gems[idx].gems * res.mult
            local used = {}
            for _, k in ipairs(party) do used[k] = true end
            units = subset(units, function(u) return not used[u.key] end)
        end
    end
    return out, value
end

-- ===== UI =====

local box = tab:AddLeftGroupbox("Tavern")
local on = box:AddToggle("TavernOn", { Text = "Auto Tavern", Default = false })
local rerollOn = box:AddToggle("TavernReroll", { Text = "Reroll Weak Board", Default = false })
local line = box:AddLabel("off")
local food = tab:AddRightGroupbox("Food")
local MEALS, mealNames = {}, {} -- every meal the game has (Ramen.Meals), in the game's order: display name -> id
for _, m in Ramen and Ramen.Meals or {} do
    local name = string.lower(m.name):gsub("(%a)([%w']*)", function(a, b) return string.upper(a) .. b end)
    MEALS[name] = m.id
    mealNames[#mealNames + 1] = name
end
local foodOn = food:AddToggle("FoodOn", { Text = "Auto Food", Default = false })
local foodDd = food:AddDropdown("FoodPick", { Text = "Food", Values = mealNames, Default = MEALS["Taiyaki"] and "Taiyaki" or mealNames[1] })
local replaceOn = food:AddToggle("FoodReplace", { Text = "Replace Other Food", Default = false })
local foodLine = food:AddLabel("off")

local stats = { sent = 0, back = 0, gems = 0, eaten = 0 }
local function say(t) line:SetText(t) end
local uid = game:GetService("Players").LocalPlayer.UserId

-- ===== Tavern loop =====

local failedAt, sentKey = {}, {} -- retry pause after a refusal; quests sent this week (guards a Data event that arrives late)

local function step()
    local p = Game.profile
    if not p then return 2 end
    local now = T.Now()

    -- 1. collect every run that is back
    local pending, soonest = 0, nil
    for _, r in ipairs(T.Runs(p, now)) do
        if r.left <= 0 then
            local res, msg = Net.call("Tavern", "collect", r.slot)
            if res then
                stats.back += 1
                stats.gems += tonumber(res.rw and res.rw.gems) or 0
                Core.log("tavern: back -", tostring(res.n), "gems", tostring(res.rw and res.rw.gems), res.lucky and "LUCKY" or "")
                return 1
            end
            Core.log("tavern: collect refused -", msg)
            say("collect refused: " .. tostring(msg))
            return 30
        end
        pending += 1
        soonest = math.min(soonest or r.left, r.left)
    end

    -- 2. quests still open this week
    local day, re, took = T.Today(p, now)
    local board = T.Board(uid, day, re)
    local open = {}
    for i = 1, T.Count(p) do
        if not took[tostring(i)] and not sentKey[day .. "_" .. re .. "_" .. i] then open[#open + 1] = i end
    end
    local untouched = #open == T.Count(p) and next(took) == nil

    -- 3. free reroll: only before anything is sent, only if the second board pays > 5% more
    if rerollOn.Value and untouched and re < T.MaxRerolls and T.FreeRerolls > re then
        local _, v0 = plan(p, board, open, now)
        local _, v1 = plan(p, T.Board(uid, day, re + 1), open, now)
        if v1 > v0 * 1.05 then
            Core.log("tavern: reroll, board value", math.floor(v0), "->", math.floor(v1))
            local res, msg = Net.call("Tavern", "reroll")
            if not res then Core.log("tavern: reroll refused -", msg) failedAt.reroll = os.clock() end
            return 2
        end
    end

    -- 4. send as many open quests as there are free slots
    local free = T.SlotCount(p) - #T.Runs(p, now)
    local want = {}
    for _, i in ipairs(open) do if os.clock() - (failedAt[i] or -1e9) > 120 then want[#want + 1] = i end end
    if #want > 0 and free > 0 then
        local picks = plan(p, board, want, now)
        for _, pick in ipairs(picks) do
            if free <= 0 then break end
            local res, msg = Net.call("Tavern", "send", pick.idx, pick.party)
            if res then
                free -= 1
                stats.sent += 1
                sentKey[day .. "_" .. re .. "_" .. pick.idx] = true
                Core.log("tavern: sent", board[pick.idx].name, "mult", pick.mult, table.concat(pick.party, ","))
            else
                failedAt[pick.idx] = os.clock()
                Core.log("tavern: send refused -", board[pick.idx].name, msg)
            end
        end
        if #picks < #want then Core.log("tavern: no valid party for", #want - #picks, "quest(s)") end
        return 2
    end

    -- 5. nothing to do now: show why and wait
    if pending > 0 then
        say(string.format("%d out, back in %s", pending, T.TimeText(soonest)))
        return math.max(1, math.min(15, soonest + 0.5))
    end
    if #open == 0 then
        say("done - next board in " .. T.LeftText((day + 1) * T.Period - now))
        return 30
    end
    say("waiting: " .. (free <= 0 and "no free slot" or "retrying a refused quest"))
    return 15
end

on:OnChanged(function(v)
    if not v then say("off") end
end)
task.spawn(function()
    while getgenv().PixelHub == Hub do
        if on.Value then
            local ok, wait = pcall(step)
            if not ok then Core.log("ERROR tavern:", wait) say("error, retrying") wait = 30 end
            task.wait(wait)
        else
            task.wait(1)
        end
    end
end)

-- ===== Food loop =====

local lastAct = 0 -- clock of our last cook/eat: wait for a newer profile before deciding again (the first answer can still show the old buff)
local function foodStep()
    local p = Game.profile
    if not p then return 2 end
    if Game.at < lastAct and os.clock() - lastAct < 10 then return 1 end
    local id = MEALS[foodDd.Value]
    if not (id and Ramen.MealById[id]) then return 30 end
    local now = T.Now() -- Ramen.Now() requires Defs at call time (wrong thread identity here)
    local cur, left = Ramen.Meal(p, now)
    local other = cur and cur.id ~= id
    if other and not replaceOn.Value then
        foodLine:SetText("other food active: " .. cur.name)
        return 60
    end
    if cur and not other and left >= 3600 then
        foodLine:SetText(string.format("%s %s left", cur.name, Ramen.TimeText(left)))
        return math.max(5, math.min(60, left - 3600 + 1))
    end
    if Ramen.Food(p, id) < 1 then
        if Ramen.MaxCook(p, id) < 1 then
            local _, need = Ramen.CanCook(p, id, 1)
            local parts = {}
            for k, n in pairs(need) do parts[#parts + 1] = n .. " " .. k end
            foodLine:SetText("need " .. table.concat(parts, ", "))
            return 120
        end
        local res, msg = Net.call("Ramen", "cook", id, 1)
        if not res then foodLine:SetText("cook refused: " .. tostring(msg)) return 60 end
        lastAct = os.clock()
        return 1
    end
    local res, msg = Net.call("Ramen", "eat", id, other and true or false)
    if not res then foodLine:SetText("eat refused: " .. tostring(msg)) return 60 end
    stats.eaten += 1
    lastAct = os.clock()
    foodLine:SetText("ate " .. Ramen.MealById[id].name)
    return 2
end

foodOn:OnChanged(function(v)
    if not v then foodLine:SetText("off") end
end)
task.spawn(function()
    while getgenv().PixelHub == Hub do
        if foodOn.Value then
            local ok, wait = pcall(foodStep)
            if not ok then Core.log("ERROR food:", wait) foodLine:SetText("error, retrying") wait = 60 end
            task.wait(wait)
        else
            task.wait(1)
        end
    end
end)

return { stats = stats, plan = plan, pool = pool }
