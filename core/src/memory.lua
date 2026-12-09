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

local chunkstride = 4
local strideshift = 2

-- Redeclare a bunch of things local for the (probably minute) performance gain that gives
local EWord = DataTypes.EWord
local ELong = DataTypes.ELong
local EReal = DataTypes.EReal
local EString = DataTypes.EString
local EWordArray = DataTypes.EWordArray
local ELongArray = DataTypes.ELongArray
local ERealArray = DataTypes.ERealArray
local EStringArray = DataTypes.EStringArray
local math_max = math.max
local string_pack = string.pack
local string_unpack = string.unpack
local string_sub = string.sub
local fmt = string.format
local isArrayType = isArrayType
local type = type
local assert = assert

local ValSize = {
    [EWord] = 2,
    [ELong] = 4,
    [EReal] = 8,
}
local FmtForType = {
    [EWord] = "<i2",
    [ELong] = "<i4",
    [EReal] = "<d",
}

Chunk = class {
    -- data is stored as 32-bit ints from self[0] to self[size//4 -1]
    address = 0, -- Note, chunk must start on a chunkstride boundary
    maxIdx = 0, -- A convenience for dump() when using unsized Chunks
    size = nil, -- Must be set to use alloc
    checkHeap = false,
    shadow = nil, -- Tracks heap metadata but is sparse (ie doesn't have actual data in, just heap cell headers)
}

local function setShadowWord(chunk, idx, val)
    chunk[idx] = val
    chunk.shadow[idx] = val
end

local function getShadowWord(chunk, idx)
    local val = chunk[idx] or 0
    if chunk.checkHeap then
        local expected = chunk.shadow[idx] or 0
        if val ~= expected then
            error(fmt("HEAP CORRUPTION: cell index %d (%08X) is %08X in heap but %08X in shadow", idx,
                idx << strideshift, val, expected))
        end
    end
    return val
end

local function clearShadowWord(chunk, idx)
    chunk.shadow[idx] = nil
end

function Chunk:checkRange(addr)
    local max = self.address + self.size
    if addr < self.address or addr >= max then
        error(fmt("Address 0x%08X out of bounds %08X-%08X", addr, self.address, max), 2)
    end
    return addr - self.address
end

function Chunk:checkShadow()
    for idx, shadowVal in pairs(self.shadow) do
        local actualVal = self[idx]
        -- printf("Checking %d (%08X) = %08X\n", idx, idx << strideshift, actualVal)
        if actualVal ~= shadowVal then
            return fmt("Heap cell %d (%08X) is %08X in heap but %08X in shadow", idx, idx << strideshift,
                actualVal, shadowVal)
        end
    end
    return nil
end

local function word(self, idx)
    local result = string_pack("<I4", self[idx] or 0)
    return result
end

local function setword(self, idx, data, dataPos)
    self[idx] = string_unpack("<I4", data, dataPos)
end

local function hexdump(word)
    return string.format("%02X%02X%02X%02X", string.byte(word, 1, 4))
end

function Chunk:read(offset, len)
    assert(offset >= 0, "Attempt read before start of chunk!")
    local rem = offset % chunkstride
    local idx = offset >> strideshift
    local words = {}
    local i = 1
    if rem ~= 0 then
        local w = word(self, idx)
        w = string_sub(w, 1 + rem, rem + len)
        words[i] = w
        i = i + 1
        len = len - #w
        idx = idx + 1
    end
    while len > 0 do
        local w = word(self, idx)
        if len >= chunkstride then
            words[i] = w
            len = len - chunkstride
        else
            words[i] = string_sub(w, 1, len)
            len = 0
        end
        idx = idx + 1
        i = i + 1
    end
    return table.concat(words)
end

function Chunk:dump(start, len)
    if not start then
        start = 0
        len = start.size or (self.maxIdx << strideshift)
    end
    local startIdx = start >> strideshift
    local maxIdx = (start + len) >> strideshift
    for i = startIdx, maxIdx - 1, 4 do
        local str = word(self, i) .. word(self, i + 1) .. word(self, i + 2) .. word(self, i + 3)
        str = str:gsub("[\x00-\x1F\x7F-\xFF]", ".")
        printf("%08X: %s %s %s %s  %s\n", self.address + i * chunkstride,
            hexdump(word(self, i)),
            hexdump(word(self, i + 1)),
            hexdump(word(self, i + 2)),
            hexdump(word(self, i + 3)),
            str)
    end
end

function Chunk:write(offset, data)
    assert(offset >= 0, "Attempt write before start of chunk!")
    local rem = offset % chunkstride
    local idx = offset >> strideshift
    local dataIdx = 0

    if rem ~= 0 then
        local w = word(self, idx)
        local firstPiece = string_sub(data, 1, chunkstride - rem)
        local newVal = string_sub(w, 1, rem) .. firstPiece
        if #newVal < chunkstride then
            -- data does not reach to the end of the word, have to add the original tail
            -- ie must be oNoo oNNo or ooNo (o=orig byte, N = new byte from data)
            newVal = newVal .. string_sub(w, -(chunkstride - #newVal))
        end
        -- print(rem, hexEscape(firstPiece))
        assert(#newVal == chunkstride)
        setword(self, idx, newVal)
        idx = idx + 1
        dataIdx = #firstPiece
    end

    local dataLen = #data
    while dataIdx < dataLen do
        if dataIdx + chunkstride <= dataLen then
            setword(self, idx, data, 1 + dataIdx)
            dataIdx = dataIdx + chunkstride
        else
            local lastPiece = string_sub(data, 1 + dataIdx)
            assert(#lastPiece < chunkstride)
            local newVal = lastPiece .. string_sub(word(self, idx), -(chunkstride - #lastPiece))
            assert(#newVal == chunkstride)
            setword(self, idx, newVal)
            dataIdx = dataLen
        end
        idx = idx + 1
    end

    self.maxIdx = math_max(self.maxIdx, idx)
end

-- Optimised version of Chunk:write(offset, string.rep("\0", length))
function Chunk:clear(offset, length)
    self:fill(offset, length, 0)
end

function Chunk:fill(offset, length, b)
    assert(offset % chunkstride == 0, "Cannot zero from a non-aligned address!")
    assert(length % chunkstride == 0, "Cannot zero a non-aligned length!")
    assert(b >= 0 and b <= 0xFF, "Cannot fill with a non-byte value!")
    local fillword = b | (b << 8) | (b << 16) | (b << 24)
    for i = offset >> strideshift, (offset + length - 1) >> strideshift do
        self[i] = fillword
    end
end

local prefixSize = {
    [EWord] = 0,
    [ELong] = 0,
    [EReal] = 0,
    [EString] = 1,
    [EWordArray] = 2,
    [ELongArray] = 2,
    [ERealArray] = 2,
    [EStringArray] = 3,
}

function Chunk:getVariableAtOffset(offset, type)
    local var = Variable {
        _type = type,
        _chunk = self,
        _offset = offset,
    }

    return var
end

function Chunk:allocVariable(type, stringMaxLen, arrayLen)
    local valType = type & 0xF
    local prefix = prefixSize[type]
    local sz
    if valType == EString then
        sz = 1 + stringMaxLen
    else
        sz = ValSize[valType]
    end
    if isArrayType(type) then
        sz = sz * arrayLen
    end
    local allocOffset = self:alloc(sz + prefix)
    assert(allocOffset, "OOM in allocVariable!")
    local result = self:makeNewVariable(allocOffset, type, stringMaxLen, arrayLen)
    result._allocOffset = allocOffset
    return result
end

-- In-place constructs a variable at startOffset
function Chunk:makeNewVariable(startOffset, type, stringMaxLen, arrayLen)
    local offset = startOffset + prefixSize[type]
    local result = self:getVariableAtOffset(offset, type)
    result:fixup(stringMaxLen, arrayLen)
    return result
end

function Chunk:setSize(len)
    assert(self.size == nil and self[0] == nil and self.maxIdx == 0, "Cannot resize chunks!")
    assert(len & 0x3 == 0, "Chunk size must be aligned!")
    self.size = len
    setShadowWord(self, 0, 1) -- 0 always points to the first free cell
    setShadowWord(self, 1, len) -- Cell size of the first (and only) free cell)
    setShadowWord(self, 2, 0) -- Next free cell index (ie, no more)
end

function Chunk:alloc(len)
    -- printf("alloc(%d) ", len)
    -- printf("freeCellList before: %s ", self:freeCellListStr())
    -- printf("\n")

    if len == 0 then
        -- This should result in a allocation rounded up to the word size
        len = 1
    end

    len = (len + 3) & ~3
    local freeCellPtrIdx = 0
    local idx, cellLen
    while true do
        idx = getShadowWord(self, freeCellPtrIdx)
        if idx == 0 then
            -- No more free cells
            print("OOM!")
            -- printf("Free cells: %s\n", self:freeCellListStr())
            -- self:dump(0x700)
            -- error("OOM DOOM")
            return nil
        end
        cellLen = getShadowWord(self, idx)
        if cellLen >= len + 4 then
            -- Found a big enough cell
            break
        end
        freeCellPtrIdx = idx + 1
    end
    -- print("idx", idx)
    local nextFreeCellIdx = getShadowWord(self, idx + 1)
    -- print("nextFreeCellIdx", nextFreeCellIdx)
    local remaining = cellLen - (len + 4)
    -- print("remaining", remaining)
    if remaining >= 8 then
        -- There's room to split the cell
        setShadowWord(self, idx, len + 4)
        local newCellIdx = idx + 1 + (len >> strideshift)
        -- print("newCellIdx", newCellIdx)
        setShadowWord(self, newCellIdx, remaining)
        setShadowWord(self, newCellIdx + 1, nextFreeCellIdx)
        nextFreeCellIdx = newCellIdx
    end
    setShadowWord(self, freeCellPtrIdx, nextFreeCellIdx)
    -- Now this is no longer a free cell, the next word is no longer protected so remove from the shadow
    clearShadowWord(self, idx + 1)
    local result = (idx + 1) << strideshift
    -- printf("--> 0x%X freeCellList after: %s\n", result, self:freeCellListStr())
    -- self:write(result, string.rep("\xAA", len))
    return result
end

function Chunk:allocz(len)
    -- printf("Chunk:allocz(%d)\n", len)
    local result = self:alloc(len)
    if result then
        self:clear(result, self:getAllocLen(result))
    end
    -- printf("freeCellList after allocz: %s\n", self:freeCellListStr())
    -- printf(" -> 0x%X alloclen=%d\n", result, result or 0 and self:getAllocLen(result) or 0)
    return result
end

function Chunk:allocAddr(len, clear)
    local offset = assert(self:alloc(len))
    if clear then
        self:clear(offset, self:getAllocLen(offset))
    end
    return Addr { chunk = self, offset = offset }
end

function Chunk:freeCellList()
    local result = {}
    local i = 1
    local fc = self[0] or 0
    while fc ~= 0 do
        result[i] = fc
        i = i + 1
        fc = self[fc + 1] or 0
    end
    return result
end

function Chunk:freeCellListStr()
    local list = self:freeCellList()
    local parts = {}
    for i, idx in ipairs(self:freeCellList()) do
        parts[i] = string.format("%X+%X", idx * 4, self:getCellLen(idx))
    end
    return table.concat(parts, ",")
end

-- This isn't a complicated calculation, it's more for clarity
function Chunk:getCellLen(cellIdx)
    return getShadowWord(self, cellIdx)
end

function Chunk:getAllocLen(offset)
    return self:getCellLen((offset - 4) >> strideshift) - 4
end

function Chunk:free(offset)
    -- printf("free(0x%X) len=%X\n", offset, self:getCellLen((offset >> strideshift) - 1))
    -- printf("freeCellList before: %s\n", self:freeCellListStr())
    assert(offset & 3 == 0, "Bad offset to free!")
    -- self:write(offset, string.rep("\xDD", self:getAllocLen(offset)))
    local cellIdx = (offset >> strideshift) - 1
    local cellLen = self:getCellLen(cellIdx)
    self:declareFreeCell(cellIdx, cellLen)
end

function Chunk:declareFreeCell(cellIdx, cellLen)
    setShadowWord(self, cellIdx, cellLen) -- In the case of Chunk:free() this is already set, but do it here anyway to handle realloc

    -- Find the freeCell immediately before where this should go
    local prev = -1
    local fc = getShadowWord(self, prev + 1)
    while fc ~= 0 do
        if fc > cellIdx then
            break
        end
        prev = fc
        fc = getShadowWord(self, prev + 1)
    end

    local nextCell = getShadowWord(self, prev + 1)
    -- printf("declareFreeCell(%X): prev=%X next=%X\n", cellIdx << strideshift, prev << strideshift, nextCell << strideshift)
    setShadowWord(self, prev + 1, cellIdx) -- prev->next = cellIdx
    setShadowWord(self, cellIdx + 1, nextCell) -- cell->next = nextCell

    -- Now check if we can coelsce cell with either its prev or its next
    if nextCell > 0 and cellIdx + (cellLen >> strideshift) == nextCell then
        -- printf("Merging cell %X len %d with next %X\n", cellIdx << strideshift, cellLen, nextCell << strideshift)
        cellLen = cellLen + self:getCellLen(nextCell)
        local newNextCellIdx = getShadowWord(self, nextCell + 1)
        clearShadowWord(self, nextCell)
        clearShadowWord(self, nextCell + 1)
        setShadowWord(self, cellIdx, cellLen)
        setShadowWord(self, cellIdx + 1, newNextCellIdx)
        nextCell = newNextCellIdx
    end
    if prev > 0 and prev + (self:getCellLen(prev) >> strideshift) == cellIdx then
        -- printf("Merging cell %X with prev %X len %d\n", cellIdx << strideshift, prev << strideshift, self:getCellLen(prev))
        clearShadowWord(self, cellIdx)
        clearShadowWord(self, cellIdx + 1)
        setShadowWord(self, prev, self:getCellLen(prev) + cellLen) -- set prev cellLen
        setShadowWord(self, prev + 1, nextCell)
    end
    -- printf("freeCellList after: %s\n", self:freeCellListStr())
end

function Chunk:realloc(offset, sz)
    -- printf("realloc(0x%X, %d) freeCellList before: %s \n", offset, sz, self:freeCellListStr())
    if sz == 0 then
        -- This should result in a allocation rounded up to the word size
        sz = 1
    end

    -- Alloc lens are always rounded to a word size (technically they should be 2-byte aligned on SIBO but hopefully
    -- nothing cares to that degree)
    sz = (sz + 3) & ~3

    local allocLen = self:getAllocLen(offset)
    if sz <= allocLen then
        -- Shrink in place
        local cellIdx = (offset - 4) >> strideshift
        if allocLen - sz >= 8 then
            setShadowWord(self, cellIdx, sz)
            self:declareFreeCell((offset + sz) >> strideshift, allocLen - sz)
        end
        return offset
    else
        local newOffset = self:alloc(sz)
        self:aligned_memcpy(newOffset, offset, allocLen)
        self:free(offset)
        return newOffset
    end
end

local function inrange(min, val, rangeLen)
    return val >= min and val < min + rangeLen
end

-- must be non-overlapping, src, dest and len must all be a multiple of chunkstride
function Chunk:aligned_memcpy(dest, src, len)
    local srcIdx = src >> strideshift
    local destIdx = dest >> strideshift
    for i = 0, (len >> strideshift) - 1 do
        self[destIdx + i] = self[srcIdx + i]
    end
end

function Chunk:memmove(dest, src, len)
    if inrange(src, dest, src + len) or inrange(src, dest + len, src + len) then
        -- overlapping just do it the dumb way
        self:write(dest, self:read(src, len))
    elseif dest % chunkstride ~= 0 or src % chunkstride ~= 0 or len % chunkstride ~= 0 then
        -- unaligned, ditto
        self:write(dest, self:read(src, len))
    else
        self:aligned_memcpy(dest, src, len)
    end
end

Variable = class {
    _type = nil,
    _chunk = nil,
    _offset = nil, -- relative to start of _chunk
    _arrayLen = nil,
    _stringMaxLen = nil,
    __name = "Variable",
}

function Variable:__index(k)
    local v = Variable[k]
    if v then
        return v
    end

    -- Support array indexing, for array vars (do away with intermediary
    -- ArrayValue object since that isn't really an OPL concept).
    if type(k) == "number" then
        local t = self:type()
        assert(isArrayType(t), "Cannot array index a non-array Variable!")
        local len = self:arrayLen()
        if not (k > 0 and k <= len) then
            -- error(KErrSubs)
            error(string.format("Out of bounds: %d len=%d", k, len)) -- for %s\n", k, len, self))
        end
        local result = self._chunk:getVariableAtOffset(self._offset + (k - 1) * self:stride(), t & 0xF)
        if t == EStringArray then
            -- It's important to set _stringMaxLen because strings inside arrays
            -- don't have the max len field in the same place and there's no way
            -- for result to know where the correct location is (given how we're
            -- currently structuring the Variable object).
            result._stringMaxLen = self:stringMaxLen()
        end
        rawset(self, k, result) -- Cache for future
        return result
    end

    -- Fallback for accessing a non-existent member
    return nil
end

-- Convenience syntax to allow `foo[3] = bar` as well as `foo[3](bar)`
function Variable:__newindex(k, v)
    if type(k) == "number" then
        local t = self:type()
        assert(isArrayType(t), "Cannot array index assign to a non-array Variable!")
        self[k](v)
    else
        rawset(self, k, v)
    end
end

function Variable:__tostring()
    return string.format("<var %s>", DataTypes[self._type])
end

-- local sets = 0
-- local gets = 0
function Variable:__call(val)
    local t = self._type
    local chunk = self._chunk
    local offset = self._offset
    local offsetAlign = offset & 0x3
    local idx = offset >> strideshift
    if val ~= nil then
        -- Set value
        -- sets = sets + 1
        -- See comment on Addr._bnot() for how this works.
        -- The logic is "if type is EWord or ELong and val is an Addr rather than a number"
        if t < 2 and not ~val then
            -- Assigning an Addr to an integer variable...
            val = val:intValue()
        end

        -- Optmised cases
        if t == EWord and offsetAlign == 0 then
            chunk[idx] = ((chunk[idx] or 0) & 0xFFFF0000) | (val & 0xFFFF)
            return
        elseif t == EWord and offsetAlign == 2 then
            chunk[idx] = ((chunk[idx] or 0) & 0xFFFF) | ((val << 16) & 0xFFFF0000)
            return
        elseif t == ELong and offsetAlign == 0 then
            chunk[idx] = val & 0xFFFFFFFF
        elseif isArrayType(t) then
            error("Cannot assign to an array variable")
        end
        
        -- Slow path
        local data
        if t == EString then
            if type(val) ~= "string" then
                error("Cannot assign a "..type(val).." value to a string variable")
            end
            if #val > self:stringMaxLen() then
                printf("String too long: maxlen=%d val='%s'\n", self:stringMaxLen(), hexEscape(val))
                error(KErrStrTooLong)
            end
            data = string_pack("<B", #val)..val
        elseif t == EReal then
            -- See https://github.com/inseven/opolua/issues/707#issuecomment-5222015874 for why we flip the data around
            local d = string_pack("<d", val)
            data = string_sub(d, 5)..string_sub(d, 1, 4)
        else
            data = string_pack(FmtForType[t], val)
        end
        chunk:write(offset, data)
    else
        -- gets = gets + 1
        -- Get value
        if t == EWord and offsetAlign == 0 then
            -- Optimisation
            local ret = (chunk[idx] or 0) & 0xFFFF
            if ret & 0x8000 ~= 0 then
                -- Have to sign extend it
                ret = ret | ~0xFFFF
            end
            return ret
        elseif t == EWord and offsetAlign == 2 then
            local ret = ((chunk[idx] or 0) & 0xFFFF0000) >> 16
            if ret & 0x8000 ~= 0 then
                -- Have to sign extend it
                ret = ret | ~0xFFFF
            end
            return ret
        elseif t == ELong and offsetAlign == 0 then
            local ret = chunk[idx] or 0
            if ret & 0x80000000 ~= 0 then
                -- Have to sign extend it
                ret = ret | ~0xFFFFFFFF
            end
            return ret
        elseif t == EString then
            local len = string_unpack("B", chunk:read(offset, 1))
            return chunk:read(offset + 1, len)
        elseif isArrayType(t) then
            error("Cannot get the value of an array variable")
        else
            -- Fall back to the slow path
            local bytes = chunk:read(offset, ValSize[t])
            if t == EReal then
                -- See https://github.com/inseven/opolua/issues/707#issuecomment-5222015874 for why we flip the data around
                bytes = string_sub(bytes, 5)..string_sub(bytes, 1, 4)
            end
            local result = string_unpack(assert(FmtForType[t]), bytes)
            return result
        end
    end
end

function Variable:fixup(stringMaxLen, arrayLen)
    if self._type & 0xF == EString then
        assert(stringMaxLen, "Initializing a string variable requires max length to be specified")
        self._chunk:write(self._offset - 1, string_pack("BB", stringMaxLen, 0))
        self._stringMaxLen = stringMaxLen -- might as well set this while we're here
    end
    if isArrayType(self._type) then
        assert(arrayLen, "Initializing an array variable requires the array length to be specified")
        local arrayFixupIndex = (self._type == DataTypes.EStringArray) and self._offset - 3 or self._offset - 2
        self._chunk:write(arrayFixupIndex, string_pack("<I2", arrayLen))
        self._arrayLen = arrayLen -- might as well set this while we're here
    end
end

function Variable:type()
    return rawget(self, "_type")
end

function Variable:addressOf()
    return Addr {
        chunk = self._chunk,
        offset = self._offset,
    }
end

function Variable:stride()
    local valType = self:type() & 0xF
    if valType == EString then
        return 1 + self:stringMaxLen()
    else
        return assert(ValSize[valType])
    end
end

function Variable:free()
    assert(self._allocOffset, "Cannot free a non-alloced variable!")
    self._chunk:free(self._allocOffset)
    self._allocOffset = nil
    self._offset = nil
end

-- We don't have a size API because that would be ambiguous as to whether it
-- should include any array length or string max length bytes that come before
-- Variable._offset.
function Variable:endOffset()
    local valSize = self:stride()
    if isArrayType(self._type) then
        return self._offset + valSize * self:arrayLen()
    else
        return self._offset + valSize
    end
end

-- Note, this definition works fine for both strings and string arrays because
-- they both put the max len byte at the same place relative to self._offset
-- (but not for strings _in_ arrays, see comment below).
function Variable:stringMaxLen()
    assert(self._type & 0xF == EString, "Bad variable type in stringMaxLen!")
    if not self._stringMaxLen then
        -- We ensure _stringMaxLen is always set for array members, so we don't have to worry about that case.
        -- Equally a variable's max length can't change so it's safe to cache this.
        self._stringMaxLen = string_unpack("B", self._chunk:read(self._offset - 1, 1))
    end
    return self._stringMaxLen
end

function Variable:arrayLen()
    assert(isArrayType(self._type), "Bad variable type in arrayLen!")
    if not self._arrayLen then
        local arrayLenIndex = (self._type == DataTypes.EStringArray) and self._offset - 3 or self._offset - 2
        self._arrayLen = string_unpack("<I2", self._chunk:read(arrayLenIndex, 2))
    end
    return self._arrayLen
end

-- Providing Chunk.__tostring isn't defined, this defines a unique string for any chunk and offset combination.
local function uniqueKey(chunk, offset)
    return fmt("%s_%x", tostring(chunk):match("^table: (.*)"), offset)
end

function Variable:uniqueKey()
    return uniqueKey(self._chunk, self._offset)
end

function Variable:getAddress()
    return self._chunk.address + self._offset
end

function Variable:isPending()
    local t = self:type()
    if t == DataTypes.EWord then
        return self() == KErrFilePending
    elseif t == DataTypes.ELong then
        return self() == KRequestPending
    else
        error("Bad type for isPending")
    end
end

function Variable:setPending()
    local t = self:type()
    if t == DataTypes.EWord then
        self(KErrFilePending)
    elseif t == DataTypes.ELong then
        self(KRequestPending)
    else
        error("Bad type for isPending")
    end
end

--

Addr = class {
    chunk = nil,
    offset = 0,
    __name = "Addr",
}

local function getAddrAndOffset(lhs, rhs)
    -- Either of lhs or rhs could be the Addr, but it's an error if somehow
    -- both are (that would indicate the program has added 2 addresses together,
    -- which never makes sense to do)
    local lt = type(lhs)
    if lt == "table" then
        assert(type(rhs) == "number", "Bad rhs to getAddrAndOffset!")
        return lhs, rhs
    else
        assert(lt == "number", "Bad lhs to getAddrAndOffset!")
        -- Don't need to check rhs in this case, we wouldn't be here if it wasn't a table with a Addr metatable
        return rhs, lhs
    end
end

function Addr.__add(lhs, rhs)
    local addr, offset = getAddrAndOffset(lhs, rhs)
    if offset == 0 then
        -- No change
        return addr
    end

    local newOffset = addr.offset + offset
    return Addr {
        chunk = addr.chunk,
        offset = newOffset,
    }
end

function Addr.__sub(lhs, rhs)
    if not ~lhs and not ~rhs then
        -- Subtracting two addresses results in a number
        assert(lhs.chunk == rhs.chunk, "Unrelated addresses!")
        return lhs.offset - rhs.offset
    end

    local addr, offset = getAddrAndOffset(lhs, rhs)
    return Addr.__add(addr, -offset)
end

-- Fast path optimisation hack for when a value is probably an integer in which
-- case no further action is needed, but might be an Addr in which case a slow
-- path is needed. Code can use `not ~val` to test if it's an Addr, because
-- ~val on any number value will always return a truthy value.
--
-- This is measurably faster in microbenchmarks, see:
--     time lua tbench_typenumber.lua
-- versus
--     time lua tbench_bnot.lua
function Addr.__bnot()
    return false
end

function Addr:__tostring()
    return fmt("0x%08X", self.chunk.address + self.offset)
end

-- This is a defense against code accidentally using an Addr as if it were a Variable
function Addr.__newindex()
    error("Cannot declare values in Addr!")
end

-- replacement for dereference
function Addr:asVariable(type)
    return self.chunk:getVariableAtOffset(self.offset, type)
end

function Addr:intValue()
    return self.chunk.address + self.offset
end

function Addr:read(len)
    return self.chunk:read(self.offset, len)
end

function Addr:readCStr(maxLen)
    local data = self.chunk:read(self.offset, math.min(maxLen, self.chunk.size - self.offset))
    local str = string.unpack("z", data)
    return str
end

function Addr:write(data)
    return self.chunk:write(self.offset, data)
end

function Addr:writeArray(array, valueType)
    local valSz = assert(ValSize[valueType], "Bad type to writeArray")
    local fmt = FmtForType[valueType]
    local parts = {}
    for i, val in ipairs(array) do
        parts[i] = string_pack(fmt, val)
    end
    self.chunk:write(self.offset, table.concat(parts))
end

function Addr:uniqueKey()
    return uniqueKey(self.chunk, self.offset)
end

function Addr:dump(len)
    self.chunk:dump(self.offset, len)
end

function Addr:fill(sz, b)
    self.chunk:fill(self.offset, sz, b)
end

function printStats()
    -- printf("gets = %d, sets = %d\n", gets, sets)
end

return _ENV
