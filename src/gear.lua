-- Gear tab: Auto Upgrade (worn gear, gems above a reserve), Auto Salvage (unworn, unlocked, up to a chosen rarity).
-- Verbs (Menus.lua): Gear "upgrade", id / "salvage", id. Equip best moved to the Team tab (src/advisor.lua). Upgrade spends gems, Salvage destroys gear: both load OFF. Salvage is capped at rarity 4 (rarity 5+ asks for a confirmation in the game and is never touched).
-- Not built: limit break, reforge, craft, mythic craft (destructive or random; verbs are in docs/remotes.md).
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Gear
if not tab then return end

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Meta = Game.require(Shared:WaitForChild("Meta"))
local Equip = Game.require(Shared:WaitForChild("Equip"))
if not (Meta and Equip) then Core.log("ERROR gear: Meta or Equip not found") return end

Net.quiet.Gear = true -- one line per upgrade / salvage would be hundreds; a summary per pass and every refusal are logged

local function shared(fn, ...) -- game modules require others at call time: identity 2 (see Game.require)
    if setthreadidentity then pcall(setthreadidentity, 2) end
    local ok, a = pcall(fn, ...)
    if setthreadidentity then pcall(setthreadidentity, 8) end
    if ok then return a end
    Core.log("ERROR gear:", a)
end

local rarNames, rarOf = {}, {}
for i = 1, 4 do
    local r = Meta.GearRarities[i]
    if r then rarNames[#rarNames + 1] = r.name rarOf[r.name] = i end
end

local box = tab:AddLeftGroupbox("Gear")
box:AddLabel("Equip best gear: Team tab")
local upOn = box:AddToggle("GearUpOn", { Text = "Auto Upgrade Worn Gear", Default = false, Spend = true })
local keep = box:AddInput("GearKeep", { Text = "Keep Gems", Numeric = true, Default = "0" })
local salOn = box:AddToggle("GearSalvageOn", { Text = "Auto Salvage Unworn Gear", Default = false, Spend = true })
local salUpTo = box:AddDropdown("GearSalvageTo", { Text = "Salvage Up To", Values = rarNames, Default = rarNames[1] })
local line = box:AddLabel("")

local stats = { upgraded = 0, salvaged = 0, gems = 0 }
local function say(extra)
    line:SetText(string.format("%d upgraded - %d salvaged%s", stats.upgraded, stats.salvaged, extra and (" - " .. extra) or ""))
end
say()

local function worn(p)
    local w = {}
    for _, slots in p.equip or {} do
        for _, id in slots do if id ~= "" then w[id] = true end end
    end
    return w
end

local function score(g) -- rarity first, then quality, then level
    return (g.r or 0) * 1e6 + (shared(Equip.Quality, g) or 0) * 100 + (g.l or 0)
end

local skip = {} -- "unit:slot:id" or "up:id" or "sal:id" -> os.clock() until which a refused call is left alone
local function refused(key, msg) skip[key] = os.clock() + 120 Core.log("gear: refused", key, tostring(msg)) end

local function doUpgrade(p)
    local list = {}
    for id in worn(p) do
        local g = p.gear[id]
        if g and (g.l or 0) < Meta.GearMaxLevel then list[#list + 1] = { id = id, g = g, s = score(g) } end
    end
    table.sort(list, function(a, b) return a.s > b.s end)
    local n = 0
    for _, c in list do
        local cost = shared(Meta.UpgradeCost, c.g)
        if not cost then break end
        if (p.gems or 0) - cost < (tonumber(keep.Value) or 0) then say("waiting for gems") break end
        if (skip["up:" .. c.id] or 0) < os.clock() then
            if Net.call("Gear", "upgrade", c.id) then
                c.g.l = (c.g.l or 0) + 1 -- the server echoes the profile; this keeps the next cost right until then
                p.gems -= cost
                stats.upgraded += 1
                stats.gems += cost
                n += 1
            else
                refused("up:" .. c.id, "upgrade")
            end
        end
        if n >= 20 then break end
    end
end

local function doSalvage(p)
    local cap = rarOf[salUpTo.Value] or 1
    local w = worn(p)
    local n = 0
    for id, g in p.gear or {} do
        if not w[id] and not g.lk and (g.r or 9) <= cap and (skip["sal:" .. id] or 0) < os.clock() then
            if Net.call("Gear", "salvage", id) then
                p.gear[id] = nil
                stats.salvaged += 1
                n += 1
            else
                refused("sal:" .. id, "salvage")
            end
            if n >= 20 then break end
        end
    end
end

task.spawn(function()
    Game.ready(60)
    while getgenv().PixelHub == Hub do
        local p = Game.profile
        if p then
            for _, step in { { upOn, doUpgrade }, { salOn, doSalvage } } do
                if step[1].Value then
                    local ok, err = pcall(step[2], p)
                    if not ok then Core.log("ERROR gear:", err) end
                end
            end
            say()
        end
        task.wait(5)
    end
end)

return { stats = stats }
