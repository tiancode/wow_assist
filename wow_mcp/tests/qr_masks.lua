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
