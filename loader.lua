-- Pixel Hub loader (Anime Pixel Legends). Entry point; also what queue_on_teleport re-runs (the game rejoins itself when idle).
-- Dev mode: modules come from workspace "Pixel Hub/Dev/" (mirrored from the repo by tools/sync.ps1; the executor cannot read outside workspace).
local PLACE = 127888232241302
if game.PlaceId ~= PLACE then return end
local env = getgenv()
-- Autoexec and the queue_on_teleport copy both start this file after a teleport; the second start is dropped.
-- shortcut: a manual re-run within 20 s of boot is ignored too; Hub.reload clears the stamp.
if env.PixelHubBoot and os.time() - env.PixelHubBoot < 20 then return end
env.PixelHubBoot = os.time()
if not game:IsLoaded() then game.Loaded:Wait() end

local Players = game:GetService("Players")
while not Players.LocalPlayer do task.wait() end

local DEV_DIR = "Pixel Hub/Dev/"
local BASE_URL = "https://raw.githubusercontent.com/tfooio/pixel-hub/main/" -- the published copy gets the raw URL of the repo folder here (tools/publish.ps1)
-- Dev: modules are read from the workspace mirror. Hosted (friends, no dev files): modules are fetched from BASE_URL.
local DEV = not env.PixelHubForceHosted and isfile(DEV_DIR .. "loader.lua")
assert(DEV or BASE_URL, "Pixel Hub: no dev files and no BASE_URL")
if env.PixelHub and env.PixelHub.unload then pcall(env.PixelHub.unload) end
local function fetch(path) -- one file of the hosted copy
    local ok, body = pcall(game.HttpGet, game, BASE_URL .. path)
    assert(ok and type(body) == "string" and #body > 0, "Pixel Hub: could not download " .. path)
    return body
end
local function source(path) return DEV and readfile(DEV_DIR .. path) or fetch(path) end

local Hub = { name = "Pixel Hub", connections = {} }
env.PixelHub = Hub

Hub.dev = DEV
Hub.source = source -- text of one file of the copy in use (the advisor reads its model scripts through this)
function Hub.require(name, dir)
    dir = dir or "src/"
    local fn = assert(loadstring(source(dir .. name .. ".lua"), "=Pixel/" .. dir .. name .. ".lua"))
    return fn(Hub)
end

function Hub.unload()
    for _, c in Hub.connections do pcall(function() c:Disconnect() end) end
    if Hub.Core then Hub.Core.save_config() end
    if Hub.Launcher and Hub.Launcher.stop then pcall(Hub.Launcher.stop) end
    if Hub.UI and Hub.UI.Library and not Hub.UI.Library.Unloaded then pcall(function() Hub.UI.Library:Unload() end) end
    if env.PixelHub == Hub then env.PixelHub = nil end
end

-- Queue first so a teleport during module load still re-injects (one queued copy per server).
local qot = queue_on_teleport or (syn and syn.queue_on_teleport)
if qot and not env.PixelHubQueued then
    env.PixelHubQueued = true
    local boot = DEV and ("loadstring(readfile(%q))()"):format(DEV_DIR .. "loader.lua") or ("loadstring(game:HttpGet(%q))()"):format(BASE_URL .. "loader.lua")
    qot("if getgenv().PixelHubBooted then return end getgenv().PixelHubBooted = true " .. boot)
end

function Hub.reload()
    local src = source("loader.lua")
    Hub.unload()
    env.PixelHubBoot = nil
    task.defer(function() loadstring(src)() end)
end

Hub.Core = Hub.require("core")
local okv, v = pcall(source, "VERSION.txt")
Hub.version = okv and v:match("%S[^%c]*") or ""
Hub.Core.log("loaded place", game.PlaceId, Hub.version)

-- Each module starts on its own: one failing never takes the others down (no UI = safe mode, features check Hub.UI).
local function load(key, name, dir)
    local ok, res = xpcall(Hub.require, debug.traceback, name, dir)
    if ok then Hub[key] = res else Hub.Core.log("ERROR " .. name .. ":", res) end
    if setthreadidentity then pcall(setthreadidentity, 8) end -- game modules can leave this thread at a lower identity
end
load("Game", "game")
load("Net", "net")
load("Modes", "modes")
load("Activity", "activity")
load("Story", "story")
load("UI", "ui")
load("Settings", "settings")
load("Misc", "misc")
load("Webhook", "webhook")
load("Claimer", "claimer")
load("Auction", "auction")
load("Gear", "gear")
load("Pets", "pets")
load("Keeper", "keeper")
load("Summon", "summon")
load("StarUp", "starup")
load("Crests", "crests")
load("Tavern", "tavern")
load("WorldBoss", "worldboss")
load("Raid", "raid")
load("Rush", "rush")
load("Elem", "elem")
load("Advisor", "advisor")
load("RunLog", "runlog")
load("Launcher", "launcher")
