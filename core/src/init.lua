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

-- We assume io and debug tables are opened, and we lock them down here.
local debug, io, os = debug, io, os
_G.io = nil
package.loaded.io = nil
_G.debug = {
    getinfo = debug.getinfo,
    getlocal = debug.getlocal,
    traceback = debug.traceback,
}
package.loaded.debug = _G.debug
_G.os = {
    date = os.date,
    time = os.time,
}
package.loaded.os = _G.os

require("const")

KLineBreakStr = string.char(KLineBreak)
KParagraphDelimiterStr = string.char(KParagraphDelimiter)

function module()
    return setmetatable({}, {__index=_G})
end

local classMt = {
    __call = function(classObj, obj)
        return setmetatable(obj or {}, classObj)
    end,
    __index = function(classObj, name)
        local super = rawget(classObj, "_super")
        if super then
            return super[name]
        end
    end,
}

function class(classObj)
    classObj.__index = classObj
    return setmetatable(classObj, classMt)
end

function enum(tbl)
    local result = {}
    for k, v in pairs(tbl) do
        result[k] = v
        result[v] = k
    end
    return result
end

json = {
    dictHintMetatable = {},
    null = function() error("json.null should never actually be called") end,
    encode = function(val) return dump(val, "json", nil, "    ") end,
    Dict = function(tbl) return setmetatable(tbl, json.dictHintMetatable) end,
}

local _jsonModule = nil

function json.decode(data, src)
    if _jsonModule == nil then
        _jsonModule = require("json")
    end
    local function traceback(err)
        if type(err) == "table" then
            err.traceback = debug.traceback(nil, 2)
            return err
        else
            return debug.traceback(err, 2)
        end
    end

    local ok, result = xpcall(_jsonModule.parse, traceback, data, src, json.null, json.dictHintMetatable)
    -- I guess we should probably translate the table-error-values here
    if not ok then
        if type(result) == "string" then
            error(result)
        else
            error(string.format("%s:%d:%d: %s\n%s", result.src.path, result.src.line, result.src.column, result.msg, result.traceback))
        end
    end
    return result
end

-- Might be overridden by native code impl
function doprint(str)
    io.stdout:write(str)
end

function printf(...)
    doprint(string.format(...))
end

function print(...)
    local nargs = select("#", ...)
    for i = 1, nargs do
        doprint(tostring(select(i, ...)))
        if i == nargs then
            doprint("\n")
        else
            doprint("\t")
        end
    end
end

function toint32(val)
    val = val & 0xFFFFFFFF
    if val & 0x80000000 ~= 0 then
        return ~0xFFFFFFFF | val
    else
        return val
    end
    return val
end

function toint16(val)
    val = val & 0xFFFF
    if val & 0x8000 ~= 0 then
        return ~0xFFFF | val
    else
        return val
    end
end

function touint16(val)
    return val & 0xFFFF
end

function touint32(val)
    return val & 0xFFFFFFFF
end

DataTypes = enum {
    EWord = 0, -- 2 bytes
    ELong = 1, -- 4 bytes
    EReal = 2, -- 8 bytes
    EString = 3,
    EWordArray = 0x80,
    ELongArray = 0x81,
    ERealArray = 0x82,
    EStringArray = 0x83,
}

function isArrayType(t)
    return t & 0x80 > 0
end

function arrayMemberType(t)
    assert(isArrayType(t))
    return t & ~0x80
end

DefaultSimpleTypes = {
    [DataTypes.EWord] = 0,
    [DataTypes.ELong] = 0,
    [DataTypes.EReal] = 0.0,
    [DataTypes.EString] = "",
}

SizeofType = {
    [DataTypes.EWord] = 2,
    [DataTypes.ELong] = 4,
    [DataTypes.EReal] = 8,
}

DataTypeSuffix = {
    [DataTypes.EWord] = "%",
    [DataTypes.ELong] = "&",
    [DataTypes.EReal] = "",
    [DataTypes.EString] = "$",
    [DataTypes.EWordArray] = "%",
    [DataTypes.ELongArray] = "&",
    [DataTypes.ERealArray] = "",
    [DataTypes.EStringArray] = "$",
}

-- Since we never have to worry about actual epoc error codes (eg -8 meaning
-- KErrBadHandle) we can just always use the OPL1993 values

KErrNone = 0
KErrNotReady = -62
KErrEvalSyntax = -87 -- Don't know what this is actually called, only used by EVAL
KStopErr = -999 -- Made this one up

Errors = enum {
    KErrNone = KErrNone,
    KErrNotReady = KErrNotReady,
    KStopErr = KStopErr,

    -- redefinitions from const.lua follow
    KErrGenFail = KErrGenFail,
    KErrInvalidArgs = KErrInvalidArgs,
    KErrOs = KErrOs,
    KErrNotSupported = KErrNotSupported,
    KErrUnderflow = KErrUnderflow,
    KErrOverflow = KErrOverflow,
    KErrOutOfRange = KErrOutOfRange,
    KErrDivideByZero = KErrDivideByZero,
    KErrInUse = KErrInUse,
    KErrNoMemory = KErrNoMemory,
    KErrNoSegments = KErrNoSegments,
    KErrNoSemaphore = KErrNoSemaphore,
    KErrNoProcess = KErrNoProcess,
    KErrAlreadyOpen = KErrAlreadyOpen,
    KErrNotOpen = KErrNotOpen,
    KErrImage = KErrImage,
    KErrNoReceiver = KErrNoReceiver,
    KErrNoDevices = KErrNoDevices,
    KErrNoFileSystem = KErrNoFileSystem,
    KErrFailedToStart = KErrFailedToStart,
    KErrFontNotLoaded = KErrFontNotLoaded,
    KErrTooWide = KErrTooWide,
    KErrTooManyItems = KErrTooManyItems,
    KErrBatLowSound = KErrBatLowSound,
    KErrBatLowFlash = KErrBatLowFlash,
    KErrExists = KErrExists,
    KErrNotExists = KErrNotExists,
    KErrWrite = KErrWrite,
    KErrRead = KErrRead,
    KErrEof = KErrEof,
    KErrFull = KErrFull,
    KErrName = KErrName,
    KErrAccess = KErrAccess,
    KErrLocked = KErrLocked,
    KErrDevNotExist = KErrDevNotExist,
    KErrDir = KErrDir,
    KErrRecord = KErrRecord,
    KErrReadOnly = KErrReadOnly,
    KErrInvalidIO = KErrInvalidIO,
    KErrFilePending = KErrFilePending,
    KErrVolume = KErrVolume,
    KErrIOCancelled = KErrIOCancelled,
    KErrSyntax = KErrSyntax,
    KOplStructure = KOplStructure,
    KErrEvalSyntax = KErrEvalSyntax,
    KErrIllegal = KErrIllegal,
    KErrNumArg = KErrNumArg,
    KErrUndef = KErrUndef,
    KErrNoProc = KErrNoProc,
    KErrNoFld = KErrNoFld,
    KErrOpen = KErrOpen,
    KErrClosed = KErrClosed,
    KErrRecSize = KErrRecSize,
    KErrModLoad = KErrModLoad,
    KErrMaxLoad = KErrMaxLoad,
    KErrNoMod = KErrNoMod,
    KErrNewVer = KErrNewVer,
    KErrModNotLoaded = KErrModNotLoaded,
    KErrBadFileType = KErrBadFileType,
    KErrTypeViol = KErrTypeViol,
    KErrSubs = KErrSubs,
    KErrStrTooLong = KErrStrTooLong,
    KErrDevOpen = KErrDevOpen,
    KErrEsc = KErrEsc,
    KErrMaxDraw = KErrMaxDraw,
    KErrDrawNotOpen = KErrDrawNotOpen,
    KErrInvalidWindow = KErrInvalidWindow,
    KErrScreenDenied = KErrScreenDenied,
    KErrOpxNotFound = KErrOpxNotFound,
    KErrOpxVersion = KErrOpxVersion,
    KErrOpxProcNotFound = KErrOpxProcNotFound,
    KErrStopInCallback = KErrStopInCallback,
    KErrIncompUpdateMode = KErrIncompUpdateMode,
    KErrInTransaction = KErrInTransaction,
}

-- Except when we do :-(
KRequestPending = toint32(0x80000001)
assert(KRequestPending == -2147483647)

-- Some misc uids used for file formats
-- OPL/OPO/AIF/MBM uid1 is KUidDirectFileStore
KDynamicLibraryUid = 0x10000079 -- ie a native app
KUidAppInfoFile8 = 0x1000006A -- AIF file uid2
KUidAppDllDoc8 = 0x1000006D -- generic uid2 for various apps (check uid3)
-- KUidOPO = 0x10000073 -- pre-unicode OPO uid2
KMultiBitmapRomImageUid = 0x10000041 -- uid1
KUidMultiBitmapFileImage = 0x10000042
KUidOplInterpreter = 0x10000168
KUidDirectFileStore = 0x10000037

KUidSisFileEr6 = 0x10003A12 -- ER6 SIS uid2, allegedly
KUidInstallApp = 0x10000419 -- SIS file uid3 (all versions)

KPermanentFileStoreLayoutUid = 0x10000050 -- DB file uid1
KUidOplFile = 0x1000008A -- DB file UID2
KUidTextEdApp = 0x10000085 -- OPL file UID3
KUidRecordApp = 0x1000007E -- WAV file UID3
KEikUidWordApp = 0x1000007F
KFontStoreFileUid = 0x10000039 -- GDR file UID2

KIoOpenModeMask = 0xF

dItemTypes = enum {
    dTEXT = 0,
    dCHOICE = 1,
    dLONG = 2,
    dFLOAT = 3,
    dTIME = 4,
    dDATE = 5,
    dEDIT = 6,
    dEDITlen = 7,
    dXINPUT = 8,
    dFILE = 9,
    dBUTTONS = 10,
    dPOSITION = 11,
    dCHECKBOX = 12,
    -- internal types, not actually used by OPL
    dSEPARATOR = 257,
    dEDITMULTI = 258,
    dFILECHOOSER = 259,
    dFILEEDIT = 260,
    dFILEFOLDER = 261,
    dFILEDISK = 262,
}

KFontSysNorm = 1 -- "Series 3 normal" aka "Sys$norm"
KFontSysBold = 2
KFontSysDigits = 3
KFontMono8x8 = 4
KFontRoman8 = 5 -- This is just Sys$norm and even calls itself that
KFontRoman11 = 6
KFontRoman13 = 7
KFontRoman16 = 8
KFontSwiss8 = 9 -- This is also the same as Sys$norm but actually does call itself "Swiss 8"
KFontSwiss11 = 10
KFontSwiss13 = 11
KFontSwiss16 = 12
KFontMono6x6 = 13
KFontDefault = 0x9A

-- This is a collection of bits of device-specific data that the native code doesn't need to know about (hence isn't
-- part of opldevicetype.h)
DeviceInfo = {
    ["psion-series-3"] = {
        defaultFont = KFontSysNorm,
        consoleFont = KFontSysNorm,
        iprintFont = KFontSysNorm,
        kernelVersion = 0x236F,
        romVersion = 0x191F,
        statusWinSizes = { 50 },
    },
    ["psion-series-3c"] = {
        defaultFont = KFontSwiss13,
        consoleFont = KFontMono8x8,
        iprintFont = KFontSwiss13,
        kernelVersion = 0x391F,
        romVersion = 0x520F,
        statusWinSizes = { 31, 63 },
        hasDiamondKey = true,
    },
    ["psion-siena"] = {
        defaultFont = KFontSwiss11,
        consoleFont = KFontSysNorm,
        iprintFont = KFontSwiss11,
        kernelVersion = 0x370F,
        romVersion = 0x420F,
        statusWinSizes = { 35 },
        hasDiamondKey = true,
    },
    -- All the later devices are probably the same...?
    ["oregon-osaris"] = {
        defaultFont = KFontArialNormal15,
        consoleFont = KFontCourierNormal11,
        iprintFont = KFontArialNormal15,
        romVersion = { 1, 5, 254 }, -- TODO
    },
    ["psion-series-5"] = {
        defaultFont = KFontArialNormal15,
        consoleFont = KFontCourierNormal11,
        iprintFont = KFontArialNormal15,
        romVersion = { 1, 5, 254 },
    },
    ["psion-revo"] = {
        defaultFont = KFontArialNormal15,
        consoleFont = KFontCourierNormal11,
        iprintFont = KFontArialNormal15,
        romVersion = { 1, 5, 254 }, -- TODO
    },
    ["psion-series-7"] = {
        defaultFont = KFontArialNormal15,
        consoleFont = KFontCourierNormal11,
        iprintFont = KFontArialNormal15,
        romVersion = { 1, 5, 254 }, -- TODO
    },
    ["geofox-one"] = {
        defaultFont = KFontArialNormal15,
        consoleFont = KFontCourierNormal11,
        iprintFont = KFontArialNormal15,
        romVersion = { 1, 5, 254 }, -- TODO
    },
}

-- These only apply on series 5 now we have full coverage of the series 3 fonts.
FontAliases = {
    [4] = KFontCourierNormal8,
    [5] = KFontTimesNormal8,
    [6] = KFontTimesNormal11,
    [7] = KFontTimesNormal13,
    [8] = KFontTimesNormal15,
    [9] = KFontArialNormal8,
    [10] = KFontArialNormal11,
    [11] = KFontArialNormal13,
    [12] = KFontArialNormal15,
    [13] = KFontTiny4,
}

-- These aren't defined in the const.oph version we're using as our baseline
KColorgCreate64KColorMode = 0x0006
KColorgCreate16MColorMode = 0x0007
KColorgCreateRGBColorMode = 0x0008
KColorgCreate4KColorMode = 0x0009

GCreateModeToBpp = {
    [KColorgCreate2GrayMode] = 1,
    [KColorgCreate4GrayMode] = 2,
    [KColorgCreate16GrayMode] = 4,
    [KColorgCreate256GrayMode] = 8,
    [KColorgCreate16ColorMode] = 4,
    [KColorgCreate256ColorMode] = 8,
    [KColorgCreate4KColorMode] = 12,
    [KColorgCreate64KColorMode] = 16,
    [KColorgCreate16MColorMode] = 24,
    [KColorgCreateRGBColorMode] = 32,
}

function sortedKeys(tbl)
    local result = {}
    for k in pairs(tbl) do
        table.insert(result, k)
    end
    table.sort(result)
    return result
end

function sortedPairs(tbl)
    local state = sortedKeys(tbl)
    state.i = 0
    state.tbl = tbl
    local iterfn = function(state)
        state.i = state.i + 1
        local k = state[state.i]
        if k == nil then
            return nil, nil
        end
        return k, state.tbl[k]
    end
    -- I don't like that a dummy control var is required to be returned here even though it's never used. I don't
    -- think Lua should conflate "control variable" with "first variable of the loop body". Since every custom iterator
    -- I write seems to not want to expose the control var to the loop body. It's a construction optimised for pairs
    -- and ipairs and not a lot else.

    return iterfn, state, "whatevs"
end

oplpath = {}

function oplpath.isabs(path)
    local locPath = path:match("^[Ll][Oo][Cc]::(.*)")
    if locPath then path = locPath end
    return path:match("^[a-zA-Z]:\\") ~= nil
end

function oplpath.split(path)
    local dir, name = path:match([[(.*[/\])(.*)$]])
    if not dir then
        return "", path
    else
        return dir, name
    end
end

function oplpath.parse(path)
    local drv = path:match("^[a-zA-Z]:") or ""
    local dir, name = oplpath.split(path:sub(#drv + 1))
    local base, ext = oplpath.splitext(name)
    return drv, dir, base, ext
end

function oplpath.dirname(path)
    local dir, file = oplpath.split(path)
    return dir
end

function oplpath.basename(path)
    local dir, file = oplpath.split(path)
    return file
end

function oplpath.splitext(path)
    -- Note, ".foo" is considered as an empty name with extension ".foo".
    -- This is different to how Linux-y filesystems generally consider such a name.
    local base, ext = path:match("^(.*)(%.[^%.\\]*)$")
    if not base then
        return path, ""
    else
        return base, ext
    end
end

function oplpath.join(path, component)
    if not path:match("\\$") then
        path = path.."\\"
    end
    return path..component
end

function oplpath.abs(path, relativeTo)
    --[[
    Paths are considered to have 4 distinct items, any or all of which can be taken from relativeTo if not specified:
    * Drive letter
    * Path
    * Name
    * Extension

    Furthermore, relativeTo can have a wildcarded name like "*.foo" meaning path should be given the extension ".foo"
    if it doesn't already have one.
    ]]
    -- printf("oplpath.abs(%q, %q)\n", path, relativeTo)

    -- Support for EPOC16 paths LOC::M:\path\to\file.ext
    local locPath = path:match("^[Ll][Oo][Cc]::(.*)")
    if locPath then
        path = locPath
    end

    local pathDrv, pathDir, pathName, pathExt = oplpath.parse(path)
    local relDrv, relDir, relName, relExt = oplpath.parse(relativeTo)

    if #pathDrv == 0 then
        pathDrv = relDrv
    end
    if #pathDir == 0 then
        pathDir = relDir
    end
    if #pathName == 0 then
        pathName = relName
    end
    if #pathExt == 0 and relName == "*" then
        pathExt = relExt
    end
    return pathDrv..pathDir..pathName..pathExt
end

-- For whenever you need to compare paths for equality - not to be used for anything else
function oplpath.canon(path)
    return path:upper():gsub("[\\/]+", "/")
end

function oplpath.isValid(path)
    local toCheck = path
    if oplpath.isabs(path) then
        toCheck = path:match("(\\.*)")
    end
    return toCheck:match('[:"*?/]') == nil and toCheck:match("\\\\") == nil
end

-- Simplest most unambiguous escaping you can get - anything that's not
-- printable ascii is converted to \xNN, including newlines and (to avoid
-- ambiguity) backslash.
function hexEscape(str)
    local pattern = "[\x00-\x1F\x7F-\xFF\\]"
    local result = str:gsub(pattern, function(ch) return string.format("\\x%02X", ch:byte()) end)
    return result
end

function hexUnescape(str)
    return str:gsub("\\x(%x%x)", function(hexcode) return string.char(tonumber(hexcode, 16)) end)
end

KKeyHelp = 291
KKeyDiamond = 292

local charCodeMap = {
    [KKeyPageLeft32] = KKeyPageLeft, -- Home
    [KKeyPageRight32] = KKeyPageRight, -- End
    [KKeyPageUp32] = KKeyPageUp, -- PgUp
    [KKeyPageDown32] = KKeyPageDown, -- PgDn
    [KKeyLeftArrow32] = KKeyLeftArrow, -- LeftArrow
    [KKeyRightArrow32] = KKeyRightArrow, -- RightArrow
    [KKeyUpArrow32] = KKeyUpArrow, -- UpArrow
    [KKeyDownArrow32] = KKeyDownArrow, -- DownArrow
    [KKeyMenu32] = KGetMenu, -- Menu (note different naming convention on charcode)
}

function keycodeToCharacterCode(rawKeycode)
    -- The Psion modifier (on keys that don't have a psion-alternate keycode) is preserved in char codes
    local psionBit = rawKeycode & 0x200
    local keycode = rawKeycode & ~0x200
    local ch = charCodeMap[keycode]
    if ch then
        return ch | psionBit
    elseif keycode < 256 then
        return rawKeycode
    elseif keycode == KKeyDiamond or keycode == KKeyHelp then
        -- for these, there is no "32" code because the key was removed in epoc32, so no translation needed.
        return rawKeycode
    else
        error("Unknown keycode "..tostring(rawKeycode))
    end
end

function readCardinality(data, pos)
    local val, pos = string.unpack("B", data, pos)
    if val & 1 == 0 then
        return val >> 1, pos
    elseif val & 2 == 0 then
        val = (val + (string.unpack("B", data, pos) << 8)) >> 2
        pos = pos + 1
    elseif val & 4 == 0 then
        local n = string.unpack("I3", data, pos)
        val = (val + (n << 8)) >> 3
        pos = pos + 3
    else
        error("Invalid TCardinality!")
    end
    return val, pos
end

-- What https://frodo.looijaard.name/psifiles/Basic_Elements refers to as
-- "Special encoding"
function readSpecialEncoding(data, pos)
    local b, pos = string.unpack("B", data, pos)
    if b & 3 == 2 then
        -- Single byte
        return b >> 2, pos
    else
        assert(b & 7 == 6, "Bad variable length encoding!")
        local b2, pos = string.unpack("B", data, pos)
        return ((b >> 3) + (b2 << 8)) >> 3, pos
    end
end

function readSpecialString(data, pos)
    local sz, nextPos = readSpecialEncoding(data, pos)
    return string.sub(data, nextPos, nextPos + sz - 1), nextPos + sz
end

function unimplemented(opName)
    error({ msg = "Unimplemented operation "..opName, unimplemented = opName })
end

function dump(...)
    require("init_dump")
    -- Will replace dump fn, so re-call the new fn
    return dump(...)
end

function hexdump(data, pos, len)
    if pos == nil then
        pos = 0
    end
    if len == nil then
        len = #data - pos
    end
    local result = {}
    local start = pos & ~ 0xF
    for i = start, pos + len - 1, 16 do
        local line = {}
        table.insert(line, string.format("%08X  ", i))
        local lineDataStart = i
        if i < pos then
            table.insert(line, string.rep("   ", pos - i))
            lineDataStart = pos
        end
        local lineEnd = math.min(i + 16, pos + len)
        local lineLen = lineEnd - lineDataStart
        for j = 0, lineLen - 1 do
            table.insert(line, string.format("%02X ", string.byte(data, 1 + lineDataStart + j)))
        end
        table.insert(line, string.rep("   ", i + 16 - lineEnd))
        table.insert(line, " ")
        if i < pos then
            table.insert(line, string.rep(" ", pos - i))
        end
        for j = 0, lineLen - 1 do
            table.insert(line, (string.sub(data, 1 + lineDataStart + j, 1 + lineDataStart + j):gsub("[\x00-\x1F\x7F-\xFF]", ".")))
        end
        table.insert(result, table.concat(line))
    end
    table.insert(result, "")
    return table.concat(result, "\n")
end

textReplacementsMatch = "[\x06\x07\x0a\x0b\x10]"

textReplacements = {
    [KParagraphDelimiterStr] = "\n\n",
    [KLineBreakStr] = "\n",
    [string.char(KNonBreakingSpace)] = " ", -- Close enough
    [string.char(KNonBreakingTab)] = "\t", -- Close enough
    [string.char(KNonBreakingHyphen)] = "-", -- Close enough
}

EOplTranVersionOplS3 = 0x110F -- No idea what this should be called officially, it was the version used on the Series 3
EOplTranVersionOpl1993 = 0x111F -- Series 3a/3c and I think Siena
EOplTranVersionOpler1 = 0x200A -- Series 5
