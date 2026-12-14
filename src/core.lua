-- Core: folders, file log, per-account JSON config.
local Hub = ...
local HttpService = game:GetService("HttpService")
local user = game:GetService("Players").LocalPlayer.Name

local Core = {}

local ROOT = "Pixel Hub"
Core.paths = {
    root = ROOT,
    config = ROOT .. "/Config/" .. user,
    data = ROOT .. "/Data",
    logs = ROOT .. "/Logs",
}
-- makefolder is not always recursive, so build one level at a time.
for _, p in { ROOT, ROOT .. "/Config", Core.paths.config, Core.paths.data, Core.paths.logs } do
    if not isfolder(p) then makefolder(p) end
end

-- Log: one file per account per day (several accounts can run at once).
local logFile = ("%s/%s_%s.log"):format(Core.paths.logs, user, os.date("%Y-%m-%d"))
function Core.log(...)
    local parts = table.pack(...)
    for i = 1, parts.n do parts[i] = tostring(parts[i]) end
    local line = ("[%s] %s\n"):format(os.date("%H:%M:%S"), table.concat(parts, " ", 1, parts.n))
    -- appendfile errors on a missing file; writefile only then (a blind writefile would replace the whole day's log)
    if not pcall(appendfile, logFile, line) and not isfile(logFile) then pcall(writefile, logFile, line) end
end

-- Config: hub state that is not a UI option (UI options are saved by the UI library next to it, ui.json).
-- A hub.json that does not parse (a crash mid-write) is kept as hub.corrupt-<time>.json and the last good copy is loaded instead.
local configFile = Core.paths.config .. "/hub.json"
local lastGood = Core.paths.config .. "/hub.last-good.json"
Core.config = {}
if isfile(configFile) then
    local raw = readfile(configFile)
    local ok, data = pcall(HttpService.JSONDecode, HttpService, raw)
    if ok and type(data) == "table" then
        Core.config = data
        pcall(writefile, lastGood, raw)
    else
        pcall(writefile, ("%s/hub.corrupt-%d.json"):format(Core.paths.config, os.time()), raw)
        local gok, good = pcall(function() return HttpService:JSONDecode(readfile(lastGood)) end)
        if gok and type(good) == "table" then Core.config = good end
        Core.log("config unreadable, kept as hub.corrupt-*.json;", gok and type(good) == "table" and "loaded hub.last-good.json" or "no good copy, starting empty")
    end
end
function Core.save_config()
    local ok, err = pcall(function() writefile(configFile, HttpService:JSONEncode(Core.config)) end)
    if not ok then Core.log("ERROR save_config:", err) end
end
if not isfile(configFile) then Core.save_config() end

return Core
