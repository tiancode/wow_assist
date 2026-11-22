-- Compare the packed renderer path with luaqrcode's per-module reference scorer.
testing = true
local qr = dofile("WoWMCP/Libs/luaqrcode/qrencode.lua")

local function verify(message, ecc)
    local version, level, modeBits, mode, length = qr.get_version_eclevel_mode_bistringlength(message, ecc)
    local data = qr.add_pad_data(version, level, modeBits .. length .. qr.encode_data(message, mode))
    data = qr.arrange_codewords_and_calculate_ec(version, level, data) .. string.rep("0", qr.remainder[version])
    local winner, best = nil, math.huge
    for mask = 0, 7 do
        local matrix, score = qr.get_matrix_and_penalty(version, level, data, mask)
        if score < best then winner, best = matrix, score end
    end
    local ok, packed = qr.qrcode(message, ecc, nil, nil, true)
    assert(ok and packed.size == #winner)
    local stride = math.ceil(packed.size / 8)
    for y = 1, packed.size do
        for x = 1, packed.size do
            local octet = packed.rows:byte((y-1)*stride + math.ceil(x/8))
            local black = math.floor(octet / 2^(7-(x-1)%8)) % 2 == 1
            assert(black == (winner[x][y] > 0), "packed mask changed a QR module")
        end
    end
end

verify("000017", 1)
verify("HELLO WORLD", 4)
verify(string.rep("任务\0\255", 31), 2)
verify(string.rep("x", 510), 3)
verify(string.rep("任务\0\255", 31), 2)

-- Exercise both tail widths and the reference's last-bit boundary for vertical
-- finders, at every byte alignment. A finder with two margins counts once.
local start = qr.build_line_scorer()
local function checkLine(line)
    local runScore = 0
    for run in line:gmatch("00000+") do runScore=runScore+#run-2 end
    for run in line:gmatch("11111+") do runScore=runScore+#run-2 end
    local function expected(bits)
        local total = runScore
        for i=1,#bits-6 do
            if bits:sub(i,i+6)=="1011101" and ((i>4 and bits:sub(i-4,i-1)=="0000") or
                    bits:sub(i+7,i+10)=="0000") then total=total+40 end
        end
        return total
    end
    local state, score = start, 0
    local tail = #line%8
    for i=1,#line-tail,8 do
        local b = tonumber(line:sub(i,i+7),2)
        score, state = score+state.score[b], state.nextByte[b]
    end
    local last = tonumber(line:sub(-tail),2)*2^(8-tail)
    assert(score+state.rowEnd[tail][last]==expected(line))
    assert(score+state.columnEnd[tail][last]==expected(line:sub(1,-2)))
end
for _, size in ipairs({21,25,53,177}) do
    for _, pattern in ipairs({"00001011101","10111010000","000010111010000","11111111111000000"}) do
        for offset=0,size-#pattern do
            local left = string.rep("10",size):sub(1,offset)
            local right = string.rep("01",size):sub(1,size-#pattern-offset)
            checkLine(left..pattern..right)
        end
    end
end
