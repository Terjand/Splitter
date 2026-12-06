-- Splitter tracker: finds new loot and follows what happens to each item.
--
-- Loot is found by comparing bag snapshots: anything that shows up in your bags
-- while a session is collecting, and while no merchant, mailbox, auction house,
-- bank, trade or profession window is open, counts as loot. This also works for
-- personal loot and when chat messages are hidden during encounters.
local ADDON_NAME, ns = ...
local S = ns.S

local T = {}
S.Tracker = T

local STICKY = 1.5 -- seconds a window still counts as open after it closes (late bag updates)
local LOG_MAX = 40

local open, closedAt = {}, {}
local snap, ready, lastMoney
local trade, outgoingMail
local inbox, processed = {}, {}

---------------------------------------------------------------------------
-- Which window is open
---------------------------------------------------------------------------

local function InContext(key)
    return open[key] or (closedAt[key] and GetTime() - closedAt[key] < STICKY)
end

-- Trade and mail come first: bag changes there are handled by other code.
local CONTEXT_ORDER = { "trade", "mail", "merchant", "auction", "bank", "craft" }
local function CurrentContext()
    for _, key in ipairs(CONTEXT_ORDER) do
        if InContext(key) then return key end
    end
end

local function SetOpen(key, isOpen)
    if open[key] and not isOpen then closedAt[key] = GetTime() end
    open[key] = isOpen and true or nil
end
T.SetOpen = SetOpen
T.CurrentContext = CurrentContext

---------------------------------------------------------------------------
-- Bag snapshots
---------------------------------------------------------------------------

local function Scan()
    local counts, values, links, info = {}, {}, {}, {}
    local function Add(itemID, link, count, quality, bound, noValue)
        counts[itemID] = (counts[itemID] or 0) + count
        local price = (link and S.SellPrice(link)) or S.SellPrice(itemID) or 0
        values[itemID] = (values[itemID] or 0) + price * count
        links[itemID] = links[itemID] or link
        if not info[itemID] then
            info[itemID] = { quality = quality or 1, bound = bound, noValue = noValue, price = price }
        end
    end

    local lastBag = NUM_TOTAL_EQUIPPED_BAG_SLOTS or ((NUM_BAG_SLOTS or 4) + 1)
    for bag = 0, lastBag do
        for slot = 1, (C_Container.GetContainerNumSlots(bag) or 0) do
            local it = C_Container.GetContainerItemInfo(bag, slot)
            if it and it.itemID then
                Add(it.itemID, it.hyperlink, it.stackCount or 1, it.quality, it.isBound, it.hasNoValue)
            end
        end
    end
    -- Equipped items count as held, so equipping loot is not "using it up".
    for slot = 1, 19 do
        local id = GetInventoryItemID("player", slot)
        if id then
            Add(id, GetInventoryItemLink("player", slot), 1, GetInventoryItemQuality("player", slot), true, false)
        end
    end
    return { counts = counts, values = values, links = links, info = info }
end

local function Trackable(info)
    if not info then return false end
    if (info.quality or 0) < (S.db.minQuality or 0) then return false end
    -- Soulbound items without a vendor price (quest items, hearthstones...) are not loot.
    if info.noValue and info.bound then return false end
    return true
end

---------------------------------------------------------------------------
-- Ledger
---------------------------------------------------------------------------

local function Log(rec, text)
    rec.log = rec.log or {}
    table.insert(rec.log, { time(), text })
    while #rec.log > LOG_MAX do table.remove(rec.log, 1) end
end
T.Log = Log

-- Our records (held by this character) in open sessions, oldest session first.
local function Records(match, field)
    local me, list = S:Me(), {}
    for _, s in ipairs(S:OpenSessions()) do
        for _, rec in ipairs(s.items) do
            if rec.holder == me and not rec.excluded and (rec[field] or 0) > 0 and match(rec) then
                list[#list + 1] = { s, rec }
            end
        end
    end
    return list
end

-- Moves up to qty units out of rec[field] in matching records; apply(session, rec, n)
-- says where they go. Returns how many units were taken.
local function TakeWhere(match, field, qty, apply)
    local taken, touched = 0, {}
    for _, pair in ipairs(Records(match, field)) do
        if qty <= 0 then break end
        local s, rec = pair[1], pair[2]
        local n = math.min(qty, rec[field])
        rec[field] = rec[field] - n
        apply(s, rec, n)
        qty = qty - n
        taken = taken + n
        touched[s] = true
    end
    for s in pairs(touched) do S:Changed(s) end
    return taken
end

local function Take(itemID, field, qty, apply)
    return TakeWhere(function(rec) return rec.itemID == itemID end, field, qty, apply)
end
T.Take = Take

local function HeldTotal(itemID)
    local n = 0
    for _, pair in ipairs(Records(function(rec) return rec.itemID == itemID end, "held")) do
        n = n + pair[2].held
    end
    return n
end

local function Add(rec, field, n)
    rec[field] = (rec[field] or 0) + n
end

-- Finds or makes the record for an item in a session, for a holder and member.
function T:Record(s, itemID, link, holder, member)
    for _, rec in ipairs(s.items) do
        if rec.itemID == itemID and rec.holder == holder and rec.member == member then
            if link and not rec.link then rec.link = link end
            return rec
        end
    end
    local rec = {
        itemID = itemID, link = link, name = S.ItemName(itemID, link),
        holder = holder, member = member,
        looted = 0, received = 0, held = 0, onAH = 0, stored = 0,
        vendorQty = 0, vendorGold = 0, ahQty = 0, ahGold = 0, tradeQty = 0, tradeGold = 0,
        keptQty = 0, keptGold = 0, gaveQty = 0, usedQty = 0, transferQty = 0,
        unitValue = (link and S.SellPrice(link)) or S.SellPrice(itemID) or 0,
    }
    s.items[#s.items + 1] = rec
    return rec
end

local function ItemText(rec, n)
    local label = rec.link or rec.name or ("item " .. rec.itemID)
    return n and n > 1 and (label .. " x" .. n) or label
end
T.ItemText = ItemText

---------------------------------------------------------------------------
-- Bag changes
---------------------------------------------------------------------------

local function OnIncrease(itemID, n, ctx, new)
    if ctx == nil then
        local s = S:Collecting()
        if s and Trackable(new.info[itemID]) then
            local link = new.links[itemID]
            local rec = T:Record(s, itemID, link, S:Me(), s.mine)
            rec.looted = rec.looted + n
            rec.held = rec.held + n
            local price = new.info[itemID].price
            if price and price > 0 then rec.unitValue = price end
            Log(rec, "Looted x" .. n)
            S:Changed(s)
        end
    elseif ctx == "merchant" then
        -- Buying back something we just sold.
        Take(itemID, "vendorQty", n, function(s, rec, k)
            local unit = rec.vendorGold / (rec.vendorQty + k)
            rec.vendorGold = rec.vendorGold - unit * k
            Add(rec, "held", k)
            Log(rec, "Bought back x" .. k)
        end)
    elseif ctx == "bank" then
        Take(itemID, "stored", n, function(s, rec, k)
            Add(rec, "held", k)
            Log(rec, "Taken out of the bank x" .. k)
        end)
    end
    -- auction (bought) and craft (made): not loot
end

local function OnDecrease(itemID, n, after, ctx, old, new)
    if ctx == "merchant" then
        local unit = ((old.values[itemID] or 0) - (new.values[itemID] or 0)) / n
        if unit <= 0 then unit = (old.info[itemID] and old.info[itemID].price) or 0 end
        local gold, sold, item = 0, 0, nil
        Take(itemID, "held", n, function(s, rec, k)
            Add(rec, "vendorQty", k)
            Add(rec, "vendorGold", unit * k)
            Log(rec, "Sold to a vendor x" .. k .. " for " .. S.Money(unit * k, true))
            gold, sold, item = gold + unit * k, sold + k, rec
        end)
        if item then S.Notify("sold " .. ItemText(item, sold) .. " to a vendor for " .. S.Money(gold) .. ".") end
    elseif ctx == "auction" then
        Take(itemID, "held", n, function(s, rec, k)
            Add(rec, "onAH", k)
            Log(rec, "Put on the auction house x" .. k)
        end)
    elseif ctx == "bank" then
        Take(itemID, "held", n, function(s, rec, k)
            Add(rec, "stored", k)
            Log(rec, "Put in the bank x" .. k)
        end)
    else
        -- Used, destroyed, disenchanted, crafted with... Items you had before the
        -- session are assumed to go first, so only count what goes below the loot amount.
        local excess = HeldTotal(itemID) - after
        if excess > 0 then
            Take(itemID, "held", math.min(excess, n), function(s, rec, k)
                Add(rec, "usedQty", k)
                Log(rec, "Used up, destroyed or disenchanted x" .. k)
            end)
        end
    end
end

function T:OnBags()
    if not ready then return end
    local new = Scan()
    local old = snap
    snap = new
    if not old then return end
    local ctx = CurrentContext()
    if ctx == "trade" or ctx == "mail" then return end

    local ids = {}
    for id in pairs(new.counts) do ids[id] = true end
    for id in pairs(old.counts) do ids[id] = true end
    for id in pairs(ids) do
        local before, after = old.counts[id] or 0, new.counts[id] or 0
        if after > before then
            OnIncrease(id, after - before, ctx, new)
        elseif after < before then
            OnDecrease(id, before - after, after, ctx, old, new)
        end
    end
end

local function Baseline()
    snap = Scan()
    ready = true
end

function T:OnSessionStarted()
    if ready then snap = Scan() end
    lastMoney = GetMoney()
end

---------------------------------------------------------------------------
-- Gold
---------------------------------------------------------------------------

function T:OnMoney()
    local now = GetMoney()
    local delta = now - (lastMoney or now)
    lastMoney = now
    if delta <= 0 or CurrentContext() then return end
    local s = S:Collecting()
    if not s then return end
    s.lootGold = (s.lootGold or 0) + delta
    S:Changed(s)
end

---------------------------------------------------------------------------
-- Trading
---------------------------------------------------------------------------

local function ItemIDFromLink(link)
    if not link then return nil end
    local id = (C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant)(link)
    return id
end

local function TradePartner()
    return S.UnitId("NPC")
end

function T:ReadTrade()
    if not trade then return end
    trade.partner = trade.partner or TradePartner()
    trade.give = {}
    for i = 1, (MAX_TRADABLE_ITEMS or 6) do
        local link = GetTradePlayerItemLink(i)
        local id = ItemIDFromLink(link)
        if id then
            local _, _, count = GetTradePlayerItemInfo(i)
            trade.give[#trade.give + 1] = { id = id, count = count or 1, link = link }
        end
    end
    trade.getMoney = GetTargetTradeMoney() or 0
end

function T:FinishTrade()
    local t = trade
    trade = nil
    if not t or not t.partner then return end
    local units, totalValue, count = {}, 0, 0
    for _, g in ipairs(t.give) do
        Take(g.id, "held", g.count, function(s, rec, n)
            local member = S:FindMember(s, t.partner)
            if member and member ~= s.mine then
                Add(rec, "transferQty", n)
                Log(rec, "Traded to " .. S.ShortName(member) .. " (session member) x" .. n)
                S.Comm:SendTransfer(s, member, rec.itemID, n)
            else
                local value = (rec.unitValue or 0) * n
                units[#units + 1] = { s = s, rec = rec, n = n, value = value }
                totalValue, count = totalValue + value, count + n
            end
        end)
    end
    -- Gold received for loot given to someone outside the session counts as a sale.
    local touched = {}
    for _, u in ipairs(units) do
        local part = totalValue > 0 and (u.value / totalValue) or (u.n / count)
        local gold = math.floor(t.getMoney * part + 0.5)
        if gold > 0 then
            Add(u.rec, "tradeQty", u.n)
            Add(u.rec, "tradeGold", gold)
            Log(u.rec, "Sold to " .. S.ShortName(t.partner) .. " x" .. u.n .. " for " .. S.Money(gold, true))
            S.Notify("sold " .. ItemText(u.rec, u.n) .. " to " .. S.ShortName(t.partner) .. " for " .. S.Money(gold) .. ".")
        else
            Add(u.rec, "gaveQty", u.n)
            Log(u.rec, "Given to " .. S.ShortName(t.partner) .. " x" .. u.n)
        end
        touched[u.s] = true
    end
    for s in pairs(touched) do S:Changed(s) end
end

---------------------------------------------------------------------------
-- Mail
---------------------------------------------------------------------------

function T:CacheInbox()
    wipe(inbox)
    for i = 1, (GetInboxNumItems() or 0) do
        local _, _, sender, subject, money, _, daysLeft, hasItem, _, _, _, canReply = GetInboxHeader(i)
        local e = { sender = sender, money = money or 0, canReply = canReply, items = {} }
        local invoiceType, itemName, _, bid, _, _, consignment, _, _, _, count = GetInboxInvoiceInfo(i)
        if invoiceType then
            e.invoice = { type = invoiceType, item = itemName, bid = bid or 0, consignment = consignment or 0, count = count }
        end
        if hasItem then
            for a = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do
                local _, itemID, _, n = GetInboxItem(i, a)
                if itemID then e.items[a] = { id = itemID, count = n or 1 } end
            end
        end
        e.key = table.concat({ tostring(sender), tostring(subject), tostring(money), tostring(daysLeft) }, "\31")
        inbox[i] = e
    end
end

local function OnMailMoney(i)
    local e = inbox[i]
    if not e or e.money <= 0 or processed[e.key .. ":money"] then return end
    processed[e.key .. ":money"] = true
    local inv = e.invoice
    if not inv or inv.type ~= "seller" or not inv.item then return end

    local count = (inv.count and inv.count > 0) and inv.count or 1
    local unit = (inv.bid - inv.consignment) / count -- the deposit is refunded, so it is not profit
    local gold, sold, item = 0, 0, nil
    TakeWhere(function(rec) return (rec.name or S.ItemName(rec.itemID, rec.link)) == inv.item end, "onAH", count,
        function(s, rec, n)
            Add(rec, "ahQty", n)
            Add(rec, "ahGold", unit * n)
            Log(rec, "Sold on the auction house x" .. n .. " for " .. S.Money(unit * n, true))
            gold, sold, item = gold + unit * n, sold + n, rec
        end)
    if item then S.Notify("sold " .. ItemText(item, sold) .. " on the auction house for " .. S.Money(gold) .. ".") end
end

local function OnMailItem(i, a)
    local e = inbox[i]
    local it = e and e.items[a]
    if not it or processed[e.key .. ":" .. a] then return end
    processed[e.key .. ":" .. a] = true
    -- Expired or cancelled auctions come back from the auction house (no reply, no invoice).
    if not e.canReply and not e.invoice then
        Take(it.id, "onAH", it.count, function(s, rec, n)
            Add(rec, "held", n)
            Log(rec, "Came back from the auction house x" .. n)
        end)
    end
end

local function OnAutoLoot(i)
    OnMailMoney(i)
    local e = inbox[i]
    if e then
        for a in pairs(e.items) do OnMailItem(i, a) end
    end
end

local function OnSendMail(recipient)
    local out = { to = S.FullName(recipient), items = {} }
    for a = 1, (ATTACHMENTS_MAX_SEND or 12) do
        local _, itemID, _, count = GetSendMailItem(a)
        if itemID then out.items[#out.items + 1] = { id = itemID, count = count or 1 } end
    end
    outgoingMail = (#out.items > 0 and out.to) and out or nil
end

function T:FinishMail()
    local out = outgoingMail
    outgoingMail = nil
    if not out then return end
    local me = S:Me()
    for _, it in ipairs(out.items) do
        Take(it.id, "held", it.count, function(s, rec, n)
            local altName = S.MatchName(out.to, S.db.chars)
            local member = S:FindMember(s, out.to)
            if altName and altName ~= me then
                -- One of your own characters: it keeps following the item for you.
                local alt = T:Record(s, rec.itemID, rec.link, altName, rec.member)
                Add(alt, "received", n)
                Add(alt, "held", n)
                Log(alt, "Received by mail from " .. S.ShortName(me) .. " x" .. n)
                Add(rec, "transferQty", n)
                Log(rec, "Mailed to your character " .. S.ShortName(altName) .. " x" .. n)
            elseif member and member ~= s.mine then
                Add(rec, "transferQty", n)
                Log(rec, "Mailed to " .. S.ShortName(member) .. " (session member) x" .. n)
                S.Comm:SendTransfer(s, member, rec.itemID, n)
            else
                Add(rec, "gaveQty", n)
                Log(rec, "Mailed to " .. S.ShortName(out.to) .. " x" .. n)
            end
        end)
    end
end

---------------------------------------------------------------------------
-- Items another member gave us (by trade or mail)
---------------------------------------------------------------------------

function T:Adopt(s, from, itemID, qty)
    local rec = T:Record(s, itemID, nil, S:Me(), s.mine)
    Add(rec, "received", qty)
    Add(rec, "held", qty)
    Log(rec, "Received from " .. S.ShortName(from) .. " x" .. qty)
    S.Notify("now following " .. ItemText(rec, qty) .. " from " .. S.ShortName(from) .. " for " .. s.name .. ".")
    S:Changed(s)
end

---------------------------------------------------------------------------
-- Manual changes from the window
---------------------------------------------------------------------------

-- Keep the remaining items yourself, at a value you agree on with the group.
function T:Keep(s, rec, value)
    local n = rec.held + rec.stored
    if n <= 0 then return end
    rec.held, rec.stored = 0, 0
    Add(rec, "keptQty", n)
    Add(rec, "keptGold", value)
    Log(rec, "Kept x" .. n .. " at " .. S.Money(value, true))
    S:Changed(s)
end

function T:SetExcluded(s, rec, excluded)
    rec.excluded = excluded and true or nil
    Log(rec, excluded and "Marked as not session loot" or "Counted as session loot again")
    S:Changed(s)
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local LEGACY = {
    MERCHANT_SHOW = { "merchant", true }, MERCHANT_CLOSED = { "merchant", false },
    AUCTION_HOUSE_SHOW = { "auction", true }, AUCTION_HOUSE_CLOSED = { "auction", false },
    BANKFRAME_OPENED = { "bank", true }, BANKFRAME_CLOSED = { "bank", false },
    GUILDBANKFRAME_OPENED = { "bank", true }, GUILDBANKFRAME_CLOSED = { "bank", false },
    MAIL_SHOW = { "mail", true }, MAIL_CLOSED = { "mail", false },
    TRADE_SHOW = { "trade", true }, TRADE_CLOSED = { "trade", false },
    TRADE_SKILL_SHOW = { "craft", true }, TRADE_SKILL_CLOSE = { "craft", false },
}

local INTERACTIONS = {
    Merchant = "merchant", Auctioneer = "auction", MailInfo = "mail", TradePartner = "trade",
    Banker = "bank", AccountBanker = "bank", CharacterBanker = "bank", GuildBanker = "bank",
}

local interactionContext = {}

local frame = CreateFrame("Frame")

local function Register(event)
    pcall(frame.RegisterEvent, frame, event) -- some events do not exist in every client
end

function T:Init()
    if Enum and Enum.PlayerInteractionType then
        for name, key in pairs(INTERACTIONS) do
            local id = Enum.PlayerInteractionType[name]
            if id then interactionContext[id] = key end
        end
    end
    for event in pairs(LEGACY) do Register(event) end
    for _, event in ipairs({
        "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE",
        "BAG_UPDATE_DELAYED", "PLAYER_EQUIPMENT_CHANGED", "PLAYER_MONEY", "PLAYER_ENTERING_WORLD",
        "TRADE_PLAYER_ITEM_CHANGED", "TRADE_MONEY_CHANGED", "TRADE_ACCEPT_UPDATE", "UI_INFO_MESSAGE",
        "MAIL_INBOX_UPDATE", "MAIL_SEND_SUCCESS", "MAIL_FAILED",
    }) do Register(event) end

    if TakeInboxMoney then hooksecurefunc("TakeInboxMoney", OnMailMoney) end
    if TakeInboxItem then hooksecurefunc("TakeInboxItem", OnMailItem) end
    if AutoLootMailItem then hooksecurefunc("AutoLootMailItem", OnAutoLoot) end
    if SendMail then hooksecurefunc("SendMail", OnSendMail) end

    lastMoney = GetMoney()
end

frame:SetScript("OnEvent", function(self, event, ...)
    local legacy = LEGACY[event]
    if legacy then
        SetOpen(legacy[1], legacy[2])
        if event == "TRADE_SHOW" then
            trade = { partner = TradePartner(), give = {}, getMoney = 0 }
        elseif event == "MAIL_SHOW" then
            T:CacheInbox()
        end
        return
    end

    if event == "BAG_UPDATE_DELAYED" or event == "PLAYER_EQUIPMENT_CHANGED" then
        if not ready then Baseline() else T:OnBags() end
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- Take a fresh baseline once the bags have loaded, without counting anything.
        ready = false
        C_Timer.After(3, function() if not ready then Baseline() end end)
        lastMoney = GetMoney()
    elseif event == "PLAYER_MONEY" then
        T:OnMoney()
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" or event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        local key = interactionContext[...]
        if key then
            local isOpen = event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW"
            SetOpen(key, isOpen)
            if key == "mail" and isOpen then T:CacheInbox() end
            if key == "trade" and isOpen and not trade then
                trade = { partner = TradePartner(), give = {}, getMoney = 0 }
            end
        end
    elseif event == "TRADE_PLAYER_ITEM_CHANGED" or event == "TRADE_MONEY_CHANGED" or event == "TRADE_ACCEPT_UPDATE" then
        T:ReadTrade()
    elseif event == "UI_INFO_MESSAGE" then
        local _, message = ...
        if message == ERR_TRADE_COMPLETE then T:FinishTrade() end
    elseif event == "MAIL_INBOX_UPDATE" then
        T:CacheInbox()
    elseif event == "MAIL_SEND_SUCCESS" then
        T:FinishMail()
    elseif event == "MAIL_FAILED" then
        outgoingMail = nil
    end
end)
