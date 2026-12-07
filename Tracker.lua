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
local OnMailItemArrived -- defined in the mail section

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
        local known = (link and S.SellPrice(link)) or S.SellPrice(itemID) -- nil while not cached
        local price = known or 0
        values[itemID] = (values[itemID] or 0) + price * count
        links[itemID] = links[itemID] or link
        if not info[itemID] then
            info[itemID] = { quality = quality or 1, bound = bound, noValue = noValue, price = price, priceKnown = known ~= nil }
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
    -- Items worth nothing (conjured food and water, quest items, hearthstones...) are not loot.
    if info.noValue then return false end
    if info.priceKnown and info.price == 0 then return false end
    return true
end

-- Removes items worth nothing from open sessions (recorded by older versions).
-- An item whose price is not loaded yet is kept until the next check.
function T:DropWorthless()
    if not S.db then return end
    for _, s in pairs(S.db.sessions) do
        if s.phase ~= "closed" then
            local keep, dropped = {}, false
            for _, rec in ipairs(s.items) do
                local price = S.SellPrice(rec.link or rec.itemID)
                if price == 0 and S.ItemGold(rec) == 0 and (rec.onAH or 0) + (rec.inMail or 0) == 0 and (rec.ahPending or 0) == 0 then
                    dropped = true
                else
                    keep[#keep + 1] = rec
                end
            end
            if dropped then
                s.items = keep
                S:Changed(s)
            end
        end
    end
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
        looted = 0, received = 0, held = 0, onAH = 0, inMail = 0, stored = 0,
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

-- When loot is disenchanted, milled, prospected or opened, what comes out of it
-- belongs to the same session, even after looting has ended.
local CONVERT_WINDOW = 4
local conversion -- { s = session, from = record, member = name, label = text, at = time }
local lastSpell  -- { name = spell name, at = time }

local function ActiveConversion()
    if conversion and GetTime() - conversion.at <= CONVERT_WINDOW and S:IsOpen(conversion.s) then
        return conversion
    end
end

local function OnIncrease(itemID, n, ctx, new)
    if ctx == nil or ctx == "craft" then
        local conv = ActiveConversion()
        local s = conv and conv.s or (ctx == nil and S:Collecting())
        if s and Trackable(new.info[itemID]) then
            local link = new.links[itemID]
            local rec = T:Record(s, itemID, link, S:Me(), conv and conv.member or s.mine)
            local price = new.info[itemID].price
            if price and price > 0 then rec.unitValue = price end
            if conv then
                Add(rec, "received", n)
                rec.held = rec.held + n
                Log(rec, string.format("From %s (%s) x%d", ItemText(conv.from), conv.label, n))
            else
                rec.looted = rec.looted + n
                rec.held = rec.held + n
                Log(rec, "Looted x" .. n)
            end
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
        local taken = Take(itemID, "held", n, function(s, rec, k)
            Add(rec, "onAH", k)
            T.Auctions:OnPosted(rec, k)
        end)
        -- Listing again something that came back without us noticing.
        if taken < n then
            Take(itemID, "inMail", n - taken, function(s, rec, k)
                T.Auctions:Returned(rec, k, "ended")
                Log(rec, "Came back from the auction house x" .. k)
                Add(rec, "onAH", k)
                T.Auctions:OnPosted(rec, k)
            end)
        end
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
            local label = (lastSpell and GetTime() - lastSpell.at <= CONVERT_WINDOW and lastSpell.name) or "used up"
            Take(itemID, "held", math.min(excess, n), function(s, rec, k)
                Add(rec, "usedQty", k)
                Log(rec, (label == "used up" and "Used up or destroyed" or label) .. " x" .. k)
                conversion = { s = s, from = rec, member = rec.member, label = label:lower(), at = GetTime() }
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
    if ctx == "trade" then return end

    local ids = {}
    for id in pairs(new.counts) do ids[id] = true end
    for id in pairs(old.counts) do ids[id] = true end
    if ctx == "mail" then
        for id in pairs(ids) do
            local d = (new.counts[id] or 0) - (old.counts[id] or 0)
            if d > 0 then OnMailItemArrived(id, d) end
        end
        return
    end
    -- Things that went away first, so disenchanting can pass its loot on.
    for id in pairs(ids) do
        local before, after = old.counts[id] or 0, new.counts[id] or 0
        if after < before then OnDecrease(id, before - after, after, ctx, old, new) end
    end
    for id in pairs(ids) do
        local before, after = old.counts[id] or 0, new.counts[id] or 0
        if after > before then OnIncrease(id, after - before, ctx, new) end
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
    if delta <= 0 then return end
    local ctx = CurrentContext()
    if ctx == "mail" then T:OnMailGold(delta) return end
    if ctx then return end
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

-- Auction mail is recognised by its invoice, or by its subject when the game has
-- not loaded the invoice yet. Each sale is counted once, however it is opened:
-- through TakeInboxMoney/AutoLootMailItem, or simply by the gold arriving.
local seenSales, usedSales, saleInfo = {}, {}, {}   -- sale id -> count / count / details
local returnable, returned = {}, {}                -- itemID -> units seen in AH return mail / taken
local hookedMoney = {}                              -- amount -> sales already credited by a hook

local function SubjectPattern(fmt)
    if type(fmt) ~= "string" then return nil end
    local p = fmt:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%%%s", "(.+)")
    return "^" .. p .. "$"
end

local function SoldItemFromSubject(subject)
    local pattern = SubjectPattern(AUCTION_SOLD_MAIL_SUBJECT or "Auction successful: %s")
    local item = subject and pattern and subject:match(pattern)
    if not item then return nil end
    local name, n = item:match("^(.-) %((%d+)%)$")
    if name then return name, tonumber(n) end
    return item, 1
end

function T:ResetMail()
    wipe(seenSales); wipe(usedSales); wipe(saleInfo)
    wipe(returnable); wipe(returned); wipe(hookedMoney)
end

function T:CacheInbox()
    wipe(inbox)
    local snapshotSales, snapshotReturns = {}, {}
    for i = 1, (GetInboxNumItems() or 0) do
        local _, _, sender, subject, money, _, _, hasItem, _, _, _, canReply = GetInboxHeader(i)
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

        -- A sale: an invoice from the seller side, or an "Auction successful" subject.
        if e.money > 0 then
            local item, n, gold
            if e.invoice and e.invoice.type == "seller" and e.invoice.item then
                item = e.invoice.item
                n = (e.invoice.count and e.invoice.count > 0) and e.invoice.count or nil
                gold = e.invoice.bid - e.invoice.consignment -- the deposit is refunded, so it is not profit
            end
            local subjItem, subjCount = SoldItemFromSubject(subject)
            if subjItem then
                item = item or subjItem
                n = n or subjCount
                gold = gold or e.money
            end
            if item then
                local id = table.concat({ tostring(sender), tostring(subject), tostring(e.money) }, "\31")
                e.saleId = id
                snapshotSales[id] = (snapshotSales[id] or 0) + 1
                saleInfo[id] = { item = item, count = n or 1, gold = gold, money = e.money }
            end
        end
        -- Expired or cancelled auctions come back with no reply button and no invoice.
        if not canReply and not e.invoice and not e.saleId then
            for _, it in pairs(e.items) do
                snapshotReturns[it.id] = (snapshotReturns[it.id] or 0) + it.count
            end
        end
        inbox[i] = e
    end
    for id, n in pairs(snapshotSales) do seenSales[id] = math.max(seenSales[id] or 0, n) end
    for id, n in pairs(snapshotReturns) do returnable[id] = math.max(returnable[id] or 0, n + (returned[id] or 0)) end
end

local function CreditSale(id)
    local info = saleInfo[id]
    if not info or (usedSales[id] or 0) >= (seenSales[id] or 0) then return false end
    usedSales[id] = (usedSales[id] or 0) + 1
    local unit = info.gold / info.count
    -- Sales noticed earlier only need their estimate replaced by the real amount.
    local remaining = T.Auctions:Settle(info.item, info.count, unit)
    local gold, sold, item = 0, 0, nil
    local function Match(rec) return S.IsItemNamed(rec, info.item) end
    -- Auctions that ended (sold while we were away) first, then ones still listed.
    for _, field in ipairs({ "inMail", "onAH" }) do
        remaining = remaining - TakeWhere(Match, field, remaining, function(s, rec, n)
            Add(rec, "ahQty", n)
            Add(rec, "ahGold", unit * n)
            T.Auctions:SoldByMail(rec, n, unit, field == "inMail" and "ended" or "active")
            Log(rec, "Sold on the auction house x" .. n .. " for " .. S.Money(unit * n, true))
            gold, sold, item = gold + unit * n, sold + n, rec
        end)
    end
    if item then S.Notify("sold " .. ItemText(item, sold) .. " on the auction house for " .. S.Money(gold) .. ".") end
    return true
end

local function OnMailMoney(i)
    local e = inbox[i]
    if not e or not e.saleId or processed[i .. e.saleId] then return end
    processed[i .. e.saleId] = true
    if CreditSale(e.saleId) then
        hookedMoney[e.money] = (hookedMoney[e.money] or 0) + 1
    end
end

-- Gold arrived while the mailbox is open: match it to a sale mail by amount.
function T:OnMailGold(amount)
    if (hookedMoney[amount] or 0) > 0 then
        hookedMoney[amount] = hookedMoney[amount] - 1 -- already counted by a hook
        return
    end
    for id, info in pairs(saleInfo) do
        if info.money == amount and (usedSales[id] or 0) < (seenSales[id] or 0) then
            CreditSale(id)
            return
        end
    end
end

-- Items appeared in the bags while the mailbox is open.
function OnMailItemArrived(itemID, n)
    -- Auctions we know have ended (cancelled or expired) come back first.
    local back = Take(itemID, "inMail", n, function(s, rec, m)
        Add(rec, "held", m)
        T.Auctions:Returned(rec, m, "ended")
        Log(rec, "Came back from the auction house x" .. m)
    end)
    returned[itemID] = (returned[itemID] or 0) + back
    n = n - back
    local k = math.min(n, (returnable[itemID] or 0) - (returned[itemID] or 0))
    if k <= 0 then return end
    returned[itemID] = (returned[itemID] or 0) + k
    local taken = Take(itemID, "onAH", k, function(s, rec, m)
        Add(rec, "held", m)
        T.Auctions:Returned(rec, m)
        Log(rec, "Came back from the auction house x" .. m)
    end)
    -- More came back than was listed: part of a stack had been counted as sold.
    local rest = k - taken
    if rest > 0 then
        for _, pair in ipairs(Records(function(rec) return rec.itemID == itemID end, "ahPending")) do
            if rest <= 0 then break end
            local n = T.Auctions:Unsell(pair[2], rest, "returned")
            if n > 0 then rest = rest - n; S:Changed(pair[1]) end
        end
    end
end

local function OnAutoLoot(i)
    OnMailMoney(i)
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

-- For auction sales Splitter missed: count everything on the AH as sold for this much.
function T:MarkAHSold(s, rec, value)
    local n = (rec.onAH or 0) + (rec.inMail or 0)
    if n <= 0 then return end
    T.Auctions:ManualSold(rec, n, value)
    rec.onAH, rec.inMail = 0, 0
    Add(rec, "ahQty", n)
    Add(rec, "ahGold", value)
    Log(rec, "Marked as sold on the auction house x" .. n .. " for " .. S.Money(value, true))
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

    pcall(frame.RegisterUnitEvent, frame, "UNIT_SPELLCAST_SUCCEEDED", "player")

    if TakeInboxMoney then hooksecurefunc("TakeInboxMoney", OnMailMoney) end
    if AutoLootMailItem then hooksecurefunc("AutoLootMailItem", OnAutoLoot) end
    if SendMail then hooksecurefunc("SendMail", OnSendMail) end

    T.Auctions:Init()
    lastMoney = GetMoney()
    C_Timer.After(10, function() T:DropWorthless() end)
end

frame:SetScript("OnEvent", function(self, event, ...)
    local legacy = LEGACY[event]
    if legacy then
        SetOpen(legacy[1], legacy[2])
        if event == "TRADE_SHOW" then
            trade = { partner = TradePartner(), give = {}, getMoney = 0 }
        elseif event == "MAIL_SHOW" then
            T:ResetMail()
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
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit, _, spellID = ...
        if unit == "player" and spellID and not (issecretvalue and issecretvalue(spellID)) then
            local name = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(spellID)
            if not name and GetSpellInfo then name = GetSpellInfo(spellID) end
            if name and not (issecretvalue and issecretvalue(name)) then
                lastSpell = { name = name, at = GetTime() }
            end
        end
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" or event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        local key = interactionContext[...]
        if key then
            local isOpen = event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW"
            SetOpen(key, isOpen)
            if key == "mail" and isOpen then
                T:ResetMail()
                T:CacheInbox()
            end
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
