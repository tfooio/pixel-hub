-- Auto Mode Keeper: keeps the game's own auto switches on (the game then fights Story, Raid, Boss Rush and Secret Boss by itself).
-- A toggle OFF means "do not touch it", not "turn it off". It asks Modes (priority 10, the lowest) so a later feature can override it.
local Hub = ...
local UI, Modes = Hub.UI, Hub.Modes
if not (UI and Modes) then return end

local OWNER, PRIO = "Keeper", 10

local function keep(box, id, text, switch, default)
    local t = box:AddToggle(id, { Text = text, Default = default })
    local function apply(v)
        if v then Modes.want(switch, true, OWNER, PRIO) else Modes.release(switch, OWNER) end
    end
    t:OnChanged(apply)
    apply(t.Value)
end

local left = UI.Tabs.Auto:AddLeftGroupbox("Battle")
keep(left, "KeepAuto", "Keep Auto Battle", "auto", true)
local story = left:AddDropdown("KeepStory", { Text = "Story Auto", Values = { "Off", "Next", "Retry", "Highest" }, Default = "Next" })
local STORY = { Next = true, Retry = "repeat", Highest = false } -- Highest: the game's own auto stays off, Hub.Story starts the stage
local function applyStory(v)
    if STORY[v] ~= nil then Modes.want("storyAuto", STORY[v], OWNER, PRIO) else Modes.release("storyAuto", OWNER) end
    if Hub.Story then Hub.Story.set(v == "Highest") end
end
story:OnChanged(applyStory)
-- Highest picks the stage by these two; created before the first applyStory so the first start already uses them.
local ST = Hub.Story
if ST and ST.options then
    local diff = left:AddDropdown("KeepStoryDiff", { Text = "Stage Difficulty", Values = ST.options.diffs, Default = "Highest" })
    local world = left:AddDropdown("KeepStoryWorld", { Text = "Stage World", Values = ST.options.worlds, Default = "Highest" })
    local function choose() ST.choose(diff.Value, world.Value) end
    diff:OnChanged(choose)
    world:OnChanged(choose)
    choose()
end
applyStory(story.Value)
local speed = left:AddDropdown("KeepSpeed", { Text = "Battle Speed", Values = { "Off", "1", "2", "3" }, Default = "2" })
local function applySpeed(v)
    if v == "Off" then Modes.release("speed", OWNER) else Modes.want("speed", tonumber(v), OWNER, PRIO) end
end
speed:OnChanged(applySpeed)
applySpeed(speed.Value)
Hub.Core.log("keeper: ready, speed option", speed.Value)

local right = UI.Tabs.Auto:AddRightGroupbox("Modes")
keep(right, "KeepRaidAuto", "Keep Raid Auto", "raidAuto", false)
keep(right, "KeepRushAuto", "Keep Boss Rush Auto", "rushAuto", false)
keep(right, "KeepSecretAuto", "Keep Secret Boss Fight", "sbAuto", false)
