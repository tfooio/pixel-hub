-- Team advisor (published): recomputes the best team / gear / crest / pet from the live profile when the owned units, gear or pets change, shows it on
-- the Team tab, logs one line per recompute, and (Equip Best Team / Auto Equip) puts the team and gear on, strongest unit first.
-- The model is src/model/rankings.lua + modes.lua + loadout.lua, read through Hub.source and run in the background at a small time budget per frame.
-- Details: docs/features/team-advisor.md.
local Hub = ...
local UI, Game, Core, Net = Hub.UI, Hub.Game, Hub.Core, Hub.Net
local tab = UI and UI.Tabs.Team
if not (tab and Game and Net) then return end

local Http = game:GetService("HttpService")
local BUDGET = 0.004 -- seconds of model work per frame; UNVERIFIED that it is invisible, measured in docs/features/team-advisor.md
local MODEL = { "rankings", "modes", "loadout" }
local CACHE = Core.paths.config .. "/advisor.json"
local LOG = Core.paths.logs .. "/team-advisor.log"
local user = game:GetService("Players").LocalPlayer.Name

local box = tab:AddLeftGroupbox("Team")
local auto = box:AddToggle("AdvisorAuto", { Text = "Auto Update", Default = true })
local autoEquip = box:AddToggle("AdvisorEquip", { Text = "Auto Equip Best Team", Default = false })
local status = box:AddLabel("starting")
local rows = {}
for i = 1, 4 do rows[i] = box:AddLabel("-") end
local petLine = box:AddLabel("-")
local state = { running = false, result = nil, sig = nil, shown = nil }
local prio = {} -- unit key -> bare power, cached per shown result

-- What the model reads: owned units, gear pieces by type (copies capped at 4), pets. Levels, stars and crests do not change it (units are scored maxed, crests are not limited).
local function signature(p)
    local u, g, pe, n = {}, {}, {}, {}
    for k in pairs(p.owned or {}) do u[#u + 1] = k end
    table.sort(u)
    for _, x in pairs(p.gear or {}) do g[x.t] = math.min(4, (g[x.t] or 0) + 1) end -- a 4-unit team wears at most 4 copies of one piece
    for t, c in pairs(g) do n[#n + 1] = t .. "x" .. c end
    table.sort(n)
    for _, x in pairs(p.petBag or {}) do pe[#pe + 1] = tostring(x.k) end
    table.sort(pe)
    return table.concat(u, ",") .. "|" .. table.concat(n, ",") .. "|" .. table.concat(pe, ",")
end

local function modelSource(f) return Hub.source("src/model/" .. f .. ".lua") end
local modelSize
local function modelId() -- size of the three model files: a changed model invalidates the saved result
    if not modelSize then
        local n = 0
        for _, f in MODEL do local ok, src = pcall(modelSource, f) n += ok and #src or 0 end
        modelSize = tostring(n)
    end
    return modelSize
end

local function show(r, note)
    for i = 1, 4 do
        local m = r.team[i]
        rows[i]:SetText(m and ("%s: %s%s%s"):format(m.name, m.g1 ~= "" and m.g1 or "-", m.g2 ~= "" and " + " .. m.g2 or "", m.crest ~= "" and ", " .. m.crest or "") or "-")
    end
    local own, top
    for _, p in r.pets do
        top = top or p
        if p.own and not own then own = p end
    end
    local function pn(p) return p.name .. (p.shiny and " (shiny)" or "") end
    petLine:SetText(own and ("Pet: " .. pn(own) .. (top ~= own and ("; better: " .. pn(top)) or "")) or ("Best pet: " .. pn(top)))
    status:SetText(note)
    if state.shown ~= r then table.clear(prio) state.tries = 0 end
    state.shown = r
end

local function save(r)
    pcall(writefile, CACHE, Http:JSONEncode({ sig = r.sig, model = r.model, at = r.at, result = r.result }))
end

local function load()
    local ok, d = pcall(function() return Http:JSONDecode(readfile(CACHE)) end)
    return ok and type(d) == "table" and d.result and d or nil
end

-- Why it ran: new unit names, gear / pet count change, or the trigger given.
local function reason(prevSig, sig, trig)
    if trig then return trig end
    if not prevSig then return "first run" end
    local old = {}
    for k in (prevSig:match("^(.-)|") or ""):gmatch("[^,]+") do old[k] = true end
    local added = {}
    for k in (sig:match("^(.-)|") or ""):gmatch("[^,]+") do if not old[k] then added[#added + 1] = k end end
    if #added > 0 then return "+" .. table.concat(added, " +") end
    return "gear or pets changed"
end

local function log(why, r)
    local names = {}
    for i, m in r.team do names[i] = m.name end
    local pet = r.pets[1] and r.pets[1].name or "-"
    for _, p in r.pets do if p.own then pet = p.name break end end
    local line = ("[%s] %s | %s | team %s | pet %s | +%d%% gear in model\n"):format(os.date("%Y-%m-%d %H:%M:%S"), user, why, table.concat(names, ", "), pet, r.gain * 100 + 0.5)
    if not pcall(appendfile, LOG, line) and not isfile(LOG) then pcall(writefile, LOG, line) end
end

-- Runs the three model scripts in this thread (identity 2 for the game's modules) and returns the loadout result or nil + error.
local function runModel()
    local env = getgenv()
    local saved = { env.ModelBudget, env.RankingsLibOnly, env.ModesLibOnly, env.LoadoutPeakOnly }
    env.ModelBudget, env.ModelYield, env.RankingsLibOnly, env.ModesLibOnly, env.LoadoutPeakOnly = BUDGET, nil, true, true, true
    env.RankingState, env.ModesLib, env.LoadoutResult = nil, nil, nil
    if setthreadidentity then pcall(setthreadidentity, 2) end
    local ok, err = true, nil
    for _, f in MODEL do
        local fn, e = loadstring(modelSource(f), "=Pixel/model/" .. f)
        if not fn then ok, err = false, e break end
        local o, e2 = xpcall(fn, debug.traceback)
        if not o then ok, err = false, e2 break end
    end
    local res = env.LoadoutResult
    env.ModelBudget, env.ModelYield, env.RankingsLibOnly, env.ModesLibOnly, env.LoadoutPeakOnly = nil, nil, nil, nil, nil
    env.RankingState, env.ModesLib, env.LoadoutResult = nil, nil, nil
    return ok and res or nil, err
end

local lastErr
local function compute(trig)
    if state.running then return end
    state.running = true
    local sig, mid = signature(Game.profile), modelId()
    local prev = state.sig
    local t0 = os.clock()
    status:SetText("calculating")
    task.spawn(function()
        local res, err = runModel()
        if setthreadidentity then pcall(setthreadidentity, 8) end
        state.running = false
        if not res then
            lastErr = tostring(err)
            Core.log("ERROR advisor:", lastErr)
            status:SetText("failed, see log")
            state.sig = nil -- retry after the next change
            return
        end
        local r = { sig = sig, model = mid, at = os.time(), result = res, team = res.team, pets = res.pets, gain = res.gain }
        state.sig = sig
        save(r)
        log(reason(prev, sig, trig), r)
        show(res, ("updated %s, took %ds"):format(os.date("%H:%M"), os.clock() - t0))
    end)
end

box:AddButton("Recompute", function() compute("manual") end)

-- Equip the shown team. Strongest unit first (bare Meta.Power), so better fighters get the better copy of each wanted piece (rarity, then upgrade level, then
-- rolls); the copy a unit already wears wins a tie (no churn). Gear equip and SetTeam both apply in the middle of a run (tested live), so it just does it.
-- Whatever the profile does not show afterwards stays queued: it is retried every poll, and after the run ends. Crests are not touched.
local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Meta = Game.require(Shared:WaitForChild("Meta"))
local EquipM = Game.require(Shared:WaitForChild("Equip"))
local function shared(fn, ...) -- game modules require others at call time: identity 2 (see Game.require)
    if setthreadidentity then pcall(setthreadidentity, 2) end
    local ok, a = pcall(fn, ...)
    if setthreadidentity then pcall(setthreadidentity, 8) end
    if ok then return a end
end

local ORDER = { tank = 1, fighter = 2, healer = 3, support = 3, ranged = 4 }
local function power(p, key)
    if not prio[key] then
        prio[key] = (Meta and shared(function() return Meta.Power(Meta.FighterStats(p, key, nil, {}, nil)) end)) or 0
    end
    return prio[key]
end

local function pieceScore(g)
    return (g.r or 0) * 1e6 + (g.l or 0) * 1000 + (EquipM and shared(EquipM.Quality, g) or 0) * 100
end

-- want[key][slot] = gear id, order = team members strongest first
local function plan(p, r)
    local order = {}
    for i, m in ipairs(r.team) do order[i] = m end
    table.sort(order, function(a, b) return power(p, a.key) > power(p, b.key) end)
    local used, want = {}, {}
    for _, m in ipairs(order) do
        want[m.key] = {}
        for slot = 1, 2 do
            local def = m[slot == 1 and "t1" or "t2"]
            if def and def ~= "" then
                local cur = (p.equip[m.key] or {})[slot]
                local pick, top
                for id, g in pairs(p.gear) do
                    if g.t == def and not used[id] then
                        local sc = pieceScore(g) + (id == cur and 0.5 or 0)
                        if not top or sc > top then pick, top = id, sc end
                    end
                end
                if pick then used[pick] = true want[m.key][slot] = pick end
            end
        end
    end
    return want, order
end

local function teamKeys(order)
    local sorted = {}
    for i, m in ipairs(order) do sorted[i] = m end
    table.sort(sorted, function(a, b) return (ORDER[a.class] or 5) < (ORDER[b.class] or 5) end) -- tanks take the 2 front slots
    local keys = {}
    for i, m in ipairs(sorted) do keys[i] = m.key end
    return keys
end

-- How many pieces / the team order the profile does not show yet.
local function pending(p, want, keys)
    local n = 0
    for key, slots in pairs(want) do
        for slot, id in pairs(slots) do
            if ((p.equip[key] or {})[slot]) ~= id then n += 1 end
        end
    end
    for i, k in ipairs(keys) do if (p.team or {})[i] ~= k then n += 1 break end end
    return n
end

local function equipBest()
    local r = state.shown
    if not r then status:SetText("no team yet") return end
    if state.running or state.equipping then return end
    state.equipping = true
    local ok, err = pcall(function()
        local p = Game.profile
        local want, order = plan(p, r)
        for _, m in ipairs(order) do
            for slot = 1, 2 do
                local id = want[m.key][slot]
                if id and ((Game.profile.equip[m.key] or {})[slot]) ~= id then
                    local res = Net.call("Gear", "equip", m.key, slot, id)
                    if not res then -- most likely the same piece in the other slot: free it and retry once
                        Net.call("Gear", "unequip", m.key, 3 - slot)
                        Net.call("Gear", "equip", m.key, slot, id)
                    end
                end
            end
        end
        local keys = teamKeys(order)
        local cur = Game.profile.team or {}
        for i, k in ipairs(keys) do
            if cur[i] ~= k then Net.fire("SetTeam", keys) break end
        end
        task.wait(1.5) -- the server answers with the new profile
        local left = pending(Game.profile, want, keys)
        status:SetText(left == 0 and "team equipped" or ("%d left, queued"):format(left))
        state.queued = left > 0
        pcall(appendfile, LOG, ("[%s] %s | equip | %d left%s\n"):format(os.date("%Y-%m-%d %H:%M:%S"), user, left, Hub.Activity and Hub.Activity.inRun() and " (in a run)" or ""))
    end)
    state.equipping = false
    if not ok then Core.log("ERROR advisor equip:", err) status:SetText("equip failed, see log") end
end
box:AddButton("Equip Best Team", function() state.tries = 0 state.queued = true task.spawn(equipBest) end)

-- Main loop: poll the signature; a change must hold for 2 polls (about 10 s) before the search runs. A saved result for the same signature and model is shown instead of searching.
task.spawn(function()
    Game.ready(60)
    local cached = load()
    if cached and cached.model == modelId() then
        state.sig = cached.sig
        local r = cached.result
        r.sig = cached.sig
        show(r, "saved " .. os.date("%H:%M", cached.at))
    end
    local seen, stable = nil, 0
    while getgenv().PixelHub == Hub do
        task.wait(5)
        local p = Game.profile
        if p and auto.Value and not state.running then
            local sig = signature(p)
            if sig == state.sig then
                seen, stable = nil, 0
            elseif sig == seen then
                stable += 1
                if stable >= 2 then seen, stable = nil, 0 compute() end
            else
                seen, stable = sig, 0
            end
        end
        -- Auto Equip / queued equip: try now even in a run, give up for the moment after 2 tries, and try again once the run is over.
        if p and state.shown and not state.running and not state.equipping and (autoEquip.Value or state.queued) then
            local want, order = plan(p, state.shown)
            local left = pending(p, want, teamKeys(order))
            if left == 0 then
                state.tries, state.queued = 0, false
            else
                local inRun = Hub.Activity and Hub.Activity.inRun()
                if (state.tries or 0) < 2 or (not inRun and (state.tries or 0) < 5) then
                    state.tries = (state.tries or 0) + 1
                    task.spawn(equipBest)
                else
                    state.queued = true
                    status:SetText("queued until the run ends")
                end
            end
        end
    end
end)

return { signature = signature, compute = compute, state = state }
