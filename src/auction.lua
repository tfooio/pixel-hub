-- Auction tab: Auto Buy (buy-now listings at or below a price cap), Auto Sell (list a stackable item whenever the auction slot is free),
-- and Auto Claim Mail (bought and sold items and gems arrive in the auction mail). The house opens at player level Auction.MinLevel (50).
-- Verbs and arguments are from the client code (AuctionUI): browse / buynow / list / claim "all". NOT TESTED LIVE: the dev account is below level 50.
-- Buy and Sell spend or give away items, so both load OFF (Spend = true). Sell offers stackables (eggs, bags, tokens) and "Mythic+ Gear" (boss drops: only
-- Mythic, Limited, Secret and Divine gear can be listed). and pets ("Pet: <name>", weakest first, never worn / locked / starred when the option is on). Never vouchers. Gear sells weakest first and skips worn, locked and (option, on) upgraded pieces.
-- The Item dropdown is multi select: choose() tries the ticked items in list order, the first with something sellable is listed.
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Auction
if not tab then return end

local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Auction = Game.require(Shared:WaitForChild("Auction"))
local Pets = Game.require(Shared:WaitForChild("Pets"))
local Meta = Game.require(Shared:WaitForChild("Meta"))
if not (Auction and Pets and Meta) then Core.log("ERROR auction: Auction or Pets module not found") return end

Net.quiet.Auction = true
Net.soft.Auction = { "full right now", "Wait a moment", "One thing at a time" } -- listing into a full house is retried every few seconds; not an error -- browse runs every few seconds; failures and every buy / list / claim are logged here

-- Shared game modules require other modules at call time, which only works at identity 2 (see Game.require).
local function shared(fn, ...)
    if setthreadidentity then pcall(setthreadidentity, 2) end
    local ok, a, b = pcall(fn, ...)
    if setthreadidentity then pcall(setthreadidentity, 8) end
    if ok then return a, b end
    Core.log("ERROR auction:", a)
end

local function levelOk(p) return (tonumber(p.level) or 0) >= (Auction.MinLevel or 50) end
local function num(box) return math.floor(tonumber(box.Value) or 0) end

-- Server and breaker texts, shortened for the one-line label.
local function nice(msg)
    msg = tostring(msg)
    if msg:find("full right now", 1, true) then return "house full, retrying" end
    if msg == "breaker open" then return "paused 30 s after repeated errors" end
    if msg:find("opens at player level", 1, true) then return "opens at level " .. (Auction.MinLevel or 50) end
    return #msg > 60 and (msg:sub(1, 57) .. "...") or msg
end

-- ===== Buy =====
local buy = tab:AddLeftGroupbox("Auto Buy")
local buyOn = buy:AddToggle("AuctionBuyOn", { Text = "Auto Buy (Buy Now)", Default = false, Spend = true })
local cat = buy:AddDropdown("AuctionBuyCat", { Text = "Category", Values = Auction.Cats, Default = "all" })
local query = buy:AddInput("AuctionBuyQuery", { Text = "Name Contains (blank = any)", Default = "" })
local maxPrice = buy:AddInput("AuctionBuyMax", { Text = "Max Price (gems)", Numeric = true, Default = "0" })
local keep = buy:AddInput("AuctionBuyKeep", { Text = "Keep Gems", Numeric = true, Default = "0" })
local buyLine = buy:AddLabel("")

local stats = { bought = 0, spent = 0, listed = 0, mail = 0 }
local function sayBuy(extra)
    buyLine:SetText(string.format("%d bought - %d gems%s", stats.bought, stats.spent, extra and (" - " .. extra) or ""))
end
sayBuy()

local tried = {} -- listing id -> os.clock() until which it is left alone (lost races, refusals)
local function scan(p)
    local cap = num(maxPrice)
    if cap <= 0 then return "set a max price" end
    for page = 1, 3 do
        local res, bmsg = Net.call("Auction", "browse", { cat = cat.Value, sort = "low", page = page, q = query.Value or "" })
        if not res then return "browse failed: " .. nice(bmsg) end
        for _, l in res.list or {} do
            local bo = tonumber(l.bo)
            if bo and bo > 0 and (tonumber(l.cur) or 0) < bo and bo <= cap and (tried[l.id] or 0) < os.clock() then
                if (p.gems or 0) - bo < num(keep) then return "waiting for gems" end
                tried[l.id] = os.clock() + 120
                local name = shared(Auction.Name, l.g) or "?"
                local r, msg = Net.call("Auction", "buynow", l.id, bo)
                if r and r.won then
                    stats.bought += 1
                    stats.spent += bo
                    Core.log("auction: bought", name, "for", bo)
                    if Hub.Webhook then Hub.Webhook.send("auction", tostring(name), "Bought with Buy Now.", { { "Price", bo .. " gems" }, { "Total bought", stats.bought }, { "Total spent", stats.spent .. " gems" } }, 0x2ECC71) end
                    sayBuy()
                    return nil, true -- the profile changes; look again next tick
                end
                Core.log("auction: buy refused:", name, bo, tostring(msg))
            end
        end
        if page >= (res.pages or 1) then break end
    end
end

-- ===== Sell =====
local sell = tab:AddRightGroupbox("Auto Sell")
local names, keyOf = {}, {}
for _, s in Pets.Stacks do
    if not s.bound and not Pets.VoucherStacks[s.key] then
        names[#names + 1] = s.name
        keyOf[s.name] = s.key
    end
end
local petOf = {} -- "Pet: Sky Cat" -> pet key; every pet type the house takes (Auction.UnitRange), owned or not
for _, k in Pets.Keys do
    local d = Pets.Defs[k]
    if d and shared(Auction.UnitRange, { k = "pet", t = k }) then
        local label = "Pet: " .. tostring(d.name)
        if petOf[label] then label = label .. " (" .. k .. ")" end
        petOf[label] = k
        names[#names + 1] = label
    end
end
local GEAR = "Mythic+ Gear"
table.insert(names, 1, GEAR) -- first: the 36 stackables below it are mostly skins
local gearFloor = {} -- rarity name -> rarity number, only the rarities the auction takes
local gearNames = {}
for r = Auction.MinGearRarity or 5, #Meta.GearRarities do
    local info = Meta.GearRarities[r]
    if info then gearNames[#gearNames + 1] = info.name gearFloor[info.name] = r end
end
local sellOn = sell:AddToggle("AuctionSellOn", { Text = "Auto Sell", Default = false, Spend = true })
local item = sell:AddDropdown("AuctionSellItem", { Text = "Items (pick several)", Values = names, Default = { GEAR }, Multi = true, Dynamic = true }) -- Dynamic: a saved gear piece is kept even before the list is rebuilt
local skipUp = sell:AddToggle("AuctionSellSkipUp", { Text = "Skip Upgraded Gear & Starred Pets", Default = true })
local minRar = sell:AddDropdown("AuctionSellRarity", { Text = "Gear From Rarity", Values = gearNames, Default = gearNames[1] })
local qty = sell:AddInput("AuctionSellQty", { Text = "Amount Per Listing", Numeric = true, Default = "1" })
local startPrice = sell:AddInput("AuctionSellPrice", { Text = "Start Price (gems)", Numeric = true, Default = "0" })
local buyout = sell:AddInput("AuctionSellBuyout", { Text = "Buy Now Price (0 = none)", Numeric = true, Default = "0" })
local hoursDd = sell:AddDropdown("AuctionSellHours", { Text = "Hours", Values = { "0.25", "0.5", "1", "2" }, Default = "1" })
local reserve = sell:AddInput("AuctionSellKeep", { Text = "Keep This Many", Numeric = true, Default = "0" })
local sellLine = sell:AddLabel("")
local function saySell(extra)
    sellLine:SetText(string.format("%d listed%s", stats.listed, extra and (" - " .. extra) or ""))
end
saySell()

-- Gear types ("Frostbite Katana") sit in the Item dropdown after "Mythic+ Gear": Auto Sell then lists any owned piece of that type, weakest first,
-- under the same rules as Mythic+ Gear (not locked, not worn, upgraded ones skipped when "Skip Upgraded Gear" is on). Rebuilt from the profile every tick.
-- A saved type you no longer own stays selected and the label says so; it is never swapped for another item.
local function gearTypeName(g) return tostring(Meta.GearName(g) or g.t) end
local function refreshPieces(p)
    local floor = Auction.MinGearRarity or 5
    local found, types = {}, {}
    for _, g in p.gear or {} do
        if (g.r or 0) >= floor then
            local n = gearTypeName(g)
            if not found[n] then found[n] = true types[#types + 1] = n end
        end
    end
    table.sort(types)
    local vals = { GEAR }
    local seen = { [GEAR] = true }
    for _, n in types do vals[#vals + 1] = n seen[n] = true end
    for i = 2, #names do if not seen[names[i]] then vals[#vals + 1] = names[i] seen[names[i]] = true end end
    for v in item.Value or {} do if not seen[v] then vals[#vals + 1] = v seen[v] = true end end
    if item.SetValues then item:SetValues(vals) end
end

local skip = {} -- "g:<gear id>" -> os.clock() until which a refused piece is left alone

-- Picks what to list: the weakest sellable piece of gear, or n of the chosen stackable. Returns ref, item (the game's own item table) or nil, why.
local function chooseOne(p, label)
    local petKey = petOf[label]
    if petKey then -- weakest pet of that type first: fewest stars, not shiny, lowest roll
        local cands, why = {}, {}
        local function no(r) why[r] = (why[r] or 0) + 1 end
        for id, v in p.petBag or {} do
            if v.k == petKey then
                if v.lk then no("locked")
                elseif id == p.petId then no("worn")
                elseif skipUp.Value and (v.st or 0) > 0 then no("starred")
                elseif (skip["p:" .. id] or 0) >= os.clock() then no("refused, retrying")
                else
                    local pick = shared(Auction.Pick, p, { k = "pet", id = id })
                    if pick then cands[#cands + 1] = { id = id, it = pick, sc = (v.st or 0) * 1000 + (v.sh == nil and 0 or 500) + (shared(Pets.Quality, v.k, v.s) or 0) }
                    else no("refused") end
                end
            end
        end
        if #cands == 0 then
            local parts = {}
            for r, n in why do parts[#parts + 1] = n .. " " .. r end
            table.sort(parts)
            return nil, #parts > 0 and (label .. ": " .. table.concat(parts, ", ")) or ("no " .. label .. " owned")
        end
        if #cands <= num(reserve) then return nil, "keeping " .. #cands .. " " .. label end
        table.sort(cands, function(a, b) return a.sc < b.sc end)
        return { k = "pet", id = cands[1].id }, cands[1].it
    end
    local typeName = label ~= GEAR and not keyOf[label] and label or nil -- a gear type chosen from the list
    if label == GEAR or typeName then
        local floor = typeName and (Auction.MinGearRarity or 5) or gearFloor[minRar.Value] or Auction.MinGearRarity or 5
        local cands = {}
        local why = {} -- reason -> count, so the label says exactly what blocks a sale
        local function no(r) why[r] = (why[r] or 0) + 1 end
        for id, g in p.gear or {} do
            if typeName and gearTypeName(g) ~= typeName then -- another type: not counted
            elseif (g.r or 0) < floor then no("below " .. minRar.Value)
            elseif g.lk then no("locked")
            elseif skipUp.Value and (g.l or 0) > 0 then no("upgraded")
            elseif (skip["g:" .. id] or 0) >= os.clock() then no("refused, retrying")
            else
                local pick, r = shared(Auction.Pick, p, { k = "gear", id = id }) -- refuses worn gear and anything the house will not take
                if pick then cands[#cands + 1] = { id = id, it = pick, sc = (g.r or 0) * 1e6 + (g.l or 0) * 1000 }
                else no(tostring(r or "refused"):gsub("^Take it off first$", "worn"):lower()) end
            end
        end
        if #cands == 0 then
            local parts = {}
            for r, n in why do if r ~= "below " .. minRar.Value then parts[#parts + 1] = n .. " " .. r end end
            table.sort(parts)
            if typeName and #parts == 0 then return nil, "no " .. typeName .. " owned" end
            return nil, #parts > 0 and ("no gear to sell: " .. table.concat(parts, ", ")) or ("no " .. minRar.Value .. "+ gear owned")
        end
        if #cands <= num(reserve) then return nil, "keeping " .. #cands .. " (Keep This Many)" end
        table.sort(cands, function(a, b) return a.sc < b.sc end)
        return { k = "gear", id = cands[1].id }, cands[1].it
    end
    local key = keyOf[label]
    if not key then return nil, "unknown item " .. label end
    local have = shared(Pets.Eggs, p, key) or 0
    local n = math.min(num(qty), have - num(reserve), Auction.MaxQty)
    if n < 1 then return nil, label .. ": nothing above the reserve" end
    return { k = "stack", id = key, n = n }, { k = "stack", t = key, n = n }
end

-- Tries the ticked items in list order; the first one with something sellable wins this tick.
local function choose(p)
    local picked = {}
    for _, v in item.Values do if item.Value[v] then picked[#picked + 1] = v end end
    if #picked == 0 then return nil, "pick an item" end
    local first
    for _, label in picked do
        local ref, it = chooseOne(p, label)
        if ref then return ref, it end
        first = first or it
    end
    if #picked == 1 then return nil, first end
    return nil, string.format("none of %d items sellable (%s)", #picked, tostring(first))
end

local function list(p)
    local out = type(p.ah) == "table" and type(p.ah.out) == "table" and p.ah.out or {}
    local used = 0
    for _ in out do used += 1 end
    if used >= (shared(Auction.Slots, p) or 1) then return "slot busy" end
    local cd = (type(p.ah) == "table" and tonumber(p.ah.cd) or 0) - math.floor(Game.now())
    if cd > 0 then return "next listing in " .. cd .. "s" end

    local ref, it = choose(p)
    if not ref then return it end
    local price, perr = shared(Auction.Start, it, num(startPrice))
    if not price then return perr or "bad start price" end
    local buyNow, berr = shared(Auction.BuyNow, price, num(buyout))
    if buyNow == nil then return berr or "bad buy now price" end
    local fee = shared(Auction.Fee, price, it) or 0
    if (p.gems or 0) < fee then return "need " .. fee .. " gems for the fee" end

    local res, msg = Net.call("Auction", "list", ref, { p = price, h = tonumber(hoursDd.Value) or 1, b = buyNow or nil })
    if res then
        stats.listed += 1
        Core.log("auction: listed", shared(Auction.Name, it) or ref.id, "from", price, "fee", res.fee or fee)
        if Hub.Webhook then Hub.Webhook.send("auction", tostring(shared(Auction.Name, it) or ref.id), "Listed on the auction house.", { { "Start price", price .. " gems" }, { "Buy now", buyNow and (buyNow .. " gems") or "None" }, { "Duration", (tonumber(hoursDd.Value) or 1) .. " h" } }, 0x3498DB) end
        return nil
    end
    local full = tostring(msg):find("full right now", 1, true)
    local slow = tostring(msg):find("Wait a moment", 1, true) or tostring(msg):find("One thing at a time", 1, true) -- server throttle: not the piece's fault either
    if ref.k ~= "stack" and not full and not slow then skip[ref.k:sub(1, 1) .. ":" .. ref.id] = os.clock() + 300 end -- refused: leave that piece alone for a while
    return nice(msg), (slow and "slow") or (full and true) or nil
end

-- ===== Mail (bought items, sold gems) =====
local mail = tab:AddLeftGroupbox("Mail")
local mailOn = mail:AddToggle("AuctionMailOn", { Text = "Auto Claim Auction Mail", Default = true })
local function claimMail(p)
    local box = type(p.mail) == "table" and type(p.mail.box) == "table" and p.mail.box or {} -- Shared.Mail: p.mail.box = { m1 = {k, g, n, ...} }; ah.hold stays empty
    if next(box) == nil then return end
    local res = Net.call("Auction", "claim", "all")
    if res then
        stats.mail += 1
        Core.log("auction: claimed mail", tostring(res.n), "items", tostring(res.gems or 0), "gems")
        if Hub.Webhook then Hub.Webhook.send("auction", "Mail claimed", "Auction mail collected (bought items and sale proceeds).", { { "Items", res.n or 0 }, { "Gems", res.gems or 0 } }, 0xF1C40F) end
    end
end

local buyAt = 0
task.spawn(function()
    Game.ready(60)
    while getgenv().PixelHub == Hub do
        local p = Game.profile
        local wait = 6
        if p and not levelOk(p) then
            local msg = "opens at level " .. (Auction.MinLevel or 50)
            sayBuy(msg) saySell(msg)
            wait = 60
        elseif p then
            pcall(refreshPieces, p)
            if mailOn.Value then pcall(claimMail, p) end
            if buyOn.Value and os.clock() >= buyAt then
                buyAt = os.clock() + 6 -- the sell retry below can run every 0.5 s; browsing stays on the slow cadence
                local ok, why, again = pcall(scan, p)
                if not ok then Core.log("ERROR auction scan:", why) why = "error" end
                if why then sayBuy(why) wait = 15 elseif not again then sayBuy() end
            end
            if sellOn.Value then
                local ok, why, full = pcall(list, p)
                if not ok then Core.log("ERROR auction list:", why) why = "error" end
                saySell(why)
                if full == "slow" then wait = 3 -- the server said "wait a moment": ease off, then go back to racing
                elseif full then wait = 0.5 -- house full: race for a freed spot (2 tries a second)
                elseif why then wait = math.max(wait, 15) end
            end
        end
        task.wait(wait)
    end
end)

return { stats = stats, choose = choose }
