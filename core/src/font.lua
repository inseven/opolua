--[[

Copyright (c) 2021-2026 Jason Morley, Tom Sutcliffe

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

]]


_ENV = module()

Font = class {}

function Font:getMetrics()
    return self.metrics
end

function Font:getBitmap()
    if self.bitmap then
        -- .FON, bitmap already calculated
        return self.bitmap
    else
        -- .GDR
        return self:getGdrFontBitmap()
    end
end

MagicFont = "FON\xE300"
MagicFast = "FNI\xC5\x10\x10"

local function bit(data, idx)
    local byteIdx = idx // 8
    local bitIdx = idx - (byteIdx * 8)
    -- local bitIdx = 7 - (idx - (byteIdx * 8))
    if byteIdx >= #data then
        error(string.format("bit %d is out of range in data len=%d", idx, #data))
    end
    local byte = string.byte(data, 1 + byteIdx)
    return (byte & (1 << bitIdx)) ~= 0
end

local function bit4(data, idx)
    return  ((bit(data, idx) and 1 or 0) << 0) |
        ((bit(data, idx + 1) and 1 or 0) << 1) |
        ((bit(data, idx + 2) and 1 or 0) << 2) |
        ((bit(data, idx + 3) and 1 or 0) << 3)
end

function parseFont(data)
    if data:sub(1, #MagicFont) == MagicFont then
        return parseFnt(data)
    else
        return parseGdr(data)
    end
end

-- Based on https://www.davros.org/psion/psionics/font.fmt
function parseFnt(data)
    local magic, chk, sz, lo, hi, height, descent, ascent, width, maxWidth, flags, pos =
        string.unpack("<c6HHHHHHHHHH", data)

    local fast = magic == MagicFast
    assert((magic == MagicFont) or fast, "Bad font header")
    -- printf("chk=0x%04X sz=%d lo=%d hi=%d height=%d descent=%d ascent=%d width=%d maxWidth=%d flags=0x%04X pos=%d\n",
    --     chk, sz, lo, hi, height, descent, ascent, width, maxWidth, flags, pos)

    local name = string.unpack("c16", data, 1 + 0x1A):match("^(.-) *$")
    -- printf("%q\n", name)

    -- local offsetTableSize = string.unpack("<H", data, 1 + 0x2A)

    local widths = {}
    for i = 0, lo - 1 do
        -- Fill in widths outside of the font definition
        widths[1 + i] = 0
    end
    local offsetTableStart = 1 + 0x3E
    local pos = offsetTableStart
    local charStarts = {}
    local stride
    if fast then
        for i = 0, 255 do
            widths[1 + i] = string.byte(data, pos + i)
        end
    else
        for i = lo, hi do
            local offset, nextOffset = string.unpack("<HH", data, pos)
            pos = pos + 2
            -- printf("Char %d offset = 0x%X width = %d\n", i, offset // 2, (nextOffset - offset) // 2)

            if (offset & 1) ~= 0 then
                widths[1 + i] = 0
            else
                widths[1 + i] = (nextOffset - offset) // 2
                charStarts[i] = offset // 2
            end
            if i == hi then
                -- printf("Last offset = 0x%X\n", nextOffset // 2)
                -- The stride rounds up to 16 bits
                stride = ((nextOffset // 2) + 0xF) & ~0xF
            end
        end
        for i = hi + 1, 255 do
            widths[1 + i] = 0
        end
    end
    assert(#widths == 256)

    local function echofont(str)
        -- io.stdout:write(str)
    end

    if fast then
        local dataStart = 0x13F
        error"TODO"
    else
        local dataStart = offsetTableStart + 4 + (hi - lo) * 2
        assert(dataStart == pos + 2)

        -- The characters are laid out as if it's a bit-indexed bitmap of width (in bits) equal to 'stride', and height
        -- (in bits, rounded up to the nearest byte) equal to the font height, with all the chars laid out in one long
        -- row.

        -- printf("DataStart = 0x%X stride = 0x%X\n", dataStart - 1, stride)
        local charData = data:sub(dataStart)

        local bmpDataArr = {}
        for chy = 0, 7 do
            for line = 0, height - 1 do
                for chx = 0, 31 do
                    local chIdx = chy * 32 + chx
                    local charStart = charStarts[chIdx]
                    if charStart == nil then
                        table.insert(bmpDataArr, string.rep('\xFF', maxWidth))
                        echofont(string.rep("-", maxWidth))
                    else
                        local chw = widths[1 + chIdx]
                        for i = 0, chw - 1 do
                            local b = bit(charData, charStart + stride * line + i)
                            -- echofont(b and "X" or ".")
                            echofont(b and "\u{2588}" or ".")
                            table.insert(bmpDataArr, b and '\x00' or '\xFF')
                        end

                        if chw < maxWidth then
                            -- Pad the image if necessary
                            table.insert(bmpDataArr, string.rep('\xFF', maxWidth - chw))
                            echofont(string.rep(" ", maxWidth - chw))
                        end
                    end
                    echofont(" ") -- DEBUG
                end
                echofont("\n") -- DEBUG
            end
            echofont("\n") -- DEBUG
        end

        local bmpData = table.concat(bmpDataArr)
        assert(#bmpData, 256 * maxWidth * height)

        local mbm = require("mbm")
        local bitmapw = 32 * maxWidth
        local bitmap = mbm.Bitmap {
            data = bmpData,
            len = #bmpData,
            width = bitmapw,
            height = 8 * height,
            bpp = 8,
            -- isColor = false,
            mode = KColorgCreate256GrayMode,
            stride = bitmapw,
            paletteSz = 0,
            compression = mbm.ENoBitmapCompression,
            imgStart = 0,
            imgLen = #bmpData
        }
        local metrics = {
            name = name,
            charh = height,
            ascent = height - descent,
            maxwidth = maxWidth,
            encoding = "IBM 850",
            firstch = 0,
            widths = widths,
        }
        return {
            Font {
                metrics = metrics,
                bitmap = bitmap
            }
        }
    end
end

-- Based on "Psion GDR Font Store File Format" by Fabrice Cappaert
function parseGdr(data)
    local uid1, uid2, uid3, checksum, rootStreamOffset = string.unpack("<I4I4I4I4I4", data)
    assert(uid1 == KUidDirectFileStore and uid2 == KFontStoreFileUid, "Not a GDR file!")
    assert(require("crc").getUidsChecksum(uid1, uid2, uid3) == checksum, "Bad UID checksum!")

    local translatorVersion, collectionUid, aspectRatio, dataStreamOffset =
        string.unpack("<I4I4I4I4", data, 1 + rootStreamOffset)
    -- printf("translatorVersion = %08X collectionUid = %08X aspectRatio = %08X\n",
    --     translatorVersion, collectionUid, aspectRatio)
    assert(translatorVersion == 0x22, "Bad GDR translatorVersion")

    -- Fonts
    local result = {}
    -- local fontStructs = {} -- for debugging only, at this point
    local fontsByUid = {}
    local numFonts, pos = string.unpack("<I4", data, 1 + dataStreamOffset)
    for i = 1, numFonts do
        local uid, posture, weight, proportional, height, ascent, maxAdvance, maxNormAdvance, bitmapsEncoding,
            numRanges, nextPos = string.unpack("<I4 B B B B B B B I4 I4", data, pos)
        -- print("uid, posture, weight, proportional, height, ascent, maxAdvance, maxNormAdvance, bitmapsEncoding, numRanges",
        --     uid, posture, weight, proportional, height, ascent, maxAdvance, maxNormAdvance, bitmapsEncoding, numRanges)
        assert(bitmapsEncoding == 0, "Unexpected font bitmap encoding")
        pos = nextPos

        local characterRanges = {}
        for j = 1, numRanges do
            local first, last, metricsPtr, bitmapsPtr, nextPos = string.unpack("<I2I2I4I4", data, pos)
            characterRanges[j] = {
                first = first,
                last = last,
                metricsPtr = metricsPtr,
                bitmapsPtr = bitmapsPtr,
            }
            pos = nextPos
        end

        local widths = {}
        local lpad = {}
        local rpad = {}
        for i = 1, 256 do
            widths[i] = 0
            lpad[i] = 0
            rpad[i] = 0
        end

        -- The font struct doesn't have the maxWidth, only the maximum _advance_ which includes left and right padding,
        -- which we're not interested in for constructing the bitmap. We want the maximum width as per what the glyph
        -- bitmaps use, which means iterating all the character metrics.
        local maxWidth = 0
        for _, range in ipairs(characterRanges) do
            local metrics = getGlyphMetrics(data, 1 + range.metricsPtr)
            assert(#metrics == range.last + 1 - range.first, "Wrong number of glyphs for this character range!")
            range.metrics = metrics
            for i, metric in ipairs(metrics) do
                local ch = range.first + (i - 1)
                -- printf("Rendering char 0x%02X\n", ch)
                widths[ch + 1] = metric.width
                lpad[ch + 1] = metric.leftBearing
                rpad[ch + 1] = metric.rightBearing
                maxWidth = math.max(maxWidth, metric.width)
            end
        end
        assert(maxWidth > 0, "No non-zero-width characters??")
        -- local fontStruct = {
        --     uid = uid,
        --     height = height,
        --     ascent = ascent,
        --     maxWidth = maxWidth,
        --     characterRanges = characterRanges,
        -- }
        -- fontStructs[i] = fontStruct
        local font = Font {
            data = data,
            characterRanges = characterRanges,
            metrics = {
                uid = uid,
                charh = height,
                ascent = ascent,
                maxwidth = maxWidth,
                encoding = "windows-1252",
                firstch = 0,
                widths = widths,
                lpad = lpad,
                rpad = rpad,
            }
        }
        result[i] = font
        fontsByUid[uid] = font
    end
    -- print(dump(fontStructs))

    -- Typefaces
    --
    -- Typefaces contain multiple fonts in a single family with a different UID for each size. The same UID can appear
    -- multiple times with different hscale+vscale (although we will ignore all which aren't hscale=vscale=1). The same
    -- font can appear in multiple typefaces, for eg in Eon.gdr TinyFont height=4 appears in all of Arial/Times/Courier
    -- presumably because at that scale they'd all be indistinguishable anyway (this doesn't matter for OPL which only
    -- does font selection by UID so the typeface groupings are irrelevant). Basically the only reason to care about
    -- parsing the typeface section is for the font name which is itself only for debugging - everything else is
    -- unimportant.
    local fontTypefaces = {} -- for deciding if font is unique to a typeface
    local numTypefaces, pos = string.unpack("<I4", data, pos)
    for i = 1, numTypefaces do
        local name, flags, numLinkedFonts
        name, pos = readSpecialString(data, pos)
        flags, numLinkedFonts, pos = string.unpack("<BI4", data, pos)
        -- printf("Typeface %s numFonts=%d\n", name, numLinkedFonts)
        for j = 1, numLinkedFonts do
            local uid, hscale, vscale
            uid, hscale, vscale, pos = string.unpack("<I4BB", data, pos)
            -- printf("Linked font %d = %08X hscale=%d vscale=%d\n", j, uid, hscale, vscale)

            if fontTypefaces[uid] == nil then
                fontTypefaces[uid] = {}
            end
            fontTypefaces[uid][name] = true
        end
    end

    for uid, typefaces in pairs(fontTypefaces) do
        local typefacesArray = sortedKeys(typefaces)
        if #typefacesArray == 1 then
            local font = fontsByUid[uid]
            if font then
                font.metrics.name = string.format("%s %d", typefacesArray[1], font.metrics.charh)
            else
                printf("Warning: couldn't find font for uid %08X\n", uid)
            end
        end
    end

    return result
end

function getGlyphMetrics(data, pos)
    local num, pos = string.unpack("<I4", data, pos)
    local result = {}
    for i = 1, num do
        local bmpOffset, ascent, height, leftBearing, advance, rightBearing, pad, nextPos =
            string.unpack("<I2bBbBbB", data, pos)
        -- printf("Char %d lb=%d rb=%d advance=%d\n", i-1, leftBearing, rightBearing, advance)
        pos = nextPos
        table.insert(result, {
            bmpOffset = bmpOffset,
            ascent = ascent,
            height = height,
            leftBearing = leftBearing,
            advance = advance,
            rightBearing = rightBearing,
            width = (advance - leftBearing) - rightBearing,
        })
    end
    return result
end

function Font:getGdrFontBitmap()
    -- Reuse Chunk logic to give us a memory buffer we can easily read/write
    local chunk = require("memory").Chunk { address = 0, shadow = {} }
    local bitmapw = 32 * self.metrics.maxwidth -- 32 chars per row
    local bitmaph = 8 * self.metrics.charh -- 8 chars per column
    local bitmapSz = bitmapw * bitmaph
    chunk:setSize(1024 * 1024)
    local bmpBuf = chunk:allocAddr(bitmapSz)
    -- Font bitmap background should be white
    bmpBuf:fill(chunk:getAllocLen(bmpBuf.offset), 0xFF)

    for _, range in ipairs(self.characterRanges) do
        for i, charMetrics in ipairs(range.metrics) do
            local ch = range.first + (i - 1)
            if ch >= 256 then
                printf("Warning: font %s has unicode characters not supported by the renderer\n", self.metrics.name)
                break
            end
            -- printf("Rendering char 0x%02X\n", ch)

            -- These are where the glyph will ultimately be rendered to in the resulting bitmap
            local bmpx = (ch % 32) * self.metrics.maxwidth
            local bmpy = (ch // 32) * self.metrics.charh + (self.metrics.ascent - charMetrics.ascent)

            if charMetrics.height > self.metrics.charh then
                -- This is allowed but messes up our concept of a font bitmap
                printf("Warning: font %s character %d exceeds the font height\n", font.name, ch)
            end

            local ptr = bmpBuf + (bmpy * bitmapw) + bmpx
            local bitmapStartPos = 1 + range.bitmapsPtr + charMetrics.bmpOffset + 4 -- +4 to skip over the size word
            local glyphBits = self.data:sub(bitmapStartPos)
            local bitIdx = 0
            local function readPattern()
                local result = {}
                for i = 0, charMetrics.width - 1 do
                    result[i + 1] = bit(glyphBits, bitIdx + i) and '\x00' or '\xFF'
                end
                bitIdx = bitIdx + charMetrics.width
                return table.concat(result)
            end
            local y = 0
            while y < charMetrics.height do
                local mode = bit(glyphBits, bitIdx)
                local count = bit4(glyphBits, bitIdx + 1)
                bitIdx = bitIdx + 5
                if mode then
                    -- read 'count' patterns as-is
                    -- printf("Mode 1 count %d\n", count)
                    for i = 1, count do
                        if y >= charMetrics.height then
                            printf("mode=1 count=%d writing past character bounds!\n", count)
                            break
                        end
                        local pattern = readPattern()
                        assert(#pattern == charMetrics.width)
                        ptr:write(pattern)
                        ptr = ptr + bitmapw -- Add stride to get to the next row of the bitmap
                        y = y + 1
                    end
                else
                    -- repeat next pattern 'count' times
                    -- printf("Mode 0 count %d\n", count)
                    local pattern = readPattern()
                    assert(#pattern == charMetrics.width)
                    for i = 1, count do
                        if y >= charMetrics.height then
                            printf("mode=0 count=%d writing past character bounds!\n", count)
                            break
                        end
                        ptr:write(pattern)
                        ptr = ptr + bitmapw -- Add stride to get to the next row of the bitmap
                        y = y + 1
                    end
                end
            end
        end
    end

    local bmpData = bmpBuf:read(bitmapSz)
    local mbm = require("mbm")
    local bitmap = mbm.Bitmap {
        data = bmpData,
        len = #bmpData,
        width = bitmapw,
        height = bitmaph,
        bpp = 8,
        mode = KColorgCreate256GrayMode,
        stride = bitmapw,
        paletteSz = 0,
        compression = mbm.ENoBitmapCompression,
        imgStart = 0,
        imgLen = #bmpData
    }
    return bitmap
end

return _ENV
