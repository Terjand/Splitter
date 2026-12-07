-- Splitter window: a flat, dark, sidebar-based design.
local ADDON_NAME, ns = ...
local S = ns.S

---------------------------------------------------------------------------
-- Style
---------------------------------------------------------------------------

local C = {
    bg          = { 0.069, 0.058, 0.047, 0.97 },
    sidebar     = { 0.048, 0.040, 0.032, 1 },
    line        = { 1, 1, 1, 0.06 },
    text        = { 1, 1, 1, 0.92 },
    dim         = { 1, 1, 1, 0.53 },
    faint       = { 1, 1, 1, 0.38 },
    accent      = { 12 / 255, 210 / 255, 157 / 255 },
    input       = { 0.030, 0.023, 0.018, 0.75 },
    inputLine   = { 1, 1, 1, 0.12 },
    button      = { 0.110, 0.099, 0.089, 0.95 },
    buttonHover = { 0.150, 0.136, 0.122, 1 },
    switchOff   = { 0.267, 0.267, 0.267 },
    danger      = { 1, 0.42, 0.42 },
    good        = { 12 / 255, 210 / 255, 157 / 255, 1 },
    bad         = { 1, 0.48, 0.42, 1 },
    card        = { 0, 0, 0, 0.25 },
}

local WHITE = "Interface\\Buttons\\WHITE8x8"
local CIRCLE_MASK = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local ICON = "Interface\\Icons\\INV_Misc_Coin_02"

local SIDEBAR_W = 190
local WIN_W, WIN_H = 860, 640
local PAD = 28
local CONTENT_W = WIN_W - SIDEBAR_W - PAD * 2

local FONT = "Fonts\\ARIALN.TTF"
local function ResolveFont()
    -- Use EllesmereUI's font when it is installed, through its public API.
    if EllesmereUI and EllesmereUI.GetFontPath then
        local ok, path = pcall(EllesmereUI.GetFontPath)
        if ok and type(path) == "string" and path ~= "" then FONT = path end
    end
end

---------------------------------------------------------------------------
-- Primitive helpers
---------------------------------------------------------------------------

local function Fill(frame, color, layer, sublevel)
    local t = frame:CreateTexture(nil, layer or "BACKGROUND", nil, sublevel or 0)
    t:SetColorTexture(color[1], color[2], color[3], color[4] or 1)
    t:SetAllPoints()
    return t
end

local function Border(frame, color)
    local edges = {}
    local specs = {
        { "TOPLEFT", "TOPRIGHT", false }, { "BOTTOMLEFT", "BOTTOMRIGHT", false },
        { "TOPLEFT", "BOTTOMLEFT", true }, { "TOPRIGHT", "BOTTOMRIGHT", true },
    }
    for i, s in ipairs(specs) do
        local t = frame:CreateTexture(nil, "BORDER")
        t:SetPoint(s[1])
        t:SetPoint(s[2])
        if s[3] then t:SetWidth(1) else t:SetHeight(1) end
        edges[i] = t
    end
    function edges:SetColor(r, g, b, a)
        for i = 1, 4 do self[i]:SetColorTexture(r, g, b, a) end
    end
    edges:SetColor(color[1], color[2], color[3], color[4] or 1)
    return edges
end

local function Text(parent, size, color, layer)
    local fs = parent:CreateFontString(nil, layer or "OVERLAY")
    fs:SetFont(FONT, size, "")
    fs:SetShadowColor(0, 0, 0, 0.8)
    fs:SetShadowOffset(1, -1)
    fs:SetTextColor(color[1], color[2], color[3], color[4] or 1)
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    return fs
end

local function Circle(parent, layer, size)
    local t = parent:CreateTexture(nil, layer)
    t:SetTexture(WHITE)
    t:SetSize(size, size)
    local mask = parent:CreateMaskTexture()
    mask:SetTexture(CIRCLE_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    mask:SetAllPoints(t)
    t:AddMaskTexture(mask)
    return t
end

local function AccentGlow(parent)
    local t = parent:CreateTexture(nil, "BACKGROUND", nil, 2)
    t:SetTexture(WHITE)
    t:SetGradient("HORIZONTAL",
        CreateColor(C.accent[1], C.accent[2], C.accent[3], 0.16),
        CreateColor(C.accent[1], C.accent[2], C.accent[3], 0))
    return t
end

---------------------------------------------------------------------------
-- Widgets
---------------------------------------------------------------------------

-- Pill switch with a sliding knob.
local function Switch(parent, onChange)
    local W, H, KNOB = 38, 20, 14
    local s = CreateFrame("Button", nil, parent)
    s:SetSize(W, H)

    local left = Circle(s, "ARTWORK", H); left:SetPoint("LEFT")
    local right = Circle(s, "ARTWORK", H); right:SetPoint("RIGHT")
    local mid = s:CreateTexture(nil, "ARTWORK")
    mid:SetTexture(WHITE)
    mid:SetPoint("TOPLEFT", H / 2, 0)
    mid:SetPoint("BOTTOMRIGHT", -H / 2, 0)
    local knob = Circle(s, "OVERLAY", KNOB)

    s.pos, s.target, s.value = 0, 0, false

    local function Apply()
        local p = s.pos
        local r = C.switchOff[1] + (C.accent[1] - C.switchOff[1]) * p
        local g = C.switchOff[2] + (C.accent[2] - C.switchOff[2]) * p
        local b = C.switchOff[3] + (C.accent[3] - C.switchOff[3]) * p
        local a = 0.65 + 0.15 * p
        left:SetVertexColor(r, g, b, a)
        right:SetVertexColor(r, g, b, a)
        mid:SetVertexColor(r, g, b, a)
        knob:SetVertexColor(1, 1, 1, 0.5 + 0.5 * p)
        knob:ClearAllPoints()
        knob:SetPoint("LEFT", 3 + p * (W - KNOB - 6), 0)
    end

    local function Animate(self, elapsed)
        local step = elapsed * 8
        if self.pos < self.target then
            self.pos = math.min(self.target, self.pos + step)
        else
            self.pos = math.max(self.target, self.pos - step)
        end
        Apply()
        if self.pos == self.target then self:SetScript("OnUpdate", nil) end
    end

    function s:SetValue(v, instant)
        v = v and true or false
        if v == self.value then return end -- keep a running slide animation
        self.value = v
        self.target = self.value and 1 or 0
        if instant then
            self.pos = self.target
            self:SetScript("OnUpdate", nil)
            Apply()
        else
            self:SetScript("OnUpdate", Animate)
        end
    end

    s:SetScript("OnClick", function(self)
        self:SetValue(not self.value)
        onChange(self.value)
    end)
    Apply()
    return s
end

-- A full-width settings row: label, optional description, switch on the right.
local function ToggleRow(parent, y, index, label, desc, getter, setter)
    local h = desc and 52 or 40
    local row = CreateFrame("Button", nil, parent)
    row:SetPoint("TOPLEFT", 0, y)
    row:SetSize(CONTENT_W, h)
    Fill(row, { 0, 0, 0, (index % 2 == 1) and 0.12 or 0.22 })
    local hover = Fill(row, { 1, 1, 1, 0.03 }, "BACKGROUND", 1)
    hover:Hide()

    local lbl = Text(row, 14, C.text)
    lbl:SetText(label)
    if desc then
        lbl:SetPoint("TOPLEFT", 16, -10)
        local d = Text(row, 12, C.dim)
        d:SetPoint("TOPLEFT", lbl, "BOTTOMLEFT", 0, -5)
        d:SetPoint("RIGHT", -80, 0)
        d:SetText(desc)
    else
        lbl:SetPoint("LEFT", 16, 0)
    end

    local sw = Switch(row, setter)
    sw:SetPoint("RIGHT", -16, 0)

    row:SetScript("OnClick", function() sw:Click() end)
    row:SetScript("OnEnter", function() hover:Show() end)
    row:SetScript("OnLeave", function() hover:Hide() end)
    row.Refresh = function() sw:SetValue(getter(), true) end
    return row, h
end

local function SectionHeader(parent, text, y)
    local fs = Text(parent, 11, C.faint)
    fs:SetPoint("TOPLEFT", 0, y)
    fs:SetText(text:upper())
    local line = parent:CreateTexture(nil, "BACKGROUND")
    line:SetColorTexture(C.line[1], C.line[2], C.line[3], C.line[4])
    line:SetHeight(1)
    line:SetPoint("LEFT", fs, "RIGHT", 10, 0)
    line:SetPoint("RIGHT", parent, "RIGHT", 0, 0)
    return fs, 26
end

local function FieldLabel(parent, x, y, label, hint)
    local lbl = Text(parent, 13, C.text)
    lbl:SetPoint("TOPLEFT", x, y)
    lbl:SetText(label)
    if hint then
        local h = Text(parent, 12, C.faint)
        h:SetPoint("LEFT", lbl, "RIGHT", 8, 0)
        h:SetText(hint)
    end
    return lbl
end

-- Single-line text input with a label above it.
local function Input(parent, x, y, width, label, hint, getter, setter, placeholder)
    local lbl = FieldLabel(parent, x, y, label, hint)

    local box = CreateFrame("Frame", nil, parent)
    box:SetPoint("TOPLEFT", lbl, "BOTTOMLEFT", 0, -6)
    box:SetSize(width, 28)
    Fill(box, C.input)
    local border = Border(box, C.inputLine)

    local eb = CreateFrame("EditBox", nil, box)
    eb:SetPoint("TOPLEFT", 10, 0)
    eb:SetPoint("BOTTOMRIGHT", -10, 0)
    eb:SetFont(FONT, 13, "")
    eb:SetTextColor(C.text[1], C.text[2], C.text[3], C.text[4])
    eb:SetAutoFocus(false)

    local ph = Text(box, 13, C.faint)
    ph:SetPoint("LEFT", 10, 0)
    ph:SetText(placeholder or "")

    local function UpdatePlaceholder()
        ph:SetShown(eb:GetText() == "" and not eb:HasFocus())
    end

    eb:SetScript("OnEscapePressed", eb.ClearFocus)
    eb:SetScript("OnEnterPressed", eb.ClearFocus)
    eb:SetScript("OnEditFocusGained", function()
        border:SetColor(C.accent[1], C.accent[2], C.accent[3], 0.8)
        UpdatePlaceholder()
    end)
    eb:SetScript("OnEditFocusLost", function()
        border:SetColor(C.inputLine[1], C.inputLine[2], C.inputLine[3], C.inputLine[4])
        UpdatePlaceholder()
    end)
    eb:SetScript("OnTextChanged", function(self, userInput)
        UpdatePlaceholder()
        if userInput and setter then setter(self:GetText()) end
    end)
    box:EnableMouse(true)
    box:SetScript("OnMouseDown", function() eb:SetFocus() end)

    eb.Refresh = function()
        if getter then
            eb:SetText(getter() or "")
            eb:SetCursorPosition(0)
        end
        UpdatePlaceholder()
    end
    eb.label = lbl
    eb.box = box
    return eb
end

local function Btn(parent, text, width, onClick, primary)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(width, 28)
    local base = primary and { C.accent[1], C.accent[2], C.accent[3], 0.85 } or C.button
    local hoverC = primary and { C.accent[1], C.accent[2], C.accent[3], 1 } or C.buttonHover
    local bg = Fill(b, base)
    Border(b, primary and { C.accent[1], C.accent[2], C.accent[3], 1 } or { 1, 1, 1, 0.08 })
    local fs = Text(b, 13, primary and { 0.04, 0.04, 0.04, 1 } or C.text)
    if primary then fs:SetShadowOffset(0, 0) end
    fs:SetPoint("CENTER")
    fs:SetJustifyH("CENTER")
    fs:SetText(text)
    b.label = fs
    b:SetScript("OnEnter", function(self)
        if self:IsEnabled() then bg:SetColorTexture(hoverC[1], hoverC[2], hoverC[3], hoverC[4] or 1) end
        if self.dangerHover and self:IsEnabled() then fs:SetTextColor(C.danger[1], C.danger[2], C.danger[3]) end
    end)
    b:SetScript("OnLeave", function()
        bg:SetColorTexture(base[1], base[2], base[3], base[4] or 1)
        if b.dangerHover then fs:SetTextColor(C.text[1], C.text[2], C.text[3], C.text[4]) end
    end)
    b:SetScript("OnClick", onClick)
    function b:SetActive(on)
        self:SetEnabled(on)
        self:SetAlpha(on and 1 or 0.4)
    end
    return b
end

-- Segmented control: a row of options where exactly one is selected.
local function Segmented(parent, x, y, width, options, onSelect)
    local box = CreateFrame("Frame", nil, parent)
    box:SetPoint("TOPLEFT", x, y)
    box:SetSize(width, 30)
    Fill(box, C.input)
    Border(box, C.inputLine)

    local segW = width / #options
    local segs = {}
    for i, opt in ipairs(options) do
        local s = CreateFrame("Button", nil, box)
        s:SetPoint("TOPLEFT", (i - 1) * segW + 2, -2)
        s:SetSize(segW - 4, 26)
        s.bg = Fill(s, { C.accent[1], C.accent[2], C.accent[3], 0.85 })
        s.text = Text(s, 13, C.dim)
        s.text:SetPoint("CENTER")
        s.text:SetJustifyH("CENTER")
        s.text:SetText(opt.label)
        s.value = opt.value
        s:SetScript("OnClick", function() onSelect(opt.value) end)
        s:SetScript("OnEnter", function(self) if not self.selected then self.text:SetTextColor(1, 1, 1, 0.92) end end)
        s:SetScript("OnLeave", function(self) if not self.selected then self.text:SetTextColor(C.dim[1], C.dim[2], C.dim[3], C.dim[4]) end end)
        segs[i] = s
    end

    function box:SetValue(value)
        for _, s in ipairs(segs) do
            s.selected = (s.value == value)
            s.bg:SetShown(s.selected)
            if s.selected then
                s.text:SetTextColor(0.04, 0.04, 0.04, 1)
                s.text:SetShadowOffset(0, 0)
            else
                s.text:SetTextColor(C.dim[1], C.dim[2], C.dim[3], C.dim[4])
                s.text:SetShadowOffset(1, -1)
            end
        end
    end
    return box
end
-- Plain text button used for small icon-like actions ("<", ">").
local function SmallBtn(parent, text, onClick)
    local b = Btn(parent, text, 28, onClick)
    return b
end

-- "12g 50s", "12.5" (gold) or "12g" -> copper. nil if it cannot be read.
local function ParseMoney(str)
    str = (str or ""):lower():gsub(",", ""):gsub("%s+", "")
    if str == "" then return nil end
    local n = tonumber(str)
    if n then return math.floor(n * 10000 + 0.5) end
    local total, found = 0, false
    for num, unit in str:gmatch("(%d+%.?%d*)([gsc])") do
        found = true
        local v = tonumber(num) or 0
        total = total + v * ((unit == "g" and 10000) or (unit == "s" and 100) or 1)
    end
    return found and math.floor(total + 0.5) or nil
end

-- A scrolling list inside a dark box. SetData(n, update) shows n rows, update(row, i).
local function List(parent, y, height, rowH, createRow, emptyText)
    local box = CreateFrame("Frame", nil, parent)
    box:SetPoint("TOPLEFT", 0, y)
    box:SetSize(CONTENT_W, height)
    Fill(box, { 0, 0, 0, 0.25 })
    Border(box, C.line)

    local scroll = CreateFrame("ScrollFrame", nil, box)
    scroll:SetPoint("TOPLEFT", 1, -1)
    scroll:SetPoint("BOTTOMRIGHT", -1, 1)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(CONTENT_W - 2, 1)
    scroll:SetScrollChild(child)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(self, delta)
        local maxScroll = math.max(0, child:GetHeight() - self:GetHeight())
        self:SetVerticalScroll(math.max(0, math.min(maxScroll, self:GetVerticalScroll() - delta * rowH)))
    end)

    local empty = Text(box, 13, C.faint)
    empty:SetPoint("CENTER")
    empty:SetText(emptyText or "")

    local rows = {}
    function box:SetData(n, update)
        for i = 1, n do
            local r = rows[i]
            if not r then
                r = createRow(child, i)
                r:SetSize(CONTENT_W - 2, rowH)
                r:SetPoint("TOPLEFT", 0, -(i - 1) * rowH)
                rows[i] = r
            end
            update(r, i)
            r:Show()
        end
        for i = n + 1, #rows do rows[i]:Hide() end
        child:SetHeight(math.max(1, n * rowH))
        empty:SetShown(n == 0)
        local maxScroll = math.max(0, n * rowH - scroll:GetHeight())
        if scroll:GetVerticalScroll() > maxScroll then scroll:SetVerticalScroll(maxScroll) end
    end
    function box:SetEmptyText(t) empty:SetText(t) end
    return box
end

-- Row with a stripe, hover and an optional "selected" look.
local function BaseRow(parent, i, clickable)
    local r = CreateFrame(clickable and "Button" or "Frame", nil, parent)
    Fill(r, { 0, 0, 0, (i % 2 == 1) and 0.1 or 0.2 })
    r.hover = Fill(r, { 1, 1, 1, 0.03 }, "BACKGROUND", 1)
    r.hover:Hide()
    r.glow = AccentGlow(r)
    r.glow:SetAllPoints()
    r.glow:Hide()
    r.bar = r:CreateTexture(nil, "ARTWORK")
    r.bar:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
    r.bar:SetPoint("TOPLEFT")
    r.bar:SetPoint("BOTTOMLEFT")
    r.bar:SetWidth(2)
    r.bar:Hide()
    r:EnableMouse(true)
    r:SetScript("OnEnter", function(self) self.hover:Show() end)
    r:SetScript("OnLeave", function(self) self.hover:Hide() end)
    function r:SetSelected(on)
        self.glow:SetShown(on)
        self.bar:SetShown(on)
    end
    return r
end

-- Small dark card with a caption and a big value.
local function Card(parent, x, y, w, caption)
    local f = CreateFrame("Frame", nil, parent)
    f:SetPoint("TOPLEFT", x, y)
    f:SetSize(w, 60)
    Fill(f, C.card)
    Border(f, C.line)
    local cap = Text(f, 11, C.faint)
    cap:SetPoint("TOPLEFT", 14, -11)
    cap:SetText(caption:upper())
    f.value = Text(f, 18, C.text)
    f.value:SetPoint("TOPLEFT", cap, "BOTTOMLEFT", 0, -7)
    f.value:SetPoint("RIGHT", -10, 0)
    return f
end

-- Small rounded label ("Looting", "Selling", "Closed").
local function Pill(parent)
    local p = CreateFrame("Frame", nil, parent)
    p:SetSize(70, 20)
    p.bg = p:CreateTexture(nil, "BACKGROUND")
    p.bg:SetAllPoints()
    p.bg:SetTexture(WHITE)
    p.text = Text(p, 11, C.text)
    p.text:SetPoint("CENTER")
    p.text:SetJustifyH("CENTER")
    function p:Set(label, color, filled)
        self.text:SetText(label:upper())
        self:SetWidth(self.text:GetStringWidth() + 20)
        if filled then
            self.bg:SetVertexColor(color[1], color[2], color[3], 0.85)
            self.text:SetTextColor(0.04, 0.04, 0.04, 1)
            self.text:SetShadowOffset(0, 0)
        else
            self.bg:SetVertexColor(color[1], color[2], color[3], 0.15)
            self.text:SetTextColor(color[1], color[2], color[3], 1)
            self.text:SetShadowOffset(1, -1)
        end
    end
    return p
end

local function Colorize(text, color)
    return string.format("|cff%02x%02x%02x%s|r", color[1] * 255, color[2] * 255, color[3] * 255, text)
end

local function ClassColored(full)
    local name = S.ShortName(full)
    local info = S.db.chars[full]
    local class = info and info.class
    if not class then
        local unit = S.UnitFor(full)
        if unit then class = select(2, UnitClass(unit)) end
    end
    local color = class and RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
    if color then return string.format("|c%s%s|r", color.colorStr, name) end
    return name
end

local PHASE_COLORS = {
    collecting = { C.accent[1], C.accent[2], C.accent[3] },
    selling = { 1, 0.78, 0.30 },
    closed = { 0.6, 0.6, 0.6 },
}

---------------------------------------------------------------------------
-- Window state
---------------------------------------------------------------------------

local frame
local pages = {}
local navButtons = {}
local refreshers = {}
local currentPage = "session"
local selectedItem

local function AddRefresher(fn) refreshers[#refreshers + 1] = fn end

local function Selected()
    return S:Get(S.selected)
end

local function ShowPage(key)
    currentPage = key
    for k, page in pairs(pages) do page:SetShown(k == key) end
    for _, b in ipairs(navButtons) do b:SetActive(b.key == key) end
    S:RefreshUI()
end

local function NewPage(key, title, subtitle)
    local page = CreateFrame("Frame", nil, frame.content)
    page:SetAllPoints()
    page:Hide()
    page.title = Text(page, 20, C.text)
    page.title:SetPoint("TOPLEFT", PAD, -24)
    page.title:SetText(title)
    page.subtitle = Text(page, 13, C.dim)
    page.subtitle:SetPoint("TOPLEFT", PAD, -52)
    page.subtitle:SetPoint("RIGHT", -PAD, 0)
    page.subtitle:SetText(subtitle or "")
    local body = CreateFrame("Frame", nil, page)
    body:SetPoint("TOPLEFT", PAD, -86)
    body:SetPoint("BOTTOMRIGHT", -PAD, PAD)
    pages[key] = page
    return body, page
end

local function SessionSubtitle(s)
    if not s then return "No session selected." end
    local parts = { s.name }
    parts[#parts + 1] = "started " .. date("%d %b %H:%M", s.started or time())
    if s.leader then parts[#parts + 1] = "by " .. S.ShortName(s.leader) end
    return table.concat(parts, "  ·  ")
end

---------------------------------------------------------------------------
-- Popups
---------------------------------------------------------------------------

StaticPopupDialogs["SPLITTER_START"] = {
    text = "Start a Splitter session for your group.\nName it (optional):",
    button1 = START or "Start",
    button2 = CANCEL or "Cancel",
    hasEditBox = true,
    maxLetters = 60,
    OnShow = function(self)
        local eb = self.editBox or self.EditBox
        if eb then
            eb:SetText(GetRealZoneText and GetRealZoneText() or "")
            eb:HighlightText()
        end
    end,
    OnAccept = function(self)
        local eb = self.editBox or self.EditBox
        S:StartSession(eb and eb:GetText() or "")
    end,
    EditBoxOnEnterPressed = function(self)
        local parent = self:GetParent()
        S:StartSession(self:GetText())
        parent:Hide()
    end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

StaticPopupDialogs["SPLITTER_CONFIRM"] = {
    text = "%s",
    button1 = YES or "Yes",
    button2 = NO or "No",
    OnAccept = function(self, data)
        data = data or self.data
        if data and data.fn then data.fn() end
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
}

local function Confirm(text, fn)
    StaticPopup_Show("SPLITTER_CONFIRM", text, nil, { fn = fn })
end

---------------------------------------------------------------------------
-- Session page
---------------------------------------------------------------------------

local MEMBER_ROW, PAYOUT_ROW = 26, 24
local COLS = { { "Member", 0, 180 }, { "Made", 190, 110 }, { "Share", 305, 110 }, { "Balance", 420, 100 }, { "Status", 525, 80 } }

local function BuildSessionPage()
    local body, page = NewPage("session", "Session")
    local pill = Pill(page)
    pill:SetPoint("LEFT", page.title, "RIGHT", 12, 0)

    -- Actions
    local startBtn = Btn(body, "Start session", 128, function() StaticPopup_Show("SPLITTER_START") end, true)
    startBtn:SetPoint("TOPLEFT", 0, 0)
    local endBtn = Btn(body, "End looting", 110, function()
        local s = Selected()
        if s then
            Confirm("End looting for " .. s.name .. " for the whole group?\n\nNew loot stops counting. Selling the loot you already have still counts.",
                function() S:EndLooting(s.id) end)
        end
    end)
    endBtn:SetPoint("LEFT", startBtn, "RIGHT", 8, 0)
    local doneBtn = Btn(body, "I'm done selling", 128, function()
        local s = Selected()
        if s then S:SetDone(s.id, not s.members[s.mine].done) end
    end)
    doneBtn:SetPoint("LEFT", endBtn, "RIGHT", 8, 0)
    local closeBtn = Btn(body, "Close", 70, function()
        local s = Selected()
        if not s then return end
        local waiting = 0
        for name, m in pairs(s.members) do if not m.done and name ~= s.mine then waiting = waiting + 1 end end
        local text = "Close " .. s.name .. "?\n\nThe split is saved in History and nothing changes after this."
        if waiting > 0 then text = text .. "\n\n" .. waiting .. " member(s) are not done selling yet." end
        Confirm(text, function() S:CloseSession(s.id) end)
    end)
    closeBtn:SetPoint("LEFT", doneBtn, "RIGHT", 8, 0)
    closeBtn.dangerHover = true

    local nextBtn = SmallBtn(body, ">", function()
        local list = S:SortedSessions()
        for i, s in ipairs(list) do
            if s.id == S.selected and list[i - 1] then S.selected = list[i - 1].id; break end
        end
        S:RefreshUI()
    end)
    nextBtn:SetPoint("TOPRIGHT", 0, 0)
    local prevBtn = SmallBtn(body, "<", function()
        local list = S:SortedSessions()
        for i, s in ipairs(list) do
            if s.id == S.selected and list[i + 1] then S.selected = list[i + 1].id; break end
        end
        S:RefreshUI()
    end)
    prevBtn:SetPoint("RIGHT", nextBtn, "LEFT", -6, 0)

    -- Cards
    local gap = 12
    local cw = (CONTENT_W - gap * 2) / 3
    local totalCard = Card(body, 0, -44, cw, "Total made")
    local shareCard = Card(body, cw + gap, -44, cw, "Each person's share")
    local youCard = Card(body, (cw + gap) * 2, -44, cw, "You")

    -- Member table
    local header = CreateFrame("Frame", nil, body)
    header:SetPoint("TOPLEFT", 0, -118)
    header:SetSize(CONTENT_W, 20)
    for _, col in ipairs(COLS) do
        local t = Text(header, 11, C.faint)
        t:SetPoint("LEFT", 14 + col[2], 0)
        t:SetText(col[1]:upper())
    end

    local members = List(body, -140, MEMBER_ROW * 7 + 2, MEMBER_ROW, function(parent, i)
        local r = BaseRow(parent, i)
        r.cols = {}
        for c, col in ipairs(COLS) do
            local t = Text(r, 13, c == 1 and C.text or C.dim)
            t:SetPoint("LEFT", 14 + col[2], 0)
            t:SetWidth(col[3])
            r.cols[c] = t
        end
        r:SetScript("OnEnter", function(self)
            self.hover:Show()
            if not self.data then return end
            local m = self.data
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(ClassColored(m.name))
            GameTooltip:AddDoubleLine("Looted gold", S.Money(m.loot), 0.8, 0.8, 0.8, 1, 1, 1)
            GameTooltip:AddDoubleLine("Sold to vendors", S.Money(m.vendor), 0.8, 0.8, 0.8, 1, 1, 1)
            GameTooltip:AddDoubleLine("Sold on the auction house", S.Money(m.ah), 0.8, 0.8, 0.8, 1, 1, 1)
            GameTooltip:AddDoubleLine("Sold by trade", S.Money(m.trade), 0.8, 0.8, 0.8, 1, 1, 1)
            GameTooltip:AddDoubleLine("Kept (agreed value)", S.Money(m.kept), 0.8, 0.8, 0.8, 1, 1, 1)
            local unsoldLabel = S.db.countUnsold and "Not sold yet (vendor value)" or "Not sold yet (not counted)"
            GameTooltip:AddDoubleLine(unsoldLabel, S.Money(m.unsold), 0.8, 0.8, 0.8, 1, 1, 1)
            GameTooltip:AddDoubleLine("Items still to sell", tostring(m.pending or 0), 0.8, 0.8, 0.8, 1, 1, 1)
            if (m.rev or 0) == 0 and m.name ~= Selected().mine then
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine("No numbers received from this member yet.", 1, 0.5, 0.4, true)
            end
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function(self) self.hover:Hide(); GameTooltip:Hide() end)
        return r
    end, "No members yet.")

    -- Payouts
    local payHeader = SectionHeader(body, "Who pays whom", -340)
    local payouts = List(body, -364, PAYOUT_ROW * 4 + 2, PAYOUT_ROW, function(parent, i)
        local r = BaseRow(parent, i)
        r.text = Text(r, 13, C.text)
        r.text:SetPoint("LEFT", 14, 0)
        r.amount = Text(r, 13, C.text)
        r.amount:SetPoint("RIGHT", -14, 0)
        r.amount:SetJustifyH("RIGHT")
        return r
    end, "Nobody owes anyone anything yet.")

    local postBtn = Btn(body, "Post to group chat", 150, function() S:PostSplit(Selected()) end)
    postBtn:SetPoint("TOPLEFT", 0, -470)
    local syncBtn = Btn(body, "Sync now", 100, function()
        local s = Selected()
        if s then S.Comm:RequestSync(s, true) end
    end)
    syncBtn:SetPoint("LEFT", postBtn, "RIGHT", 8, 0)
    local hint = Text(body, 12, C.faint)
    hint:SetPoint("LEFT", syncBtn, "RIGHT", 14, 0)
    hint:SetPoint("RIGHT", 0, 0)

    AddRefresher(function()
        local s = Selected()
        local collecting = S:Collecting()
        page.subtitle:SetText(s and SessionSubtitle(s) or "Start a session when your group begins. Everyone with Splitter can join.")
        pill:SetShown(s ~= nil)
        if s then pill:Set(S.PHASE_LABELS[s.phase], PHASE_COLORS[s.phase], s.phase == "collecting") end

        startBtn:SetActive(true)
        endBtn:SetActive(s and s.phase == "collecting" or false)
        doneBtn:SetActive(s and s.phase == "selling" or false)
        closeBtn:SetActive(s and s.phase ~= "closed" or false)
        local mine = s and s.members[s.mine]
        doneBtn.label:SetText(mine and mine.done and "Not done yet" or "I'm done selling")
        postBtn:SetActive(s ~= nil and IsInGroup())
        syncBtn:SetActive(s ~= nil and s.phase ~= "closed")

        local list = S:SortedSessions()
        local idx
        for i, x in ipairs(list) do if x.id == S.selected then idx = i end end
        prevBtn:SetActive(idx ~= nil and idx < #list)
        nextBtn:SetActive(idx ~= nil and idx > 1)

        if not s then
            totalCard.value:SetText("-")
            shareCard.value:SetText("-")
            youCard.value:SetText("-")
            members:SetData(0, function() end)
            payouts:SetData(0, function() end)
            hint:SetText("")
            return
        end

        local split = (s.phase == "closed" and s.final) or S:ComputeSplit(s)
        totalCard.value:SetText(S.Money(split.total))
        shareCard.value:SetText(S.Money(split.share or 0))
        local myRow
        for _, r in ipairs(split.rows) do if r.name == s.mine then myRow = r end end
        if not myRow or myRow.balance == 0 then
            youCard.value:SetText("Even")
        elseif myRow.balance > 0 then
            youCard.value:SetText(Colorize("Pay ", C.bad) .. S.Money(myRow.balance))
        else
            youCard.value:SetText(Colorize("Get ", C.good) .. S.Money(-myRow.balance))
        end

        members:SetData(#split.rows, function(r, i)
            local row = split.rows[i]
            local m = s.members[row.name] or { name = row.name }
            r.data = m
            r.cols[1]:SetText(ClassColored(row.name) .. (row.name == s.mine and Colorize("  (you)", C.faint) or ""))
            r.cols[2]:SetText(S.Money(row.made))
            r.cols[3]:SetText(S.Money(row.share))
            if row.balance > 0 then
                r.cols[4]:SetText(Colorize("pays ", C.bad) .. S.Money(row.balance))
            elseif row.balance < 0 then
                r.cols[4]:SetText(Colorize("gets ", C.good) .. S.Money(-row.balance))
            else
                r.cols[4]:SetText("even")
            end
            local status
            if s.phase == "closed" then
                status = "closed"
            elseif (m.rev or 0) == 0 and row.name ~= s.mine then
                status = Colorize("no data", C.bad)
            elseif s.phase == "collecting" then
                status = "looting"
            elseif row.done then
                status = Colorize("done", C.good)
            else
                status = (row.pending or 0) > 0 and (row.pending .. " to sell") or "selling"
            end
            r.cols[5]:SetText(status)
        end)

        payouts:SetData(#split.transfers, function(r, i)
            local t = split.transfers[i]
            r.text:SetText(ClassColored(t.from) .. Colorize("  pays  ", C.faint) .. ClassColored(t.to))
            r.amount:SetText(S.Money(t.amount))
        end)

        if s.phase == "collecting" then
            hint:SetText("Loot and gold you get now count toward the split.")
        elseif s.phase == "selling" then
            hint:SetText("Looting is over. Sales of the loot still count.")
        else
            hint:SetText("Final numbers from " .. date("%d %b %H:%M", s.closed or time()) .. ".")
        end
    end)
end

---------------------------------------------------------------------------
-- Items page
---------------------------------------------------------------------------

local ITEM_ROW = 30

local function MyItems(s, filter)
    local list = {}
    if not s then return list end
    for _, rec in ipairs(s.items) do
        if rec.member == s.mine or rec.holder == S:Me() then
            local pending = S.ItemPending(rec) > 0 and not rec.excluded
            if filter == "all" or (filter == "pending" and pending) or (filter == "done" and not pending) then
                list[#list + 1] = rec
            end
        end
    end
    table.sort(list, function(a, b)
        local pa, pb = S.ItemPending(a) > 0, S.ItemPending(b) > 0
        if pa ~= pb then return pa end
        return (a.name or "") < (b.name or "")
    end)
    return list
end

local function ItemStatus(rec)
    if rec.excluded then return Colorize("not counted", C.faint) end
    local parts = {}
    local pending = S.ItemPending(rec)
    if rec.held > 0 then parts[#parts + 1] = rec.held .. " to sell" end
    if (rec.onAH or 0) > 0 then
        local price, known = S.Tracker.Auctions.ListedPrice(rec)
        parts[#parts + 1] = rec.onAH .. " on AH" .. ((known and price > 0) and (" for " .. S.Money(price, true)) or "")
    end
    if (rec.inMail or 0) > 0 then parts[#parts + 1] = rec.inMail .. " off the AH, result in mail" end
    if (rec.ahPending or 0) > 0 then parts[#parts + 1] = rec.ahPending .. " sold, gold in mail" end
    if (rec.stored or 0) > 0 then parts[#parts + 1] = rec.stored .. " in bank" end
    local sold = (rec.vendorQty or 0) + (rec.ahQty or 0) + (rec.tradeQty or 0)
    if sold > 0 then parts[#parts + 1] = sold .. " sold" end
    if (rec.keptQty or 0) > 0 then parts[#parts + 1] = rec.keptQty .. " kept" end
    if (rec.usedQty or 0) > 0 then parts[#parts + 1] = rec.usedQty .. " used up" end
    if (rec.gaveQty or 0) > 0 then parts[#parts + 1] = rec.gaveQty .. " given away" end
    if (rec.transferQty or 0) > 0 then parts[#parts + 1] = rec.transferQty .. " passed on" end
    if rec.holder ~= S:Me() then parts[#parts + 1] = "on " .. S.ShortName(rec.holder) end
    local text = table.concat(parts, "  ·  ")
    if pending == 0 then text = Colorize(text ~= "" and text or "done", C.faint) end
    return text
end

local function BuildItemsPage()
    local body, page = NewPage("items", "My loot")

    local filterLbl = Text(body, 12, C.faint)
    filterLbl:SetPoint("TOPLEFT", 0, -9)
    filterLbl:SetText("SHOW")
    local filter = Segmented(body, 50, 0, 330, {
        { label = "All", value = "all" }, { label = "Still to sell", value = "pending" }, { label = "Done", value = "done" },
    }, function(v) S.db.itemFilter = v; S:RefreshUI() end)

    local items = List(body, -40, ITEM_ROW * 6 + 2, ITEM_ROW, function(parent, i)
        local r = BaseRow(parent, i, true)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetSize(20, 20)
        r.icon:SetPoint("LEFT", 12, 0)
        r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        r.name = Text(r, 13, C.text)
        r.name:SetPoint("LEFT", r.icon, "RIGHT", 10, 0)
        r.name:SetWidth(230)
        r.status = Text(r, 12, C.dim)
        r.status:SetPoint("LEFT", 280, 0)
        r.status:SetWidth(200)
        r.gold = Text(r, 13, C.text)
        r.gold:SetPoint("RIGHT", -12, 0)
        r.gold:SetJustifyH("RIGHT")
        r:SetScript("OnClick", function(self)
            selectedItem = self.rec
            S:RefreshUI()
        end)
        r:SetScript("OnEnter", function(self)
            self.hover:Show()
            if self.rec and self.rec.link then
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetHyperlink(self.rec.link)
                GameTooltip:Show()
            end
        end)
        r:SetScript("OnLeave", function(self) self.hover:Hide(); GameTooltip:Hide() end)
        return r
    end, "No items here.")

    -- Details of the selected item
    local detail = CreateFrame("Frame", nil, body)
    detail:SetPoint("TOPLEFT", 0, -232)
    detail:SetSize(CONTENT_W, 290)

    local dIcon = detail:CreateTexture(nil, "ARTWORK")
    dIcon:SetSize(32, 32)
    dIcon:SetPoint("TOPLEFT", 0, -2)
    dIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    local dName = Text(detail, 16, C.text)
    dName:SetPoint("TOPLEFT", dIcon, "TOPRIGHT", 12, 0)
    dName:SetPoint("RIGHT", -10, 0)
    local dSub = Text(detail, 12, C.dim)
    dSub:SetPoint("TOPLEFT", dName, "BOTTOMLEFT", 0, -5)
    dSub:SetPoint("RIGHT", -10, 0)

    local LEFT_W = 300
    local lines = {}
    for i = 1, 8 do
        local l = Text(detail, 12, C.dim)
        l:SetPoint("TOPLEFT", 0, -46 - (i - 1) * 17)
        l:SetWidth(LEFT_W)
        local v = Text(detail, 12, C.text)
        v:SetPoint("TOPRIGHT", detail, "TOPLEFT", LEFT_W, -46 - (i - 1) * 17)
        v:SetJustifyH("RIGHT")
        lines[i] = { l, v }
    end

    local logTitle = Text(detail, 11, C.faint)
    logTitle:SetPoint("TOPLEFT", 0, -192)
    logTitle:SetText("HISTORY")
    local logLines = {}
    for i = 1, 4 do
        local l = Text(detail, 12, C.dim)
        l:SetPoint("TOPLEFT", 0, -210 - (i - 1) * 17)
        l:SetPoint("RIGHT", detail, "LEFT", LEFT_W + 40, 0)
        logLines[i] = l
    end

    -- Actions (right column)
    local AX = LEFT_W + 50
    local AW = CONTENT_W - AX
    local actTitle = Text(detail, 11, C.faint)
    actTitle:SetPoint("TOPLEFT", AX, -46)
    actTitle:SetText("SET A VALUE")
    local actDesc = Text(detail, 12, C.dim)
    actDesc:SetPoint("TOPLEFT", AX, -64)
    actDesc:SetWidth(AW)
    actDesc:SetWordWrap(true)
    actDesc:SetText("Keep what is left at a value the group agrees on, or enter an auction sale Splitter missed.")
    local valueInput = Input(detail, AX, -104, AW, "Value", "e.g. 120g 50s", nil, nil, "0g")
    local keepBtn = Btn(detail, "Keep the rest", 130, function()
        local s, rec = Selected(), selectedItem
        local value = ParseMoney(valueInput:GetText())
        if not s or not rec then return end
        if not value then S.Print("type a value, for example 120g 50s.") return end
        S.Tracker:Keep(s, rec, value)
        valueInput:SetText("")
    end, true)
    keepBtn:SetPoint("TOPLEFT", AX, -160)
    local ahBtn = Btn(detail, "Sold on AH", 110, function()
        local s, rec = Selected(), selectedItem
        local value = ParseMoney(valueInput:GetText())
        if not s or not rec then return end
        if not value then S.Print("type what it sold for in total, for example 120g 50s.") return end
        S.Tracker:MarkAHSold(s, rec, value)
        valueInput:SetText("")
    end)
    ahBtn:SetPoint("LEFT", keepBtn, "RIGHT", 8, 0)

    local exTitle = Text(detail, 11, C.faint)
    exTitle:SetPoint("TOPLEFT", AX, -204)
    exTitle:SetText("NOT LOOT?")
    local excludeBtn = Btn(detail, "Don't count this item", 170, function()
        local s, rec = Selected(), selectedItem
        if s and rec then S.Tracker:SetExcluded(s, rec, not rec.excluded) end
    end)
    excludeBtn:SetPoint("TOPLEFT", AX, -222)
    excludeBtn.dangerHover = true

    local noSel = Text(detail, 13, C.faint)
    noSel:SetPoint("TOP", 0, -100)
    noSel:SetText("Select an item to see what happened to it.")

    local detailParts = { dIcon, dName, dSub, logTitle, actTitle, actDesc, valueInput.label, valueInput.box, keepBtn, ahBtn, exTitle, excludeBtn }

    AddRefresher(function()
        local s = Selected()
        page.subtitle:SetText(s and (s.name .. "  ·  everything you looted, and what happened to it") or "No session selected.")
        S.db.itemFilter = S.db.itemFilter or "all"
        filter:SetValue(S.db.itemFilter)
        local list = MyItems(s, S.db.itemFilter)
        local found = false
        for _, rec in ipairs(list) do if rec == selectedItem then found = true end end
        if not found then selectedItem = nil end

        items:SetData(#list, function(r, i)
            local rec = list[i]
            r.rec = rec
            r.icon:SetTexture(C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(rec.itemID) or GetItemIcon(rec.itemID))
            local total = (rec.looted or 0) + (rec.received or 0)
            r.name:SetText((rec.link or rec.name or ("item " .. rec.itemID)) .. (total > 1 and Colorize("  x" .. total, C.dim) or ""))
            r.name:SetAlpha((rec.excluded or S.ItemPending(rec) == 0) and 0.55 or 1)
            r.status:SetText(ItemStatus(rec))
            local gold = S.ItemGold(rec)
            r.gold:SetText(gold > 0 and S.Money(gold) or Colorize("-", C.faint))
            r:SetSelected(rec == selectedItem)
        end)

        local rec = selectedItem
        for _, p in ipairs(detailParts) do p:SetShown(rec ~= nil) end
        noSel:SetShown(rec == nil and #list > 0)
        for i = 1, #lines do lines[i][1]:SetText(""); lines[i][2]:SetText("") end
        for i = 1, #logLines do logLines[i]:SetText("") end
        if not rec then return end

        dIcon:SetTexture(C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(rec.itemID) or GetItemIcon(rec.itemID))
        dName:SetText(rec.link or rec.name or ("item " .. rec.itemID))
        local sub = string.format("Looted %d", rec.looted or 0)
        if (rec.received or 0) > 0 then sub = sub .. string.format("  ·  received %d", rec.received) end
        if (rec.unitValue or 0) > 0 then sub = sub .. "  ·  vendor price " .. S.Money(rec.unitValue) end
        dSub:SetText(sub)

        local listed, known = S.Tracker.Auctions.ListedPrice(rec)
        local ahLabel = "Sold on the auction house"
        if (rec.ahPending or 0) > 0 then ahLabel = ahLabel .. Colorize(" (" .. rec.ahPending .. " waiting for mail)", C.faint) end
        local listLabel = "Listed on the auction house"
        if (rec.inMail or 0) > 0 then listLabel = listLabel .. Colorize(" (" .. rec.inMail .. " ended, result in mail)", C.faint)
        elseif not known and (rec.onAH or 0) > 0 then listLabel = listLabel .. Colorize(" (price unknown)", C.faint) end
        local rowsData = {
            { "Sold to vendors", rec.vendorQty, rec.vendorGold },
            { ahLabel, rec.ahQty, rec.ahGold },
            { listLabel, (rec.onAH or 0) + (rec.inMail or 0), (rec.onAH or 0) > 0 and listed or nil },
            { "In bags or bank", (rec.held or 0) + (rec.stored or 0), nil },
            { "Sold by trade", rec.tradeQty, rec.tradeGold },
            { "Kept at an agreed value", rec.keptQty, rec.keptGold },
            { "Passed to another member or alt", rec.transferQty, nil },
            { "Given away or used up", (rec.gaveQty or 0) + (rec.usedQty or 0), nil },
        }
        for i, d in ipairs(rowsData) do
            lines[i][1]:SetText(string.format("%s  %s", d[1], Colorize("x" .. (d[2] or 0), C.faint)))
            lines[i][2]:SetText(d[3] and S.Money(d[3]) or "")
            lines[i][1]:SetAlpha((d[2] or 0) > 0 and 1 or 0.5)
        end

        local log = rec.log or {}
        for i = 1, #logLines do
            local e = log[#log - i + 1]
            if e then logLines[i]:SetText(Colorize(date("%d %b %H:%M", e[1]), C.faint) .. "   " .. e[2]) end
        end

        local canKeep = s and s.phase ~= "closed" and not rec.excluded and (rec.held + (rec.stored or 0)) > 0 and rec.holder == S:Me()
        keepBtn:SetActive(canKeep or false)
        ahBtn:SetActive((s and s.phase ~= "closed" and not rec.excluded and (rec.onAH or 0) + (rec.inMail or 0) > 0 and rec.holder == S:Me()) or false)
        excludeBtn:SetActive(s and s.phase ~= "closed" or false)
        excludeBtn.label:SetText(rec.excluded and "Count this item again" or "Don't count this item")
        if not valueInput:HasFocus() and valueInput:GetText() == "" then
            valueInput.box:SetAlpha((canKeep or (rec.onAH or 0) + (rec.inMail or 0) > 0) and 1 or 0.5)
        end
    end)
end

---------------------------------------------------------------------------
-- All loot page: every member's items
---------------------------------------------------------------------------

local function ItemLink(itemID, link)
    if link then return link end
    local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
    local _, l = GetInfo(itemID)
    return l or S.ItemName(itemID) or ("item " .. itemID)
end

-- What another member reported for an item: {itemID, qty, gold, held, onAH, mail}.
local function SummaryStatus(e)
    local parts = {}
    if e[4] > 0 then parts[#parts + 1] = e[4] .. " to sell" end
    if e[5] > 0 then parts[#parts + 1] = e[5] .. " on AH" end
    if e[6] > 0 then parts[#parts + 1] = e[6] .. " sold, gold in mail" end
    local text = table.concat(parts, "  ·  ")
    if e[4] + e[5] == 0 then text = Colorize(e[3] > 0 and "sold" or "done", C.faint) end
    return text
end

local function GroupItems(s, filter)
    local list = {}
    if not s then return list end
    local function Add(row)
        if filter == "all" or (filter == "pending" and row.pending) or (filter == "done" and not row.pending) then
            list[#list + 1] = row
        end
    end
    for _, rec in ipairs(s.items) do
        if rec.member == s.mine and not rec.excluded then
            Add({
                member = s.mine, itemID = rec.itemID, link = rec.link, rec = rec,
                qty = (rec.looted or 0) + (rec.received or 0), gold = S.ItemGold(rec),
                pending = S.ItemPending(rec) > 0, status = ItemStatus(rec),
            })
        end
    end
    for name, m in pairs(s.members) do
        if name ~= s.mine and m.items then
            for _, e in ipairs(m.items) do
                Add({
                    member = name, itemID = e[1], qty = e[2], gold = e[3],
                    pending = e[4] + e[5] > 0, status = SummaryStatus(e),
                })
            end
        end
    end
    for _, row in ipairs(list) do row.name = S.ItemName(row.itemID, row.link) or "" end
    table.sort(list, function(a, b)
        if a.pending ~= b.pending then return a.pending end
        if a.name ~= b.name then return a.name < b.name end
        return a.member < b.member
    end)
    return list
end

local function BuildGroupPage()
    local body, page = NewPage("group", "All loot")

    local filterLbl = Text(body, 12, C.faint)
    filterLbl:SetPoint("TOPLEFT", 0, -9)
    filterLbl:SetText("SHOW")
    local filter = Segmented(body, 50, 0, 330, {
        { label = "All", value = "all" }, { label = "Still to sell", value = "pending" }, { label = "Done", value = "done" },
    }, function(v) S.db.groupFilter = v; S:RefreshUI() end)
    local summary = Text(body, 12, C.dim)
    summary:SetPoint("TOPRIGHT", 0, -9)
    summary:SetJustifyH("RIGHT")

    local items = List(body, -40, ITEM_ROW * 15 + 2, ITEM_ROW, function(parent, i)
        local r = BaseRow(parent, i, true)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetSize(20, 20)
        r.icon:SetPoint("LEFT", 12, 0)
        r.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        r.name = Text(r, 13, C.text)
        r.name:SetPoint("LEFT", r.icon, "RIGHT", 10, 0)
        r.name:SetWidth(195)
        r.name:SetWordWrap(false)
        r.member = Text(r, 12, C.text)
        r.member:SetPoint("LEFT", 250, 0)
        r.member:SetWidth(100)
        r.member:SetWordWrap(false)
        r.status = Text(r, 12, C.dim)
        r.status:SetPoint("LEFT", 355, 0)
        r.status:SetWidth(170)
        r.status:SetWordWrap(false)
        r.gold = Text(r, 13, C.text)
        r.gold:SetPoint("RIGHT", -12, 0)
        r.gold:SetJustifyH("RIGHT")
        r:SetScript("OnClick", function(self)
            if self.row and self.row.rec then
                selectedItem = self.row.rec
                S.db.itemFilter = "all"
                ShowPage("items")
            end
        end)
        r:SetScript("OnEnter", function(self)
            self.hover:Show()
            if not self.row then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if self.row.link then GameTooltip:SetHyperlink(self.row.link) else GameTooltip:SetItemByID(self.row.itemID) end
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Looted by " .. ClassColored(self.row.member), 1, 1, 1)
            if self.row.rec then GameTooltip:AddLine("Click to open it in My loot.", 0.6, 0.6, 0.6) end
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function(self) self.hover:Hide(); GameTooltip:Hide() end)
        return r
    end, "No loot yet.")

    local note = Text(body, 12, C.faint)
    note:SetPoint("TOPLEFT", 0, -40 - ITEM_ROW * 15 - 14)
    note:SetPoint("RIGHT", 0, 0)
    note:SetWordWrap(true)
    note:SetText("Other members' items come from their Splitter, and update a few seconds after they change. Members on Splitter 1.1.1 or older don't share their items.")

    -- Item names load in the background: redraw when they arrive.
    local waiting
    page:RegisterEvent("GET_ITEM_INFO_RECEIVED")
    page:SetScript("OnEvent", function()
        if waiting or not page:IsShown() then return end
        waiting = true
        C_Timer.After(0.5, function() waiting = nil; S:RefreshUI() end)
    end)

    AddRefresher(function()
        if not page:IsShown() then return end
        local s = Selected()
        page.subtitle:SetText(s and (s.name .. "  ·  everything the group looted") or "No session selected.")
        S.db.groupFilter = S.db.groupFilter or "all"
        filter:SetValue(S.db.groupFilter)

        local all = GroupItems(s, "all")
        local toSell, gold = 0, 0
        for _, row in ipairs(all) do
            if row.pending then toSell = toSell + 1 end
            gold = gold + row.gold
        end
        summary:SetText(#all > 0 and string.format("%d items  ·  %d still to sell  ·  %s", #all, toSell, S.Money(gold)) or "")

        local list = GroupItems(s, S.db.groupFilter)
        items:SetData(#list, function(r, i)
            local row = list[i]
            r.row = row
            r.icon:SetTexture(C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(row.itemID) or GetItemIcon(row.itemID))
            r.name:SetText(ItemLink(row.itemID, row.link) .. (row.qty > 1 and Colorize("  x" .. row.qty, C.dim) or ""))
            r.name:SetAlpha(row.pending and 1 or 0.55)
            r.member:SetText(ClassColored(row.member))
            r.status:SetText(row.status)
            r.gold:SetText(row.gold > 0 and S.Money(row.gold) or Colorize("-", C.faint))
        end)
    end)
end

---------------------------------------------------------------------------
-- History page
---------------------------------------------------------------------------

local function BuildHistoryPage()
    local body = NewPage("history", "History", "All sessions on this account. Click one to open it.")
    local selectedHist

    local list = List(body, 0, 34 * 11 + 2, 34, function(parent, i)
        local r = BaseRow(parent, i, true)
        r.name = Text(r, 13, C.text)
        r.name:SetPoint("LEFT", 14, 0)
        r.name:SetWidth(200)
        r.date = Text(r, 12, C.dim)
        r.date:SetPoint("LEFT", 224, 0)
        r.pill = Pill(r)
        r.pill:SetPoint("LEFT", 320, 0)
        r.total = Text(r, 13, C.text)
        r.total:SetPoint("RIGHT", -14, 0)
        r.total:SetJustifyH("RIGHT")
        r:SetScript("OnClick", function(self)
            if selectedHist == self.sid then
                S.selected = self.sid
                ShowPage("session")
            else
                selectedHist = self.sid
                S:RefreshUI()
            end
        end)
        r:SetScript("OnDoubleClick", function(self)
            S.selected = self.sid
            ShowPage("session")
        end)
        return r
    end, "No sessions yet.")

    local openBtn = Btn(body, "Open", 90, function()
        if selectedHist then S.selected = selectedHist; ShowPage("session") end
    end, true)
    openBtn:SetPoint("TOPLEFT", 0, -394)
    local delBtn = Btn(body, "Delete", 90, function()
        local s = S:Get(selectedHist)
        if s then Confirm("Delete " .. s.name .. "? This cannot be undone.", function()
            S:DeleteSession(s.id)
            selectedHist = nil
        end) end
    end)
    delBtn:SetPoint("LEFT", openBtn, "RIGHT", 8, 0)
    delBtn.dangerHover = true

    AddRefresher(function()
        local sessions = S:SortedSessions()
        if selectedHist and not S:Get(selectedHist) then selectedHist = nil end
        list:SetData(#sessions, function(r, i)
            local s = sessions[i]
            r.sid = s.id
            r.name:SetText(s.name)
            r.date:SetText(date("%d %b %Y", s.started or time()))
            r.pill:Set(S.PHASE_LABELS[s.phase], PHASE_COLORS[s.phase], s.phase == "collecting")
            local split = (s.phase == "closed" and s.final) or S:ComputeSplit(s)
            r.total:SetText(S.Money(split.total) .. Colorize("  ·  " .. #split.rows .. " members", C.faint))
            r:SetSelected(s.id == selectedHist)
        end)
        openBtn:SetActive(selectedHist ~= nil)
        delBtn:SetActive(selectedHist ~= nil)
    end)
end

---------------------------------------------------------------------------
-- Settings page
---------------------------------------------------------------------------

local function DBToggle(label, key, desc)
    return {
        label = label, desc = desc,
        get = function() return S.db[key] end,
        set = function(v) S.db[key] = v; S:RefreshUI() end,
    }
end

local function BuildSettingsPage()
    local body = NewPage("settings", "Settings")
    local y = 0
    local _, h = SectionHeader(body, "General", y)
    y = y - h
    local rows = {
        DBToggle("Ask before joining", "askToJoin", "Ask when a group member starts a session. Off: join automatically."),
        DBToggle("Count unsold items", "countUnsold", "Items not sold yet count at their vendor price until they are sold."),
        DBToggle("Chat messages", "notify", "Show sales, joins and transfers in your chat window."),
        {
            label = "Minimap button", desc = "Show the Splitter button on the minimap.",
            get = function() return not S.db.minimap.hide end,
            set = function(v) S.db.minimap.hide = not v; S:RefreshUI() end,
        },
    }
    for i, r in ipairs(rows) do
        local row, rh = ToggleRow(body, y, i, r.label, r.desc, r.get, r.set)
        AddRefresher(row.Refresh)
        y = y - rh
    end

    y = y - 24
    _, h = SectionHeader(body, "Loot", y)
    y = y - h
    FieldLabel(body, 0, y, "Lowest item quality that counts as loot")
    local seg = Segmented(body, 0, y - 22, CONTENT_W, {
        { label = "Poor", value = 0 }, { label = "Common", value = 1 },
        { label = "Uncommon", value = 2 }, { label = "Rare", value = 3 },
    }, function(v) S.db.minQuality = v; S:RefreshUI() end)
    AddRefresher(function() seg:SetValue(S.db.minQuality or 0) end)

    local note = Text(body, 12, C.faint)
    note:SetPoint("TOPLEFT", 0, y - 68)
    note:SetWidth(CONTENT_W)
    note:SetWordWrap(true)
    note:SetText("Loot is anything that appears in your bags during a session while no vendor, mailbox, bank, auction house, trade or profession window is open. Items you get by mistake can be removed on the My loot page.")
end

---------------------------------------------------------------------------
-- Frame
---------------------------------------------------------------------------

local function NavButton(sidebar, index, key, label)
    local b = CreateFrame("Button", nil, sidebar)
    b:SetSize(SIDEBAR_W, 36)
    b:SetPoint("TOPLEFT", 0, -84 - (index - 1) * 36)
    b.key = key
    local hover = Fill(b, { 1, 1, 1, 0.03 }, "BACKGROUND", 1)
    hover:Hide()
    local glow = AccentGlow(b)
    glow:SetAllPoints()
    local bar = b:CreateTexture(nil, "ARTWORK")
    bar:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
    bar:SetPoint("TOPLEFT")
    bar:SetPoint("BOTTOMLEFT")
    bar:SetWidth(3)
    local text = Text(b, 14, C.dim)
    text:SetPoint("LEFT", 22, 0)
    text:SetText(label)

    function b:SetActive(on)
        self.active = on
        glow:SetShown(on)
        bar:SetShown(on)
        if on then text:SetTextColor(1, 1, 1, 0.95) else text:SetTextColor(C.dim[1], C.dim[2], C.dim[3], C.dim[4]) end
    end
    b:SetScript("OnClick", function() ShowPage(key) end)
    b:SetScript("OnEnter", function(self)
        hover:Show()
        if not self.active then text:SetTextColor(1, 1, 1, 0.8) end
    end)
    b:SetScript("OnLeave", function(self)
        hover:Hide()
        self:SetActive(self.active)
    end)
    navButtons[#navButtons + 1] = b
    return b
end

local function CloseButton(parent)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(28, 28)
    b:SetPoint("TOPRIGHT", -10, -10)
    local lines = {}
    for i, angle in ipairs({ 45, -45 }) do
        local t = b:CreateTexture(nil, "ARTWORK")
        t:SetColorTexture(1, 1, 1, 1)
        t:SetSize(14, 1.5)
        t:SetPoint("CENTER")
        t:SetRotation(math.rad(angle))
        t:SetAlpha(0.5)
        lines[i] = t
    end
    b:SetScript("OnEnter", function() for _, t in ipairs(lines) do t:SetAlpha(0.95) end end)
    b:SetScript("OnLeave", function() for _, t in ipairs(lines) do t:SetAlpha(0.5) end end)
    b:SetScript("OnClick", function() parent:Hide() end)
    return b
end

local function CreateMainFrame()
    ResolveFont()

    local f = CreateFrame("Frame", "SplitterFrame", UIParent)
    frame = f
    f:SetSize(WIN_W, WIN_H)
    f:SetPoint("CENTER")
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetMovable(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetScript("OnShow", function() S:RefreshUI() end)
    Fill(f, C.bg)
    Border(f, { 1, 1, 1, 0.08 })

    -- Sidebar
    local sidebar = CreateFrame("Frame", nil, f)
    sidebar:SetPoint("TOPLEFT")
    sidebar:SetPoint("BOTTOMLEFT")
    sidebar:SetWidth(SIDEBAR_W)
    Fill(sidebar, C.sidebar)
    local edge = sidebar:CreateTexture(nil, "BORDER")
    edge:SetColorTexture(C.line[1], C.line[2], C.line[3], C.line[4])
    edge:SetPoint("TOPRIGHT")
    edge:SetPoint("BOTTOMRIGHT")
    edge:SetWidth(1)

    local icon = sidebar:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(ICON)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    icon:SetSize(28, 28)
    icon:SetPoint("TOPLEFT", 20, -24)
    local title = Text(sidebar, 17, C.text)
    title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 1)
    title:SetText("Splitter")
    local version = Text(sidebar, 11, C.faint)
    version:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -3)
    local v = C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON_NAME, "Version")
    version:SetText((v and not v:find("@", 1, true)) and v or "development")

    NavButton(sidebar, 1, "session", "Session")
    NavButton(sidebar, 2, "items", "My loot")
    NavButton(sidebar, 3, "group", "All loot")
    NavButton(sidebar, 4, "history", "History")
    NavButton(sidebar, 5, "settings", "Settings")

    -- Status block at the bottom of the sidebar
    local status = CreateFrame("Frame", nil, sidebar)
    status:SetPoint("BOTTOMLEFT", 0, 0)
    status:SetSize(SIDEBAR_W - 1, 84)
    local statusLine = status:CreateTexture(nil, "BORDER")
    statusLine:SetColorTexture(C.line[1], C.line[2], C.line[3], C.line[4])
    statusLine:SetPoint("TOPLEFT")
    statusLine:SetPoint("TOPRIGHT")
    statusLine:SetHeight(1)
    local dot = Circle(status, "ARTWORK", 8)
    dot:SetPoint("TOPLEFT", 20, -24)
    local statusTitle = Text(status, 14, C.text)
    statusTitle:SetPoint("LEFT", dot, "RIGHT", 8, 0)
    local statusText = Text(status, 12, C.dim)
    statusText:SetPoint("TOPLEFT", 20, -44)
    statusText:SetPoint("RIGHT", -12, 0)
    AddRefresher(function()
        local s = S:Collecting()
        if s then
            dot:SetVertexColor(C.accent[1], C.accent[2], C.accent[3], 1)
            statusTitle:SetText("Recording loot")
            statusText:SetText(s.name)
        else
            local open = S:OpenSessions()
            if #open > 0 then
                dot:SetVertexColor(1, 0.78, 0.30, 1)
                statusTitle:SetText("Selling")
                statusText:SetText(#open == 1 and open[1].name or (#open .. " open sessions"))
            else
                dot:SetVertexColor(0.45, 0.45, 0.45, 1)
                statusTitle:SetText("Not recording")
                statusText:SetText("No open session")
            end
        end
    end)

    -- Content area
    local content = CreateFrame("Frame", nil, f)
    content:SetPoint("TOPLEFT", SIDEBAR_W, 0)
    content:SetPoint("BOTTOMRIGHT")
    f.content = content
    CloseButton(f)

    BuildSessionPage()
    BuildItemsPage()
    BuildGroupPage()
    BuildHistoryPage()
    BuildSettingsPage()

    tinsert(UISpecialFrames, "SplitterFrame") -- close with Escape
    f:Hide()
    ShowPage(currentPage)
end

---------------------------------------------------------------------------
-- Public functions
---------------------------------------------------------------------------

function S:RefreshUI()
    if not self.db then return end
    self:UpdateMinimapButton()
    if not frame or not frame:IsShown() then return end
    if not self:Get(self.selected) then
        local list = self:SortedSessions()
        self.selected = list[1] and list[1].id or nil
    end
    for _, fn in ipairs(refreshers) do fn() end
end

function S:ToggleUI()
    if not self.db then return end
    if not frame then CreateMainFrame() end
    if not frame:IsShown() then self.Tracker:DropWorthless() end
    frame:SetShown(not frame:IsShown())
end

---------------------------------------------------------------------------
-- Entry in the game's Options > AddOns list
---------------------------------------------------------------------------

do
    local panel = CreateFrame("Frame")
    panel.name = "Splitter"
    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("Splitter")
    local desc = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlight")
    desc:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    desc:SetText("Tracks what your group makes in a session and splits it evenly. Type /split in chat, or click below.")
    local openBtn = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    openBtn:SetSize(200, 24)
    openBtn:SetText("Open Splitter")
    openBtn:SetScript("OnClick", function()
        if SettingsPanel and SettingsPanel:IsShown() then HideUIPanel(SettingsPanel) end
        if not frame or not frame:IsShown() then S:ToggleUI() end
    end)
    openBtn:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -12)

    if Settings and Settings.RegisterCanvasLayoutCategory then
        local category = Settings.RegisterCanvasLayoutCategory(panel, "Splitter")
        Settings.RegisterAddOnCategory(category)
    end
end
