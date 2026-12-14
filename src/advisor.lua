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
local follow = box:AddToggle("AdvisorMode", { Text = "Team For Running Mode", Default = true }) -- off: one all-round team for every mode
local pinDd = box:AddDropdown("AdvisorPins", { Text = "Pin Units (always on the team)", Values = {}, Default = {}, Multi = true, Dynamic = true })
local pinMap = {} -- dropdown text -> unit key, rebuilt from the owned units
local autoEquip = box:AddToggle("AdvisorEquip", { Text = "Auto Equip Best Team", Default = false })
local status = box:AddLabel("starting")
local rows = {}
for i = 1, 4 do rows[i] = box:AddLabel("-") end
local petLine = box:AddLabel("-")
local state = { running = false, result = nil, sig = nil, shown = nil, byMode = {}, active = "all" } -- byMode: "all" or a modes.lua id -> loadout result for state.sig
local function pinned() -- list of pinned unit keys (up to 4, sorted) and their dropdown names, or nil
    local names = {}
    for nm, on in pairs(pinDd.Value or {}) do if on and pinMap[nm] then names[#names + 1] = nm end end
    if #names == 0 then return nil end
    table.sort(names)
    local keys = {}
    for i = 1, math.min(4, #names) do keys[i] = pinMap[names[i]] end
    return keys, table.concat(names, ", ", 1, #keys)
end
-- Boss element(s) for the Boss mode: the Raid Boss dropdown while Auto Raid is on. Twin Devils start as a fire + water pair and fuse into dark at 30% hp
-- (user, 2026-12-12; the game's own table only says dark). Other modes stay neutral (no per-wave foe known).
local TWIN = { { "fire", 0.35 }, { "water", 0.35 }, { "dark", 0.3 } }
local function foeOf(mode)
    local L = Hub.UI.Library
    if mode ~= "boss" or not (L.Toggles.RaidOn and L.Toggles.RaidOn.Value) then return nil end
    local nm = L.Options.RaidBoss and L.Options.RaidBoss.Value
    local key
    for k, b in pairs(Hub.Game.require(game:GetService("ReplicatedStorage").Shared.Raid).Bosses) do if b.name == nm then key = k end end
    if key == "rb_twin" then return TWIN, "twin" end
    local el = key and Hub.Game.require(game:GetService("ReplicatedStorage").Shared.Elements).Foes[key]
    return el and { { el, 1 } } or nil, el
end
local function cacheKey(mode)
    local k = pinned()
    local _, f = foeOf(mode)
    return mode .. (f and ("@" .. f) or "") .. (k and ("+" .. table.concat(k, "+")) or "") -- results are kept per mode, boss element and pinned units
end
local MODE_NAMES = { all = "All-round", story = "Story", infinite = "Infinite", boss = "Boss fights", world = "World Boss" }
local prio = {} -- unit key -> bare power, cached per shown result

-- What the model reads: owned units with their +X, gear pieces by type (copies capped at 4), pets. Levels and crests do not change it (units are scored at level 80, crests are not limited).
local function signature(p)
    local u, g, pe, n, gr = {}, {}, {}, {}, {}
    for k in pairs(p.owned or {}) do u[#u + 1] = k end
    table.sort(u)
    for i, k in ipairs(u) do gr[i] = k .. p.owned[k] end
    for _, x in pairs(p.gear or {}) do g[x.t] = math.min(4, (g[x.t] or 0) + 1) end -- a 4-unit team wears at most 4 copies of one piece
    for t, c in pairs(g) do n[#n + 1] = t .. "x" .. c end
    table.sort(n)
    for _, x in pairs(p.petBag or {}) do pe[#pe + 1] = tostring(x.k) end
    table.sort(pe)
    return table.concat(u, ",") .. "|" .. table.concat(n, ",") .. "|" .. table.concat(pe, ",") .. "|" .. table.concat(gr, ",")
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
    state.shown, state.shownKey = r, cacheKey(state.active)
end

local function save(mid)
    pcall(writefile, CACHE, Http:JSONEncode({ sig = state.sig, model = mid, at = os.time(), modes = state.byMode }))
end

local function load()
    local ok, d = pcall(function() return Http:JSONDecode(readfile(CACHE)) end)
    if not (ok and type(d) == "table") then return nil end
    if not d.modes and d.result then d.modes = { all = d.result } end -- file written before per-mode results
    return d.modes and d or nil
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

local Defs = Game.require(game:GetService("ReplicatedStorage"):WaitForChild("Shared"):WaitForChild("Defs"))
local pinCount = -1
local function refreshPins(p) -- owned units into the Pin Unit dropdown (rebuilt when the owned count changes)
    local n = 0
    for _ in pairs(p.owned or {}) do n += 1 end
    if n == pinCount then return end
    pinCount = n
    local names = {}
    table.clear(pinMap)
    for k in pairs(p.owned or {}) do
        local c = Defs and Defs.Chars and Defs.Chars[k]
        local nm = c and c.name or k
        if not pinMap[nm] then pinMap[nm] = k names[#names + 1] = nm end
    end
    table.sort(names)
    if pinDd.SetValues then pinDd:SetValues(names) end
end

local function log(why, r, mode)
    local names = {}
    for i, m in r.team do names[i] = m.name end
    local pet = r.pets[1] and r.pets[1].name or "-"
    for _, p in r.pets do if p.own then pet = p.name break end end
    local line = ("[%s] %s | %s | %s | team %s | pet %s | +%d%% gear in model\n"):format(os.date("%Y-%m-%d %H:%M:%S"), user, why, MODE_NAMES[mode:match("^[^+@]+")] or mode, table.concat(names, ", "), pet, r.gain * 100 + 0.5)
    if not pcall(appendfile, LOG, line) and not isfile(LOG) then pcall(writefile, LOG, line) end
end

-- Runs the three model scripts in this thread (identity 2 for the game's modules) and returns the loadout result or nil + error.
local function runModel(mode, pin)
    local env = getgenv()
    env.LoadoutMust = pin
    env.LoadoutFoe = foeOf(mode)
    env.ModelBudget, env.ModelYield, env.RankingsLibOnly, env.ModesLibOnly, env.LoadoutPeakOnly = BUDGET, nil, true, true, true
    env.LoadoutModes = mode ~= "all" and { mode } or nil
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
    env.ModelBudget, env.ModelYield, env.RankingsLibOnly, env.ModesLibOnly, env.LoadoutPeakOnly, env.LoadoutModes, env.LoadoutMust, env.LoadoutFoe = nil, nil, nil, nil, nil, nil, nil, nil
    env.RankingState, env.ModesLib, env.LoadoutResult = nil, nil, nil
    return ok and res or nil, err
end

local lastErr
local function compute(trig, mode)
    if state.running then return end
    mode = mode or state.active
    local pin, key = pinned(), cacheKey(mode)
    local _, pinText = pinned()
    state.running = true
    local sig, mid = signature(Game.profile), modelId()
    local prev = state.sig
    local t0 = os.clock()
    status:SetText("calculating")
    task.spawn(function()
        local res, err = runModel(mode, pin)
        if setthreadidentity then pcall(setthreadidentity, 8) end
        state.running = false
        if not res then
            lastErr = tostring(err)
            Core.log("ERROR advisor:", lastErr)
            status:SetText("failed, see log")
            state.sig = nil -- retry after the next change
            return
        end
        if sig ~= state.sig then state.byMode = {} end -- owned units, gear or pets changed: every saved mode result is stale
        state.sig = sig
        state.byMode[key] = res
        save(mid)
        log(reason(prev, sig, trig), res, key)
        if key == cacheKey(state.active) then show(res, ("%s%s, updated %s, took %ds"):format(MODE_NAMES[mode] or mode, pinText and (" + " .. pinText) or "", os.date("%H:%M"), os.clock() - t0)) end
    end)
end

box:AddButton("Recompute", function() compute("manual", state.active) end)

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
    if follow.Value and Hub.Activity and Hub.Activity.mode then state.active = Hub.Activity.mode() or "all" end
    local cached = load()
    if cached and cached.model == modelId() then
        state.sig = cached.sig
        state.byMode = cached.modes
        if state.byMode[cacheKey(state.active)] then show(state.byMode[cacheKey(state.active)], "saved " .. os.date("%H:%M", cached.at)) end
    end
    local seen, stable = nil, 0
    local modeSeen, modeStable = nil, 0
    while getgenv().PixelHub == Hub do
        task.wait(5)
        local p = Game.profile
        -- The mode to aim for: the fight in progress (Hub.Activity.mode), held for 2 polls (about 10 s) before it counts, so a stage change does not swap gear.
        if p then refreshPins(p) end
        local want = "all"
        if follow.Value and Hub.Activity and Hub.Activity.mode then want = Hub.Activity.mode() or "all" end
        if want == state.active then
            modeSeen, modeStable = nil, 0
        elseif want == modeSeen then
            modeStable += 1
            if modeStable >= 2 then state.active, modeSeen, modeStable = want, nil, 0 end
        else
            modeSeen, modeStable = want, 0
        end
        if p and auto.Value and not state.running then
            local sig = signature(p)
            if sig == state.sig then
                seen, stable = nil, 0
                local have = state.byMode[cacheKey(state.active)]
                if have and state.shownKey ~= cacheKey(state.active) then
                    show(have, (MODE_NAMES[state.active] or state.active) .. (select(2, pinned()) and (" + " .. select(2, pinned())) or ""))
                elseif not have then
                    compute(state.sig and ("mode " .. state.active) or nil, state.active)
                end
            elseif sig == seen then
                stable += 1
                if stable >= 2 then seen, stable = nil, 0 compute(nil, state.active) end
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
