-- Splitter: track what a group makes during a session and split it evenly.
local ADDON_NAME, ns = ...

local S = {}
ns.S = S
Splitter = S

S.PHASE_LABELS = { collecting = "Looting", selling = "Selling", closed = "Closed" }

local DEFAULTS = {
    askToJoin = true,      -- ask before joining a session someone else starts
    countUnsold = true,    -- count items not sold yet at their vendor value
    notify = true,         -- chat messages for sales, joins, phase changes
    minQuality = 0,        -- lowest item quality that counts as loot (0 = Poor)
    minimap = { hide = false, angle = 200 },
}

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

function S.Print(msg)
    print("|cff0cd29dSplitter|r: " .. tostring(msg))
end

function S.Notify(msg)
    if S.db and S.db.notify then S.Print(msg) end
end

-- 1234567 -> "123g 45s 67c" (colored); zero parts are left out.
function S.Money(copper, plain)
    copper = math.floor((copper or 0) + 0.5)
    local neg = copper < 0
    copper = math.abs(copper)
    local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
    local G, Sv, Cc = "g", "s", "c"
    if not plain then G, Sv, Cc = "|cffffd700g|r", "|cffc7c7cfs|r", "|cffeda55fc|r" end
    local parts = {}
    if g > 0 then
        local gs = BreakUpLargeNumbers and BreakUpLargeNumbers(g) or tostring(g)
        parts[#parts + 1] = gs .. G
    end
    if s > 0 then parts[#parts + 1] = s .. Sv end
    if c > 0 or #parts == 0 then parts[#parts + 1] = c .. Cc end
    return (neg and "-" or "") .. table.concat(parts, " ")
end

local function Realm()
    local r = GetNormalizedRealmName and GetNormalizedRealmName()
    if not r or r == "" then r = (GetRealmName() or ""):gsub("[%s%-]", "") end
    return r
end

-- Character names
--
-- In WoW Forever characters have a first name and a surname, and there are no
-- realm names. UnitName() returns the surname as its second value (where other
-- clients put the realm), and some APIs give only the first name. Splitter uses
-- "First Surname" there ("Name-Realm" on clients with realms), and matches a
-- first name alone only when it is unique.

-- "Bob-Realm" -> "Bob", "Realm"; "Bob Smith-" -> "Bob Smith", ""; "Bob" -> "Bob", ""
local function SplitName(name)
    local base, realm = name:match("^(.-)%-([^%-]*)$")
    if not base or base == "" then return name, "" end
    return base, (realm:gsub("%s", ""))
end

-- The one spelling Splitter uses for a character.
function S.FullName(name)
    if type(name) ~= "string" or name == "" then return nil end
    local base, realm = SplitName(name)
    if realm == "" then realm = Realm() end
    if realm == "" then return base end
    return base .. "-" .. realm
end

function S.ShortName(full)
    if not full then return "?" end
    local base, realm = SplitName(full)
    if realm == "" or realm == Realm() then return base end
    return base .. "-" .. realm
end

function S.HasSurnames()
    if S.surnames == nil then
        local _, second = UnitName("player")
        S.surnames = (second ~= nil and second ~= "")
    end
    return S.surnames
end

-- Full name of a unit ("player", "party1", "NPC" for the trade partner...).
function S.UnitId(unit)
    if not UnitExists(unit) then return nil end
    local first, second = UnitName(unit)
    local full = (GetUnitName and GetUnitName(unit, true)) or first
    if not full or full == "" then return nil end
    if S.HasSurnames() and second and second ~= "" and not full:find(second, 1, true) then
        local base, realm = full:match("^(.-)%-([^%-]+)$")
        if base and base ~= "" then
            full = base .. " " .. second .. "-" .. realm
        else
            full = full .. " " .. second
        end
    end
    return S.FullName(full)
end

function S.Me()
    if not S.me then S.me = S.UnitId("player") or S.FullName(UnitName("player")) end
    return S.me
end

-- First name and realm, lowercased, and whether the name has a surname.
local function NameParts(full)
    local base, realm = SplitName(full)
    if realm == "" then realm = Realm() end
    local first = base:match("^(%S+)") or base
    return first:lower(), realm:lower(), base:find("%s") ~= nil
end

-- Finds the key in tbl that means the same character as name. Exact match
-- first, then ignoring case, then a first name without surname if it is unique.
function S.MatchName(name, tbl)
    if not name or not tbl then return nil end
    name = S.FullName(name)
    if tbl[name] ~= nil then return name end
    local lower = name:lower()
    for k in pairs(tbl) do
        if type(k) == "string" and k:lower() == lower then return k end
    end
    local f, r, hasSurname = NameParts(name)
    local found
    for k in pairs(tbl) do
        if type(k) == "string" then
            local kf, kr, kHasSurname = NameParts(k)
            if kf == f and kr == r and (not hasSurname or not kHasSurname) then
                if found then return nil end -- two candidates: don't guess
                found = k
            end
        end
    end
    return found
end

function S.SameCharacter(a, b)
    if not a or not b then return false end
    return S.MatchName(a, { [b] = true }) ~= nil
end

function S:FindMember(session, name)
    return S.MatchName(name, session.members)
end

function S.IsMyCharacter(full)
    return S.db and S.MatchName(full, S.db.chars) ~= nil
end

-- Group members by full name -> unit token.
function S.GroupUnits()
    local units = {}
    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            local id = S.UnitId("raid" .. i)
            if id then units[id] = "raid" .. i end
        end
    else
        for i = 1, 4 do
            local id = S.UnitId("party" .. i)
            if id then units[id] = "party" .. i end
        end
    end
    local me = S.Me()
    units[me] = "player"
    return units
end

function S.UnitFor(name)
    local units = S.GroupUnits()
    local key = S.MatchName(name, units)
    return key and units[key]
end

-- Vendor price of one item (link or itemID). Returns nil while the item is not cached.
function S.SellPrice(item)
    local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
    local price = select(11, GetInfo(item))
    return price
end

-- An item name without colours or links, for comparing names from mail and chat.
function S.CleanName(name)
    if type(name) ~= "string" then return nil end
    name = name:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|c%w+:", ""):gsub("|H.-|h%[?(.-)%]?|h", "%1"):gsub("|r", "")
    return (name:gsub("^%s+", ""):gsub("%s+$", ""):lower())
end

-- Does this record hold the item called name?
function S.IsItemNamed(rec, name)
    name = S.CleanName(name)
    if not name or name == "" then return false end
    if S.CleanName(rec.name) == name then return true end
    local current = S.ItemName(rec.itemID, rec.link)
    if current and S.CleanName(current) == name then
        rec.name = current
        return true
    end
    return false
end

function S.ItemName(itemID, link)
    local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
    local name = GetInfo(link or itemID)
    if not name and C_Item and C_Item.GetItemNameByID then name = C_Item.GetItemNameByID(itemID) end
    return name
end

---------------------------------------------------------------------------
-- Sessions
--
-- A session belongs to the whole group. Each member's addon keeps its own
-- items and sends a summary (their totals) to the other members.
--   collecting: new loot and looted gold are recorded.
--   selling:    no new loot; what happens to the items is still followed.
--   closed:     archived, nothing changes any more.
---------------------------------------------------------------------------

function S:Sessions()
    return self.db.sessions
end

function S:Get(sid)
    return sid and self.db.sessions[sid]
end

function S:IsOpen(session)
    return session and session.phase ~= "closed"
end

function S:Collecting()
    for _, s in pairs(self.db.sessions) do
        if s.phase == "collecting" and s.mine == self:Me() then return s end
    end
end

-- Open sessions, oldest first.
function S:OpenSessions()
    local list = {}
    for _, s in pairs(self.db.sessions) do
        if s.phase ~= "closed" then list[#list + 1] = s end
    end
    table.sort(list, function(a, b) return (a.started or 0) < (b.started or 0) end)
    return list
end

function S:SortedSessions()
    local list = {}
    for _, s in pairs(self.db.sessions) do list[#list + 1] = s end
    table.sort(list, function(a, b) return (a.started or 0) > (b.started or 0) end)
    return list
end

local function NewMember(name)
    return {
        name = name, rev = 0, loot = 0, vendor = 0, ah = 0, trade = 0, kept = 0,
        unsold = 0, pending = 0, done = false,
    }
end

-- Creates the local copy of a session (ours or one we join).
function S:CreateSession(sid, name, leader, started)
    local s = self.db.sessions[sid]
    if s then return s end
    s = {
        id = sid, name = name, leader = leader, started = started or time(),
        phase = "collecting", mine = self:Me(), members = {}, items = {}, nextItem = 1,
        lootGold = 0,
    }
    s.members[s.mine] = NewMember(s.mine)
    s.members[s.mine].rev = 1
    self.db.sessions[sid] = s
    return s
end

function S:EnsureMember(session, name)
    name = S.FullName(name) or name
    local key = S.MatchName(name, session.members)
    if key and key ~= name then
        -- Same character under a shorter name: keep the full one.
        local _, _, newFull = NameParts(name)
        local _, _, oldFull = NameParts(key)
        if newFull and not oldFull and key ~= session.mine then
            local m = session.members[key]
            session.members[key] = nil
            m.name = name
            session.members[name] = m
            if session.leader == key then session.leader = name end
            key = name
        end
        return session.members[key]
    end
    if not session.members[name] then session.members[name] = NewMember(name) end
    return session.members[name]
end

function S:StartSession(name)
    local current = self:Collecting()
    if current then self:EndLooting(current.id) end
    local sid = string.format("%d%04d", time(), math.random(0, 9999))
    if not name or name == "" then name = (GetRealZoneText and GetRealZoneText() or "Session") .. " " .. date("%H:%M") end
    name = name:gsub("%^", "")
    local s = self:CreateSession(sid, name, self:Me(), time())
    self.selected = sid
    self.Tracker:OnSessionStarted(s)
    self.Comm:SendStart(s)
    self.Print(string.format("session |cffffffff%s|r started. Loot and gold you get now counts toward the split.", name))
    self:Changed(s)
    return s
end

function S:JoinSession(sid, name, leader, started)
    local current = self:Collecting()
    if current and current.id ~= sid then self:EndLooting(current.id) end
    local s = self:CreateSession(sid, name, leader, started)
    if s.phase == "closed" then return s end
    self.selected = sid
    self.Tracker:OnSessionStarted(s)
    self.Comm:SendJoin(s)
    self.Print(string.format("joined |cffffffff%s|r (started by %s).", name, S.ShortName(leader)))
    self:Changed(s)
    return s
end

function S:EndLooting(sid, fromComm)
    local s = self:Get(sid)
    if not s or s.phase ~= "collecting" then return end
    s.phase = "selling"
    s.ended = time()
    if not fromComm then self.Comm:SendPhase(s) end
    self.Print(string.format("looting ended for |cffffffff%s|r. Keep selling: sales of these items still count. Click \"I'm done\" when you have sold what you want.", s.name))
    self:Changed(s)
end

function S:SetDone(sid, done)
    local s = self:Get(sid)
    if not s or s.phase == "closed" then return end
    local m = s.members[s.mine]
    m.done = done and true or false
    m.rev = (m.rev or 0) + 1
    self:Changed(s)
end

function S:CloseSession(sid)
    local s = self:Get(sid)
    if not s then return end
    if s.phase == "collecting" then self:EndLooting(sid) end
    self:Recompute(s)
    s.phase = "closed"
    s.closed = time()
    s.final = self:ComputeSplit(s)
    self:RefreshUI()
end

function S:DeleteSession(sid)
    self.db.sessions[sid] = nil
    if self.selected == sid then self.selected = nil end
    self:RefreshUI()
end

---------------------------------------------------------------------------
-- Totals
---------------------------------------------------------------------------

function S.ItemGold(rec)
    return (rec.vendorGold or 0) + (rec.ahGold or 0) + (rec.tradeGold or 0) + (rec.keptGold or 0)
end

function S.ItemPending(rec)
    return (rec.held or 0) + (rec.onAH or 0) + (rec.inMail or 0) + (rec.stored or 0)
end

-- Rebuilds our own member summary from our items and looted gold.
function S:Recompute(session)
    local m = self:EnsureMember(session, session.mine)
    local t = { loot = session.lootGold or 0, vendor = 0, ah = 0, trade = 0, kept = 0, unsold = 0, pending = 0 }
    for _, rec in pairs(session.items) do
        if (rec.unitValue or 0) == 0 then rec.unitValue = S.SellPrice(rec.link or rec.itemID) or 0 end
        if not rec.excluded and rec.member == session.mine then
            t.vendor = t.vendor + (rec.vendorGold or 0)
            t.ah = t.ah + (rec.ahGold or 0)
            t.trade = t.trade + (rec.tradeGold or 0)
            t.kept = t.kept + (rec.keptGold or 0)
            local p = S.ItemPending(rec)
            t.pending = t.pending + p
            t.unsold = t.unsold + ((rec.held or 0) + (rec.stored or 0)) * (rec.unitValue or 0)
                + (S.Tracker.Auctions and S.Tracker.Auctions.ActiveValue(rec) or ((rec.onAH or 0) + (rec.inMail or 0)) * (rec.unitValue or 0))
        end
    end
    local changed = false
    for k, v in pairs(t) do
        if m[k] ~= v then m[k] = v; changed = true end
    end
    return changed
end

function S:MemberMade(session, m)
    local made = (m.loot or 0) + (m.vendor or 0) + (m.ah or 0) + (m.trade or 0) + (m.kept or 0)
    if self.db.countUnsold then made = made + (m.unsold or 0) end
    return made
end

-- Even split of everything the members made, plus who pays whom.
function S:ComputeSplit(session)
    local rows, total = {}, 0
    for name, m in pairs(session.members) do
        if not m.left then
            local made = self:MemberMade(session, m)
            rows[#rows + 1] = { name = name, made = made, done = m.done, pending = m.pending or 0 }
            total = total + made
        end
    end
    table.sort(rows, function(a, b)
        if a.made ~= b.made then return a.made > b.made end
        return a.name < b.name
    end)
    local n = #rows
    local result = { rows = rows, total = total, transfers = {} }
    if n == 0 then return result end

    local base = math.floor(total / n)
    local extra = total - base * n -- leftover copper goes to the first members
    for i, r in ipairs(rows) do
        r.share = base + ((i <= extra) and 1 or 0)
        r.balance = r.made - r.share -- positive: pays this much to others
    end
    result.share = base

    local payers, receivers = {}, {}
    for _, r in ipairs(rows) do
        if r.balance > 0 then payers[#payers + 1] = { name = r.name, amount = r.balance } end
        if r.balance < 0 then receivers[#receivers + 1] = { name = r.name, amount = -r.balance } end
    end
    table.sort(payers, function(a, b) return a.amount > b.amount end)
    table.sort(receivers, function(a, b) return a.amount > b.amount end)
    local i, j = 1, 1
    while i <= #payers and j <= #receivers do
        local amount = math.min(payers[i].amount, receivers[j].amount)
        if amount > 0 then
            result.transfers[#result.transfers + 1] = { from = payers[i].name, to = receivers[j].name, amount = amount }
        end
        payers[i].amount = payers[i].amount - amount
        receivers[j].amount = receivers[j].amount - amount
        if payers[i].amount <= 0 then i = i + 1 end
        if receivers[j].amount <= 0 then j = j + 1 end
    end
    return result
end

-- Call after anything in a session changes: updates our summary, tells the group, redraws.
function S:Changed(session)
    if session and session.phase ~= "closed" then
        if self:Recompute(session) then
            local m = session.members[session.mine]
            m.rev = (m.rev or 0) + 1
        end
        self.Comm:QueueState(session)
    end
    self:RefreshUI()
end

---------------------------------------------------------------------------
-- Posting the split to chat
---------------------------------------------------------------------------

function S:PostSplit(session)
    session = session or self:Get(self.selected)
    if not session then return end
    local channel = IsInGroup(LE_PARTY_CATEGORY_INSTANCE) and "INSTANCE_CHAT" or IsInRaid() and "RAID" or IsInGroup() and "PARTY"
    if not channel then
        self.Print("you are not in a group.")
        return
    end
    if C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown() then
        self.Print("chat is locked during this encounter. Try again afterwards.")
        return
    end
    local split = self:ComputeSplit(session)
    local lines = { string.format("[Splitter] %s: total %s, %s each.", session.name, S.Money(split.total, true), S.Money(split.share or 0, true)) }
    if #split.transfers == 0 then
        lines[#lines + 1] = "[Splitter] Nobody owes anyone anything."
    end
    for _, t in ipairs(split.transfers) do
        lines[#lines + 1] = string.format("[Splitter] %s pays %s %s", S.ShortName(t.from), S.ShortName(t.to), S.Money(t.amount, true))
    end
    local send = C_ChatInfo and C_ChatInfo.SendChatMessage or SendChatMessage
    for _, line in ipairs(lines) do pcall(send, line, channel) end
end

---------------------------------------------------------------------------
-- Stubs replaced by the other files
---------------------------------------------------------------------------

function S:RefreshUI() end
function S:ToggleUI() end
function S:UpdateMinimapButton() end

function Splitter_OnAddonCompartmentClick()
    S:ToggleUI()
end

---------------------------------------------------------------------------
-- Saved variables
---------------------------------------------------------------------------

local function ApplyDefaults(dst, src)
    for k, v in pairs(src) do
        if type(v) == "table" then
            if type(dst[k]) ~= "table" then dst[k] = {} end
            ApplyDefaults(dst[k], v)
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
end

-- Older versions saved names that did not match each other in Forever: first
-- names only (1.0.0) and a "-" for the missing realm (1.0.1), so members showed up
-- twice. This puts every name in one spelling and merges the duplicates. It runs
-- at every login and changes nothing once the names are clean.
local function HasSurname(name)
    return (SplitName(name)):find("%s") ~= nil
end

local function CanonKeys(tbl, onMerge)
    local renames = {}
    for k in pairs(tbl) do
        local c = S.FullName(k)
        if c and c ~= k then renames[k] = c end
    end
    for old, new in pairs(renames) do
        local v = tbl[old]
        tbl[old] = nil
        if tbl[new] == nil then tbl[new] = v elseif onMerge then onMerge(tbl[new], v) end
    end
end

local function MergeMember(keep, other)
    if (other.rev or 0) > (keep.rev or 0) then
        for k, v in pairs(other) do if k ~= "name" then keep[k] = v end end
    end
end

function S:MigrateNames()
    local db = self.db
    local me = self:Me()
    local oldMe = S.FullName((UnitName("player"))) -- first name only
    local function Fix(name)
        name = S.FullName(name)
        if name == oldMe then return me end
        return name
    end

    CanonKeys(db.chars)
    if oldMe ~= me and db.chars[oldMe] then db.chars[oldMe] = nil end
    CanonKeys(db.whisper)
    for _, o in pairs(db.outbox) do o.to = S.FullName(o.to) or o.to end

    for _, s in pairs(db.sessions) do
        s.mine = Fix(s.mine) or me
        s.leader = Fix(s.leader)
        for _, rec in ipairs(s.items or {}) do
            rec.holder = Fix(rec.holder)
            rec.member = Fix(rec.member)
        end

        CanonKeys(s.members, MergeMember)
        if oldMe ~= me and s.members[oldMe] then
            local old = s.members[oldMe]
            s.members[oldMe] = nil
            if s.members[me] then MergeMember(s.members[me], old) else s.members[me] = old end
        end

        -- A first name alone, when exactly one member has that first name and a surname.
        local drop = {}
        for name in pairs(s.members) do
            if not HasSurname(name) then
                local others = {}
                for k, v in pairs(s.members) do
                    if k ~= name and HasSurname(k) then others[k] = v end
                end
                local full = S.MatchName(name, others)
                if full then drop[name] = full end
            end
        end
        for name, full in pairs(drop) do
            if full ~= s.mine then MergeMember(s.members[full], s.members[name]) end
            s.members[name] = nil
            if s.leader == name then s.leader = full end
        end
        for name, m in pairs(s.members) do m.name = name end

        if s.phase == "closed" and s.final then
            local rows = 0
            for _ in pairs(s.members) do rows = rows + 1 end
            local stale = #(s.final.rows or {}) ~= rows
            for _, r in ipairs(s.final.rows or {}) do
                if not s.members[r.name] then stale = true end
            end
            if stale then s.final = S:ComputeSplit(s) end
        end
    end
end

local function InitDB()
    SplitterDB = SplitterDB or {}
    local db = SplitterDB
    ApplyDefaults(db, DEFAULTS)
    db.sessions = db.sessions or {}
    db.chars = db.chars or {}
    db.outbox = db.outbox or {} -- item transfers to other members not confirmed yet
    db.whisper = db.whisper or {} -- full name -> name to whisper
    S.db = db
    S:MigrateNames()
    db.chars[S:Me()] = { class = select(2, UnitClass("player")) }

    -- Pick the newest open session to show.
    local open = S:OpenSessions()
    if #open > 0 then S.selected = open[#open].id end
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------

local function Help()
    S.Print("commands:")
    print("  /split - open the window")
    print("  /split start [name] - start a session for your group")
    print("  /split end - stop collecting loot (sales still count)")
    print("  /split done - mark that you have finished selling")
    print("  /split post - post the split to group chat")
    print("  /split sync - ask the other members for their numbers")
    print("  /split status - show the split in your chat window")
end

local function Status()
    local s = S:Get(S.selected)
    if not s then
        S.Print("no session. Type /split start to begin one.")
        return
    end
    local split = S:ComputeSplit(s)
    S.Print(string.format("%s (%s): total %s, %s each.", s.name, S.PHASE_LABELS[s.phase], S.Money(split.total), S.Money(split.share or 0)))
    for _, r in ipairs(split.rows) do
        print(string.format("  %s made %s, balance %s", S.ShortName(r.name), S.Money(r.made), S.Money(r.balance)))
    end
    for _, t in ipairs(split.transfers) do
        print(string.format("  %s pays %s %s", S.ShortName(t.from), S.ShortName(t.to), S.Money(t.amount)))
    end
end

SLASH_SPLITTER1 = "/split"
SLASH_SPLITTER2 = "/splitter"
SlashCmdList.SPLITTER = function(input)
    if not S.db then return end
    local cmd, rest = (input or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "" or cmd == "show" then
        S:ToggleUI()
    elseif cmd == "start" then
        S:StartSession(rest)
    elseif cmd == "end" or cmd == "stop" then
        local s = S:Collecting()
        if s then S:EndLooting(s.id) else S.Print("no session is collecting loot.") end
    elseif cmd == "done" then
        local s = S:Get(S.selected)
        if s then S:SetDone(s.id, true); S.Print("marked as done selling.") end
    elseif cmd == "post" then
        S:PostSplit()
    elseif cmd == "sync" then
        local s = S:Get(S.selected)
        if s then S.Comm:RequestSync(s, true) end
    elseif cmd == "status" then
        Status()
    else
        Help()
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:RegisterEvent("PLAYER_LOGIN")
loader:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
        InitDB()
    elseif event == "PLAYER_LOGIN" then
        S.Tracker:Init()
        S.Comm:Init()
        S:UpdateMinimapButton()
    end
end)
