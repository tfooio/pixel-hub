-- Run log (Settings tab): one JSON line per finished run or wave in Data\runs-YYYY-MM-DD.jsonl, for tuning the team advisor.
-- A record: time, event, mode, result, fight seconds, the team (unit, element, level, gear, crest) with damage / taken / healing per unit from the game's own
-- battle stats (the "bstats" event behind the BattleStatsUI), pets, and the enemy keys seen with their element (Elements.Foes). Local only, never committed.
-- Size: about 1 KB a line; a day is capped at 4 MB and files older than 30 days are deleted at start.
local Hub = ...
local UI, Core, Game = Hub.UI, Hub.Core, Hub.Game
local tab = UI and UI.Tabs.Settings
if not tab then return end

local RS = game:GetService("ReplicatedStorage")
local Http = game:GetService("HttpService")
local me = game:GetService("Players").LocalPlayer.UserId
local Shared = RS:WaitForChild("Shared")
local Meta = Game.require(Shared:WaitForChild("Meta"))
local Elements = Game.require(Shared:WaitForChild("Elements"))

local box = tab:AddRightGroupbox("Run Log")
local on = box:AddToggle("RunLogOn", { Text = "Log Every Run", Default = true })
local line = box:AddLabel("")

local DAY_CAP, KEEP_DAYS = 4 * 1024 * 1024, 30
local written, count, day = 0, 0, nil

-- End events: the mode each one is scored as. defeat / wavereset carry no mode of their own, so Activity.mode() decides.
local ENDS = { raidend = "boss", rushend = "boss", erushend = "boss", storyend = "story", defeat = false, wavereset = "infinite" }

local function file() return ("%s/runs-%s.jsonl"):format(Core.paths.data, os.date("%Y-%m-%d")) end

-- delete old files (names carry their date)
task.spawn(function()
    local ok, list = pcall(listfiles, Core.paths.data)
    if not ok then return end
    local cutoff = os.time() - KEEP_DAYS * 86400
    for _, f in list do
        local y, m, d = tostring(f):match("runs%-(%d+)%-(%d+)%-(%d+)%.jsonl$")
        if y and os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 }) < cutoff then pcall(delfile, f) end
    end
end)

local snap, snapAt, prevRun -- last "bstats" payload; the last one of the run before a reset (the next run starts at once, so its zeroed stats can arrive before the end event is handled)
local foes = {} -- enemy key -> element, seen since the last record

local function scan(v, depth)
    if depth > 3 then return end
    if type(v) == "string" then
        if Elements.Foes[v] then foes[v] = Elements.Foes[v] end
    elseif type(v) == "table" then
        for _, x in v do scan(x, depth + 1) end
    end
end

local function unitRow(p, key, stat)
    local row = { k = key, el = Elements.Of(key), lv = p.lv and p.lv[key], evo = p.evo and p.evo[key] or nil }
    local gear = {}
    for slot = 1, 2 do
        local id = (p.equip[key] or {})[slot]
        local g = id and id ~= "" and p.gear[id]
        gear[slot] = g and ("%s r%d +%d"):format(tostring(Meta.GearName(g)), g.r or 0, g.l or 0) or ""
    end
    row.gear = gear
    row.crest = p.crests and p.crests[key]
    if stat then row.d, row.t, row.h = math.floor(tonumber(stat.d) or 0), math.floor(tonumber(stat.t) or 0), math.floor(tonumber(stat.h) or 0) end
    return row
end

local function record(ev, payload, cap)
    local p = Game.profile
    if not (p and on.Value) then return end
    local fresh = cap ~= nil
    local byKey, pets = {}, {}
    if fresh then
        for _, e in cap.list or {} do
            if e.own == nil or e.own == me then
                if e.pet then pets[#pets + 1] = { k = e.key, d = math.floor(tonumber(e.d) or 0), h = math.floor(tonumber(e.h) or 0) }
                else byKey[e.key] = e end
            end
        end
    end
    local team = {}
    local keys = type(payload) == "table" and type(payload.keys) == "table" and payload.keys or p.team or {} -- a raid result names the team it fought with
    for i, key in ipairs(keys) do team[i] = unitRow(p, key, byKey[key]) end
    if type(payload) == "table" and type(payload.boss) == "string" and Elements.Of(payload.boss) then foes[payload.boss] = Elements.Of(payload.boss) end
    local mode = ENDS[ev] or (Hub.Activity and Hub.Activity.mode and Hub.Activity.mode()) or nil
    local rec = {
        at = os.time(), ev = ev, mode = mode, result = type(payload) == "table" and payload.result or nil,
        wave = ev == "wavereset" and type(payload) == "table" and payload.at or nil,
        secs = type(payload) == "table" and tonumber(payload.time) or (fresh and cap.t) or nil, team = team, pets = pets, foes = foes,
        final = fresh and cap.final and Http:JSONEncode(cap.final):sub(1, 400) or nil,
        raw = type(payload) == "table" and Http:JSONEncode(payload):sub(1, 300) or nil,
    }
    foes = {}
    local text = Http:JSONEncode(rec) .. "\n"
    local d = os.date("%Y-%m-%d")
    if d ~= day then day, written = d, 0 end
    if written + #text > DAY_CAP then line:SetText("today's log is full (4 MB)") return end
    local f = file()
    if not pcall(appendfile, f, text) and not isfile(f) then pcall(writefile, f, text) end
    written += #text
    count += 1
    line:SetText(("%d logged this session"):format(count))
end

table.insert(Hub.connections, RS:WaitForChild("Remotes"):WaitForChild("Battle").OnClientEvent:Connect(function(ev, payload)
    if not on.Value then return end
    if ev == "bstats" then
        if type(payload) == "table" and type(payload.list) == "table" then
            if snap and (tonumber(payload.t) or 0) < (tonumber(snap.t) or 0) - 2 then prevRun = snap end -- fight clock went back: a new run began
            snap, snapAt = payload, os.clock()
        end
    elseif ev == "join" or ev == "state" then
        pcall(scan, payload, 0)
    elseif ENDS[ev] ~= nil then
        -- Take the stats of the run that just ended now: if the next run's first stats are already in (clock under 5 s), they are the previous snapshot instead.
        local cap = snap
        if snap and (tonumber(snap.t) or 0) < 5 and prevRun then cap = prevRun end
        if cap and snapAt and os.clock() - snapAt > 90 and cap == snap then cap = nil end
        task.delay(1.2, function() -- the final stats can land just after the result: take them if they continue the same run
            if snap and cap and snap ~= cap and (tonumber(snap.t) or 0) >= (tonumber(cap.t) or 0) then cap = snap end
            local ok, err = pcall(record, ev, payload, cap)
            if not ok then Core.log("ERROR runlog:", err) end
        end)
    end
end))

line:SetText("on")
return { record = record }
