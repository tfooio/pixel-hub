-- Team to aim for + gear, crest and pet per unit (not shipped). A MODEL: see tools/modes.lua for what it assumes.
-- Run order, same session, thread identity 2: tools/rankings.lua, then tools/modes.lua with getgenv().ModesLibOnly = true, then this.
-- Two pools: "reachable" (every non-born unit, maxed) and "owned" (units you own, maxed). Writes Pixel Hub/Logs/loadout.md.
local RS = game:GetService("ReplicatedStorage")
local Defs, Meta, Equip, Crests, Pets = require(RS.Shared.Defs), require(RS.Shared.Meta), require(RS.Shared.Equip), require(RS.Shared.Crests), require(RS.Shared.Pets)
local P = getgenv().PixelHub.Game.profile
local L = getgenv().ModesLib
assert(L and getgenv().RankingState, "run tools/rankings.lua and tools/modes.lua (ModesLibOnly) first")
local fake, units, teamScore, MODES = L.fake, L.units, L.teamScore, L.MODES
if getgenv().LoadoutModes then -- the hub advisor can ask for one mode (ids from modes.lua: story, infinite, boss, world) instead of the all-round blend
    local want, only = getgenv().LoadoutModes, {}
    for _, M in ipairs(MODES) do if table.find(want, M.id) then only[#only + 1] = M end end
    if #only > 0 then MODES = only end
end
local Y = getgenv().ModelYield
local function nm(k) return Defs.Chars[k].name or k end
local function cls(k) return Defs.Chars[k].class end

local pieces, gname = {}, {}
for pid, g in fake.gear do
    gname[pid] = Meta.GearName(g)
    if pid:sub(1, 2) == "m_" and Equip.Defs[g.t].r <= 5 then pieces[#pieces + 1] = pid end
end
table.sort(pieces)
local crestIds = {}
for _, id in Crests.Order do if Crests.Defs[id].r <= 4 then crestIds[#crestIds + 1] = id end end
local function clash(a, b) return a ~= "" and b ~= "" and gname[a] == gname[b] end
local curPieces, limit = pieces, nil -- limit: gear def id -> copies you own (nil = unlimited)
local function okPiece(team, u, slot, id)
    if clash(id, fake.equip[u][3 - slot]) then return false end
    if limit then
        local def, used = fake.gear[id].t, 0
        for _, w in ipairs(team) do
            for sl = 1, 2 do
                local x = fake.equip[w][sl]
                if not (w == u and sl == slot) and x ~= "" and fake.gear[x].t == def then used += 1 end
            end
        end
        if used >= (limit[def] or 0) then return false end
    end
    return true
end

local function modeScores(t)
    Y()
    local r = {}
    for i, M in ipairs(MODES) do r[i] = (teamScore(t, M)) end
    return r
end
-- The mode model and the game's own power formula disagree on gear (the model values special damage and energy more), so loadouts
-- and pets are tuned on the average of both, each relative to the starting value.
local function blend(team, base, basePow)
    local s, v = modeScores(team), 0
    for i = 1, #MODES do v += s[i] / base[i] end
    fake.team = team
    return 0.5 * v / #MODES + 0.5 * Meta.TeamPower(fake) / basePow
end
local function baseOf(team) local b = modeScores(team) fake.team = team return b, Meta.TeamPower(fake) end

-- pool: best damage dealers + best solo + best 3 of each support role, then every 4-team in each mode
local function searchPool(filter)
    local cand = {}
    for _, u in ipairs(units) do if filter(u) then cand[#cand + 1] = u end end
    local pool, seen = {}, {}
    local function add(u) if not seen[u] then seen[u] = true pool[#pool + 1] = u end end
    for _, M in ipairs(MODES) do
        local d, s = {}, {}
        for _, u in ipairs(cand) do local sc, dps = teamScore({ u }, M) d[u], s[u] = dps, sc end
        local byD, byS = table.clone(cand), table.clone(cand)
        table.sort(byD, function(x, y) return d[x] > d[y] end)
        table.sort(byS, function(x, y) return s[x] > s[y] end)
        for i = 1, 10 do add(byD[i]) end
        for i = 1, 4 do add(byS[i]) end
        for _, c in { "tank", "support", "healer" } do
            local n = 0
            for _, u in ipairs(byS) do if cls(u) == c and n < 3 then add(u) n += 1 end end
        end
    end
    local must = getgenv().LoadoutMust -- unit key (or list of keys) every team must contain (pinned units), nil = free search
    if type(must) == "string" then must = { must } end
    if must then
        local ok = {}
        for _, u in ipairs(must) do if filter(u) then add(u) ok[#ok + 1] = u end end
        must = #ok > 0 and ok or nil
    end
    local function has(tm)
        for _, u in ipairs(must) do if tm[1] ~= u and tm[2] ~= u and tm[3] ~= u and tm[4] ~= u then return false end end
        return true
    end
    local teams, bestPer = {}, {}
    for mi, M in ipairs(MODES) do
        local best, cnt, tm = {}, 0, { "", "", "", "" }
        local n = #pool
        for a = 1, n - 3 do for b = a + 1, n - 2 do for c = b + 1, n - 1 do for d = c + 1, n do
            tm[1], tm[2], tm[3], tm[4] = pool[a], pool[b], pool[c], pool[d]
            local sc = (not must or has(tm)) and (teamScore(tm, M)) or -1
            cnt += 1
            Y()
            if sc >= 0 and (#best < 6 or sc > best[#best].sc) then
                best[#best + 1] = { sc = sc, t = { tm[1], tm[2], tm[3], tm[4] } }
                table.sort(best, function(x, y) return x.sc > y.sc end)
                if #best > 6 then best[#best] = nil end
            end
        end end end end
        bestPer[mi] = best[1].sc
        for _, r in ipairs(best) do teams[table.concat(r.t, ",")] = r.t end
    end
    -- all-round pick: highest mean share of each mode's best
    local picks = {}
    for _, t in pairs(teams) do
        local sc = modeScores(t)
        local sh, sum = {}, 0
        for i = 1, #MODES do sh[i] = math.min(1, sc[i] / bestPer[i]) sum += sh[i] end
        picks[#picks + 1] = { t = t, sh = sh, v = sum / #MODES }
    end
    table.sort(picks, function(x, y) return x.v > y.v end)
    return picks
end

-- tune gear/crest per unit for the team, objective = sum of mode scores relative to the starting scores
local function tune(team)
    if limit then -- drop copies the team cannot have
        for _, u in ipairs(team) do
            for slot = 1, 2 do
                local x = fake.equip[u][slot]
                if x ~= "" then fake.equip[u][slot] = "" if not okPiece(team, u, slot, x) then x = "" end fake.equip[u][slot] = x end
            end
        end
    end
    local base, bp = baseOf(team)
    local function obj() return blend(team, base, bp) end
    local function climb()
      for _ = 1, 4 do
        local moved = false
        for _, u in ipairs(team) do
            local e = fake.equip[u]
            for slot = 1, 2 do
                local cur, keep = obj(), e[slot]
                local bp = nil
                for _, id in ipairs(curPieces) do
                    if okPiece(team, u, slot, id) then e[slot] = id local v = obj() if v > cur + 1e-9 then cur, bp = v, id end end
                end
                e[slot] = bp or keep
                if bp and bp ~= keep then moved = true end
            end
            local cur, keep, bp = obj(), fake.crests[u], nil
            for _, id in ipairs(crestIds) do fake.crests[u] = id local v = obj() if v > cur + 1e-9 then cur, bp = v, id end end
            fake.crests[u] = bp or keep
            if bp and bp ~= keep then moved = true end
        end
        if not moved then break end
      end
    end
    -- Slot-by-slot climbing can strand the best piece on the wrong unit, so also try swapping any two worn pieces, then climb again.
    local function swaps()
        local any, pos = false, {}
        for _, u in ipairs(team) do pos[#pos + 1] = { u, 1 } pos[#pos + 1] = { u, 2 } end
        for i = 1, #pos - 1 do
            for j = i + 1, #pos do
                local ua, sa, ub, sb = pos[i][1], pos[i][2], pos[j][1], pos[j][2]
                local x, y = fake.equip[ua][sa], fake.equip[ub][sb]
                if x ~= y then
                    local cur = obj()
                    fake.equip[ua][sa], fake.equip[ub][sb] = y, x
                    local bad = clash(fake.equip[ua][1], fake.equip[ua][2]) or clash(fake.equip[ub][1], fake.equip[ub][2])
                    if bad or obj() <= cur + 1e-9 then fake.equip[ua][sa], fake.equip[ub][sb] = x, y else any = true end
                end
            end
        end
        return any
    end
    for _ = 1, 3 do
        climb()
        if not swaps() then break end
    end
    return obj()
end

local ownPet = {}
for _, p in P.petBag do ownPet[Pets.Defs[p.k].name] = true end
local function pets(team, allowSecret)
    fake.petBag, fake.petId = {}, nil
    local base, bp = baseOf(team)
    local rows = {}
    for k, d in Pets.Defs do
        if not d.retired and (allowSecret or not d.secret) then
            for _, shiny in { false, true } do
                if not shiny or d.canShiny then
                    local rolls = {}
                    for stat in d.passive.stats do rolls[stat] = Pets.RollHi end
                    fake.petBag = { m = { k = k, st = Pets.MaxStars, s = rolls, sh = shiny and Pets.SHINY_ON or nil } }
                    fake.petId = "m"
                    rows[#rows + 1] = { name = d.name .. (shiny and " (shiny)" or "") .. (d.secret and " [secret pet]" or "") .. (ownPet[d.name] and " (you own it)" or ""), pet = d.name, shiny = shiny, own = ownPet[d.name] or false, v = blend(team, base, bp) - 1 }
                end
            end
        end
    end
    fake.petBag, fake.petId = {}, nil
    table.sort(rows, function(a, b) return a.v > b.v end)
    return rows
end

local out = {}
local function say(s) out[#out + 1] = s end
say("# Team to aim for (model)")
say("")
say("Units maxed (5 stars, evolved, level 80, bond 10); gear = perfect-roll pieces at the break cap (level 10) up to mythic; crests up to mythic; pets at 5 stars with a max roll. Loadouts are tuned for the team as a whole, scored across Story, Infinite, Boss fights and World Boss equally. Pieces are assumed to be available in the copies needed. It is a model of damage and durability, not a simulation.")

local function report(title, picks, allowSecret)
    local pick, shares = picks[1].t, picks[1].sh
    local bare = {}
    for _, u in ipairs(pick) do bare[u] = { table.clone(fake.equip[u]), fake.crests[u] } end
    for _, u in ipairs(pick) do fake.equip[u], fake.crests[u] = { "", "" }, nil end
    local b = modeScores(pick)
    for _, u in ipairs(pick) do fake.equip[u], fake.crests[u] = bare[u][1], bare[u][2] end
    tune(pick)
    local t = modeScores(pick)
    local g = 0
    for i = 1, #MODES do g += t[i] / b[i] end
    local data = { team = {}, pets = {}, gain = g / #MODES - 1, score = t[1] } -- score: tuned team score in the first mode (the only one when LoadoutModes is set)
    say("")
    say("## " .. title)
    say("")
    local sh = {}
    for i, M in ipairs(MODES) do sh[#sh + 1] = ("%s %d%%"):format(M.name:match("^%S+"), shares[i] * 100 + 0.5) end
    say("Runners-up by average share of each mode's best team:")
    for i = 2, 3 do
        local names = {}
        for j, u in ipairs(picks[i].t) do names[j] = nm(u) end
        say(("- %s (%d%%)"):format(table.concat(names, ", "), picks[i].v * 100 + 0.5))
    end
    say("")
    say("Share of the best team found per mode before tuning: " .. table.concat(sh, ", ") .. ". Tuned gear and crests add about " .. ("%d%%"):format((g / #MODES - 1) * 100 + 0.5) .. " in the mode model over wearing nothing.")
    say("")
    say("| Unit | Class | You | Gear | Crest |")
    say("|---|---|---|---|---|")
    for _, u in ipairs(pick) do
        local e = fake.equip[u]
        local o = P.owned[u] and ("lv" .. Defs.LevelOf(P, u) .. (P.evo[u] and " E" or "")) or "not owned"
        local d = Defs.Chars[u]
        data.team[#data.team + 1] = { key = u, name = nm(u), class = cls(u), g1 = e[1] ~= "" and gname[e[1]] or "", g2 = e[2] ~= "" and gname[e[2]] or "", crest = fake.crests[u] and Crests.Defs[fake.crests[u]].name or "", t1 = e[1] ~= "" and fake.gear[e[1]].t or "", t2 = e[2] ~= "" and fake.gear[e[2]].t or "" }
        say(("| %s (%s%s) | %s | %s | %s + %s | %s |"):format(nm(u), Defs.RarityOf(u).name, d.limited and ", limited" or "", cls(u), o, e[1] ~= "" and gname[e[1]] or "-", e[2] ~= "" and gname[e[2]] or "-", fake.crests[u] and Crests.Defs[fake.crests[u]].name or "-"))
    end
    local pr = pets(pick, allowSecret)
    say("")
    say("Pets for this team (average gain, model and power formula blended):")
    say("")
    for i = 1, 6 do say(("%d. %s %+.1f%%"):format(i, pr[i].name, pr[i].v * 100)) end
    for i = 1, #pr do if i <= 6 or pr[i].own then data.pets[#data.pets + 1] = { name = pr[i].pet, shiny = pr[i].shiny, own = pr[i].own, v = pr[i].v } end end
    return data
end

-- both searches first, so tuning one team does not change the loadouts the other search sees
local only = getgenv().LoadoutPeakOnly -- the hub advisor: just the "what you own at peak" search, result in getgenv().LoadoutResult
if not only then
    local reach = searchPool(function(u) return not Defs.Chars[u].born end)
    local own = searchPool(function(u) return P.owned[u] ~= nil end)
    local dream = searchPool(function() return true end)
    report("Best reachable team (any non-Secret, non-Divine unit)", reach)
    report("Best team from units you own", own)
    report("Best possible team (Secret and Divine units allowed; farmable gear and crests; secret pets allowed)", dream, true)
end
-- units you own with the gear pieces you own, all at peak (perfect rolls, level 10 break); crests and pets are not limited to what you own
local function soloClimb(u)
    local team, e = { u }, { "", "" }
    fake.equip[u], fake.crests[u] = e, crestIds[1]
    local function pw() Y() fake.team = team return Meta.TeamPower(fake) end
    for _ = 1, 4 do
        local moved = false
        for slot = 1, 2 do
            local cur, bp, keep = pw(), nil, e[slot]
            for _, id in ipairs(curPieces) do
                if not clash(id, e[3 - slot]) then e[slot] = id local v = pw() if v > cur then cur, bp = v, id end end
            end
            e[slot] = bp or keep
            moved = moved or (bp ~= nil and bp ~= keep)
        end
        local cur, bp, keep = pw(), nil, fake.crests[u]
        for _, id in ipairs(crestIds) do fake.crests[u] = id local v = pw() if v > cur then cur, bp = v, id end end
        fake.crests[u] = bp or keep
        moved = moved or (bp ~= nil and bp ~= keep)
        if not moved then break end
    end
end
local count = {}
for _, g in P.gear do count[g.t] = (count[g.t] or 0) + 1 end
local mine = {}
for id in count do if fake.gear["m_" .. id] then mine[#mine + 1] = "m_" .. id end end
table.sort(mine)
curPieces, limit = mine, count
-- The peak search is about what you can field now: owned units keep their real "+X" (stars / grade, 0 to 5, about +5% power a step) instead of the maxed model's +5.
for u, g in pairs(P.owned) do if fake.owned[u] ~= nil then fake.owned[u] = g end end
for _, u in ipairs(units) do if P.owned[u] then soloClimb(u) end end
local peak = searchPool(function(u) return P.owned[u] ~= nil end)
local res = report("Best from what you own at peak (your units, your gear pieces with copies limited to what you hold; perfect rolls, level 10)", peak)
if only then getgenv().LoadoutResult = res return end
writefile("Pixel Hub/Logs/loadout.md", table.concat(out, "\n"))
