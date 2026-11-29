local _, addon = ...
local host = _G.BlackthornesTS
addon.reason = addon.check()
if addon.reason then return end
local policy = addon.policy
if policy.supply == "native" and policy.count == "native" then addon.ready = true; return end
local road, queue, crafting = host.RoadPlan, host.Queue, host.Crafting
local made = {}
local function player()
    return host.Config:GetCharacterKey()
end

local function knows(id, owner)
    local recipe = host.Recipes:Get(id)
    return recipe and not (host.Recipes.IsDropped and host.Recipes:IsDropped(recipe, owner))
end

local function pending(id)
    local owner = player()
    if not owner then return end
    for _, line in ipairs(host.db and host.db.queueBuys or {}) do
        if line.forRecipe == id and line.zhRoadOwner == owner then return line end
    end
end

local function collision(entry, owner)
    return entry and ((entry.owner and entry.owner ~= owner)
        or (entry.crafter and entry.crafter ~= owner))
end

if policy.supply == "fix" then
    -- The host sometimes returns the previous plan while asynchronously pricing
    -- the next one. A click on that old plan must not restore completed crafts.
    local originalPlan = road.Plan
    local baselines = setmetatable({}, { __mode = "k" })
    function road:Plan(options)
        local plan = originalPlan(self, options)
        for _, step in ipairs(plan.steps or {}) do
            if step.recipeID then baselines[step] = made[step.recipeID] or 0 end
        end
        return plan
    end

    local originalEnsure = queue.Ensure
    local function ensureMine(id, count, owner)
        local _, entry = queue:Find(id, true)
        if collision(entry, owner) then return false end
        if not originalEnsure(queue, id, count) then return false end
        _, entry = queue:Find(id, true)
        if not entry then return false end
        entry.zhRoadOwner = owner
        return true
    end

    -- QueueLearned calls Ensure only after checking the logged-in character's
    -- recipe cache. Its native success path also removes the pending buy rows.
    local converting = false
    local originalLearned = queue.QueueLearned
    function queue:QueueLearned()
        local previous = converting
        converting = true
        local ok, result = pcall(originalLearned, self)
        converting = previous
        if not ok then error(result, 0) end
        return result
    end
    function queue:Ensure(id, count)
        if converting and pending(id) then return knows(id, player()) and ensureMine(id, count, player()) end
        return originalEnsure(self, id, count)
    end

    local originalStep = road.QueueStep
    function road:QueueStep(step, plan)
        local owner = player()
        if not (step and not step.done and step.kind == "craft" and step.recipeID and owner and host.db) then
            return originalStep(self, step, plan)
        end
        local id = step.recipeID
        local planned = step.queueCrafts or step.crafts
        local completed = baselines[step] and ((made[id] or 0) - baselines[step]) or 0
        local count = planned - completed
        if count <= 0 then return true end
        if plan then queue:SetRoadBuys(plan.line, {}, plan.professionName) end
        local _, entry = queue:Find(id, true)
        local blocked = collision(entry, owner)
        if knows(id, owner) and not blocked then
            local earlier = pending(id)
            return ensureMine(id, math.max(count, earlier and earlier.forCrafts or 0), owner)
        end

        local needs = step.queueNeeds or step.needs or {}
        if #needs == 0 then
            host.Print("冲级队列缺少配方材料记录。请打开专业窗口后重新加入这一步。")
            return false
        end
        if blocked and not pending(id) then
            host.Print(("其他角色已有「%s」订单。本角色的次数先保存在备料中，订单结束后再转入。"):format(step.name or tostring(id)))
        end
        local tag = { recipeID = id, name = step.name, crafts = count }
        for _, need in ipairs(needs) do
            local units = math.ceil(need.count * count / planned)
            for _, line in ipairs(host.db.queueBuys or {}) do
                if line.forRecipe == id and line.itemID == need.itemID
                    and (not line.owner or line.owner == owner) then
                    units = math.max(units, line.count)
                    break
                end
            end
            if not queue:EnsureBuy(need.itemID, units, nil, tag) then return false end
            for _, line in ipairs(host.db.queueBuys or {}) do
                if line.forRecipe == id and line.itemID == need.itemID
                    and (not line.owner or line.owner == owner) then
                    line.owner, line.zhRoadOwner = owner, owner
                    break
                end
            end
        end
        return true
    end

    -- Retry a known recipe held behind another character's row after that row
    -- leaves, or after login. Never manufacture a second manual row of the same ID.
    local scheduled = false
    local function retry()
        if scheduled or not C_Timer or not C_Timer.After then return end
        if not (host.db and host.db.queueBuys and #host.db.queueBuys > 0) then return end
        scheduled = true
        C_Timer.After(0, function()
            scheduled = false
            for _, line in ipairs(host.db and host.db.queueBuys or {}) do
                if line.zhRoadOwner and line.zhRoadOwner == player() and knows(line.forRecipe, player()) then
                    local _, entry = queue:Find(line.forRecipe, true)
                    if not collision(entry, player()) then queue:QueueLearned(); return end
                end
            end
        end)
    end
    local notify = queue.Notify
    function queue:Notify()
        notify(self)
        retry()
    end
    host.RegisterEvent({}, "PLAYER_ENTERING_WORLD", retry)
else
    -- When upstream owns the plan, observe successful native additions only.
    -- Ownership is needed to protect leveling rows from unrelated bag gains.
    local function tag(id, owner)
        local _, entry = queue:Find(id, true)
        if entry and not collision(entry, owner) then entry.zhRoadOwner = owner end
    end
    local stepNative = road.QueueStep
    function road:QueueStep(step, ...)
        local done = stepNative(self, step, ...)
        local owner = player()
        if done and owner and step and step.kind == "craft" then
            local id = step.recipeID
            local waiting = false
            for _, line in ipairs(host.db and host.db.queueBuys or {}) do
                if line.forRecipe == id and line.forCrafts and line.owner == owner then
                    line.zhRoadOwner, waiting = owner, true
                end
            end
            if not waiting and knows(id, owner) then tag(id, owner) end
        end
        return done
    end
    local learnNative = queue.QueueLearned
    function queue:QueueLearned()
        local owner, waiting = player(), {}
        for _, line in ipairs(host.db and host.db.queueBuys or {}) do
            if owner and line.zhRoadOwner == owner then waiting[line.forRecipe] = true end
        end
        local result = learnNative(self)
        for _, item in ipairs(result or {}) do
            if waiting[item.recipeID] then tag(item.recipeID, owner) end
        end
        return result
    end
end

if policy.count == "native" then
    -- Keep stale displayed route quantities in sync with native completion.
    local change = queue.SetQuantity
    function queue:SetQuantity(id, qty)
        local _, entry = self:Find(id, true)
        local before = entry and entry.quantity
        local completed = entry and entry.zhRoadOwner == player() and crafting.walking and qty < before
        local ok = change(self, id, qty)
        if ok and completed then made[id] = (made[id] or 0) + before - math.max(0,qty) end
        return ok
    end
    addon.ready = true
    return
end

-- Match an exact successful player cast to a positive bag change. Either
-- event can arrive first. Evidence is bound to the live queue row so removing
-- and re-adding the same recipe cannot inherit an earlier cast or receipt.
local casts, deliveries, seenCast, castOrder = {}, {}, {}, {}
local window = 10
local function usable(value, kind)
    return type(value) == kind and not (issecretvalue and issecretvalue(value))
end

local function reconcile(entry, recipe)
    local output = recipe.outputItemID
    local receipts, evidence = deliveries[output], casts[entry]
    if not receipts or not evidence then return end
    local now = GetTime()
    while evidence[1] and now - evidence[1] > window do table.remove(evidence, 1) end
    local units = math.max(1, recipe.quantityMin or 1)
    local available = 0
    for _, receipt in ipairs(receipts) do
        if receipt.rows[entry] and now - receipt.at <= window then available = available + receipt.units end
    end
    local count = math.min(#evidence, math.floor(available / units), entry.quantity)
    if count < 1 then return end
    for i = 1, count do table.remove(evidence, 1) end
    local leftToMatch = units * count
    for _, receipt in ipairs(receipts) do
        if receipt.rows[entry] and now - receipt.at <= window then
            local take = math.min(leftToMatch, receipt.units)
            receipt.units, leftToMatch = receipt.units - take, leftToMatch - take
        end
        if leftToMatch == 0 then break end
    end
    made[entry.recipeID] = (made[entry.recipeID] or 0) + count
    local left = entry.quantity - count
    if host.QueueActions then host.QueueActions:NoteMade(entry, output, units * count) end
    -- Native notifications must not reset unrelated bag snapshots or zero the
    -- queue-done counter in the middle of this reconciliation.
    local walking = crafting.walking
    crafting.walking = true
    local ok, err = pcall(queue.SetQuantity, queue, entry.recipeID, left)
    crafting.walking = walking
    if not ok then error(err, 0) end
    crafting:NoteQueueMade(count)
    if host.Config:Get("craftChat") ~= false then
        host.Print(("冲级制作「%s」完成 %d 次，队列剩余 %d 次。"):format(recipe.name or tostring(entry.recipeID), count, left))
    end
end

local function onSuccess(_, _, unit, guid, id)
    if not usable(unit, "string") or unit ~= "player" or not usable(id, "number")
        or not usable(guid, "string") or guid == "" or seenCast[guid] then return end
    local _, entry = queue:Find(id, true)
    if not entry or not entry.zhRoadOwner or entry.zhRoadOwner ~= player() then return end
    local recipe = host.Recipes:Get(id)
    if not recipe or not recipe.outputItemID then return end -- native enchant path
    seenCast[guid] = true
    castOrder[#castOrder + 1] = guid
    if #castOrder > 128 then seenCast[table.remove(castOrder, 1)] = nil end
    local evidence = casts[entry] or {}
    casts[entry] = evidence
    evidence[#evidence + 1] = GetTime()
    if #evidence > 128 then table.remove(evidence, 1) end
    reconcile(entry, recipe)
end
host.RegisterPlayerEvent({}, "UNIT_SPELLCAST_SUCCEEDED", onSuccess)

local originalBag = crafting.OnBagUpdate
function crafting:OnBagUpdate()
    if not self.seen then return originalBag(self) end
    local now, owner = GetTime(), player()
    local groups, live, nativeCast = {}, {}, {}
    local waiting = {}
    for _, line in ipairs(host.db and host.db.queueBuys or {}) do
        if line.zhRoadOwner and owner == line.zhRoadOwner then waiting[line.forRecipe] = true end
    end
    for _, entry in ipairs(queue:GetAll()) do
        local id = entry.recipeID
        local recipe = host.Recipes:GetAny(id)
        local output = recipe and recipe.outputItemID
        if output and (entry.zhRoadOwner or (waiting[id] and not entry.isDependency and collision(entry, owner))) then
            local rows = groups[output] or {}
            groups[output] = rows
            if self.casts then self.casts[id] = nil end
            if owner and entry.zhRoadOwner == owner then
                live[entry], rows[entry] = recipe, true
            end
        elseif output and not entry.isDependency then
            local cast = self.casts and self.casts[id]
            if cast and now - cast.at <= window then nativeCast[output] = true end
        end
    end
    for entry in pairs(casts) do if not live[entry] then casts[entry] = nil end end
    for output, receipts in pairs(deliveries) do
        for i = #receipts, 1, -1 do
            if receipts[i].units == 0 or now - receipts[i].at > window then table.remove(receipts, i) end
        end
        if not groups[output] or #receipts == 0 then deliveries[output] = nil end
    end
    for output, rows in pairs(groups) do
        -- Let the native walk use a cast of a different recipe sharing this
        -- output. Its per-recipe cast cap protects our rows in that walk.
        if nativeCast[output] then
            deliveries[output] = nil
        else
            local held, previous = host.Inventory:GetBagCount(output), self.seen[output]
            if previous and held > previous and next(rows) then
                local receipts = deliveries[output] or {}
                receipts[#receipts + 1] = { units = held - previous, rows = rows, at = now }
                if #receipts > 128 then table.remove(receipts, 1) end
                deliveries[output] = receipts
            end
            self.seen[output] = held
        end
    end
    originalBag(self)
    for entry, recipe in pairs(live) do
        local _, current = queue:Find(entry.recipeID, true)
        if entry == current then reconcile(entry, recipe) end
    end
end

-- The normal queue editor remains available when the client cannot identify
-- a cast. Make the counting rule discoverable beside the actual craft row.
if host.CraftPanel and host.CraftPanel.QueuedStatus then
    local status = host.CraftPanel.QueuedStatus
    function host.CraftPanel:QueuedStatus(entry, ...)
        local label, colour, ready = status(self, entry, ...)
        if entry.zhRoadOwner and label then
            local recipe = host.Recipes:GetAny(entry.recipeID)
            for _, receipt in ipairs(recipe and deliveries[recipe.outputItemID] or {}) do
                if receipt.rows[entry] and receipt.units > 0 and GetTime() - receipt.at <= window then
                    return "已入包，待核对制作次数 · " .. label, colour, ready
                end
            end
            label = label .. " · 按制作次数核对"
        end
        return label, colour, ready
    end
end

addon.ready = true
