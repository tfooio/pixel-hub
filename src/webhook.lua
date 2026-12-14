-- Webhook (Settings tab): Discord messages for Mythic+ gear drops, auction buys / listings / mail, and secret units from the banner.
-- The URL lives only in ui.json (workspace, per account), never in the repo. Other modules call Hub.Webhook.send(kind, title, fields, color).
-- Gear drops come from the game's own Battle "drop" event, so they are seen in any mode. Summon and auction lines come from the hub's own calls
-- (a summon done by hand in the game UI is NOT reported: UNVERIFIED whether a client event exists for it).
local Hub = ...
local UI, Game, Core = Hub.UI, Hub.Game, Hub.Core
local tab = UI and UI.Tabs.Settings
if not tab then return end

local RS = game:GetService("ReplicatedStorage")
local Http = game:GetService("HttpService")
local Players = game:GetService("Players")
local req = request or http_request or (syn and syn.request)
local Meta = Game.require(RS:WaitForChild("Shared"):WaitForChild("Meta"))

local MYTHIC = 5 -- Shared.Equip: MYTHIC 5, LIMITED 6, SECRET 7 (DIVINE 8 is above); everything from Mythic up is sent

local box = tab:AddLeftGroupbox("Webhook")
local url = box:AddInput("WebhookUrl", { Text = "Discord Webhook URL", Default = "" })
local gear = box:AddToggle("WebhookGear", { Text = "Mythic+ Gear Drops", Default = true })
local auction = box:AddToggle("WebhookAuction", { Text = "Auction (Buy, List, Mail)", Default = true })
local summon = box:AddToggle("WebhookSummon", { Text = "Secret Units From Summon", Default = true })
local line = box:AddLabel("")

local KIND = { gear = gear, auction = auction, summon = summon }
local queue, working = {}, false

local function valid(u) -- only Discord webhook URLs: the value is user input and the post is the one thing that leaves the machine
    return type(u) == "string" and (u:match("^https://discord%.com/api/webhooks/%d+/[%w_%-]+$") or u:match("^https://discordapp%.com/api/webhooks/%d+/[%w_%-]+$")) ~= nil
end

local function pump()
    if working then return end
    working = true
    task.spawn(function()
        while #queue > 0 and getgenv().PixelHub == Hub do
            local body = table.remove(queue, 1)
            local ok, res = pcall(req, { Url = url.Value, Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = body })
            local code = ok and res and res.StatusCode or 0
            if code == 429 then -- rate limited: put it back and wait what Discord says
                table.insert(queue, 1, body)
                local _, d = pcall(Http.JSONDecode, Http, res.Body or "{}")
                task.wait((type(d) == "table" and tonumber(d.retry_after) or 2) + 0.2)
            else
                if code < 200 or code >= 300 then Core.log("ERROR webhook: HTTP", tostring(ok and code or res)) line:SetText("last send failed: " .. tostring(code)) else line:SetText("last send ok") end
                task.wait(1)
            end
        end
        working = false
    end)
end

local W = {}
local HEAD = { gear = "GEAR DROP", auction = "AUCTION HOUSE", summon = "SUMMON" } -- author line above the title

local function int(c) -- Color3 -> embed color integer
    return math.floor(c.R * 255 + 0.5) * 65536 + math.floor(c.G * 255 + 0.5) * 256 + math.floor(c.B * 255 + 0.5)
end

-- title: the thing itself (item or unit name). desc: one plain sentence. fields: { {name, value}, ... } shown three across.
function W.send(kind, title, desc, fields, color)
    if KIND[kind] and not KIND[kind].Value then return end
    if not req then line:SetText("executor has no request function") return end
    if not valid(url.Value) then if url.Value ~= "" then line:SetText("not a Discord webhook URL") end return end
    if #queue >= 50 then return end -- a flood (a bad loop elsewhere) must not pile up
    local fs = {}
    for _, f in fields or {} do fs[#fs + 1] = { name = f[1], value = "**" .. tostring(f[2]):sub(1, 200) .. "**", inline = true } end
    local gems = Game.profile and tonumber(Game.profile.gems)
    if gems then fs[#fs + 1] = { name = "Total gems", value = "**" .. tostring(math.floor(gems)):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "") .. "**", inline = true } end
    queue[#queue + 1] = Http:JSONEncode({
        username = "Pixel Hub",
        embeds = { {
            author = { name = "PIXEL HUB  |  " .. (HEAD[kind] or "TEST") },
            title = title:sub(1, 200),
            description = desc,
            color = color or 0x5865F2,
            fields = fs,
            footer = { text = Players.LocalPlayer.Name .. "  |  Anime Pixel Legends" },
            timestamp = os.date("!%Y-%m-%dT%H:%M:%SZ"),
        } },
    })
    pump()
end

box:AddButton({ Text = "Send Test", Func = function()
    if not valid(url.Value) then line:SetText("paste a Discord webhook URL first") return end
    W.send(nil, "Webhook connected", "Test message from the hub. Gear drops, auction activity and secret summons will appear here.", { { "Account", Players.LocalPlayer.Name } })
end })

-- Gear drops: Battle("drop", {item = {r, ...}, auto?, sold?}), the same payload the game's own drop banner reads.
table.insert(Hub.connections, RS:WaitForChild("Remotes"):WaitForChild("Battle").OnClientEvent:Connect(function(ev, payload)
    if ev ~= "drop" or type(payload) ~= "table" or type(payload.item) ~= "table" then return end
    local item = payload.item
    if (item.r or 0) < MYTHIC then return end
    local ok, err = pcall(function()
        local rar = Meta.GearRarities[item.r]
        local what = item.sold and "Auto sold" or item.auto and "Bag full" or "Kept"
        local rname = rar and rar.name or tostring(item.r)
        W.send("gear", tostring(Meta.GearName(item)), "A **" .. rname .. "** piece just dropped.", { { "Rarity", rname }, { "Result", what } }, rar and typeof(rar.color) == "Color3" and int(rar.color) or nil)
    end)
    if not ok then Core.log("ERROR webhook drop:", err) end
end))

line:SetText(req and "ready" or "executor has no request function")
return W
