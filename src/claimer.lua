-- Daily Claimer: claims daily / missions / milestones (Claim "all"), offline earnings, the group gift, the free 10-pull, and redeems a code list.
-- Readiness comes from the game's own Meta.Claimable(profile), so nothing is called when there is nothing to take. Claiming costs nothing, so it loads ON.
local Hub = ...
local UI, Net, Game, Core = Hub.UI, Hub.Net, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Auto
if not tab then return end

local RS = game:GetService("ReplicatedStorage")
local Shared = RS:WaitForChild("Shared")
local Defs = Game.require(Shared:WaitForChild("Defs"))
local Meta = Game.require(Shared:WaitForChild("Meta"))
if not (Defs and Meta) then Core.log("ERROR claimer: Defs or Meta not found") return end

local box = tab:AddRightGroupbox("Daily Claim")
local on = box:AddToggle("ClaimOn", { Text = "Auto Claim Rewards", Default = true })
local pull = box:AddToggle("ClaimPull", { Text = "Claim Free Pull", Default = true })
local codes = box:AddInput("ClaimCodes", { Text = "Codes (space separated)", Default = "" })
local line = box:AddLabel("")

local stats = { claims = 0, offline = 0, codes = 0, pulls = 0 }
local function say(extra)
    line:SetText(string.format("%d claims - %d offline - %d codes - %d free pulls%s", stats.claims, stats.offline, stats.codes, stats.pulls, extra and (" - " .. extra) or ""))
end
say()

Core.config.codes = Core.config.codes or {} -- code -> true once the server took it (or said it was already used)
local function redeem()
    local list = {}
    for c in string.gmatch(codes.Value or "", "[^%s,;]+") do
        if not Core.config.codes[c] then list[#list + 1] = c end
    end
    for _, c in list do
        local res, msg = Net.call("Code", c)
        if res then
            stats.codes += 1
            Core.config.codes[c] = true
        elseif string.find(string.lower(tostring(msg)), "already", 1, true) or string.find(string.lower(tostring(msg)), "redeemed", 1, true) then
            Core.config.codes[c] = true
        end
        task.wait(1)
    end
    if #list > 0 then Core.save_config() say() end
end
box:AddButton({ Text = "Redeem Codes", Func = function() task.spawn(redeem) end })

local function featured() -- what the game's own Standard banner sends
    local f = RS:GetAttribute("FeaturedMythic")
    if type(f) ~= "string" or not Defs.Chars[f] then f = Defs.FeaturedPool.keys[1] end
    return f
end

-- A refused claim is retried after a pause, not every tick (e.g. "all" with only an index reward the server will not give).
local retryAt = {}
local function attempt(key, pause, ...)
    if (retryAt[key] or 0) > os.clock() then return nil end
    local res = Net.call(...)
    if not res then retryAt[key] = os.clock() + pause end
    return res
end

local nextGroup = 0
local function step()
    local p = Game.profile
    if not p then return end
    -- Meta.Claimable requires a game module at call time, which only works at identity 2 (see Game.require)
    if setthreadidentity then pcall(setthreadidentity, 2) end
    local okc, c = pcall(Meta.Claimable, p)
    if setthreadidentity then pcall(setthreadidentity, 8) end
    if not okc then Core.log("ERROR claimer: Claimable:", c) return end
    if p.offline then
        if attempt("offline", 300, "Claim", "offline") then stats.offline += 1 say() end
    end
    if c.daily or c.missions or c.milestones or c.index then
        local res = attempt("all", 300, "Claim", "all")
        if res then
            stats.claims += (res.reward and res.reward.count) or 1
            say()
        elseif c.daily and attempt("daily", 300, "Claim", "daily") then
            stats.claims += 1
            say()
        end
    end
    if os.clock() >= nextGroup then -- unknown readiness: one quiet try an hour (fails harmlessly when not in the group or already taken)
        nextGroup = os.clock() + 3600
        if Net.call("Claim", "group") then stats.claims += 1 say() end
    end
    if pull.Value and Defs.FreeLeft(p, Defs.ServerNow()) <= 0 then
        local res = attempt("free", 120, "Roll", 10, nil, "free", featured())
        if res then stats.pulls += 1 say() end
    end
end

task.spawn(function()
    Game.ready(60)
    if on.Value then pcall(redeem) end
    while getgenv().PixelHub == Hub do
        if on.Value then
            local ok, err = pcall(step)
            if not ok then Core.log("ERROR claimer:", err) end
        end
        task.wait(30)
    end
end)

return { stats = stats }
