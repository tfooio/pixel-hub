-- Mode-aware unit and team scoring (not shipped). Extends the game's Power number with passives, specials, energy, healing and shields.
-- A MODEL, not a simulation: the fights run on the server, so every effect is turned into a damage or durability multiplier using the
-- assumptions in MODES and the constants below. Reuses the maxed units and farmable gear from tools/rankings.lua (run that first, same session).
-- Run at thread identity 2. Reads the profile only. Writes Pixel Hub/Logs/modes.md and modes.json.
local Hub = getgenv().PixelHub
local RS = game:GetService("ReplicatedStorage")
local Defs, Meta, Pass, Status, Balance = require(RS.Shared.Defs), require(RS.Shared.Meta), require(RS.Shared.Passives), require(RS.Shared.Status), require(RS.Shared.Balance)
local Elements = require(RS.Shared.Elements)
-- Foe element(s) of the fight: getgenv().LoadoutFoe = { {element, share of the fight}, ... } (nil = neutral). A unit's damage is scaled by the share-weighted
-- Elements.Mult(its element, foe); damage dealers take the full effect, tanks/supports/healers only part of it (user rule: elements matter little for them).
-- UNVERIFIED that the multiplier applies server-side in raids; the 2026-12-12 raid test (Lioness 2.2M on a nature golem vs 1.2M on Twin Devils) points to yes.
local FOE_EL = getgenv().LoadoutFoe
local ELW = { tank = 0.4, support = 0.15, healer = 0.1 }
local function elemFactor(u)
    local ce = FOE_EL and Elements.Chars[u]
    if not ce then return 1 end
    local m = 0
    for _, f in ipairs(FOE_EL) do m += f[2] * Elements.Mult(ce, f[1]) end
    return 1 + (ELW[Defs.Chars[u].class] or 1) * (m - 1)
end
local P = Hub.Game.profile
local RK = getgenv().RankingState
assert(RK, "run tools/rankings.lua first")
local fake, units, loadout = RK.fake, RK.units, RK.loadout
for _, u in ipairs(units) do fake.equip[u], fake.crests[u] = { loadout[u][1], loadout[u][2] }, loadout[u][3] end
fake.petBag, fake.petId = {}, nil

-- ASSUMPTIONS (UNVERIFIED unless noted). Change here and rerun to test sensitivity.
local EN_MAX = 100           -- energy needed to cast a special (the UI shows +gain per attack; the cap was not found in the dump)
local ALL_DAMAGE_SHARE = 1   -- step.mult marked `all` hits every enemy
local MODES = {
    { id = "story",    name = "Story",                         foes = 3.5, bossShare = 0.12, wave = 18,  lowFrac = 0.20, hit = 0.30, a = 0.60 },
    { id = "infinite", name = "Infinite",                      foes = 4.5, bossShare = 0.08, wave = 25,  lowFrac = 0.30, hit = 0.45, a = 0.50 },
    { id = "boss",     name = "Boss fights (Raid, Boss Rush, Secret Boss)", foes = 1.5, bossShare = 0.85, wave = 90,  lowFrac = 0.30, hit = 0.40, a = 0.65 },
    { id = "world",    name = "World Boss",                    foes = 1.0, bossShare = 1.00, wave = 240, lowFrac = 0.45, hit = 0.50, a = 0.45 },
}
local function variant(M, k) -- sensitivity: scale the main assumptions
    local v = table.clone(M)
    v.foes, v.bossShare, v.hit = M.foes * k, math.min(1, M.bossShare * k), M.hit * k
    return v
end

local FOE = { armorbreak = true, weaken = true } -- enemy debuffs valued as damage dealt / damage taken (stun, freeze and slow are crowd control below)
local function ownStatus(p, s)
    for _, pr in ipairs(p.procs or {}) do if pr.st == s then return true end end
    return (p.critSt and p.critSt.st == s) or (p.nth and p.nth.st == s) or false
end
local function upt(p, s) return ownStatus(p, s) and 0.7 or 0.3 end
local function ccWeight(s) return (s == "stun" or s == "freeze" or s == "timestop") and 1 or (s == "slow" and 0.35 or 0) end

-- one unit in one mode. st = Meta.FighterStats result. enIn = energy per second given by allies.
local function unitModel(u, st, M, enIn)
    local p = Pass.For(u, true) or {}
    local f = Defs.Form(u, true)
    local sp = f.special
    local atk, itv = st.atk, st.interval
    if p.lowHp and p.lowHp.spd then itv = itv / (1 + p.lowHp.spd * M.lowFrac) end
    local rate = 1 / itv
    local hit = atk * (1 + st.crit * ((st.critMult or 2) - 1))
    local m = 1
    m += (p.vsBoss or 0) * M.bossShare
    if p.vsStatus then m += p.vsStatus.bonus * upt(p, p.vsStatus.st) end
    for _, v in ipairs(p.vsStatuses or {}) do m += v.bonus * upt(p, v.st) end
    if p.vsLow then m += p.vsLow.bonus * 0.25 end
    if p.lowHp and p.lowHp.atk then m += p.lowHp.atk * M.lowFrac end
    if p.echo then m += p.echo end
    if p.burst then m += p.burst.chance * p.burst.mult end
    if p.execute then m += p.execute * (1 - M.bossShare) * 0.5 end
    local nA = M.wave * rate
    if p.first then m += p.first / math.max(1, nA) end
    if p.ramp then
        local r = (p.ramp.on == "hurt") and math.max(0.05, M.hit) or rate
        local fill = (p.ramp.max / p.ramp.per) / r
        m += p.ramp.max * (fill <= M.wave and (1 - fill / (2 * M.wave)) or (M.wave / (2 * fill)))
    end
    local extraT = 1 + (p.splash or 0) * math.min(M.foes - 1, 1)
    local flat = 0 -- damage per second outside the crit/multiplier path
    if p.nth then
        local per = p.nth.mult or ((p.nth.cap or 5) * 0.5)
        flat += atk * per / p.nth.n * (p.nth.all and M.foes or 1) * rate
    end
    if p.counter then flat += p.counter.chance * p.counter.mult * atk * M.hit end
    if p.dodgeCounter then flat += p.dodgeCounter * atk * (st.dodge or 0) * M.hit end

    -- energy and specials
    local er = st.gain * rate + (p.hurtEn or 0) * M.hit + (enIn or 0) + ((p.start and p.start.en) or 0) / M.wave + ((p.onKill and p.onKill.en) or 0) * (M.foes / M.wave)
    er /= Defs.UltSlow[Defs.Chars[u].class] or 1 -- tanks/supports fill the special 2x slower, healers 3x (Defs.UltSlow; applied server-side, assumed to scale all energy)
    local cycle = EN_MAX / math.max(0.5, er)
    local busy = sp and sp.busy or 0
    local casts = sp and 1 / (cycle + busy) or 0
    local cc, healFrac, tm = 0, 0, 0
    local spDmg = 0
    if sp then
        local sumM, allM = 0, 0
        for _, s in ipairs(sp.steps or {}) do
            local rep = s.rep or 1
            sumM += (s.mult or 0) * rep
            if s.all then allM += (s.mult or 0) * rep end
            if s.heal then healFrac += s.heal * rep * casts end
            if s.st then cc += ccWeight(s.st) * (s.sd or 1.5) * casts end
            if s.freeze then cc += (s.freeze == true and 1.5 or s.freeze) * casts end
        end
        local tgt = 1 + (sumM > 0 and allM / sumM or 0) * (M.foes - 1)
        spDmg = sp.budget.value * atk * (st.sp or 1) * m * tgt
    end
    -- team buffs (might, haste, guard) and enemy debuffs (armor break, weaken) from the passive, the attack and the special. Each is a magnitude and
    -- the share of time it is on; teamScore combines the units (strongest magnitude, uptimes add up). ASSUMPTION: every `buff` hits the whole team.
    local tb, fd = {}, {}
    local function addS(t, k, v, up)
        if up <= 0 then return end
        local o = t[k]
        if not o then t[k] = { v = v, off = 1 - up } else o.v, o.off = math.max(o.v, v), o.off * (1 - up) end
    end
    local one = math.min(1, 1 / M.foes) -- a single-target debuff covers one foe of the pack
    if p.start then
        for _, b in ipairs(p.start.team or {}) do addS(tb, b[1], b[2], math.min(1, b[3] / M.wave)) end
        for _, b in ipairs(p.start.foes or {}) do if FOE[b[1]] then addS(fd, b[1], b[2], math.min(1, b[3] / M.wave)) end end
    end
    local at = f.attack
    if at then
        for _, b in ipairs(at.buff or {}) do addS(tb, b[1], b[2], math.min(1, rate * b[3])) end
        local a = at.st
        if a and FOE[a.k] then addS(fd, a.k, a.v or Status.Defs[a.k].v, math.min(1, (a.chance or 1) * rate * (a.dur or 4)) * one) end
    end
    if sp then
        for _, st in ipairs(sp.steps or {}) do
            for _, b in ipairs(st.buff or {}) do addS(tb, b[1], b[2], math.min(1, casts * b[3])) end
            if st.st and FOE[st.st] then addS(fd, st.st, st.sv or Status.Defs[st.st].v, math.min(1, casts * (st.sd or Status.Defs[st.st].dur)) * (st.all and 1 or one)) end
        end
    end
    -- statuses from procs
    local dot = 0
    for _, pr in ipairs(p.procs or {}) do
        local d = Status.Defs[pr.st]
        if d then
            local r = (pr.on == "sp") and casts or rate
            local up = math.min(1, (pr.chance or 1) * r * (pr.dur or d.dur or 3))
            if d.dot == "atk" then dot += up * (pr.v or d.v or 0.05) * atk
            elseif d.dot == "maxhp" then dot += up * 0.15 * atk
            elseif d.cc then cc += up * ccWeight(pr.st) end
        end
    end
    if p.critSt then
        local d = Status.Defs[p.critSt.st]
        if d then
            local up = math.min(1, st.crit * rate * (p.critSt.dur or d.dur or 3))
            if d.dot == "atk" then dot += up * (p.critSt.v or d.v or 0.05) * atk elseif d.cc then cc += up * ccWeight(p.critSt.st) end
        end
    end
    local auto = hit * m * extraT * rate + flat + dot
    local dps = (auto * cycle + spDmg) / (cycle + busy) * elemFactor(u)

    -- durability
    local surv = 1 / math.max(0.25, (1 - (st.dr or 0)) * (1 - (st.dodge or 0) * 0.8))
    local hpv = st.hp
    local ehp = hpv * surv
    ehp += ((st.ls or 0) + ((p.lowHp and p.lowHp.ls or 0) * M.lowFrac)) * dps * M.wave * surv
    ehp += (p.regen or 0) * hpv * M.wave * surv + ((p.lowHp and p.lowHp.regen or 0) * M.lowFrac) * hpv * M.wave * surv
    if p.start then
        ehp += (p.start.shield or 0) * hpv * surv
    end
    if p.undying then ehp += hpv * surv * (0.4 + 0.6 * p.undying.heal) end
    local teamBuf = 0 -- extra team durability, as a fraction of one average ally's ehp
    if p.save then teamBuf += p.save.team and 1.5 or (p.save.self and 0 or 0.5) if p.save.self then ehp += hpv * surv end end
    if p.revive then teamBuf += p.revive.hp * 0.8 end
    if p.guardian then teamBuf += p.guardian.heal * 0.6 end
    local shield = ((p.start and p.start.teamShield) or 0) + ((p.onSp and p.onSp.teamShield or 0) * casts * M.wave)
    local healAbs = 0 -- HP per second to the team in total
    if p.teamRegen then healAbs += p.teamRegen * Balance.HealPerAtk * atk * 4 end
    if p.every and p.every.healLowest then healAbs += p.every.healLowest * Balance.HealPerAtk * atk / p.every.t end
    if p.lowest then healAbs += p.lowest * Balance.HealPerAtk * atk * rate end
    healAbs += (st.heal or 0) * atk * 0 -- healer stat is already inside the special's heal steps
    local give = 0
    if p.every and p.every.teamEn then give += p.every.teamEn / p.every.t end
    if p.onSp and p.onSp.teamEn then give += p.onSp.teamEn * casts end
    if p.start and p.start.teamEn then give += p.start.teamEn / M.wave end
    return { dps = dps, ehp = ehp, hp = hpv, surv = surv, teamBuf = teamBuf, shield = shield, healAbs = healAbs, healFrac = healFrac, give = give, cc = cc, taunt = p.taunt and 1 or 0, tb = tb, fd = fd }
end

local function gives(u)
    local p = Pass.For(u, true) or {}
    return (p.every and p.every.teamEn) or (p.onSp and p.onSp.teamEn) or (p.start and p.start.teamEn)
end

-- a team (list of unit keys) in one mode -> score, dps, durability
local function teamScore(team, M)
    fake.team = team
    local aura = Meta.TeamBonusOf(fake)
    local sts, n = {}, #team
    for i, u in ipairs(team) do sts[i] = Meta.FighterStats(fake, u, nil, nil, aura[u]) end
    local ms = {}
    local anyGive = false
    for _, u in ipairs(team) do if gives(u) then anyGive = true end end
    for i, u in ipairs(team) do ms[i] = unitModel(u, sts[i], M, 0) end
    if anyGive then
        local tot = 0
        for i = 1, n do tot += ms[i].give end
        for i, u in ipairs(team) do ms[i] = unitModel(u, sts[i], M, tot - ms[i].give) end
    end
    local dps, hpAvg, cc, tauntBoost = 0, 0, 0, 0
    for i = 1, n do dps += ms[i].dps hpAvg += ms[i].hp / n cc += ms[i].cc if ms[i].taunt > 0 then tauntBoost = 0.25 end end
    local order = {}
    for i = 1, n do order[i] = ms[i].ehp end
    table.sort(order, function(x, y) return x > y end)
    local D = 0
    for i = 1, n do D += order[i] * (i <= 2 and 1 or 0.5) end
    D *= 1 + tauntBoost
    local avgEhp = 0
    for i = 1, n do avgEhp += ms[i].ehp / n end
    local surv = 0
    for i = 1, n do surv += ms[i].surv / n end
    for i = 1, n do
        local m = ms[i]
        D += m.teamBuf * avgEhp
        D += m.shield * hpAvg * surv * n
        D += (m.healAbs + m.healFrac * hpAvg * n) * M.wave * surv
    end
    D *= 1 / (1 - math.min(0.5, cc * 0.35))
    -- buffs and debuffs: strongest magnitude per status, uptimes of the sources combine
    local function on(key, k)
        local v, off = 0, 1
        for i = 1, n do local o = ms[i][key][k] if o then v, off = math.max(v, o.v), off * o.off end end
        return v * (1 - off)
    end
    dps *= (1 + on("tb", "might")) * (1 + on("tb", "haste")) * (1 + on("fd", "armorbreak"))
    D *= 1 / ((1 - math.min(0.6, on("tb", "guard"))) * (1 - math.min(0.6, on("fd", "weaken"))))
    local score = (dps ^ M.a) * (D ^ (1 - M.a))
    return score, dps, D
end

local function nm(k) return Defs.Chars[k].name or k end
local function cls(k) return Defs.Chars[k].class end
getgenv().ModesLib = { teamScore = teamScore, MODES = MODES, fake = fake, units = units } -- reused by tools/loadout.lua
if getgenv().ModesLibOnly then return end
local out = {}
local function say(s) out[#out + 1] = s end
local function owned(u) return P.owned[u] ~= nil end

say("# Mode rankings (model)")
say("")
say("Passive- and special-aware scores from `tools/modes.lua`. This is a **model**, not a combat simulation: the fights run on the server. Every passive effect (vs boss, ramp, splash, echo, lifesteal, shields, revive, heals, status procs, energy gifts) and the unit's special (damage budget, area hits, heals, stuns) is turned into a damage-per-second or durability number, using the per-mode assumptions below. Units are maxed (5 stars, evolved, level 80) with the best farmable gear from `rankings.md`. Team score = DPS^a x Durability^(1-a), shown as a share of the mode's best team. Units are ranked two ways: by their own damage, and by how much they add as the 4th slot behind the mode's top three damage dealers (a solo blended score would overrate tanks, since a team needs only one).")
say("")
say("| Mode | Enemies on screen | Boss share of damage | Seconds per wave | Share of time at low HP | Hits taken per s | a (damage weight) |")
say("|---|---|---|---|---|---|---|")
for _, M in ipairs(MODES) do say(("| %s | %.1f | %d%% | %d | %d%% | %.2f | %.2f |"):format(M.name, M.foes, M.bossShare * 100, M.wave, M.lowFrac * 100, M.hit, M.a)) end
say("")
say("Unverified assumptions: special costs 100 energy; special damage = its budget value x ATK per target, area steps hit every enemy; healing steps heal the whole team by that fraction; enemy damage is not modelled, so durability is relative, not a survival check. Team buffs (might, haste, guard) and enemy debuffs (armor break, weaken) count by magnitude x uptime (the share of time on, from fight length, attack rate and special cycle); every buff is assumed to reach the whole team, a single-target debuff covers one foe of the pack.")

local results, soloAll = {}, {}
local json = { modes = {}, units = {} }
local jidx = {}
for _, u in ipairs(units) do json.units[#json.units + 1] = { name = nm(u), cls = cls(u), own = owned(u) and ((P.evo[u] and "E " or "") .. "lv" .. Defs.LevelOf(P, u)) or nil, s = {} } jidx[u] = json.units[#json.units] end
for mi, M in ipairs(MODES) do
    local solo = {}
    for _, u in ipairs(units) do
        fake.team = { u }
        local sc, dps, D = teamScore({ u }, M)
        solo[u] = { sc = sc, dps = dps, D = D }
    end
    local ranked = table.clone(units)
    table.sort(ranked, function(x, y) return solo[x].sc > solo[y].sc end)
    local byDps = table.clone(units)
    table.sort(byDps, function(x, y) return solo[x].dps > solo[y].dps end)
    local core = { byDps[1], byDps[2], byDps[3] }
    local slot, slotRank = {}, {}
    for _, u in ipairs(units) do
        if not table.find(core, u) then slot[u] = (teamScore({ core[1], core[2], core[3], u }, M)) slotRank[#slotRank + 1] = u end
    end
    table.sort(slotRank, function(x, y) return slot[x] > slot[y] end)
    soloAll[mi] = { solo = solo, ranked = ranked, byDps = byDps, core = core, slot = slot, slotRank = slotRank }
    local topD, topS = solo[byDps[1]].dps, slot[slotRank[1]]
    for i, u in ipairs(byDps) do jidx[u].s[mi] = { r = i, v = math.floor(solo[u].dps / topD * 1000 + 0.5) / 10 } end
    for i, u in ipairs(slotRank) do jidx[u].s[mi].sr = i jidx[u].s[mi].sv = math.floor(slot[u] / topS * 1000 + 0.5) / 10 end

    -- team search over a pool: the best 22 solo units plus the best 3 tanks, supports and healers
    local pool, seen = {}, {}
    local function add(u) if not seen[u] then seen[u] = true pool[#pool + 1] = u end end
    for i = 1, 22 do add(ranked[i]) end
    for _, c in { "tank", "support", "healer" } do
        local n = 0
        for _, u in ipairs(ranked) do if cls(u) == c and n < 3 then add(u) n += 1 end end
    end
    local function search(poolList)
        local best, tm = {}, { "", "", "", "" }
        local n = #poolList
        local cnt = 0
        for a = 1, n - 3 do for b = a + 1, n - 2 do for c = b + 1, n - 1 do for d = c + 1, n do
            tm[1], tm[2], tm[3], tm[4] = poolList[a], poolList[b], poolList[c], poolList[d]
            local sc, dps, D = teamScore(tm, M)
            cnt += 1
            if cnt % 800 == 0 then task.wait() end
            if #best < 10 or sc > best[#best].sc then
                best[#best + 1] = { sc = sc, dps = dps, D = D, t = { tm[1], tm[2], tm[3], tm[4] } }
                table.sort(best, function(x, y) return x.sc > y.sc end)
                if #best > 10 then best[#best] = nil end
            end
        end end end end
        return best
    end
    local bestAll = search(pool)
    local ownPool, seenO = {}, {}
    for _, u in ipairs(ranked) do if owned(u) and #ownPool < 26 then ownPool[#ownPool + 1] = u end end
    local bestOwn = search(ownPool)
    results[mi] = { all = bestAll, own = bestOwn }
    json.modes[mi] = { id = M.id, name = M.name, teams = {}, ownTeams = {} }
    local tb = bestAll[1].sc
    for _, r in ipairs(bestAll) do local t = {} for j, u in ipairs(r.t) do t[j] = nm(u) end json.modes[mi].teams[#json.modes[mi].teams + 1] = { names = t, v = math.floor(r.sc / tb * 1000 + 0.5) / 10 } end
    for _, r in ipairs(bestOwn) do local t = {} for j, u in ipairs(r.t) do t[j] = nm(u) end json.modes[mi].ownTeams[#json.modes[mi].ownTeams + 1] = { names = t, v = math.floor(r.sc / tb * 1000 + 0.5) / 10 } end
    task.wait()
end

for mi, M in ipairs(MODES) do
    local s = soloAll[mi]
    local topD = s.solo[s.byDps[1]].dps
    say("")
    say("## " .. M.name)
    say("")
    say("Best damage dealers (the unit's own damage per second with its passives, special and energy; share of the best):")
    say("")
    say("| # | Unit | Class | DPS | Share | You |")
    say("|---|---|---|---|---|---|")
    for i = 1, 15 do
        local u = s.byDps[i]
        say(("| %d | %s | %s | %d | %.1f%% | %s |"):format(i, nm(u), cls(u), s.solo[u].dps, s.solo[u].dps / topD * 100, owned(u) and ("lv" .. Defs.LevelOf(P, u) .. (P.evo[u] and " E" or "")) or "-"))
    end
    say("")
    say(("Best 4th slot with %s, %s and %s (team score, share of the best):"):format(nm(s.core[1]), nm(s.core[2]), nm(s.core[3])))
    say("")
    say("| # | Unit | Class | Share | You |")
    say("|---|---|---|---|---|")
    for i = 1, 12 do
        local u = s.slotRank[i]
        say(("| %d | %s | %s | %.1f%% | %s |"):format(i, nm(u), cls(u), s.slot[u] / s.slot[s.slotRank[1]] * 100, owned(u) and ("lv" .. Defs.LevelOf(P, u) .. (P.evo[u] and " E" or "")) or "-"))
    end
    for _, kind in { "all", "own" } do
        say("")
        say(kind == "all" and "Best teams of 4 (any unit, maxed):" or "Best teams of 4 if you maxed units you already own:")
        say("")
        say("| # | Team | Share of best | DPS | Durability |")
        say("|---|---|---|---|---|")
        local tb = results[mi].all[1].sc
        for i, r in ipairs(results[mi][kind]) do
            local t = {}
            for j, u in ipairs(r.t) do t[j] = nm(u) .. " (" .. cls(u):sub(1, 3) .. ")" end
            say(("| %d | %s | %.1f%% | %d | %d |"):format(i, table.concat(t, ", "), r.sc / tb * 100, r.dps, r.D))
            if i >= 6 then break end
        end
    end
end

-- sensitivity: do the top 10 units survive changed assumptions?
say("")
say("## Sensitivity")
say("")
say("Top-10 overlap with the baseline when the enemy-count, boss-share and hit-rate assumptions are scaled by 0.6x and 1.5x, and when the damage weight a moves by +-0.15.")
say("")
say("| Mode | foes/boss/hit x0.6 | x1.5 | a - 0.15 | a + 0.15 |")
say("|---|---|---|---|---|")
for mi, M in ipairs(MODES) do
    local function top10(Mx)
        local sc = {}
        for _, u in ipairs(units) do sc[u] = (teamScore({ u }, Mx)) end
        local r = table.clone(units)
        table.sort(r, function(x, y) return sc[x] > sc[y] end)
        local set = {}
        for i = 1, 10 do set[r[i]] = true end
        return set
    end
    local base = {}
    for i = 1, 10 do base[soloAll[mi].ranked[i]] = true end
    local function overlap(set) local c = 0 for u in set do if base[u] then c += 1 end end return c end
    local lo, hi = top10(variant(M, 0.6)), top10(variant(M, 1.5))
    local a1, a2 = table.clone(M), table.clone(M)
    a1.a, a2.a = M.a - 0.15, M.a + 0.15
    say(("| %s | %d/10 | %d/10 | %d/10 | %d/10 |"):format(M.name, overlap(lo), overlap(hi), overlap(top10(a1)), overlap(top10(a2))))
end
writefile("Pixel Hub/Logs/modes.md", table.concat(out, "\n"))
writefile("Pixel Hub/Logs/modes.json", game:GetService("HttpService"):JSONEncode(json))
