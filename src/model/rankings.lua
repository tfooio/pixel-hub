-- Ranking tables (not shipped): units, gear, crests, pets, team-ups and stat weights, all scored with the game's own Meta.Power / Meta.TeamPower.
-- Maxed model: every unit 5 stars, evolved, level 80, bond 10. "Farmable" loadouts: gear up to mythic, crests up to mythic (no limited/secret/divine, no dev Test units).
-- Run at thread identity 2. Reads the profile only. Writes Pixel Hub/Logs/rankings.md.
local Hub = getgenv().PixelHub
local RS = game:GetService("ReplicatedStorage")
local Defs, Meta, Equip = require(RS.Shared.Defs), require(RS.Shared.Meta), require(RS.Shared.Equip)
local Crests, Pets, Bond, Pass = require(RS.Shared.Crests), require(RS.Shared.Pets), require(RS.Shared.Bond), require(RS.Shared.Passives)
local P = Hub.Game.profile
local RCAP, CCAP = 5, 4
local out = {}
local function say(s) out[#out + 1] = s end
-- Time-sliced yield shared by the three model scripts: waits one frame once `ModelBudget` seconds of work have run (the hub sets a small budget).
local budget, last = getgenv().ModelBudget or 0.05, os.clock()
local function Y() if os.clock() - last > budget then task.wait() last = os.clock() end end
getgenv().ModelYield = Y

local fake = table.clone(P)
fake.baseForm, fake.skill = nil, nil
fake.owned, fake.evo, fake.lv, fake.bond, fake.crests, fake.gear, fake.equip = {}, {}, {}, {}, {}, {}, {}
fake.petBag, fake.petId, fake.petSkinOn, fake.team = {}, nil, {}, {}
local units, isTest = {}, {}
for k, d in Defs.Chars do
    if tostring(d.name):find("Test") then isTest[k] = true
    else
        fake.owned[k], fake.evo[k], fake.lv[k], fake.bond[k] = 5, true, 80, Bond.Need[Bond.Max]
        units[#units + 1] = k
    end
end
table.sort(units)
local function cls(k) return Defs.Chars[k].class end
local function nm(k) return Defs.Chars[k].name or k end

local pieces, gname, allPieces = {}, {}, {}
for id, d in Equip.Defs do
    local s = Equip.Perfect(id)
    s.x = nil
    fake.gear["m_" .. id] = { t = id, l = Meta.GearBreakMax, s = s }
    fake.gear["f_" .. id] = { t = id, l = Meta.GearMaxLevel, s = table.clone(s) }
    allPieces[#allPieces + 1] = id
    gname["m_" .. id] = Meta.GearName(fake.gear["m_" .. id])
    if d.r <= RCAP then pieces[#pieces + 1] = "m_" .. id end
end
table.sort(pieces) table.sort(allPieces)
local crestIds, allCrests = {}, table.clone(Crests.Order)
for _, id in allCrests do if Crests.Defs[id].r <= CCAP then crestIds[#crestIds + 1] = id end end

local evals = 0
local function power(team)
    fake.team = team
    evals += 1
    Y()
    return Meta.TeamPower(fake)
end
local function clash(a, b) return a ~= "" and b ~= "" and gname[a] == gname[b] end
local function bare(u) fake.equip[u], fake.crests[u] = { "", "" }, nil end

-- A. best farmable gear + crest per unit, alone
local function climb(u, starts)
    local team = { u }
    local best, bl = -1, nil
    for st = 1, starts do
        local a, b, c = "", "", crestIds[1]
        if st > 1 then
            a, b, c = pieces[math.random(#pieces)], pieces[math.random(#pieces)], crestIds[math.random(#crestIds)]
            if clash(a, b) then b = "" end
        end
        local function set() fake.equip[u], fake.crests[u] = { a, b }, c end
        set()
        local cur = power(team)
        for _ = 1, 8 do
            local imp = false
            local bp, bv, keep = nil, cur, a
            for _, id in pieces do if not clash(id, b) then a = id set() local v = power(team) if v > bv then bp, bv = id, v end end end
            a = bp or keep if bp then cur, imp = bv, true end
            bp, bv, keep = nil, cur, b
            for _, id in pieces do if not clash(a, id) then b = id set() local v = power(team) if v > bv then bp, bv = id, v end end end
            b = bp or keep if bp then cur, imp = bv, true end
            bp, bv, keep = nil, cur, c
            for _, id in crestIds do c = id set() local v = power(team) if v > bv then bp, bv = id, v end end
            c = bp or keep if bp then cur, imp = bv, true end
            set()
            if not imp then break end
        end
        set()
        cur = power(team)
        if cur > best then best, bl = cur, { a, b, c } end
    end
    fake.equip[u], fake.crests[u] = { bl[1], bl[2] }, bl[3]
    return best, bl
end
local t0 = os.clock()
local geared, loadout, bareScore, stat = {}, {}, {}, {}
for _, u in ipairs(units) do
    bare(u)
    bareScore[u] = power({ u })
    local st = Meta.FighterStats(fake, u)
    stat[u] = { atk = st.atk, hp = st.hp, interval = st.interval, dps = st.atk * (1 + st.crit * ((st.critMult or 2) - 1)) / st.interval }
    geared[u], loadout[u] = climb(u, 3)
end
local rank = table.clone(units)
table.sort(rank, function(a, b) return geared[a] > geared[b] end)

getgenv().RankingState = { fake = fake, units = units, rank = rank, loadout = loadout, geared = geared, bareScore = bareScore, stat = stat } -- reused by tools/modes.lua
if getgenv().RankingsLibOnly then return end -- the advisor needs only the units and loadouts above

-- reference sets
local R, seenR = {}, {}
local function addR(u) if not seenR[u] then seenR[u] = true R[#R + 1] = u end end
for i = 1, 12 do addR(rank[i]) end
for _, c in { "tank", "support", "healer" } do
    local n = 0
    for _, u in ipairs(rank) do if cls(u) == c and n < 3 then addR(u) n += 1 end end
end
local pool, seenP = {}, {}
local function addP(u) if not seenP[u] then seenP[u] = true pool[#pool + 1] = u end end
for i = 1, 25 do addP(rank[i]) end
for _, c in { "tank", "support", "healer", "ranged", "fighter" } do
    local n = 0
    for _, u in ipairs(rank) do if cls(u) == c and n < 5 then addP(u) n += 1 end end
end

-- B. best team containing each unit (partners from the pool), loadouts fixed from A
local bestWith, bestOverall = {}, 0
local team = { "", "", "", "" }
local cnt = 0
for _, u in ipairs(units) do
    local others = {}
    for _, k in pool do if k ~= u then others[#others + 1] = k end end
    local m, bs = #others, -1
    for a = 1, m - 2 do for b = a + 1, m - 1 do for c = b + 1, m do
        team[1], team[2], team[3], team[4] = u, others[a], others[b], others[c]
        fake.team = team
        local s = Meta.TeamPower(fake)
        if s > bs then bs = s end
        cnt += 1
        if cnt % 12000 == 0 then task.wait() end
    end end end
    bestWith[u] = bs
    if bs > bestOverall then bestOverall = bs end
end

-- helpers
local function pct(x) return ("%+.1f%%"):format(x * 100) end
local function tier(r) return r >= 0.75 and "S" or r >= 0.5 and "A" or r >= 0.3 and "B" or r >= 0.15 and "C" or "D" end
local RN = { "Rare", "Epic", "Legendary", "Mythic" }
local GR = { [1] = "Common", [3] = "Epic", [4] = "Legendary", [5] = "Mythic", [6] = "Limited", [7] = "Secret", [8] = "Divine" }
local function own(u)
    if not P.owned[u] then return "-" end
    return ("lv%d %s%d*"):format(Defs.LevelOf(P, u), P.evo[u] and "E " or "", P.owned[u])
end
local function gn(id) return id ~= "" and gname[id] or "-" end

say("# Anime Pixel Legends rankings")
say("")
say("Generated by `tools/rankings.lua` from the game's own formulas (`Meta.Power` / `Meta.TeamPower`), not from opinion. Maxed model: every unit 5 stars, evolved, level 80, bond 10; gear perfect-rolled. **Power ignores skills, special moves, healing and shields and front/back position**, so tanks, healers and supports are undervalued. Dev units named Test are left out. Skill tree is disabled in this game.")
say("")
say("## Units")
say("")
say(("Score = solo power with the best farmable gear (up to Mythic) and crest (up to Mythic) found by search. Bare = no gear. Tier = score / top score: S >= 75%%, A >= 50%%, B >= 30%%, C >= 15%%, else D. Team = best 4-unit team containing the unit (partners from the top 25 units plus the best 5 of each class) as a share of the best team found (%d). Own = your current level / evolved / stars."):format(bestOverall))
say("")
say("| # | Unit | Class | Rarity | Tier | Score | Bare | ATK | HP | Interval | Team | Own | Best loadout |")
say("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
for i, u in ipairs(rank) do
    local d = Defs.Chars[u]
    local flag = (d.limited and " (limited)" or "") .. (d.guild and " (guild)" or "")
    say(("| %d | %s | %s | %s%s | %s | %d | %d | %d | %d | %.2fs | %.0f%% | %s | %s + %s, %s |"):format(
        i, nm(u), cls(u), Defs.RarityOf(u).name, flag, tier(geared[u] / geared[rank[1]]), geared[u], bareScore[u],
        stat[u].atk, stat[u].hp, stat[u].interval, bestWith[u] / bestOverall * 100, own(u),
        gn(loadout[u][1]), gn(loadout[u][2]), Crests.Defs[loadout[u][3]].name))
end
say("")
say("### By class (average of the class's top 5 scores)")
say("")
say("| Class | Top 5 avg | Best |")
say("|---|---|---|")
local cl = {}
for _, u in ipairs(rank) do
    local c = cls(u)
    cl[c] = cl[c] or { sum = 0, n = 0, best = u }
    if cl[c].n < 5 then cl[c].sum += geared[u] cl[c].n += 1 end
end
local clist = {}
for c, v in cl do clist[#clist + 1] = c end
table.sort(clist, function(a, b) return cl[a].sum / cl[a].n > cl[b].sum / cl[b].n end)
for _, c in ipairs(clist) do say(("| %s | %d | %s (%d) |"):format(c, cl[c].sum / cl[c].n, nm(cl[c].best), geared[cl[c].best])) end

-- C. gear: marginal gain of one piece on a bare unit, averaged over the reference units
local gear = {}
for _, id in ipairs(allPieces) do
    local d = Equip.Defs[id]
    local g10, g5, byc, bycn = 0, 0, {}, {}
    for _, u in ipairs(R) do
        fake.crests[u] = nil
        fake.equip[u] = { "m_" .. id, "" }
        local a = power({ u }) / bareScore[u] - 1
        fake.equip[u] = { "f_" .. id, "" }
        local b = power({ u }) / bareScore[u] - 1
        g10 += a g5 += b
        byc[cls(u)] = (byc[cls(u)] or 0) + a
        bycn[cls(u)] = (bycn[cls(u)] or 0) + 1
    end
    local bc, bv = "", -1
    for c, v in byc do if v / bycn[c] > bv then bc, bv = c, v / bycn[c] end end
    gear[#gear + 1] = { id = id, d = d, g10 = g10 / #R, g5 = g5 / #R, bc = bc, bv = bv }
end
for _, u in ipairs(R) do fake.equip[u], fake.crests[u] = { loadout[u][1], loadout[u][2] }, loadout[u][3] end
table.sort(gear, function(a, b) return a.g10 > b.g10 end)
say("")
say("## Gear")
say("")
say(("Gain = power added by wearing that one piece (perfect roll) on a bare unit, averaged over %d reference units (the top 12 plus the best 3 tanks, supports and healers). Lv10 = fully broken, Lv5 = normal cap. Tier = gain / best gain. Best for = class that gains most. Passive effects and abilities are not in the number. Source = map it drops on."):format(#R))
say("")
say("| # | Piece | Rarity | Tier | Gain Lv10 | Gain Lv5 | Best for | Source | Passive |")
say("|---|---|---|---|---|---|---|---|---|")
for i, g in ipairs(gear) do
    say(("| %d | %s | %s | %s | %s | %s | %s %s | %s | %s |"):format(i, g.d.name, GR[g.d.r] or g.d.r, tier(g.g10 / gear[1].g10), pct(g.g10), pct(g.g5), g.bc, pct(g.bv), tostring(g.d.map), tostring(g.d.pname or "-")))
end
-- best pairs on the top 3 units
say("")
say("### Best two-piece sets (farmable)")
say("")
say("| Unit | Best pair (no crest) | Score | Bare |")
say("|---|---|---|---|")
for i = 1, 3 do
    local u = rank[i]
    local bestV, bp = -1, nil
    fake.crests[u] = nil
    for x = 1, #pieces do for y = x + 1, #pieces do
        if not clash(pieces[x], pieces[y]) then
            fake.equip[u] = { pieces[x], pieces[y] }
            local v = power({ u })
            if v > bestV then bestV, bp = v, { pieces[x], pieces[y] } end
        end
    end end
    say(("| %s | %s + %s | %d | %d |"):format(nm(u), gn(bp[1]), gn(bp[2]), bestV, bareScore[u]))
    fake.equip[u], fake.crests[u] = { loadout[u][1], loadout[u][2] }, loadout[u][3]
end

-- D. crests: swap each crest in, everything else per unit loadout
say("")
say("## Crests")
say("")
say("Gain = power change vs no crest, averaged over the same reference units, with each unit's best farmable gear on. Tier = gain / best gain.")
say("")
say("| # | Crest | Rarity | Tier | Gain | Effect |")
say("|---|---|---|---|---|---|")
local crows = {}
for _, id in ipairs(allCrests) do
    local g = 0
    for _, u in ipairs(R) do
        fake.crests[u] = nil
        local b0 = power({ u })
        fake.crests[u] = id
        g += power({ u }) / b0 - 1
        fake.crests[u] = loadout[u][3]
    end
    crows[#crows + 1] = { id = id, g = g / #R }
end
table.sort(crows, function(a, b) return a.g > b.g end)
for i, c in ipairs(crows) do
    local d = Crests.Defs[c.id]
    say(("| %d | %s | %s | %s | %s | %s |"):format(i, d.name, Crests.Rarities[d.r].name, tier(c.g / crows[1].g), pct(c.g), Crests.Text(c.id)))
end

-- E. pets on three reference teams, with each unit's best farmable loadout
local function topOf(c, n, skip)
    local r = {}
    for _, u in ipairs(rank) do if cls(u) == c and not (skip and skip[u]) and #r < n then r[#r + 1] = u end end
    return r
end
local t1 = { rank[1], rank[2], rank[3], rank[4] }
local f2, tk, hl, rg, sp = topOf("fighter", 2), topOf("tank", 1)[1], topOf("healer", 1)[1], topOf("ranged", 2), topOf("support", 1)[1]
local refTeams = { t1, { f2[1], f2[2], tk, hl }, { rg[1], rg[2], topOf("fighter", 1)[1], sp } }
local function petPower(k, shiny)
    local rolls = {}
    for stat in Pets.Defs[k].passive.stats do rolls[stat] = Pets.RollHi end
    fake.petBag = { m = { k = k, st = Pets.MaxStars, s = rolls, sh = shiny and Pets.SHINY_ON or nil } }
    fake.petId = "m"
    local sum = 0
    for _, t in ipairs(refTeams) do sum += power(t) end
    return sum
end
fake.petBag, fake.petId = {}, nil
local basePets = 0
for _, t in ipairs(refTeams) do basePets += power(t) end
local prow = {}
for k, d in Pets.Defs do
    local ok, g = pcall(petPower, k, false)
    local ok2, gs = pcall(petPower, k, true)
    prow[#prow + 1] = { k = k, d = d, g = ok and g / basePets - 1 or 0, gs = ok2 and gs / basePets - 1 or 0, shiny = d.canShiny }
end
fake.petBag, fake.petId = {}, nil
table.sort(prow, function(a, b) return (a.shiny and a.gs or a.g) > (b.shiny and b.gs or b.g) end)
say("")
say("## Pets")
say("")
say("Gain = team power added by the pet at 5 stars with max passive roll, averaged over three reference teams (the top 4 units; 2 fighters + tank + healer; 2 ranged + fighter + support), with each unit's best gear on. Shiny = +10% pet passive where the pet can be shiny. Tier = best-case gain / top gain. Pet abilities are not in the number.")
say("")
say("| # | Pet | Rarity | Tier | Gain | Shiny | Passive (5 stars) | Notes |")
say("|---|---|---|---|---|---|---|---|")
for i, p in ipairs(prow) do
    local best = p.shiny and p.gs or p.g
    local top = prow[1].shiny and prow[1].gs or prow[1].g
    local ps = Pets.PassiveStats(p.k, Pets.MaxStars, false, nil)
    local tx = {}
    for s, v in ps do tx[#tx + 1] = ("%s +%.1f%%"):format(s, v * 100) end
    table.sort(tx)
    say(("| %d | %s | %s | %s | %s | %s | %s | %s%s |"):format(i, p.d.name, tostring(Pets.Rarities[p.d.rarity] and Pets.Rarities[p.d.rarity].name or p.d.rarity), tier(best / top), pct(p.g), p.shiny and pct(p.gs) or "-", table.concat(tx, ", "), p.d.secret and "secret " or "", p.d.retired and "retired" or ""))
end

-- F. team-ups: the same team with and without the bonus
say("")
say("## Team-ups")
say("")
say("Value = power of the best team containing the full set (other slots filled from the pool), with the team-up vs the identical team without it. vs best = that team as a share of the best team found. You own = how many of the units you have.")
say("")
say("| # | Team-up | Units | Value | Team power | vs best | You own |")
say("|---|---|---|---|---|---|---|")
local saved = Pass.TeamUps
local trows = {}
for _, tu in ipairs(saved) do
    local ok = true
    for _, k in ipairs(tu.keys) do if not Defs.Chars[k] or isTest[k] then ok = false end end
    if ok then
        local others = {}
        for _, k in pool do
            local inSet = false
            for _, kk in ipairs(tu.keys) do if kk == k then inSet = true end end
            if not inSet then others[#others + 1] = k end
        end
        local need = 4 - #tu.keys
        local bestV, bestT = -1, nil
        local function try(t)
            local v = power(t)
            if v > bestV then bestV, bestT = v, table.clone(t) end
        end
        local base = table.clone(tu.keys)
        if need <= 0 then try(base)
        elseif need == 1 then for _, a in others do local t = table.clone(base) t[#t + 1] = a try(t) end
        else for x = 1, #others do for y = x + 1, #others do local t = table.clone(base) t[#t + 1] = others[x] t[#t + 1] = others[y] try(t) end end end
        Pass.TeamUps = {}
        local without = power(bestT)
        Pass.TeamUps = saved
        local owned, names = 0, {}
        for j, k in ipairs(tu.keys) do names[j] = nm(k) if P.owned[k] then owned += 1 end end
        trows[#trows + 1] = { name = tu.base and tu.base.name or tu.name or tu.id, names = names, v = bestV / without - 1, score = bestV, owned = owned, n = #tu.keys }
    end
end
Pass.TeamUps = saved
table.sort(trows, function(a, b) return a.v > b.v end)
for i, r in ipairs(trows) do
    say(("| %d | %s | %s | %s | %d | %.0f%% | %d/%d |"):format(i, tostring(r.name), table.concat(r.names, " + "), pct(r.v), r.score, r.score / bestOverall * 100, r.owned, r.n))
end

-- G. stat weights
say("")
say("## Stat weights")
say("")
say("Power gained from +10 percentage points of one stat on a maxed, geared unit, averaged over the reference units, relative to ATK. Caps and the over-cap conversion are included, so a stat already at its cap shows less.")
say("")
say("| Stat | Avg gain per +10% | Relative to ATK |")
say("|---|---|---|")
local stats = { "atk", "hp", "spd", "crit", "critDmg", "en", "sp", "ls", "dr", "dodge" }
local sg = {}
for _, s in ipairs(stats) do
    local g = 0
    for _, u in ipairs(R) do
        local a = Meta.Power(Meta.FighterStats(fake, u, nil, {}, nil))
        local b = Meta.Power(Meta.FighterStats(fake, u, nil, { [s] = 0.1 }, nil))
        g += b / a - 1
    end
    sg[#sg + 1] = { s = s, g = g / #R }
end
local atkg = 0
for _, r in ipairs(sg) do if r.s == "atk" then atkg = r.g end end
table.sort(sg, function(a, b) return a.g > b.g end)
for _, r in ipairs(sg) do say(("| %s | %s | %.2fx |"):format(r.s, pct(r.g), atkg > 0 and r.g / atkg or 0)) end

say("")
say(("_Scored %d evaluations; %d units, %d gear pieces, %d crests, %d pets, %d team-ups._"):format(evals, #units, #allPieces, #allCrests, #prow, #trows))
writefile("Pixel Hub/Logs/rankings.md", table.concat(out, "\n"))
