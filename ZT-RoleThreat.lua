local addonName = ...

local bars = {}       -- [nameplateFrame] = statusBar
local threatCache = {} -- [guid] = { value = number, time = number, tps = number }
local testMode = false

local COLOR_TANK   = { 0.15, 0.55, 1.00 }
local COLOR_ORANGE = { 1.00, 0.50, 0.00 }
local COLOR_YELLOW = { 1.00, 0.82, 0.00 }
local COLOR_DPS    = { 0.95, 0.15, 0.15 }
local COLOR_HEALER = { 1.00, 0.10, 0.10 }

local function GetDB()
    ZTRoleThreatDB = ZTRoleThreatDB or {}
    if not ZTRoleThreatDB.anchor then ZTRoleThreatDB.anchor = "TOP" end
    if not ZTRoleThreatDB.style then ZTRoleThreatDB.style = "ROLE" end
    return ZTRoleThreatDB
end

local function ApplyBarAnchor(bar, nameplate)
    local db = GetDB()
    bar:ClearAllPoints()
    if db.anchor == "BOTTOM" then
        bar:SetPoint("TOP", nameplate, "BOTTOM", 0, -2)
    else
        bar:SetPoint("BOTTOM", nameplate, "TOP", 0, 2)
    end
end

local EDGE_THRESHOLD = 80 -- % threat at which a non-tank is "edging" your threat

local function FormatNumber(val)
    if not val or val <= 0 then
        return "0"
    elseif val >= 1000000 then
        return string.format("%.1fM", val / 1000000)
    elseif val >= 1000 then
        return string.format("%.1fk", val / 1000)
    else
        return string.format("%d", val)
    end
end

local function GetUnitRole(unit)
    if not unit or not UnitExists(unit) then
        return "NONE"
    end
    if UnitIsUnit(unit, "pet") or unit:match("pet%d*$") then
        return "DAMAGER"
    end
    local role = UnitGroupRolesAssigned(unit)
    if role == "NONE" then
        if GetPartyAssignment("MAINTANK", unit) then
            return "TANK"
        elseif UnitIsUnit(unit, "player") then
            return "TANK" -- Default player to tank when role is NONE
        end
    end
    return role
end

local function GetPlayerTPS(mobUnit, threatValue)
    local guid = UnitGUID(mobUnit)
    if not guid then
        return 0
    end
    local now = GetTime()
    local entry = threatCache[guid]
    if not entry then
        threatCache[guid] = { value = threatValue, time = now, tps = 0 }
        return 0
    end
    local dt = now - entry.time
    if dt >= 0.5 then
        local tps = math.max(0, (threatValue - entry.value) / dt)
        entry.value = threatValue
        entry.time = now
        entry.tps = tps
    end
    return entry.tps
end

-- Returns unit token of the group/raid member (or pet) currently tanking `mobUnit`, or nil.
local function GetThreatHolder(mobUnit)
    local targetUnit = mobUnit .. "target"
    if UnitExists(targetUnit) and (UnitInParty(targetUnit) or UnitInRaid(targetUnit) or UnitIsUnit(targetUnit, "pet")) then
        return targetUnit
    end

    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            local u = "raid" .. i
            local s = UnitThreatSituation(u, mobUnit)
            if s and s >= 2 then return u end
            local p = "raidpet" .. i
            if UnitExists(p) then
                local ps = UnitThreatSituation(p, mobUnit)
                if ps and ps >= 2 then return p end
            end
        end
    elseif IsInGroup() then
        for i = 1, GetNumSubgroupMembers() do
            local u = "party" .. i
            local s = UnitThreatSituation(u, mobUnit)
            if s and s >= 2 then return u end
            local p = "partypet" .. i
            if UnitExists(p) then
                local ps = UnitThreatSituation(p, mobUnit)
                if ps and ps >= 2 then return p end
            end
        end
    end

    if UnitExists("pet") then
        local ps = UnitThreatSituation("pet", mobUnit)
        if ps and ps >= 2 then return "pet" end
    end

    return nil
end

-- Checks if any non-tank group member is edging your threat (>= EDGE_THRESHOLD% or status == 1).
local function GetEdgingNonTank(mobUnit)
    local function CheckUnit(u)
        if not UnitExists(u) or UnitIsUnit(u, "player") then
            return nil
        end
        local role = GetUnitRole(u)
        if role == "TANK" then
            return nil
        end
        local _, status, scaledPercent = UnitDetailedThreatSituation(u, mobUnit)
        if (status and status >= 1) or (scaledPercent and scaledPercent >= EDGE_THRESHOLD) then
            return scaledPercent or 100
        end
        return nil
    end

    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            local pct = CheckUnit("raid" .. i) or CheckUnit("raidpet" .. i)
            if pct then return pct end
        end
    elseif IsInGroup() then
        for i = 1, GetNumSubgroupMembers() do
            local pct = CheckUnit("party" .. i) or CheckUnit("partypet" .. i)
            if pct then return pct end
        end
    end
    return CheckUnit("pet")
end

-- Counts how many DPS/Healers are above the player's threat on `mobUnit`.
local function GetNonTankPlacement(mobUnit, playerThreat)
    local above = 0
    local function CheckUnit(u)
        if not UnitExists(u) or UnitIsUnit(u, "player") then
            return
        end
        local role = GetUnitRole(u)
        if role == "DAMAGER" or role == "HEALER" then
            local _, _, _, _, threatVal = UnitDetailedThreatSituation(u, mobUnit)
            if threatVal and threatVal > playerThreat then
                above = above + 1
            end
        end
    end

    if IsInRaid() then
        for i = 1, GetNumGroupMembers() do
            CheckUnit("raid" .. i)
        end
    elseif IsInGroup() then
        for i = 1, GetNumSubgroupMembers() do
            CheckUnit("party" .. i)
        end
    end
    return above > 0 and (above + 1) or nil
end

local function CreateThreatBar(nameplate)
    local bar = CreateFrame("StatusBar", nil, nameplate)
    bar:SetSize(110, 10)
    ApplyBarAnchor(bar, nameplate)
    bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    bar:SetMinMaxValues(0, 100)
    bar:SetValue(0)

    local bg = bar:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(bar)
    bg:SetColorTexture(0, 0, 0, 0.65)
    bar.bg = bg

    local border = CreateFrame("Frame", nil, bar, "BackdropTemplate")
    border:SetPoint("TOPLEFT", -1, 1)
    border:SetPoint("BOTTOMRIGHT", 1, -1)
    border:SetBackdrop({
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    border:SetBackdropBorderColor(0, 0, 0, 0.9)
    bar.border = border

    local text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("CENTER", bar, "CENTER", 0, 0)
    text:SetFont(text:GetFont(), 9, "OUTLINE")
    bar.text = text

    local animGroup = bar:CreateAnimationGroup()
    animGroup:SetLooping("BOUNCE")
    local fade = animGroup:CreateAnimation("Alpha")
    fade:SetFromAlpha(1.0)
    fade:SetToAlpha(0.25)
    fade:SetDuration(0.35)
    fade:SetSmoothing("IN_OUT")
    bar.flashAnim = animGroup

    bar:Hide()
    bars[nameplate] = bar
    return bar
end

local function UpdateNameplateThreat(unit)
    if not unit or not unit:match("^nameplate%d+$") then
        return
    end

    local nameplate = C_NamePlate.GetNamePlateForUnit(unit)
    if not nameplate then
        return
    end

    local bar = bars[nameplate] or CreateThreatBar(nameplate)
    ApplyBarAnchor(bar, nameplate)

    if testMode and UnitIsUnit(unit, "target") then
        bar.flashAnim:Stop()
        bar:SetAlpha(1.0)
        bar:SetStatusBarColor(COLOR_TANK[1], COLOR_TANK[2], COLOR_TANK[3])
        bar.border:SetBackdropBorderColor(COLOR_TANK[1], COLOR_TANK[2], COLOR_TANK[3], 1)
        bar:SetValue(64)
        bar.text:SetText("64%, 1.2k/s, #2")
        bar:Show()
        return
    end

    if not UnitExists(unit) or UnitIsDead(unit) or not UnitCanAttack("player", unit) then
        bar.flashAnim:Stop()
        bar:Hide()
        return
    end

    local _, playerStatus, scaledPercent, _, threatValue = UnitDetailedThreatSituation("player", unit)
    scaledPercent = scaledPercent or 0
    threatValue = threatValue or 0
    local tps = GetPlayerTPS(unit, threatValue)

    -- You have threat: hide unless a non-tank is edging your threat (Yellow)
    if playerStatus and playerStatus >= 2 then
        local edgePct = GetEdgingNonTank(unit)
        if edgePct then
            bar.flashAnim:Stop()
            bar:SetAlpha(1.0)
            bar:SetStatusBarColor(COLOR_YELLOW[1], COLOR_YELLOW[2], COLOR_YELLOW[3])
            bar.border:SetBackdropBorderColor(COLOR_YELLOW[1], COLOR_YELLOW[2], COLOR_YELLOW[3], 1)
            bar:SetValue(math.min(100, math.max(0, edgePct)))
            bar.text:SetText(string.format("%.0f%%, %s/s", edgePct, FormatNumber(tps)))
            bar:Show()
        else
            bar.flashAnim:Stop()
            bar:Hide()
        end
        return
    end

    local holder = GetThreatHolder(unit)
    if not holder then
        bar.flashAnim:Stop()
        bar:Hide()
        return
    end

    local role = GetUnitRole(holder)
    local db = GetDB()

    if db.style == "SIMPLE" then
        bar.flashAnim:Stop()
        bar:SetAlpha(1.0)
        local c
        if role == "DAMAGER" or role == "HEALER" then
            c = COLOR_DPS -- Red: non-tank has threat
        elseif scaledPercent >= EDGE_THRESHOLD then
            c = COLOR_ORANGE -- Orange: tank has threat, you are close
        else
            c = COLOR_YELLOW -- Yellow: tank has threat, safe
        end
        bar:SetStatusBarColor(c[1], c[2], c[3])
        bar.border:SetBackdropBorderColor(c[1], c[2], c[3], 1)
        bar:SetValue(math.min(100, math.max(0, scaledPercent)))
        local placement = (role == "TANK") and GetNonTankPlacement(unit, threatValue) or nil
        if placement then
            bar.text:SetText(string.format("%.0f%%, %s/s, #%d", scaledPercent, FormatNumber(tps), placement))
        else
            bar.text:SetText(string.format("%.0f%%, %s/s", scaledPercent, FormatNumber(tps)))
        end
        bar:Show()
        return
    end

    if role == "TANK" then
        bar.flashAnim:Stop()
        bar:SetAlpha(1.0)
        bar:SetStatusBarColor(COLOR_TANK[1], COLOR_TANK[2], COLOR_TANK[3])
        bar.border:SetBackdropBorderColor(COLOR_TANK[1], COLOR_TANK[2], COLOR_TANK[3], 1)
        bar:SetValue(math.min(100, math.max(0, scaledPercent)))

        local placement = GetNonTankPlacement(unit, threatValue)
        if placement then
            bar.text:SetText(string.format("%.0f%%, %s/s, #%d", scaledPercent, FormatNumber(tps), placement))
        else
            bar.text:SetText(string.format("%.0f%%, %s/s", scaledPercent, FormatNumber(tps)))
        end
        bar:Show()
    elseif role == "HEALER" then
        bar:SetStatusBarColor(COLOR_HEALER[1], COLOR_HEALER[2], COLOR_HEALER[3])
        bar.border:SetBackdropBorderColor(COLOR_HEALER[1], COLOR_HEALER[2], COLOR_HEALER[3], 1)
        bar:SetValue(math.min(100, math.max(0, scaledPercent)))
        bar.text:SetText(string.format("%.0f%%, %s/s", scaledPercent, FormatNumber(tps)))
        if not bar.flashAnim:IsPlaying() then
            bar.flashAnim:Play()
        end
        bar:Show()
    elseif role == "DAMAGER" then
        bar.flashAnim:Stop()
        bar:SetAlpha(1.0)
        bar:SetStatusBarColor(COLOR_DPS[1], COLOR_DPS[2], COLOR_DPS[3])
        bar.border:SetBackdropBorderColor(COLOR_DPS[1], COLOR_DPS[2], COLOR_DPS[3], 1)
        bar:SetValue(math.min(100, math.max(0, scaledPercent)))
        bar.text:SetText(string.format("%.0f%%, %s/s", scaledPercent, FormatNumber(tps)))
        bar:Show()
    else
        bar.flashAnim:Stop()
        bar:Hide()
    end
end

local function UpdateAllNameplates()
    for _, nameplate in ipairs(C_NamePlate.GetNamePlates()) do
        local unit = nameplate.namePlateUnitToken or (nameplate.UnitFrame and nameplate.UnitFrame.unit)
        if unit then
            UpdateNameplateThreat(unit)
        end
    end
    if testMode and UnitExists("target") then
        local targetPlate = C_NamePlate.GetNamePlateForUnit("target")
        if targetPlate then
            local bar = bars[targetPlate] or CreateThreatBar(targetPlate)
            ApplyBarAnchor(bar, targetPlate)
            bar.flashAnim:Stop()
            bar:SetAlpha(1.0)
            bar:SetStatusBarColor(COLOR_TANK[1], COLOR_TANK[2], COLOR_TANK[3])
            bar.border:SetBackdropBorderColor(COLOR_TANK[1], COLOR_TANK[2], COLOR_TANK[3], 1)
            bar:SetValue(64)
            bar.text:SetText("64%, 1.2k/s, #2")
            bar:Show()
        end
    end
end

local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
eventFrame:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
eventFrame:RegisterEvent("UNIT_THREAT_LIST_UPDATE")
eventFrame:RegisterEvent("UNIT_THREAT_SITUATION_UPDATE")
eventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
eventFrame:RegisterEvent("PLAYER_ROLES_ASSIGNED")
eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
eventFrame:RegisterEvent("PLAYER_TARGET_CHANGED")

eventFrame:SetScript("OnEvent", function(_, event, unit)
    if event == "NAME_PLATE_UNIT_ADDED" then
        UpdateNameplateThreat(unit)
    elseif event == "NAME_PLATE_UNIT_REMOVED" then
        local nameplate = C_NamePlate.GetNamePlateForUnit(unit)
        if nameplate and bars[nameplate] then
            bars[nameplate].flashAnim:Stop()
            bars[nameplate]:Hide()
        end
    elseif event == "UNIT_THREAT_LIST_UPDATE" or event == "UNIT_THREAT_SITUATION_UPDATE" then
        if unit and unit:match("^nameplate%d+$") then
            UpdateNameplateThreat(unit)
        else
            UpdateAllNameplates()
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        wipe(threatCache)
        UpdateAllNameplates()
    else
        UpdateAllNameplates()
    end
end)

-- Settings Frame
local settingsFrame = CreateFrame("Frame", "ZTRoleThreatSettingsFrame", UIParent, "BackdropTemplate")
settingsFrame:SetSize(250, 175)
settingsFrame:SetPoint("CENTER")
settingsFrame:SetFrameStrata("DIALOG")
settingsFrame:SetMovable(true)
settingsFrame:EnableMouse(true)
settingsFrame:RegisterForDrag("LeftButton")
settingsFrame:SetScript("OnDragStart", settingsFrame.StartMoving)
settingsFrame:SetScript("OnDragStop", settingsFrame.StopMovingOrSizing)
settingsFrame:SetBackdrop({
    bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
    edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
    tile = true, tileSize = 32, edgeSize = 16,
    insets = { left = 4, right = 4, top = 4, bottom = 4 },
})
settingsFrame:Hide()

local title = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOP", 0, -12)
title:SetText("ZT-RoleThreat Settings")

local anchorBtn = CreateFrame("Button", nil, settingsFrame, "UIPanelButtonTemplate")
anchorBtn:SetSize(210, 26)
anchorBtn:SetPoint("TOP", 0, -38)

local styleBtn = CreateFrame("Button", nil, settingsFrame, "UIPanelButtonTemplate")
styleBtn:SetSize(210, 26)
styleBtn:SetPoint("TOP", anchorBtn, "BOTTOM", 0, -8)

local testBtn = CreateFrame("Button", nil, settingsFrame, "UIPanelButtonTemplate")
testBtn:SetSize(210, 26)
testBtn:SetPoint("TOP", styleBtn, "BOTTOM", 0, -8)

local closeBtn = CreateFrame("Button", nil, settingsFrame, "UIPanelButtonTemplate")
closeBtn:SetSize(90, 24)
closeBtn:SetPoint("BOTTOM", 0, 12)
closeBtn:SetText("Close")
closeBtn:SetScript("OnClick", function() settingsFrame:Hide() end)

local function RefreshSettingsUI()
    local db = GetDB()
    anchorBtn:SetText("Anchor: " .. (db.anchor == "BOTTOM" and "Below Nameplate" or "Above Nameplate"))
    styleBtn:SetText("Style: " .. (db.style == "SIMPLE" and "Simple (R/O/Y)" or "Role Colors"))
    testBtn:SetText("Test Mode: " .. (testMode and "ON" or "OFF"))
end

anchorBtn:SetScript("OnClick", function()
    local db = GetDB()
    db.anchor = (db.anchor == "TOP") and "BOTTOM" or "TOP"
    RefreshSettingsUI()
    UpdateAllNameplates()
end)

styleBtn:SetScript("OnClick", function()
    local db = GetDB()
    db.style = (db.style == "ROLE") and "SIMPLE" or "ROLE"
    RefreshSettingsUI()
    UpdateAllNameplates()
end)

testBtn:SetScript("OnClick", function()
    testMode = not testMode
    RefreshSettingsUI()
    UpdateAllNameplates()
end)

settingsFrame:SetScript("OnShow", RefreshSettingsUI)

SLASH_ZTSMARTTHREATBARS1 = "/zttb"
SlashCmdList["ZTSMARTTHREATBARS"] = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if msg == "test" then
        testMode = not testMode
        print("|cff268cffZT-RoleThreat:|r Test mode " .. (testMode and "|cff00ff00ON|r (target a mob)" or "|cffff0000OFF|r"))
        UpdateAllNameplates()
    else
        settingsFrame:SetShown(not settingsFrame:IsShown())
    end
end

-- Minimap Button
local minimapAngle = 225
local mmBtn = CreateFrame("Button", "ZTRoleThreatMinimapButton", Minimap)
mmBtn:SetSize(32, 32)
mmBtn:SetFrameStrata("MEDIUM")
mmBtn:SetFrameLevel(8)
mmBtn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
mmBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mmBtn:RegisterForDrag("LeftButton")

local mmIcon = mmBtn:CreateTexture(nil, "BACKGROUND")
mmIcon:SetTexture("Interface\\Icons\\Ability_Warrior_DefensiveStance")
mmIcon:SetSize(20, 20)
mmIcon:SetPoint("CENTER", 0, 1)

local mmBorder = mmBtn:CreateTexture(nil, "OVERLAY")
mmBorder:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
mmBorder:SetSize(54, 54)
mmBorder:SetPoint("TOPLEFT", 0, 0)

local function UpdateMinimapButtonPos()
    local rad = math.rad(minimapAngle)
    mmBtn:SetPoint("CENTER", Minimap, "CENTER", math.cos(rad) * 80, math.sin(rad) * 80)
end
UpdateMinimapButtonPos()

mmBtn:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
        local mx, my = Minimap:GetCenter()
        local cx, cy = GetCursorPosition()
        local scale = Minimap:GetEffectiveScale()
        minimapAngle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
        UpdateMinimapButtonPos()
    end)
end)

mmBtn:SetScript("OnDragStop", function(self)
    self:SetScript("OnUpdate", nil)
end)

mmBtn:SetScript("OnClick", function(_, button)
    if button == "RightButton" then
        settingsFrame:SetShown(not settingsFrame:IsShown())
    else
        testMode = not testMode
        print("|cff268cffZT-RoleThreat:|r Test mode " .. (testMode and "|cff00ff00ON|r (target a mob)" or "|cffff0000OFF|r"))
        UpdateAllNameplates()
    end
end)

mmBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("ZT-RoleThreat", 0.15, 0.55, 1.0)
    GameTooltip:AddLine("Left-Click: Toggle Test Mode", 1, 1, 1)
    GameTooltip:AddLine("Right-Click: Settings", 1, 1, 1)
    GameTooltip:AddLine("Drag: Move Button", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end)

mmBtn:SetScript("OnLeave", function()
    GameTooltip:Hide()
end)
