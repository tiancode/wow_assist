local _, A = ...
local FONT = STANDARD_TEXT_FONT or "Fonts\\ARKai_T.ttf"
local WHITE = "Interface\\Buttons\\WHITE8X8"
local DEFAULT_TAG_COLOR = { 1, 1, .5 }

function A.CreateTrainer(anchor, safe)
    local frame = CreateFrame("Frame", "NaiMaAssistTrainer", UIParent)
    frame:SetSize(304, 306)
    frame:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 10, 0)
    frame:SetClampedToScreen(true)
    frame:SetFrameStrata("DIALOG")
    frame:EnableMouse(true)
    local background = frame:CreateTexture(nil, "BACKGROUND")
    background:SetAllPoints()
    background:SetColorTexture(0.035, 0.06, 0.08, 0.98)
    local function text(parent, size, x, y, width)
        local label = parent:CreateFontString(nil, "OVERLAY")
        label:SetFont(FONT, size, "OUTLINE")
        label:SetPoint("TOPLEFT", x, y)
        label:SetJustifyH("LEFT")
        if width then label:SetWidth(width) end
        return label
    end
    local heading = text(frame, 15, 12, -12)
    heading:SetText("按键练习 · 不会实际施法")
    heading:SetTextColor(0.34, 0.88, 0.76)
    local progress = text(frame, 11, 12, -37)
    local task = text(frame, 13, 12, -60, 280)
    local practice = CreateFrame("Button", "NaiMaAssistPracticeButton", frame)
    practice:SetSize(280, 60)
    practice:SetPoint("TOPLEFT", 12, -104)
    practice:RegisterForClicks("AnyUp")
    local dark = practice:CreateTexture(nil, "BACKGROUND")
    dark:SetAllPoints()
    dark:SetColorTexture(.20, .06, .07, 1)
    local health = CreateFrame("StatusBar", nil, practice)
    health:SetAllPoints()
    health:EnableMouse(false)
    health:SetStatusBarTexture(WHITE)
    health:SetMinMaxValues(0, 1)
    local labels = CreateFrame("Frame", nil, practice)
    labels:SetAllPoints()
    labels:EnableMouse(false)
    labels:SetFrameLevel(health:GetFrameLevel() + 2)
    local name = text(labels, 14, 8, -8)
    local tag = text(labels, 11, 8, -37)
    local hint = text(frame, 11, 12, -176, 280)
    local feedback = text(frame, 12, 12, -210, 280)
    local function button(label, x, action)
        local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
        b:SetSize(86, 24)
        b:SetPoint("BOTTOMLEFT", x, 12)
        b:SetText(label)
        b:SetScript("OnClick", function() safe(action) end)
        return b
    end
    local lessons, index, passed, solved = {}, 1, false, 0
    local nextButton
    local function render()
        passed = false
        nextButton:SetEnabled(false)
        local lesson = lessons[index]
        if not lesson then
            progress:SetText("已完成 " .. solved .. " 项练习")
            task:SetText(solved > 0 and "按键练熟了！关闭练习，回到真实队友血条。" or "当前职业或已学技能没有对应练习。")
            name:SetText("练习结束")
            tag:SetText("演示血条")
            health:SetValue(1)
            health:SetStatusBarColor(.12, .63, .43)
            hint:SetText("下一步：熟悉移动、看地面和控制蓝量。")
            feedback:SetText("可点“重来”再练一遍。")
            return
        end
        progress:SetText("第 " .. index .. " / " .. #lessons .. " 项 · 先记按键，再练实战")
        task:SetText(lesson.task)
        name:SetText(lesson.name .. "   " .. math.floor(lesson.health * 100) .. "%")
        tag:SetText(lesson.tag)
        health:SetValue(lesson.health)
        if lesson.health < .35 then health:SetStatusBarColor(.85, .16, .20)
        else health:SetStatusBarColor(.12, .63, .43) end
        tag:SetTextColor(unpack(lesson.tagColor or DEFAULT_TAG_COLOR))
        hint:SetText("按键提示：" .. lesson.action.key .. "  →  " .. lesson.action.spell)
        feedback:SetText("点击上方的演示血条。")
        feedback:SetTextColor(.8, .84, .88)
    end
    practice:SetScript("OnClick", function(_, mouse)
        safe(function()
            if InCombatLockdown() or passed or not lessons[index] then return end
            if A.CheckTrainingAction(lessons[index], mouse, IsShiftKeyDown(), IsControlKeyDown(), IsAltKeyDown()) then
                passed, solved = true, solved + 1
                feedback:SetText("按对了！点“下一步”继续。")
                feedback:SetTextColor(.34, .95, .65)
                nextButton:SetEnabled(true)
            else
                feedback:SetText("再试一次：" .. lessons[index].action.key .. "。")
                feedback:SetTextColor(1, .69, .35)
            end
        end)
    end)
    button("重来", 12, function() index, solved = 1, 0; render() end)
    nextButton = button("下一步", 109, function()
        if not passed then return end
        index = index + 1
        render()
    end)
    button("关闭", 206, function() frame:Hide() end)
    function frame:Begin(resolved)
        lessons, index, solved = A.TrainingLessons(resolved), 1, 0
        render()
        self:Show()
    end
    frame:Hide()
    return frame
end
