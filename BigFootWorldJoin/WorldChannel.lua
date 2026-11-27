local channel = "大脚世界频道"
local frame = CreateFrame("Frame")

frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function()
    C_Timer.After(3, function()
        if (GetChannelName(channel) or 0) == 0 then
            JoinPermanentChannel(channel)
        end
        ChatFrame_AddChannel(DEFAULT_CHAT_FRAME, channel)
    end)
end)
