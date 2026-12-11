-- Net: every remote call goes through here. Spacing per remote, a log line per call, a breaker after repeated failures,
-- and a block list (staff-only remotes and the server-to-client reward events are never fired).
local Hub = ...
local Core = Hub.Core
local RS = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")

local Net = {}
Net.quiet = {} -- remotes called in a tight loop (Roll): successes are not logged, failures still are
local BLOCK = {
    Admin = true, AdminCommand = true, AdminPanel = true, GetAdminRights = true,
    GiveGems = true, AddCurrency = true, GiveReward = true, GiveUnit = true, UnlockAll = true,
}
local GAP = 0.25 -- seconds between calls on one remote; a feature sets Net.gap[remote] to change it (Crest: 0, the server answers in 50 ms)
Net.gap = {}
Net.soft = {} -- remote -> list of reply texts that are expected waits (a full auction house): not logged, not counted toward the breaker
local nextAt, fails, openUntil = {}, {}, {}

local function remote(name)
    assert(not BLOCK[name], "Net: remote " .. name .. " is blocked")
    return RS:WaitForChild("Remotes"):WaitForChild(name)
end

local function short(args)
    local ok, s = pcall(HttpService.JSONEncode, HttpService, { table.unpack(args, 1, args.n) })
    s = ok and s or "?"
    return #s > 90 and s:sub(1, 90) .. "..." or s
end

local function pace(name)
    local now = os.clock()
    local at = math.max(now, nextAt[name] or 0)
    nextAt[name] = at + (Net.gap[name] or GAP)
    if at > now then task.wait(at - now) end
end

-- RemoteFunction. Returns the result table when the server says ok, else nil and a message.
function Net.call(name, ...)
    local r = remote(name)
    if (openUntil[name] or 0) > os.clock() then return nil, "breaker open" end
    local args = table.pack(...)
    pace(name)
    local ok, res = pcall(function() return r:InvokeServer(table.unpack(args, 1, args.n)) end)
    if ok and type(res) == "table" and res.ok then
        fails[name] = 0
        if not Net.quiet[name] then Core.log("net", name, short(args), "ok") end
        return res
    end
    local msg = not ok and tostring(res) or type(res) == "table" and tostring(res.msg) or "no result"
    for _, frag in Net.soft[name] or {} do
        if msg:find(frag, 1, true) then return nil, msg end
    end
    fails[name] = (fails[name] or 0) + 1
    Core.log("net", name, short(args), "FAIL", msg)
    if fails[name] >= 5 then
        fails[name], openUntil[name] = 0, os.clock() + 30
        Core.log("ERROR net: 5 failures in a row on", name, "- paused 30 s")
    end
    return nil, msg
end

-- RemoteEvent (no answer).
function Net.fire(name, ...)
    local r = remote(name)
    local args = table.pack(...)
    pace(name)
    local ok, err = pcall(function() r:FireServer(table.unpack(args, 1, args.n)) end)
    Core.log("net", name, short(args), ok and "sent" or ("FAIL " .. tostring(err)))
    return ok
end

return Net
