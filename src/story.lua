-- Story: the "Highest" story mode. Starts the highest unlocked stage of the highest unlocked difficulty, and starts it again after every
-- result (win or loss). The game's own Story Auto is held OFF by the Keeper meanwhile, so only this module starts stages.
local Hub = ...
local Core, Game, Net = Hub.Core, Hub.Game, Hub.Net
local RS = game:GetService("ReplicatedStorage")

local Story = {}
local SD = Game.require(RS:WaitForChild("Shared"):WaitForChild("Story"))
if not SD then Core.log("ERROR story: Shared.Story not found") function Story.set() end return Story end

-- What the player picked: a difficulty name (or "Highest") and a world number (or "Highest"). The lists come from the game's own tables,
-- so a new difficulty or world shows up without a code change.
local choice = { diff = "Highest", world = "Highest" }
local worlds = SD.World(SD.Count)
Story.options = { diffs = { "Highest" }, worlds = { "Highest" } }
for _, d in SD.Diffs do table.insert(Story.options.diffs, d.name) end
for w = 1, worlds do table.insert(Story.options.worlds, tostring(w)) end

local function worldRange(w)
    if w == 1 then return 1, SD.Count1 end
    if w == 2 then return SD.Count1 + 1, SD.Count end
    return 1, SD.Count
end

-- highest unlocked stage in lo..hi over the difficulties in ids (tried in order)
local function find(p, ids, lo, hi)
    for _, id in ids do
        if SD.DiffUnlocked(p, id) then
            local prog = SD.Prog(p, id)
            for i = hi, lo, -1 do if SD.Unlocked(prog, i) then return i, id end end
        end
    end
end

-- stage, diff, exact. exact = false: the pick is not unlocked yet, so this is the highest stage of the highest difficulty instead.
function Story.target(p)
    local all = {}
    for id = #SD.Diffs, 1, -1 do table.insert(all, SD.Diffs[id].id) end
    local ids = all
    for _, d in SD.Diffs do if d.name == choice.diff then ids = { d.id } end end
    local lo, hi = worldRange(tonumber(choice.world))
    local stage, diff = find(p, ids, lo, hi)
    if stage then return stage, diff, true end
    stage, diff = find(p, all, 1, SD.Count)
    return stage, diff, false
end

local on, pending, lastStart, warned = false, false, 0, false
local A = Hub.Activity
local function inRun() return A ~= nil and A.inRun() end
if A then A.register("Story", 1, function() return on end) end

local function start(reason)
    if pending or not on then return end
    if A and A.blocked("Story") then return end -- a higher mode (Raid, Boss Rush, Elemental Rush) is on and starts its own run
    pending = true
    task.spawn(function()
        for _ = 1, 3 do
            local p = Game.ready(30)
            if not (on and p) then break end
            local stage, diff, exact = Story.target(p)
            if not stage then break end
            if not exact and not warned then
                warned = true
                Core.log("story: " .. choice.diff .. " / world " .. choice.world .. " is not unlocked yet, using difficulty", diff, "stage", stage)
                if Hub.UI and Hub.UI.Library then pcall(function() Hub.UI.Library:Notify("That difficulty / world is not unlocked yet") end) end
            end
            local res, msg = Net.call("Story", "start", stage, diff)
            if res then
                lastStart = os.clock()
                Core.log("story: started stage", stage, "difficulty", diff, "-", reason)
                break
            end
            Core.log("story: start refused -", msg)
            task.wait(10)
        end
        lastStart = os.clock()
        pending = false
    end)
end

table.insert(Hub.connections, RS:WaitForChild("Remotes"):WaitForChild("Battle").OnClientEvent:Connect(function(ev)
    if on and ev == "storyend" then task.delay(3, start, "after the result") end
end))

-- Not in any run (a lost stage drops back to Infinite, a raid or rush ended, a rejoin): start the highest stage again.
task.spawn(function()
    while getgenv().PixelHub == Hub do
        task.wait(3)
        if on and not pending and os.clock() - lastStart > 12 and not inRun() then start("not in a run") end
    end
end)

function Story.choose(diff, world)
    if diff == choice.diff and world == choice.world then return end
    choice.diff, choice.world, warned = diff, world, false
    if on then start("settings changed") end
end

function Story.set(v)
    on = v == true
    if on then start("enabled") end
end

return Story
