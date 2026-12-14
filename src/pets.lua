-- Pets tab: Auto Equip Best Pet, Auto Fuse (spare copies into the best copy of each pet), Auto Sell Extras (the game's own safe rule), Auto Hatch Eggs.
-- Verbs (PetsUI): Pet "equip", id / "fuse", targetId, fodderId / "extras" / "hatch", n or "beast", n. Fuse, sell and hatch use up pets or eggs: they load OFF.
-- The game keeps the best copy of each pet on "extras" (only unstarred, non-shiny Rare and Epic spares go) and picks fodder itself (Pets.Fodder: never locked or equipped).
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Pets
if not tab then return end

local Shared = game:GetService("ReplicatedStorage"):WaitForChild("Shared")
local Pets = Game.require(Shared:WaitForChild("Pets"))
if not Pets then Core.log("ERROR pets: Pets module not found") return end

local function shared(fn, ...) -- game modules require others at call time: identity 2 (see Game.require)
    if setthreadidentity then pcall(setthreadidentity, 2) end
    local ok, a, b = pcall(fn, ...)
    if setthreadidentity then pcall(setthreadidentity, 8) end
    if ok then return a, b end
    Core.log("ERROR pets:", a)
end

local box = tab:AddLeftGroupbox("Pets")
local equipOn = box:AddToggle("PetEquipOn", { Text = "Auto Equip Best Pet", Default = false })
local extrasOn = box:AddToggle("PetExtrasOn", { Text = "Auto Sell Extra Pets", Default = false, Spend = true })
local fuseOn = box:AddToggle("PetFuseOn", { Text = "Auto Fuse Pets", Default = false, Spend = true })
local hatchOn = box:AddToggle("PetHatchOn", { Text = "Auto Hatch Eggs", Default = false, Spend = true })
local kind = box:AddDropdown("PetEgg", { Text = "Egg", Values = { "egg", "beast" }, Default = "egg" })
local amount = box:AddInput("PetHatchN", { Text = "Hatch Amount (1-10)", Numeric = true, Default = "10" })
local line = box:AddLabel("")

local stats = { sold = 0, gems = 0, fused = 0, hatched = 0, equips = 0 }
local function say(extra)
    line:SetText(string.format("%d hatched - %d fused - %d sold (+%d gems)%s", stats.hatched, stats.fused, stats.sold, stats.gems, extra and (" - " .. extra) or ""))
end
say()

local function quality(v) return shared(Pets.Quality, v.k, v.s) or 0 end
local function rank(p, id, v) -- same order the game uses to keep the best copy
    return (id == p.petId and 100000 or 0) + (v.st or 0) * 1000 + (v.sh == nil and 0 or 500) + quality(v)
end
local function score(v) -- which pet to wear: rarity first, then stars, shiny, quality
    local d = Pets.Def(v.k)
    return (d and d.rarity or 0) * 1e6 + (v.st or 0) * 1000 + (v.sh == nil and 0 or 500) + quality(v)
end

local function equipBest(p)
    local best, top
    for id, v in p.petBag or {} do
        local s = score(v)
        if not top or s > top then best, top = id, s end
    end
    if best and best ~= p.petId and Net.call("Pet", "equip", best) then
        p.petId = best
        stats.equips += 1
        Core.log("pets: equipped", best)
    end
end

local function sellExtras(p)
    local list = shared(Pets.Extras, p)
    if type(list) ~= "table" or #list == 0 then return end
    local res = Net.call("Pet", "extras")
    if res then
        stats.sold += res.sold or #list
        stats.gems += res.gems or 0
        Core.log("pets: sold", res.sold, "extras for", res.gems, "gems")
    end
end

local function fuse(p)
    local groups = {}
    for id, v in p.petBag or {} do
        groups[v.k] = groups[v.k] or {}
        table.insert(groups[v.k], { id = id, v = v })
    end
    local n = 0
    for _, g in groups do
        if #g >= 2 then
            local target
            for _, c in g do
                if not target or rank(p, c.id, c.v) > rank(p, target.id, target.v) then target = c end
            end
            while n < 10 and (target.v.st or 0) < Pets.MaxStars do
                local fid = shared(Pets.Fodder, p, target.id)
                local f = fid and p.petBag[fid]
                if not f or f.sh ~= nil or (f.st or 0) > 0 then break end -- never feed a shiny or starred pet
                local res = Net.call("Pet", "fuse", target.id, fid)
                if not res then break end
                p.petBag[fid] = nil
                target.v.st = res.stars or ((target.v.st or 0) + 1)
                stats.fused += 1
                n += 1
            end
        end
    end
end

local function hatch(p)
    local k = kind.Value == "beast" and "beast" or "egg"
    local n = math.clamp(math.floor(tonumber(amount.Value) or 10), 1, Pets.HatchMany)
    local have = shared(Pets.Eggs, p, k) or 0
    n = math.min(n, have)
    if n < 1 then return "no eggs" end
    local room = shared(Pets.Room, p) or 0
    if room < n then return "pet storage full" end
    local res = Net.call("Pet", k == "beast" and "beast" or "hatch", n)
    if res then
        stats.hatched += n
        Core.log("pets: hatched", n, k)
    end
end

task.spawn(function()
    Game.ready(60)
    while getgenv().PixelHub == Hub do
        local p = Game.profile
        local why
        if p then
            local function run(on, fn)
                if not on.Value then return end
                local ok, r = pcall(fn, p)
                if not ok then Core.log("ERROR pets:", r) elseif r then why = r end
            end
            run(extrasOn, sellExtras) -- first: makes room
            run(fuseOn, fuse)
            run(equipOn, equipBest)
            run(hatchOn, hatch)
            say(why)
        end
        task.wait(8)
    end
end)

return { stats = stats }
