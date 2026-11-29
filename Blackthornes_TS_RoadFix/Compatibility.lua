local _, addon = ...
local host = _G.BlackthornesTS
local version = host and host.VERSION
-- After testing an upstream release, choose "native" or "fix" for each
-- behavior separately. An absent release never inherits the previous policy.
local policies = {
    ["1.51.0"] = { supply = "fix", count = "fix" },
    ["1.53.0"] = { supply = "fix", count = "fix" },
}
addon.policy = policies[version]
local function methods(object, names)
    for name in names:gmatch("%S+") do
        if not object or type(object[name]) ~= "function" then return false end
    end
    return true
end

local function legacy()
    if version ~= "1.51.0" or GetLocale() ~= "zhCN" then return false end
    local loaded = C_AddOns and C_AddOns.IsAddOnLoaded or IsAddOnLoaded
    local meta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
    if not loaded or not meta then return true end -- cannot exclude the previous overlay
    return loaded("Blackthornes_TS_zhCN") and meta("Blackthornes_TS_zhCN","Version") == "0.2.1"
end

function addon.check()
    local p = addon.policy
    if not p then return "此原版版本尚未验证" end
    if legacy() then return "请把旧版合并简中包更新到 0.3.0 或更高版本" end
    if p.supply == "native" and p.count == "native" then return end
    if not (methods(host,"Print") and methods(host.Config,"GetCharacterKey")
        and methods(host.RoadPlan,"QueueStep QueueAll")
        and methods(host.Queue,"GetAll Find QueueLearned")
        and methods(host.Recipes,"Get GetAny")) then return "原版队列接口有变化" end
    if p.supply == "fix" and not (methods(host.RoadPlan,"Plan") and
        methods(host.Queue,"Ensure EnsureBuy Notify SetRoadBuys") and methods(host,"RegisterEvent"))
        then return "原版备料接口有变化" end
    if p.supply == "fix" and p.count == "native" and not (host.Crafting and methods(host.Queue,"SetQuantity"))
        then return "原版队列进度接口有变化" end
    if p.count == "fix" and not (methods(host.Crafting,"OnBagUpdate NoteQueueMade") and
        methods(host.Queue,"SetQuantity") and methods(host.Config,"Get") and
        methods(host.Inventory,"GetBagCount") and methods(host,"RegisterPlayerEvent"))
        then return "原版制作计数接口有变化" end
end
local function status()
    local prefix = "冲级修复包 1.0.0（原版 " .. tostring(version or "未知") .. "）："
    if not addon.ready then
        print(prefix .. (addon.reason or "未完成加载") .. "。本包未接管备料或扣数。请把这行发给 Codex 更新。")
        return
    end
    local p = addon.policy
    print(prefix .. "备料与入队由" .. (p.supply == "fix" and "修复包" or "原版") ..
        "处理，制作扣数由" .. (p.count == "fix" and "修复包" or "原版") .. "处理。")
end
SLASH_BLACKTHORNESROADFIX1 = "/btsfix"
SlashCmdList.BLACKTHORNESROADFIX = status
local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function(self)
    self:UnregisterEvent("PLAYER_LOGIN")
    if not addon.ready then status() end
end)

