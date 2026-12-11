-- Settings tab: menu key, unload.
local Hub = ...
local UI = Hub.UI
if not UI then return end

local box = UI.Tabs.Settings:AddLeftGroupbox("Hub")
local KEYS = { "P", "M", "K", "L", "J", "Insert", "RightShift", "RightControl" }
local menuKey = box:AddDropdown("MenuKey", { Text = "Menu Key", Values = KEYS, Default = "P" })
local function apply(v)
    local key = Enum.KeyCode[v or "P"]
    if UI.Native then UI.Library.ToggleKey = key else UI.Library.ToggleKeybind = key end -- Obsidian side UNVERIFIED
end
if menuKey.OnChanged then menuKey:OnChanged(apply) end
apply(menuKey.Value)
box:AddLabel("Version " .. (Hub.version ~= "" and Hub.version or "dev"))
box:AddButton({ Text = "Unload", Func = function() Hub.unload() end })
