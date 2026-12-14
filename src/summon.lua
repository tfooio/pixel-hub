-- Auto Summon: calls the Roll remote directly (the long reveal animation is client-only and never plays) and paces itself to the server gap
-- (1 s, 2 s after a x50). Spends gems above the "Keep Gems" reserve, waits while below it, and uses the free 10-pull when it is ready.
-- The toggle is a Spend widget: it always loads OFF.
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Summon
if not tab then return end

local RS = game:GetService("ReplicatedStorage")
local Defs = Game.require(RS:WaitForChild("Shared"):WaitForChild("Defs"))
if not Defs then Core.log("ERROR summon: Defs not found") return end

Net.quiet.Roll = true -- one log line per pull would be thousands an hour; failures are still logged

local COUNT = { x1 = 1, x10 = 10, x50 = 50 }
local TOP = 4 -- Defs.Rarities: Rare, Epic, Legendary, Mythic = 1..4; secrets count as top too

local BANNERS, names = {}, { "Standard" }
for _, b in Defs.Banners do
    if Defs.BannerLive(b, Game.serverNow()) then names[#names + 1] = b.name BANNERS[b.name] = b.id end
end

local box = tab:AddLeftGroupbox("Summon")
local on = box:AddToggle("SummonOn", { Text = "Auto Summon", Default = false, Spend = true })
local banner = box:AddDropdown("SummonBanner", { Text = "Banner", Values = names, Default = "Standard" })
local count = box:AddDropdown("SummonCount", { Text = "Pull", Values = { "x1", "x10", "x50" }, Default = "x10" })
local floor = box:AddInput("SummonFloor", { Text = "Keep Gems", Numeric = true, Default = "0" })
local free = box:AddToggle("SummonFree", { Text = "Use Free Pull", Default = true })
local line = box:AddLabel("")

local stats = { pulls = 0, top = 0, spent = 0 }
local function say(extra)
    line:SetText(string.format("%d pulls - %d mythic - %d gems%s", stats.pulls, stats.top, stats.spent, extra and (" - " .. extra) or ""))
end
say()

local function featured() -- what the game's own Standard banner sends
    local f = RS:GetAttribute("FeaturedMythic")
    if type(f) ~= "string" or not Defs.Chars[f] then f = Defs.FeaturedPool.keys[1] end
    return f
end

local gen = 0
local function stop(reason)
    Core.log("summon: stopped -", reason)
    say("stopped: " .. reason)
    on:SetValue(false)
end

-- One pull. Returns how many seconds to wait before the next one.
local function step()
    local p = Game.profile
    if not p then return 2 end
    local now = Game.serverNow()
    local id = BANNERS[banner.Value]
    if id and not Defs.BannerLive(Defs.BannerById[id], now) then stop("banner ended") return 1 end

    local n = COUNT[count.Value] or 10
    local isFree = free.Value and Defs.FreeLeft(p, now) <= 0
    local cost = isFree and 0 or Defs.SummonCost(p, n)
    if not isFree and (p.gems or 0) - cost < (tonumber(floor.Value) or 0) then
        say("waiting for gems")
        return 3
    end

    local res, msg = Net.call("Roll", isFree and 10 or n, id, isFree and "free" or nil, (not id) and featured() or nil, (not isFree) and "normal" or nil)
    if not res then
        msg = string.lower(tostring(msg))
        if msg:find("too fast", 1, true) then return 1 end
        if msg:find("breaker", 1, true) or msg:find("enough", 1, true) then say("waiting") return 5 end
        stop(msg)
        return 1
    end
    for _, r in res.results or {} do
        stats.pulls += 1
        local c = Defs.Chars[r.key]
        if (c and c.rarity or 0) >= TOP or Defs.IsSecret(r.key) then
            stats.top += 1
            Core.log("summon: mythic or better:", r.key)
        end
        if Defs.IsSecret(r.key) and Hub.Webhook then
            Hub.Webhook.send("summon", tostring(c and c.name or r.key), "A **secret** unit was pulled on the " .. banner.Value .. " banner.", { { "Banner", banner.Value }, { "Pull", "x" .. n }, { "Pulls this session", stats.pulls } }, 0xA020F0)
        end
    end
    stats.spent += cost
    say()
    return Defs.SummonWait(isFree and 10 or n) + 0.05
end

on:OnChanged(function(v)
    gen += 1
    if not v then return end
    local mine = gen
    task.spawn(function()
        while gen == mine and getgenv().PixelHub == Hub do
            local ok, wait = pcall(step)
            if not ok then Core.log("ERROR summon:", wait) stop("error") break end
            task.wait(wait)
        end
    end)
end)

return { stats = stats }
