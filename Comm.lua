-- Splitter comms: members tell each other what they made.
--
-- Messages are short "^"-separated strings on the addon channel. The second
-- field is always the sender's full name ("First Surname-Realm" in Forever), so
-- nobody depends on how the game spells the sender's name.
--   S sid leader started name    a session started (or is still looting)
--   J sid                        the sender joined
--   U sid member rev loot vendor ah trade kept unsold pending done
--                                a member's totals (rev: newer wins)
--   P sid phase                  looting ended
--   Q sid                        please send your totals
--   M sid name,name,...          members of the session
--   T sid tid to itemID qty      (whisper) I gave you session loot, follow it
--   A tid                        (whisper) got it
--   L sid member rev part parts id:qty:gold:held:onAH:mail,...
--                                a member's items, split over several messages
local ADDON_NAME, ns = ...
local S = ns.S

local Comm = {}
S.Comm = Comm

local PREFIX = "Splitter2" -- 1.0.0 used "Splitter1" with first names only
local SEP = "^"

local queue = {}
local tokens, MAX_TOKENS = 6, 6
local pendingState = {}
local declined = {}
local recentWhispers = {}
local pendingLoot = {}
local lootBuffers = {}
local lastLoot = {}

---------------------------------------------------------------------------
-- Sending
---------------------------------------------------------------------------

local function GroupChannel()
    if IsInGroup(LE_PARTY_CATEGORY_INSTANCE) then return "INSTANCE_CHAT" end
    if IsInRaid() then return "RAID" end
    if IsInGroup() then return "PARTY" end
end

local function Locked()
    return C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown()
end

local function Join(...)
    local parts = { ... }
    for i = 1, select("#", ...) do parts[i] = tostring(parts[i] == nil and "" or parts[i]) end
    return table.concat(parts, SEP)
end

-- The name to whisper a member by: how their messages arrived, else their full name.
local function WhisperTarget(name)
    return (S.db.whisper and S.db.whisper[name]) or name
end

-- target nil: the group. Messages wait in a queue so the game's limits are not hit.
-- tag: a newer message with the same tag replaces older ones still waiting.
local function Send(msg, target, tag)
    local channel = target and "WHISPER" or GroupChannel()
    if not channel then return end
    local kind, rest = msg:match("^(%a)%^?(.*)$")
    msg = kind .. SEP .. S:Me() .. (rest ~= "" and (SEP .. rest) or "")
    queue[#queue + 1] = { msg = msg, channel = channel, target = target and WhisperTarget(target), tag = tag }
end

local function DropQueued(tag, target)
    target = target and WhisperTarget(target)
    for i = #queue, 1, -1 do
        if queue[i].tag == tag and queue[i].target == target then table.remove(queue, i) end
    end
end

local RETRY = {}
local function IsRetryable(result)
    return RETRY[result] or false
end

local function Flush()
    tokens = math.min(MAX_TOKENS, tokens + 0.2) -- about one message per second on average
    while #queue > 0 and tokens >= 1 do
        if Locked() then return end
        local item = queue[1]
        if item.channel ~= "WHISPER" then
            item.channel = GroupChannel() -- the group may have changed
            if not item.channel then table.remove(queue, 1); item = nil end
        end
        if item then
            local ok, result = pcall(C_ChatInfo.SendAddonMessage, PREFIX, item.msg, item.channel, item.target)
            if ok and IsRetryable(result) then
                tokens = 0
                return
            end
            table.remove(queue, 1)
            tokens = tokens - 1
            if item.target then recentWhispers[item.target] = GetTime() end
        end
    end
end

---------------------------------------------------------------------------
-- Messages we send
---------------------------------------------------------------------------

local function StateMessage(s, m)
    return Join("U", s.id, m.name, m.rev or 0, math.floor(m.loot or 0), math.floor(m.vendor or 0), math.floor(m.ah or 0),
        math.floor(m.trade or 0), math.floor(m.kept or 0), math.floor(m.unsold or 0), m.pending or 0, m.done and 1 or 0)
end

local function Mine(s)
    return s and s.mine == S:Me() and s.members[s.mine]
end

function Comm:SendStart(s, target)
    Send(Join("S", s.id, s.leader, s.started, (s.name or ""):sub(1, 60)), target)
end

function Comm:SendJoin(s)
    Send(Join("J", s.id))
    Send(Join("Q", s.id))
end

function Comm:SendPhase(s)
    Send(Join("P", s.id, s.phase))
end

function Comm:SendState(s, target)
    local m = Mine(s)
    if m then Send(StateMessage(s, m), target) end
end

function Comm:SendMembers(s, target)
    local line
    for name in pairs(s.members) do
        if not line then
            line = Join("M", s.id, name)
        elseif #line + #name + 1 > 190 then
            Send(line, target)
            line = Join("M", s.id, name)
        else
            line = line .. "," .. name
        end
    end
    if line then Send(line, target) end
end

-- Our items in a session, one entry per item: {itemID, qty, gold, held, onAH, mail}.
function Comm.MyLoot(s)
    local byID, list = {}, {}
    for _, rec in ipairs(s.items) do
        if rec.member == s.mine and not rec.excluded then
            local e = byID[rec.itemID]
            if not e then
                e = { rec.itemID, 0, 0, 0, 0, 0 }
                byID[rec.itemID] = e
                list[#list + 1] = e
            end
            e[2] = e[2] + (rec.looted or 0) + (rec.received or 0)
            e[3] = e[3] + S.ItemGold(rec)
            e[4] = e[4] + (rec.held or 0) + (rec.stored or 0)
            e[5] = e[5] + (rec.onAH or 0) + (rec.inMail or 0)
            e[6] = e[6] + (rec.ahPending or 0)
        end
    end
    table.sort(list, function(a, b) return a[1] < b[1] end)
    return list
end

local function EncodeLoot(list)
    local out = {}
    for i, e in ipairs(list) do
        out[i] = string.format("%d:%d:%d:%d:%d:%d", e[1], e[2], math.floor(e[3]), e[4], e[5], e[6])
    end
    return out
end

-- Sends a member's item list in as many messages as it needs.
local function SendLoot(s, name, rev, entries, target)
    local tag = "L" .. s.id .. name
    DropQueued(tag, target)
    local head = 2 + #S:Me() + #s.id + #name + #tostring(rev) + 12
    local parts, line = {}, nil
    for _, e in ipairs(entries) do
        if line and head + #line + 1 + #e > 250 then
            parts[#parts + 1] = line
            line = nil
        end
        line = line and (line .. "," .. e) or e
    end
    parts[#parts + 1] = line or ""
    for i, p in ipairs(parts) do
        Send(Join("L", s.id, name, rev, i, #parts, p), target, tag)
    end
end

-- Our item list, when it changed since we last sent it (or always, with force).
function Comm:SendLoot(s, target, force)
    local m = Mine(s)
    if not m then return end
    local entries = EncodeLoot(Comm.MyLoot(s))
    local key = table.concat(entries, ",")
    if key ~= m.lootKey then
        m.lootKey = key
        m.lootRev = (m.lootRev or 0) + 1
    elseif not force and lastLoot[s.id] == key then
        return
    end
    if not target then lastLoot[s.id] = key end
    SendLoot(s, s.mine, m.lootRev, entries, target)
end

-- Sends our totals a moment after the last change, so a burst of sales is one message.
-- The item list follows less often: it can take several messages.
function Comm:QueueState(s)
    if not Mine(s) then return end
    if not pendingState[s.id] then
        pendingState[s.id] = true
        C_Timer.After(2, function()
            pendingState[s.id] = nil
            if GroupChannel() then Comm:SendState(s) end
        end)
    end
    if not pendingLoot[s.id] then
        pendingLoot[s.id] = true
        C_Timer.After(8, function()
            pendingLoot[s.id] = nil
            if GroupChannel() then Comm:SendLoot(s) end
        end)
    end
end

local function InMyGroup(name)
    return S.UnitFor(name) ~= nil
end

-- Ask the other members for their totals. With whisper, also members outside the group.
function Comm:RequestSync(s, manual)
    if GroupChannel() then
        Send(Join("Q", s.id))
        Comm:SendState(s)
        Comm:SendLoot(s)
    end
    if manual then
        for name in pairs(s.members) do
            if name ~= S:Me() and not InMyGroup(name) then
                Send(Join("Q", s.id), name)
                Comm:SendState(s, name)
            end
        end
        S.Print("asked the other members for their numbers.")
    end
end

function Comm:SendTransfer(s, to, itemID, qty)
    local tid = string.format("%s%d%04d", s.id:sub(-4), time() % 100000, math.random(0, 9999))
    S.db.outbox[tid] = { sid = s.id, to = to, itemID = itemID, qty = qty, tried = time() }
    Send(Join("T", s.id, tid, to, itemID, qty), to)
end

local function RetryOutbox(name)
    for tid, o in pairs(S.db.outbox) do
        if S.SameCharacter(o.to, name) and time() - (o.tried or 0) > 30 then
            o.tried = time()
            Send(Join("T", o.sid, tid, o.to, o.itemID, o.qty), o.to)
        end
    end
end

---------------------------------------------------------------------------
-- Messages we receive
---------------------------------------------------------------------------

local function N(v) return tonumber(v) or 0 end

StaticPopupDialogs["SPLITTER_JOIN"] = {
    text = "%s started a Splitter session: |cffffffff%s|r\n\nJoin it? Loot and gold you get from now on will count toward an even split.",
    button1 = YES or "Yes",
    button2 = NO or "No",
    OnAccept = function(self, data)
        data = data or self.data
        if data then S:JoinSession(data.sid, data.name, data.leader, data.started) end
    end,
    OnCancel = function(self, data)
        data = data or self.data
        if data then declined[data.sid] = true end
    end,
    timeout = 120,
    whileDead = true,
    hideOnEscape = true,
}

local handlers = {}

handlers.S = function(sender, sid, leader, started, name)
    local s = S:Get(sid)
    if s then
        S:EnsureMember(s, sender)
        S:RefreshUI()
        return
    end
    if declined[sid] then return end
    local data = { sid = sid, leader = S.FullName(leader) or sender, started = N(started), name = name ~= "" and name or "Session" }
    if S.db.askToJoin then
        StaticPopup_Show("SPLITTER_JOIN", S.ShortName(data.leader), data.name, data)
    else
        S:JoinSession(data.sid, data.name, data.leader, data.started)
    end
end

handlers.J = function(sender, sid)
    local s = S:Get(sid)
    if not s then return end
    S:EnsureMember(s, sender)
    S.Notify(S.ShortName(sender) .. " joined " .. s.name .. ".")
    S:RefreshUI()
end

handlers.U = function(sender, sid, member, rev, loot, vendor, ah, trade, kept, unsold, pending, done)
    local s = S:Get(sid)
    if not s or s.phase == "closed" or member == "" or S.SameCharacter(member, s.mine) then return end
    local m = S:EnsureMember(s, member)
    if N(rev) <= (m.rev or 0) then return end
    m.rev, m.loot, m.vendor, m.ah, m.trade, m.kept = N(rev), N(loot), N(vendor), N(ah), N(trade), N(kept)
    m.unsold, m.pending, m.done = N(unsold), N(pending), done == "1"
    m.seen = time()
    S:RefreshUI()
end

handlers.P = function(sender, sid, phase)
    local s = S:Get(sid)
    if s and phase == "selling" then S:EndLooting(sid, true) end
end

handlers.Q = function(sender, sid, _, whispered)
    local s = S:Get(sid)
    if not s then return end
    S:EnsureMember(s, sender)
    local target = whispered and sender or nil
    -- Spread the answers out a little in big groups.
    C_Timer.After(math.random() * 1.5, function()
        Comm:SendState(s, target)
        Comm:SendMembers(s, target)
        Comm:SendLoot(s, target, true)
        -- Pass on what we know about members who are not here to answer themselves.
        for name, m in pairs(s.members) do
            if name ~= s.mine and name ~= sender and (m.rev or 0) > 0 and not InMyGroup(name) then
                Send(StateMessage(s, m), target)
                if m.items and (m.lootRev or 0) > 0 then SendLoot(s, name, m.lootRev, EncodeLoot(m.items), target) end
            end
        end
    end)
end

handlers.M = function(sender, sid, list)
    local s = S:Get(sid)
    if not s or not list then return end
    for name in list:gmatch("[^,]+") do S:EnsureMember(s, name) end
    S:RefreshUI()
end

handlers.L = function(sender, sid, member, rev, part, parts, list)
    local s = S:Get(sid)
    if not s or s.phase == "closed" or not member or member == "" or S.SameCharacter(member, s.mine) then return end
    local m = S:EnsureMember(s, member)
    rev, part, parts = N(rev), N(part), N(parts)
    if rev <= (m.lootRev or 0) or part < 1 or part > parts or parts > 200 then return end
    local key = sid .. "\0" .. m.name
    local buf = lootBuffers[key]
    if not buf or buf.rev < rev then
        buf = { rev = rev, parts = parts, got = 0, data = {} }
        lootBuffers[key] = buf
    elseif buf.rev > rev then
        return
    end
    if buf.data[part] then return end
    buf.data[part] = list or ""
    buf.got = buf.got + 1
    if buf.got < buf.parts then return end
    lootBuffers[key] = nil
    local items = {}
    for i = 1, buf.parts do
        for entry in buf.data[i]:gmatch("[^,]+") do
            local id, qty, gold, held, ah, mail = strsplit(":", entry)
            if N(id) > 0 then items[#items + 1] = { N(id), N(qty), N(gold), N(held), N(ah), N(mail) } end
        end
    end
    m.items, m.lootRev = items, rev
    S:RefreshUI()
end

handlers.T = function(sender, sid, tid, to, itemID, qty)
    local s = S:Get(sid)
    if not s or not S.SameCharacter(to, S:Me()) or s.mine ~= S:Me() then return end
    S.db.received = S.db.received or {}
    if not S.db.received[tid] then
        S.db.received[tid] = time()
        S.Tracker:Adopt(s, sender, N(itemID), N(qty))
    end
    Send(Join("A", tid), sender)
end

handlers.A = function(sender, tid)
    S.db.outbox[tid] = nil
end

local function OnAddonMessage(prefix, text, channel, rawSender)
    if issecretvalue and (issecretvalue(prefix) or issecretvalue(text) or issecretvalue(rawSender)) then return end
    if prefix ~= PREFIX or not text or not rawSender then return end
    local fields = { strsplit(SEP, text) }
    local kind = table.remove(fields, 1)
    local sender = S.FullName(table.remove(fields, 1))
    local handler = handlers[kind]
    if not handler or not sender or sender == "" or sender == S:Me() then return end
    S.db.whisper[sender] = rawSender -- this is how the game addresses them
    if kind == "Q" then fields[2], fields[3] = nil, channel == "WHISPER" end
    handler(sender, unpack(fields, 1, 12))
    RetryOutbox(sender)
end

---------------------------------------------------------------------------
-- Hide "No player named X is currently playing" after whispering an offline member.
---------------------------------------------------------------------------

local function SystemFilter(_, _, msg)
    if type(msg) ~= "string" or (issecretvalue and issecretvalue(msg)) or not ERR_CHAT_PLAYER_NOT_FOUND_S then return false end
    for name, t in pairs(recentWhispers) do
        if GetTime() - t > 5 then
            recentWhispers[name] = nil
        elseif msg == ERR_CHAT_PLAYER_NOT_FOUND_S:format(name) or msg == ERR_CHAT_PLAYER_NOT_FOUND_S:format(S.ShortName(name)) then
            return true
        end
    end
    return false
end

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------

local frame = CreateFrame("Frame")
local rosterTimer

local function AnnounceToGroup()
    for _, s in ipairs(S:OpenSessions()) do
        if Mine(s) then
            if s.phase == "collecting" then Comm:SendStart(s) end
            Comm:SendState(s)
        end
    end
end

function Comm:Init()
    C_ChatInfo.RegisterAddonMessagePrefix(PREFIX)
    local R = Enum and Enum.SendAddonMessageResult
    if R then
        for _, key in ipairs({ "AddonMessageThrottle", "ChannelThrottle", "AddOnMessageLockdown", "AddonMessageLockdown" }) do
            if R[key] then RETRY[R[key]] = true end
        end
    end

    local addFilter = ChatFrame_AddMessageEventFilter or (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter)
    if addFilter then addFilter("CHAT_MSG_SYSTEM", SystemFilter) end

    frame:RegisterEvent("CHAT_MSG_ADDON")
    frame:RegisterEvent("GROUP_ROSTER_UPDATE")
    frame:SetScript("OnEvent", function(_, event, ...)
        if event == "CHAT_MSG_ADDON" then
            OnAddonMessage(...)
        elseif event == "GROUP_ROSTER_UPDATE" then
            -- Tell new group members about a running session (once things settle).
            if rosterTimer then rosterTimer:Cancel() end
            rosterTimer = C_Timer.NewTimer(3, AnnounceToGroup)
        end
    end)
    C_Timer.NewTicker(0.2, Flush)

    -- After a login or /reload, catch up with the group.
    C_Timer.After(6, function()
        for _, s in ipairs(S:OpenSessions()) do
            if Mine(s) then Comm:RequestSync(s) end
        end
    end)
end
