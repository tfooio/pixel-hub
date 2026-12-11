-- Auto Crest Roll: rolls the chosen unit's crest with the game's own "auto" verb (one roll per call, rolls below the lowest wanted rarity are
-- discarded by the server) back to back until one of the chosen crests lands, then equips it and switches off. A wanted crest that rolls is
-- equipped over the old one; any other crest of that rarity is declined ("keep"). Waits while out of tokens. Spend toggle: loads OFF.
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Units
if not (tab and UI.Native) then return end -- the hero-card picker exists only in the game-style window (Obsidian fallback: no crest roll)

local RS = game:GetService("ReplicatedStorage")
local Defs = Game.require(RS:WaitForChild("Shared"):WaitForChild("Defs"))
local Crests = Game.require(RS:WaitForChild("Shared"):WaitForChild("Crests"))
if not (Defs and Crests) then Core.log("ERROR crests: Shared.Defs / Crests not found") return end
if not Game.ready(10) then Core.log("ERROR crests: no profile") return end

Net.quiet.Crest = true -- thousands of rolls; failures are still logged
Net.gap.Crest = 0

-- Crest list, best rarity first. Common crests are left out: the server's auto roll starts at Epic.
local idOf, crestNames = {}, {}
for r = #Crests.ByRarity, 2, -1 do
    for _, id in Crests.ByRarity[r] do
        idOf[Crests.Defs[id].name] = id
        table.insert(crestNames, Crests.Defs[id].name)
    end
end

-- Units in the order of the game's own Heroes screen: team first, then the rest by rarity, best first.
local function unitKeys(p)
    local keys, seen = {}, {}
    local function add(k)
        if seen[k] or not (p.owned and p.owned[k]) or not Defs.Form(k, false) then return end
        seen[k] = true
        table.insert(keys, k)
    end
    for _, k in p.team or {} do add(k) end
    for i = #Defs.ByRarity, 1, -1 do add(Defs.ByRarity[i]) end
    return keys
end

local box = tab:AddRightGroupbox("Crest Roll")
local on = box:AddToggle("CrestOn", { Text = "Auto Crest Roll", Default = false, Spend = true })
local unit = box:AddUnitPicker("CrestUnit", { Text = "Unit", Keys = unitKeys })
local picks = box:AddDropdown("CrestPick", {
    Text = "Stop At", Values = crestNames, Multi = true,
    Default = { ["Drums of Liberation"] = true, ["Moonlight Miracle"] = true, ["Void Monarch"] = true, ["Celestial Sovereign"] = true },
})
local line = box:AddLabel("")

local stats = { rolls = 0 }
local function say(extra)
    local p = Game.profile
    local id = Crests.Of(p, unit.Value)
    line:SetText(string.format("%s - %d rolls - %d tokens%s", id and Crests.Defs[id].name or "no crest", stats.rolls, tonumber(p.crestTokens) or 0, extra and (" - " .. extra) or ""))
end
say()

local gen = 0
local function stop(reason)
    Core.log("crests: stopped -", reason, "-", stats.rolls, "rolls")
    say("stopped: " .. reason)
    on:SetValue(false)
end

local function equip(k, c) -- mirror what the game's own UI does so the next read sees the new crest
    local p = Game.profile
    p.crests = p.crests or {}
    p.crests[k], p.crestPending = c, nil
end

local function run(mine)
    local function alive() return gen == mine and getgenv().PixelHub == Hub end
    local want, minR, key = {}, 5, unit.Value
    for n in picks.Value do
        local id = idOf[n]
        if id then want[id] = true minR = math.min(minR, Crests.Defs[id].r) end
    end
    if not key then return stop("pick a unit") end
    if not next(want) then return stop("pick a crest") end
    local p = Game.profile
    if want[Crests.Of(p, key)] then return stop("already wears one") end

    local pend = p.crestPending -- an unanswered crest from earlier: same rule as a roll
    if pend then
        if pend.k ~= key then return stop("answer the pending crest first") end
        local good = want[pend.c] == true
        local ans, m = Net.call("Crest", good and "replace" or "keep")
        if not ans then return stop(tostring(m)) end
        if good then equip(key, pend.c) return stop("got " .. Crests.Defs[pend.c].name) end
        p.crestPending = nil
    end

    local left, seen, shown = 0, nil, 0
    while alive() do
        local t = tonumber(Game.profile.crestTokens) or 0 -- the profile is replaced by server updates; our own count covers the gaps
        if t ~= seen or left < 1 then seen, left = t, t end
        if left < 1 then
            say("waiting for tokens")
            task.wait(3)
            continue
        end
        local res, msg = Net.call("Crest", "auto", { key, minR })
        if not res then
            msg = string.lower(tostring(msg))
            if msg:find("token", 1, true) then left = 0 task.wait(3)
            elseif msg:find("breaker", 1, true) then task.wait(2)
            else return stop(msg) end
            continue
        end
        local r = res.res or {}
        left -= 1
        stats.rolls += 1
        if r.out == "tokens" then left = 0 end
        if r.hit and Crests.Defs[r.crest] then
            local good = want[r.crest] == true
            if r.pending then
                local ans, m = Net.call("Crest", good and "replace" or "keep")
                if not ans then return stop(tostring(m)) end
                if good then equip(key, r.crest) end
            elseif not r.same then
                equip(key, r.crest) -- a unit with no crest gets it without a question
            end
            if good then return stop("got " .. Crests.Defs[r.crest].name) end
        end
        if os.clock() - shown > 0.3 then shown = os.clock() say() end
    end
end

on:OnChanged(function(v)
    gen += 1
    if not v then return end
    local mine = gen
    task.spawn(function()
        local ok, err = pcall(run, mine)
        if not ok then Core.log("ERROR crests:", err) stop("error") end
    end)
end)

return { stats = stats }
