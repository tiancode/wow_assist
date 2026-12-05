local addonName, NS = ...
if type(NS) ~= "table" then
    NS = {}
end

local CHANNEL_NAME = "大脚世界频道"
local JOIN_DELAY = 3
NS.CHANNEL_NAME = CHANNEL_NAME

local frame = CreateFrame("Frame")
local initialized = false
local timerPending = false
local pendingAttach = false
local pendingVerbose = false
local pendingHadDisplay = false

local function isSecret(value)
    return type(issecretvalue) == "function" and issecretvalue(value)
end

local function publicValue(value)
    if isSecret(value) then
        return nil
    end
    return value
end

local function canIndex(value)
    local valueType = type(value)
    return valueType == "table" or valueType == "userdata"
end

local function say(message)
    local text = "|cffffd100大脚世界频道|r " .. message
    local chatFrame = publicValue(DEFAULT_CHAT_FRAME)
    if canIndex(chatFrame) and type(chatFrame.AddMessage) == "function" then
        pcall(chatFrame.AddMessage, chatFrame, text)
    elseif type(print) == "function" then
        pcall(print, text)
    end
end

local function getChannelId()
    if type(GetChannelName) ~= "function" then
        return nil
    end
    local ok, id = pcall(GetChannelName, CHANNEL_NAME)
    id = ok and publicValue(id) or nil
    if type(id) ~= "number" then
        return nil
    end
    return id
end

local function getFrameId(chatFrame)
    if not canIndex(chatFrame) or isSecret(chatFrame) then
        return nil
    end
    if type(chatFrame.GetID) == "function" then
        local ok, frameId = pcall(chatFrame.GetID, chatFrame)
        frameId = ok and publicValue(frameId) or nil
        if type(frameId) == "number" and frameId > 0 then
            return frameId
        end
    end
    return nil
end

local function hasChannelInList(...)
    local count = select("#", ...)
    for i = 1, count do
        local value = publicValue(select(i, ...))
        if value == CHANNEL_NAME then
            return true
        end
    end
    return false
end

local function scanWindowChannels(ok, ...)
    if not ok then
        return false
    end
    return hasChannelInList(...)
end

local function isChannelInWindowId(frameId)
    if type(GetChatWindowChannels) ~= "function" or type(frameId) ~= "number" then
        return false
    end
    return scanWindowChannels(pcall(GetChatWindowChannels, frameId))
end

local function isChannelInFrameList(chatFrame)
    if not canIndex(chatFrame) or isSecret(chatFrame) then
        return false
    end
    local list = publicValue(chatFrame.channelList)
    if type(list) == "table" then
        for i = 1, #list do
            local value = publicValue(list[i])
            if value == CHANNEL_NAME then
                return true
            end
        end
    end
    return false
end

local function isChannelDisplayed(chatFrame)
    if not chatFrame or isSecret(chatFrame) then
        return false
    end
    local frameId = getFrameId(chatFrame)
    if frameId and isChannelInWindowId(frameId) then
        return true
    end
    return isChannelInFrameList(chatFrame)
end

local function getChatFrameByIndex(index)
    if type(_G) == "table" then
        local chatFrame = publicValue(_G["ChatFrame" .. index])
        if canIndex(chatFrame) then
            return chatFrame
        end
    end
    return nil
end

local function getChatWindowCount()
    local count = publicValue(NUM_CHAT_WINDOWS)
    if type(count) == "number" and count >= 1 then
        return math.floor(count)
    end
    return 10
end

local function isChannelDisplayedAny()
    local defaultFrame = publicValue(DEFAULT_CHAT_FRAME)
    local defaultId = getFrameId(defaultFrame)
    if isChannelDisplayed(defaultFrame) then
        return true, defaultId or 1, defaultFrame
    end
    local maxWindows = getChatWindowCount()
    for i = 1, maxWindows do
        if i ~= defaultId then
            local chatFrame = getChatFrameByIndex(i)
            if isChannelInWindowId(i) or isChannelInFrameList(chatFrame) then
                return true, i, chatFrame
            end
        end
    end
    return false, nil, nil
end

local function getWindowLabel(frameId, chatFrame)
    local defaultFrame = publicValue(DEFAULT_CHAT_FRAME)
    local defaultId = getFrameId(defaultFrame)
    if (chatFrame and chatFrame == defaultFrame) or (defaultId and frameId == defaultId) then
        return "主聊天窗口"
    end
    local name = nil
    if type(GetChatWindowInfo) == "function" and type(frameId) == "number" then
        local ok, tabName = pcall(GetChatWindowInfo, frameId)
        tabName = ok and publicValue(tabName) or nil
        if type(tabName) == "string" and tabName ~= "" then
            name = tabName
        end
    end
    if not name and canIndex(chatFrame) and not isSecret(chatFrame) then
        local frameName = publicValue(chatFrame.name)
        if type(frameName) == "string" and frameName ~= "" then
            name = frameName
        end
    end
    if name and type(frameId) == "number" then
        return ("聊天窗口 %d（%s）"):format(frameId, name)
    elseif type(frameId) == "number" then
        return ("聊天窗口 %d（ChatFrame%d）"):format(frameId, frameId)
    end
    return "其他聊天窗口"
end

local function attachToDefaultFrame()
    local chatFrame = publicValue(DEFAULT_CHAT_FRAME)
    if not chatFrame then
        return false
    end
    if isChannelDisplayed(chatFrame) then
        return true
    end
    local method = canIndex(chatFrame) and publicValue(chatFrame.AddChannel) or nil
    local globalAdd = publicValue(ChatFrame_AddChannel)
    local addFn = (type(method) == "function" and method)
        or (type(globalAdd) == "function" and globalAdd)
    if type(addFn) ~= "function" then
        return false
    end
    local ok = pcall(addFn, chatFrame, CHANNEL_NAME)
    if not ok then
        return false
    end
    return isChannelDisplayed(chatFrame)
end

local function isTargetChannel(channelName, channelBaseName)
    local base = publicValue(channelBaseName)
    if type(base) == "string" and base == CHANNEL_NAME then
        return true
    end
    local full = publicValue(channelName)
    if type(full) == "string" then
        if full == CHANNEL_NAME then
            return true
        end
        local stripped = full:match("^%d+%.%s*(.-)%s*$")
        if stripped == CHANNEL_NAME then
            return true
        end
    end
    return false
end

local function ensureJoined(verbose)
    local channelId = getChannelId()
    local alreadyJoined = channelId ~= nil and channelId > 0
    local displayedBefore, displayedId, displayedFrame = isChannelDisplayedAny()

    if alreadyJoined then
        pendingAttach = false
        pendingVerbose = false
        pendingHadDisplay = false

        local attached = false
        if not displayedBefore then
            attached = attachToDefaultFrame()
            if attached then
                displayedBefore, displayedId, displayedFrame = isChannelDisplayedAny()
            end
        end

        if verbose then
            local joinText = ("已在频道中（#%d）"):format(channelId)
            local displayText
            if attached then
                displayText = "已添加到主聊天窗口"
            elseif displayedBefore then
                displayText = getWindowLabel(displayedId, displayedFrame) .. "已显示"
            else
                displayText = "未能添加到主聊天窗口"
            end
            say(joinText .. "，" .. displayText .. "。")
        end
        return
    end

    local joinFrameId = displayedBefore and displayedId or getFrameId(publicValue(DEFAULT_CHAT_FRAME))
    local joinedAttempted = false
    if type(JoinPermanentChannel) == "function" then
        local ok
        if type(joinFrameId) == "number" and joinFrameId > 0 then
            ok = pcall(JoinPermanentChannel, CHANNEL_NAME, nil, joinFrameId)
        else
            ok = pcall(JoinPermanentChannel, CHANNEL_NAME)
        end
        if ok then
            joinedAttempted = true
            local updatedId = getChannelId()
            if updatedId ~= nil and updatedId > 0 then
                channelId = updatedId
            end
        end
    end

    if not joinedAttempted then
        if verbose then
            local displayText = displayedBefore
                and (getWindowLabel(displayedId, displayedFrame) .. "已显示")
                or "主聊天窗口未显示"
            say("加入频道接口不可用或调用失败，" .. displayText .. "。")
        end
        return
    end

    if channelId and channelId > 0 then
        pendingAttach = false
        pendingVerbose = false
        pendingHadDisplay = false

        local displayedNow, nowId, nowFrame = isChannelDisplayedAny()
        local attached = false
        if not displayedNow then
            attached = attachToDefaultFrame()
            if attached then
                displayedNow, nowId, nowFrame = isChannelDisplayedAny()
            end
        elseif not displayedBefore and getWindowLabel(nowId, nowFrame) == "主聊天窗口" then
            attached = true
        end

        if verbose then
            local joinText = ("已加入频道（#%d）"):format(channelId)
            local displayText
            if attached then
                displayText = "已添加到主聊天窗口"
            elseif displayedNow then
                displayText = getWindowLabel(nowId, nowFrame) .. "已显示"
            else
                displayText = "未能添加到主聊天窗口"
            end
            say(joinText .. "，" .. displayText .. "。")
        end
        return
    end

    pendingAttach = true
    pendingVerbose = pendingVerbose or (verbose == true)
    pendingHadDisplay = displayedBefore == true

    if verbose then
        if displayedBefore then
            say("已发送加入请求，等待服务器确认（" .. getWindowLabel(displayedId, displayedFrame) .. "已配置显示）。")
        else
            say("已发送加入请求，等待服务器确认后自动添加到主聊天窗口。")
        end
    end
end

local function onChannelNotice(noticeType, _, _, channelName, _, _, _, channelIndex, channelBaseName)
    if not pendingAttach then
        return
    end
    local notice = publicValue(noticeType)
    if type(notice) ~= "string" then
        return
    end
    if notice ~= "YOU_JOINED" and notice ~= "YOU_CHANGED" then
        return
    end
    if not isTargetChannel(channelName, channelBaseName) then
        return
    end

    local verbose = pendingVerbose
    local hadDisplay = pendingHadDisplay
    pendingAttach = false
    pendingVerbose = false
    pendingHadDisplay = false

    local channelId = getChannelId()
    if not (channelId and channelId > 0) then
        local idx = publicValue(channelIndex)
        if type(idx) == "number" and idx > 0 then
            channelId = idx
        end
    end

    local displayedAny, displayedId, displayedFrame = isChannelDisplayedAny()
    local attached = false
    if not displayedAny then
        attached = attachToDefaultFrame()
        if attached then
            displayedAny, displayedId, displayedFrame = isChannelDisplayedAny()
        end
    elseif not hadDisplay and getWindowLabel(displayedId, displayedFrame) == "主聊天窗口" then
        attached = true
    end

    if verbose then
        local idSuffix = (channelId and channelId > 0) and ("（#%d）"):format(channelId) or ""
        if attached then
            say("已加入并添加到主聊天窗口" .. idSuffix .. "。")
        elseif displayedAny then
            local label = getWindowLabel(displayedId, displayedFrame)
            if label == "主聊天窗口" then
                say("已加入并在主聊天窗口显示" .. idSuffix .. "。")
            else
                say("已加入，当前在" .. label .. "显示" .. idSuffix .. "。")
            end
        else
            say("已加入频道" .. idSuffix .. "，但未能添加到主聊天窗口。")
        end
    end
end

local function printStatus()
    local channelId = getChannelId()
    local joinText
    if channelId and channelId > 0 then
        joinText = ("已在频道中（#%d）"):format(channelId)
    elseif pendingAttach then
        joinText = "已发送加入请求，等待服务器确认"
    else
        joinText = "当前未加入频道"
    end

    local displayedAny, displayedId, displayedFrame = isChannelDisplayedAny()
    local displayText = displayedAny
        and (getWindowLabel(displayedId, displayedFrame) .. "已显示")
        or "当前未在任何聊天窗口显示"
    say(joinText .. "，" .. displayText .. "。")
end

local function shouldAutoJoinOnEnteringWorld(isInitialLogin, isReloadingUi)
    if isSecret(isInitialLogin) or isSecret(isReloadingUi) then
        local initial = publicValue(isInitialLogin)
        local reload = publicValue(isReloadingUi)
        if initial == true or reload == true then
            initialized = true
            return true
        end
        return false
    end
    if isInitialLogin == nil and isReloadingUi == nil then
        if initialized then
            return false
        end
        initialized = true
        return true
    end
    if isInitialLogin or isReloadingUi then
        initialized = true
        return true
    end
    return false
end

local function onTimer()
    timerPending = false
    if pendingAttach then
        return
    end
    ensureJoined(false)
end

NS.isSecret = isSecret
NS.publicValue = publicValue
NS.say = say
NS.getChannelId = getChannelId
NS.ensureJoined = ensureJoined

frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("CHAT_MSG_CHANNEL_NOTICE")
frame:SetScript("OnEvent", function(_, event, ...)
    local eventName = publicValue(event)
    if eventName == "PLAYER_LOGIN" then
        if type(NS.InitChatBar) == "function" then
            pcall(NS.InitChatBar)
        end
    elseif eventName == "PLAYER_ENTERING_WORLD" then
        if type(NS.InitChatBar) == "function" then
            pcall(NS.InitChatBar)
        end
        local isInitialLogin, isReloadingUi = ...
        if not shouldAutoJoinOnEnteringWorld(isInitialLogin, isReloadingUi) then
            return
        end
        if timerPending then
            return
        end
        if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
            timerPending = true
            local ok = pcall(C_Timer.After, JOIN_DELAY, onTimer)
            if not ok then
                timerPending = false
            end
        else
            ensureJoined(false)
        end
    elseif eventName == "CHAT_MSG_CHANNEL_NOTICE" then
        onChannelNotice(...)
    end
end)

SLASH_BIGFOOTWORLDJOIN1 = "/bfworld"
if type(SlashCmdList) == "table" then
    SlashCmdList.BIGFOOTWORLDJOIN = function(message)
        local command = ""
        local text = publicValue(message)
        if type(text) == "string" then
            command = text:match("^%s*(.-)%s*$"):lower()
        end
        if command == "status" then
            printStatus()
        elseif command == "bar" then
            if type(NS.ToggleChatBar) == "function" then
                NS.ToggleChatBar()
            end
        elseif command == "reset" then
            if type(NS.ResetChatBar) == "function" then
                NS.ResetChatBar()
            end
        else
            ensureJoined(true)
        end
    end
end
