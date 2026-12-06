-- Splitter minimap button: drag it around the minimap edge.
local ADDON_NAME, ns = ...
local S = ns.S

local ICON = "Interface\\Icons\\INV_Misc_Coin_02"
local button

local function Settings()
    return S.db.minimap
end

local function UpdatePosition()
    if not button then return end
    local angle = math.rad(Settings().angle or 200)
    local x, y = math.cos(angle), math.sin(angle)

    -- Square minimaps (from some UI addons): push the button out to the corners.
    local shape = GetMinimapShape and GetMinimapShape() or "ROUND"
    if shape ~= "ROUND" then
        x = math.max(-1, math.min(1, x * 1.414))
        y = math.max(-1, math.min(1, y * 1.414))
    end

    local radius = (Minimap:GetWidth() / 2) + 5
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", x * radius, y * radius)
end

local function OnDragUpdate()
    local mx, my = Minimap:GetCenter()
    local px, py = GetCursorPosition()
    local scale = Minimap:GetEffectiveScale()
    px, py = px / scale, py / scale
    Settings().angle = math.deg(math.atan2(py - my, px - mx)) % 360
    UpdatePosition()
end

local function ShowTooltip(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Splitter")
    local s = S:Collecting() or S:Get(S.selected)
    if s and s.phase ~= "closed" then
        local split = S:ComputeSplit(s)
        GameTooltip:AddDoubleLine(s.name, S.PHASE_LABELS[s.phase], 1, 1, 1, 0.05, 0.82, 0.62)
        GameTooltip:AddDoubleLine("Total made", S.Money(split.total), 0.8, 0.8, 0.8, 1, 1, 1)
        GameTooltip:AddDoubleLine("Each person's share", S.Money(split.share or 0), 0.8, 0.8, 0.8, 1, 1, 1)
        for _, r in ipairs(split.rows) do
            if r.name == s.mine then
                local text = r.balance > 0 and ("you pay " .. S.Money(r.balance)) or r.balance < 0 and ("you get " .. S.Money(-r.balance)) or "even"
                GameTooltip:AddDoubleLine("You", text, 0.8, 0.8, 0.8, 1, 1, 1)
            end
        end
    else
        GameTooltip:AddLine("No open session", 0.8, 0.8, 0.8)
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("|cffffd200Left-click|r to open Splitter", 0.8, 0.8, 0.8)
    if not S:Collecting() then GameTooltip:AddLine("|cffffd200Right-click|r to start a session", 0.8, 0.8, 0.8) end
    GameTooltip:AddLine("|cffffd200Drag|r to move this button", 0.8, 0.8, 0.8)
    GameTooltip:Show()
end

local function CreateButton()
    local b = CreateFrame("Button", "SplitterMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(Minimap:GetFrameLevel() + 8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local background = b:CreateTexture(nil, "BACKGROUND")
    background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    background:SetSize(20, 20)
    background:SetPoint("TOPLEFT", 7, -5)

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(ICON)
    icon:SetSize(17, 17)
    icon:SetPoint("TOPLEFT", 7, -6)
    icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
    b.icon = icon

    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")

    b:SetScript("OnClick", function(self, mouseButton)
        if mouseButton == "RightButton" then
            if S:Collecting() then
                S:ToggleUI()
            else
                StaticPopup_Show("SPLITTER_START")
            end
        else
            S:ToggleUI()
        end
    end)
    b:SetScript("OnDragStart", function(self)
        GameTooltip:Hide()
        self:SetScript("OnUpdate", OnDragUpdate)
    end)
    b:SetScript("OnDragStop", function(self)
        self:SetScript("OnUpdate", nil)
    end)
    b:SetScript("OnEnter", ShowTooltip)
    b:SetScript("OnLeave", GameTooltip_Hide)

    return b
end

-- Called from S:RefreshUI whenever settings change.
function S:UpdateMinimapButton()
    if not self.db then return end
    if Settings().hide then
        if button then button:Hide() end
        return
    end
    if not button then button = CreateButton() end
    button.icon:SetDesaturated(self:Collecting() == nil)
    UpdatePosition()
    button:Show()
end

local loader = CreateFrame("Frame")
loader:RegisterEvent("PLAYER_LOGIN")
loader:SetScript("OnEvent", function()
    S:UpdateMinimapButton()
end)
