-- Splitter auctions: what loot is listed for on the auction house, and when it sells.
--
-- Each record keeps a list of listings: { qty, unit (buyout per item), posted,
-- status = "active" | "sold" | "done" | "returned", est, gold }.
--   active:   on the auction house
--   sold:     a buyer was found; counted at the listed price minus the AH cut
--             (est) until the gold arrives by mail
--   done:     the sale mail arrived; gold is the real amount
--   ended:    gone from the auction house (cancelled, expired, or sold while
--             we were away); the mail will say which
--   returned: expired or cancelled, back in the bags
--
-- Sales are counted as soon as a buyer is found (the "A buyer has been found"
-- message), and also noticed in the list of your auctions when the auction house
-- is open and in the sale mail. The message does not say how many sold, so a
-- stack counts as sold in full; if part of it did not sell, the auction list or
-- the returned items put it back.
local ADDON_NAME, ns = ...
local S = ns.S
local T = S.Tracker

local A = {}
T.Auctions = A

local AH_CUT = 0.05
local POST_WINDOW = 15 -- seconds between the post call and the items leaving the bags
local RECENT = 30 -- seconds a new listing may be missing from the auction list
local pendingPosts = {}
local listReady, awaiting -- the auction list has loaded since the auction house opened
local owned = {} -- auctionID -> { id = itemID, qty = quantity }, from the auction list

---------------------------------------------------------------------------
-- Listings on a record
---------------------------------------------------------------------------

local function Copy(t)
    local c = {}
    for k, v in pairs(t) do c[k] = v end
    return c
end

-- Units on the auction house (or ended) without a listing (from an older version).
local function Sync(rec)
    rec.listings = rec.listings or {}
    for status, field in pairs({ active = "onAH", ended = "inMail" }) do
        local n = 0
        for _, l in ipairs(rec.listings) do
            if l.status == status then n = n + l.qty end
        end
        if n < (rec[field] or 0) then
            table.insert(rec.listings, 1, { qty = rec[field] - n, status = status })
        end
    end
    return rec.listings
end
A.Sync = Sync

-- Moves up to qty units from listings in status `from` to status `to`, oldest
-- first, splitting a listing when only part of it moves. apply(listing, n) runs
-- on each moved part. Returns the number moved.
local function Move(rec, from, qty, to, apply, eligible)
    local list = rec.listings or {}
    local moved, count = 0, #list
    for i = 1, count do
        if qty <= 0 then break end
        local l = list[i]
        if l.status == from and (not eligible or eligible(l)) then
            local k = math.min(qty, l.qty)
            if k < l.qty then
                local rest = Copy(l)
                rest.qty = l.qty - k
                if l.est then
                    rest.est = l.est * rest.qty / l.qty
                    l.est = l.est - rest.est
                end
                list[#list + 1] = rest
                l.qty = k
            end
            l.status = to
            if apply then apply(l, k) end
            qty, moved = qty - k, moved + k
        end
    end
    return moved
end

local function Add(rec, field, n)
    rec[field] = (rec[field] or 0) + n
end

-- Records held by this character in open sessions, oldest session first.
local function MyRecords(match)
    local me, list = S:Me(), {}
    for _, s in ipairs(S:OpenSessions()) do
        for _, rec in ipairs(s.items) do
            if rec.holder == me and not rec.excluded and match(rec) then list[#list + 1] = { s, rec } end
        end
    end
    return list
end

local function ByName(name)
    return function(rec) return S.IsItemNamed(rec, name) end
end

local function ByID(itemID)
    return function(rec) return rec.itemID == itemID end
end

-- What the listings still on the auction house (or ended, result not known yet)
-- would bring after the AH cut (vendor value when the price is unknown).
function A.ActiveValue(rec)
    local value, listed = 0, 0
    for _, l in ipairs(rec.listings or {}) do
        if l.status == "active" or l.status == "ended" then
            value = value + (l.unit and l.unit * (1 - AH_CUT) or (rec.unitValue or 0)) * l.qty
            listed = listed + l.qty
        end
    end
    value = value + math.max(0, (rec.onAH or 0) + (rec.inMail or 0) - listed) * (rec.unitValue or 0)
    return value
end

-- Total buyout of the active listings, and whether every price is known.
function A.ListedPrice(rec)
    local total, known = 0, true
    for _, l in ipairs(rec.listings or {}) do
        if l.status == "active" then
            if l.unit then total = total + l.unit * l.qty else known = false end
        end
    end
    return total, known
end

---------------------------------------------------------------------------
-- Posting
---------------------------------------------------------------------------

local function ItemIDFromLocation(location)
    if not location then return nil end
    local ok, id = pcall(C_Item.GetItemID, location)
    return ok and id or nil
end

local function OnPostItem(location, duration, quantity, bid, buyout)
    local id = ItemIDFromLocation(location) -- nil if the item already left the slot
    pendingPosts[#pendingPosts + 1] = { id = id, qty = quantity or 1, unit = buyout or bid, duration = duration, at = GetTime() }
end

local function OnPostCommodity(location, duration, quantity, unitPrice)
    local id = ItemIDFromLocation(location)
    pendingPosts[#pendingPosts + 1] = { id = id, qty = quantity or 1, unit = unitPrice, duration = duration, at = GetTime() }
end

-- Called by the tracker when loot leaves the bags at the auction house.
function A:OnPosted(rec, n)
    Sync(rec)
    local listing = { qty = n, status = "active", posted = time() }
    for i = #pendingPosts, 1, -1 do
        local p = pendingPosts[i]
        if GetTime() - p.at > POST_WINDOW then
            table.remove(pendingPosts, i)
        elseif not listing.unit and (p.id == rec.itemID or (not p.id and p.qty == n)) then
            listing.unit, listing.duration = p.unit, p.duration
            p.qty = p.qty - n
            if p.qty <= 0 then table.remove(pendingPosts, i) end
        end
    end
    -- Sync added the n units we are listing now as an unknown listing: replace it.
    local list = rec.listings
    for i = 1, #list do
        if list[i].status == "active" and not list[i].posted and list[i].qty >= n then
            list[i].qty = list[i].qty - n
            if list[i].qty == 0 then table.remove(list, i) end
            break
        end
    end
    list[#list + 1] = listing
    if not listing.unit then A:QueryOwned(2) end -- read the price from the auction list
    if listing.unit then
        T.Log(rec, string.format("Listed on the auction house x%d for %s", n, S.Money(listing.unit * n, true)))
    else
        T.Log(rec, "Put on the auction house x" .. n)
    end
end

---------------------------------------------------------------------------
-- Sales
---------------------------------------------------------------------------

-- A buyer was found: count it at the listed price minus the cut until the mail comes.
function A:MarkSold(match, qty, eligible)
    local touched = {}
    for _, pair in ipairs(MyRecords(match)) do
        if qty <= 0 then break end
        local s, rec = pair[1], pair[2]
        if (rec.onAH or 0) > 0 then
            Sync(rec)
            local est = 0
            local n = Move(rec, "active", math.min(qty, rec.onAH), "sold", function(l, k)
                local unit = l.unit or rec.unitValue or 0
                l.est = math.floor(unit * k * (1 - AH_CUT) + 0.5)
                l.soldAt = time()
                est = est + l.est
            end, eligible)
            if n > 0 then
                rec.onAH = rec.onAH - n
                Add(rec, "ahQty", n)
                Add(rec, "ahGold", est)
                Add(rec, "ahPending", n)
                T.Log(rec, string.format("Sold on the auction house x%d, about %s after the AH cut (gold on its way)", n, S.Money(est, true)))
                S.Notify("sold " .. T.ItemText(rec, n) .. " on the auction house for about " .. S.Money(est) .. ". The gold comes by mail.")
                qty = qty - n
                touched[s] = true
            end
        end
    end
    for s in pairs(touched) do S:Changed(s) end
end

-- The sale mail arrived: replace the estimate with the real amount. Returns how
-- many of the units were not marked as sold before.
function A:Settle(name, count, unit)
    local touched = {}
    for _, pair in ipairs(MyRecords(ByName(name))) do
        if count <= 0 then break end
        local s, rec = pair[1], pair[2]
        if (rec.ahPending or 0) > 0 then
            local diff, real = 0, 0
            local n = Move(rec, "sold", math.min(count, rec.ahPending), "done", function(l, k)
                l.gold = unit * k
                diff = diff + l.gold - (l.est or 0)
                real = real + l.gold
            end)
            if n > 0 then
                rec.ahPending = rec.ahPending - n
                Add(rec, "ahGold", diff)
                T.Log(rec, string.format("Gold from the auction house arrived x%d: %s", n, S.Money(real, true)))
                count = count - n
                touched[s] = true
            end
        end
    end
    for s in pairs(touched) do S:Changed(s) end
    return count
end

-- Undo a sale that was counted too early (part of a stack did not sell).
-- to = "active" (still on the auction house) or "returned" (back in the bags).
function A:Unsell(rec, n, to)
    local est = 0
    local moved = Move(rec, "sold", math.min(n, rec.ahPending or 0), to, function(l, k)
        est = est + (l.est or 0)
        l.est, l.soldAt = nil, nil
    end)
    if moved > 0 then
        rec.ahPending = rec.ahPending - moved
        rec.ahQty = (rec.ahQty or 0) - moved
        rec.ahGold = (rec.ahGold or 0) - est
        if to == "active" then
            Add(rec, "onAH", moved)
            T.Log(rec, "Still on the auction house x" .. moved .. " (counted as sold too early)")
        else
            Add(rec, "held", moved)
            T.Log(rec, "Came back from the auction house x" .. moved .. " (had been counted as sold)")
        end
    end
    return moved
end

-- A sale found only through its mail (no earlier notice): close the listings too.
-- from: "ended" or "active".
function A:SoldByMail(rec, n, unit, from)
    Sync(rec)
    Move(rec, from or "active", n, "done", function(l, k)
        l.gold = unit * k
        l.soldAt = l.soldAt or time()
    end)
end

function A:Returned(rec, n, from)
    Sync(rec)
    Move(rec, from or "active", n, "returned")
end

-- For a sale entered by hand.
function A:ManualSold(rec, n, total)
    Sync(rec)
    local moved = Move(rec, "ended", n, "done", function(l, k) l.gold = total * k / n end)
    Move(rec, "active", n - moved, "done", function(l, k) l.gold = total * k / n end)
end

-- Auctions gone from the auction house (cancelled, expired, or sold while we
-- were away): their result comes by mail.
function A:End(itemID, qty, why)
    return T.Take(itemID, "onAH", qty, function(s, rec, k)
        Sync(rec)
        Move(rec, "active", k, "ended")
        Add(rec, "inMail", k)
        T.Log(rec, string.format("%s x%d, the result comes by mail", why or "Gone from the auction house", k))
    end)
end

-- Ended auctions that turned out to be still listed.
function A:Reopen(itemID, qty)
    return T.Take(itemID, "inMail", qty, function(s, rec, k)
        Sync(rec)
        Move(rec, "ended", k, "active")
        Add(rec, "onAH", k)
        T.Log(rec, "Still on the auction house x" .. k)
    end)
end

---------------------------------------------------------------------------
-- "A buyer has been found for your auction of X."
---------------------------------------------------------------------------

local function Pattern(fmt)
    if type(fmt) ~= "string" then return nil end
    local p = fmt:gsub("([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"):gsub("%%%%s", "(.+)")
    return "^" .. p .. "$"
end

local function OnSystemMessage(msg)
    if type(msg) ~= "string" or (issecretvalue and issecretvalue(msg)) then return end
    local pattern = Pattern(ERR_AUCTION_SOLD_S or "A buyer has been found for your auction of %s.")
    local name = pattern and msg:match(pattern)
    if not name then return end
    name = name:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|c%w+:", ""):gsub("|H.-|h%[?(.-)%]?|h", "%1"):gsub("|r", "")
    local base, n = name:match("^(.-) x(%d+)$")
    if not base then base, n = name:match("^(.-) %((%d+)%)$") end
    if base then name = base end
    n = tonumber(n)
    if not n then
        -- How many is not in the message: count the oldest listing of it as sold.
        for _, pair in ipairs(MyRecords(ByName(name))) do
            for _, l in ipairs(Sync(pair[2])) do
                if l.status == "active" then n = l.qty break end
            end
            if n then break end
        end
    end
    if n then A:MarkSold(ByName(name), n) end
end

---------------------------------------------------------------------------
-- Your auctions, read when the auction house is open
---------------------------------------------------------------------------

local SOLD = Enum and Enum.AuctionStatus and Enum.AuctionStatus.Sold or 1

local function Totals(id)
    local records = MyRecords(ByID(id))
    local tot = { records = records, pending = 0, onAH = 0, inMail = 0, recent = 0 }
    for _, pair in ipairs(records) do
        local rec = pair[2]
        tot.pending = tot.pending + (rec.ahPending or 0)
        tot.onAH = tot.onAH + (rec.onAH or 0)
        tot.inMail = tot.inMail + (rec.inMail or 0)
        for _, l in ipairs(rec.listings or {}) do
            if l.status == "active" and l.posted and time() - l.posted < RECENT then tot.recent = tot.recent + l.qty end
        end
    end
    return tot
end

local function PostingNow(id)
    for _, p in ipairs(pendingPosts) do
        if (p.id == id or not p.id) and GetTime() - p.at <= POST_WINDOW then return true end
    end
end

function A:ReadOwned()
    if not C_AuctionHouse or not C_AuctionHouse.GetNumOwnedAuctions then return end
    local sold, active, prices = {}, {}, {}
    for i = 1, C_AuctionHouse.GetNumOwnedAuctions() do
        local info = C_AuctionHouse.GetOwnedAuctionInfo(i)
        local id = info and info.itemKey and info.itemKey.itemID
        if id then
            local qty = info.quantity or 1
            if info.auctionID then owned[info.auctionID] = { id = id, qty = qty } end
            if info.status == SOLD then
                sold[id] = (sold[id] or 0) + qty
            else
                active[id] = (active[id] or 0) + qty
                if info.buyoutAmount and info.buyoutAmount > 0 then
                    prices[id] = prices[id] or {}
                    table.insert(prices[id], { qty = qty, unit = info.buyoutAmount })
                end
            end
        end
    end

    -- Every item we have on the auction house, listed or not.
    local ids = {}
    for id in pairs(sold) do ids[id] = true end
    for id in pairs(active) do ids[id] = true end
    for _, pair in ipairs(MyRecords(function(rec) return (rec.onAH or 0) + (rec.inMail or 0) > 0 end)) do
        ids[pair[2].itemID] = true
    end

    for id in pairs(ids) do
        local soldQty, activeQty = sold[id] or 0, active[id] or 0
        -- Only trust a missing auction once the whole list has loaded, and not
        -- while an item is being posted (the list and the bags update at different times).
        local trusted = listReady and not PostingNow(id)
        local tot = Totals(id)
        -- Thought to have ended, but still listed (or sold and not counted yet).
        local want = activeQty + math.max(0, soldQty - tot.pending)
        if trusted and want > tot.onAH and tot.inMail > 0 then
            A:Reopen(id, math.min(want - tot.onAH, tot.inMail))
            tot = Totals(id)
        end
        if soldQty > tot.pending then
            A:MarkSold(ByID(id), soldQty - tot.pending)
        elseif activeQty > tot.onAH and tot.pending > soldQty then
            -- Counted a whole stack as sold, but part of it is still listed.
            local back = math.min(activeQty - tot.onAH, tot.pending - soldQty)
            local touched = {}
            for i = #tot.records, 1, -1 do
                if back <= 0 then break end
                local n = A:Unsell(tot.records[i][2], back, "active")
                if n > 0 then back = back - n; touched[tot.records[i][1]] = true end
            end
            for s in pairs(touched) do S:Changed(s) end
        end
        -- Listed by us but no longer on the auction house: the mail will tell.
        if trusted then
            tot = Totals(id)
            local gone = tot.onAH - tot.recent - activeQty
            if gone > 0 then A:End(id, gone, "No longer on the auction house") end
        end
    end

    -- Fill in prices we missed when the item was posted.
    local touched = {}
    for id, list in pairs(prices) do
        for _, pair in ipairs(MyRecords(ByID(id))) do
            for _, l in ipairs(Sync(pair[2])) do
                if l.status == "active" and not l.unit and #list > 0 then
                    local pick = 1
                    for i, p in ipairs(list) do
                        if p.qty == l.qty then pick = i break end
                    end
                    l.unit = table.remove(list, pick).unit
                    T.Log(pair[2], string.format("Listed on the auction house x%d for %s", l.qty, S.Money(l.unit * l.qty, true)))
                    touched[pair[1]] = true
                end
            end
        end
    end
    for s in pairs(touched) do S:Changed(s) end
    S:RefreshUI()
end

-- Cancelling: the item comes back by mail.
local function OnCancel(auctionID)
    local a = auctionID and owned[auctionID]
    if not a then return end
    owned[auctionID] = nil
    A:End(a.id, a.qty, "Auction cancelled")
end

local queryTimer
function A:QueryOwned(delay)
    if queryTimer then queryTimer:Cancel() end
    queryTimer = C_Timer.NewTimer(delay or 1, function()
        queryTimer = nil
        if C_AuctionHouse and C_AuctionHouse.QueryOwnedAuctions and T.CurrentContext() == "auction" then
            awaiting = true
            pcall(C_AuctionHouse.QueryOwnedAuctions, {})
        end
    end)
end

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------

local frame = CreateFrame("Frame")

local function Hook(name, fn)
    if C_AuctionHouse and C_AuctionHouse[name] then hooksecurefunc(C_AuctionHouse, name, fn) end
end

function A:Init()
    Hook("PostItem", OnPostItem)
    Hook("PostCommodity", OnPostCommodity)
    Hook("ConfirmPostItem", OnPostItem)
    Hook("ConfirmPostCommodity", OnPostCommodity)
    Hook("CancelAuction", OnCancel)
    for _, event in ipairs({ "OWNED_AUCTIONS_UPDATED", "CHAT_MSG_SYSTEM", "AUCTION_HOUSE_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_SHOW",
        "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_CANCELED" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    frame:SetScript("OnEvent", function(_, event, ...)
        if event == "OWNED_AUCTIONS_UPDATED" then
            if awaiting then listReady, awaiting = true, nil end
            A:ReadOwned()
        elseif event == "CHAT_MSG_SYSTEM" then
            OnSystemMessage(...)
        elseif event == "AUCTION_HOUSE_AUCTION_CREATED" or event == "AUCTION_CANCELED" then
            A:QueryOwned(1)
        elseif event == "AUCTION_HOUSE_SHOW" or (event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW"
            and Enum and Enum.PlayerInteractionType and ... == Enum.PlayerInteractionType.Auctioneer) then
            -- Ask for the list of our auctions, so sales are seen without opening the tab.
            listReady, awaiting = nil, nil
            A:QueryOwned(1)
        end
    end)
end
