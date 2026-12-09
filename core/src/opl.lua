-- Copyright (c) 2021-2026 Jason Morley, Tom Sutcliffe
-- See LICENSE file for license information.

--[[

The idea of this file is to define a Lua equivalent of some of the OPL APIs,
using normal Lua function arguments and return values. Where it makes sense to
do so, implementations of individual opcodes pull values from the OPL stack and
convert them to call these functions.

The reason for doing it like this is so that Lua implementations of modules and
OPXes have an equivalent-level API to use, rather than having to do
everything in terms of calls to runtime and iohandler, which would be both
verbose and brittle (since the iohandler API in particular is always subject to
change).

All of the APIs in this file are available via runtime member fns, eg
runtime:gCREATE(20, 20). As a convenience, modules (ie the files
in the modules directory, currently just toolbar.lua) plus menu.lua and
dialog.lua, plus anything else loaded using runtime:require("...") like
scrollbar.lua, can call them directly as gCREATE(20, 20).

Boolean parameters should be actual bools - ie pass true or false, not -1 or 0.

All the functions in this file have implicit access to the current runtime via
a global variable of that name. Different runtimes therefore load separate
copies of opl.lua.

]]

_ENV = module()

local string_byte = string.byte

local mbm = require("mbm")

function _setRuntime(r)
    _ENV.runtime = r
    -- Load everything that's defined elsewhere
    local separateModules = {
        "menu",
        "dialog",
    }
    for _, module in ipairs(separateModules) do
        for name, fn in pairs(runtime:require(module)) do
            if type(fn) == "function" then
                assert(_ENV[name] == nil, "Duplicate definition of "..name)
                _ENV[name] = fn
            end
        end
    end
end

function darkGrey()
    gCOLOR(0x55, 0x55, 0x55)
end

function lightGrey()
    -- Use gGREY here rather than gCOLOR because everywhere we use lightGrey() we will want it to do grey plane drawing
    -- if applicable
    gGREY(1)
end

function black()
    gCOLOR(0, 0, 0)
end

function white()
    gCOLOR(0xFF, 0xFF, 0xFF)
end

-- Graphics APIs

function gCLOSE(id)
    local ctx = runtime:getGraphicsContext(id)
    assert(ctx, KErrInvalidArgs)
    assert(ctx.bmpRefCount == nil, "Cannot gCLOSE a bitmap opened with BITMAPLOAD")
    runtime:closeGraphicsContext(id)
end

function gUSE(id)
    -- printf("gUSE(%d)\n", id)
    runtime:setGraphicsContext(id)
end

function gVISIBLE(show)
    local context = runtime:getGraphicsContext()
    assert(context.isWindow, KErrInvalidWindow)
    runtime:iohandler().graphicsop("show", context.id, show)
end

function gFONT(id)
    assert(id, "No font id specified?")
    local font = runtime:getFont(id)
    if not font then
        printf("No font found for 0x%08X\n", id)
        error(KErrFontNotLoaded)
    end
    runtime:getGraphicsContext().fontUid = font.uid
end

function gGMODE(mode)
    runtime:getGraphicsContext().mode = mode
end

function gTMODE(tmode)
    runtime:getGraphicsContext().tmode = tmode
end

function gSTYLE(style)
    runtime:getGraphicsContext().style = style
end

function gORDER(id, pos)
    local ctx = runtime:getGraphicsContext(id)
    assert(ctx and ctx.isWindow, KErrInvalidWindow)
    runtime:iohandler().graphicsop("order", id, pos)
end

function gRANK(id)
    local ctx = runtime:getGraphicsContext()
    assert(ctx and ctx.isWindow, KErrInvalidWindow)
    local result = runtime:iohandler().graphicsop("rank", ctx.id)
    if result < 0 then
        error(result)
    end
    return result
end

function gCLS()
    -- printf("gCLS\n")
    local context = runtime:getGraphicsContext()
    context.pos = { x = 0, y = 0 }
    runtime:drawCmd("fill", { width = context.width, height = context.height, mode = 1, greyMode = 2 })
end

function gAT(x, y)
    local contextPos = runtime:getGraphicsContext().pos
    contextPos.x = assert(x)
    contextPos.y = assert(y)
end

function gMOVE(x, y)
    local contextPos = runtime:getGraphicsContext().pos
    contextPos.x = contextPos.x + x
    contextPos.y = contextPos.y + y
end

-- Only support a single arg since we can't express the difference between comma and semicolon separators
function gPRINT(val)
    local str = tostring(val)
    local context = runtime:getGraphicsContext()
    local w, h, ascent = gTWIDTH(str)
    -- gPRINT and friends have this nonsense about text coords being relative to
    -- the baseline rather than the top left or bottom left corners; all our
    -- native operations assume text coords are for the top-left of the text.
    -- Since we always have to ask about the text size anyway, fix it up here.
    runtime:drawText(str, context.pos.x, context.pos.y - ascent)
    context.pos.x = context.pos.x + w
end

function gPRINTB(text, width, align, top, bottom, margin)
    if not align then align = KgPrintBLeftAligned end
    if not top then top = 0 end
    if not bottom then bottom = 0 end
    if not margin then margin = 0 end
    local context = runtime:getGraphicsContext()
    local textw, texth, fontAscent = gTWIDTH(text)

    runtime:drawCmd("fill", {
        x = context.pos.x,
        y = context.pos.y - fontAscent - top,
        width = width,
        height = top + texth + bottom,
        mode = KgModeClear
    })

    local textX
    if align == KgPrintBRightAligned then
        textX = context.pos.x + width - margin - textw
    elseif align == KgPrintBCentredAligned then
        -- Ugh how does margin work for center, docs aren't clear to me right now...
        textX = context.pos.x + (width // 2) - (textw // 2)
    else
        textX = context.pos.x + margin
    end

    runtime:drawText(text, textX, context.pos.y - fontAscent, KgModeSet)
end

function gPRINTCLIP(text, width, align)
    -- align is a opolua extension
    local twidth = gTWIDTH(text)
    while #text > 0 and twidth > width do
        text = text:sub(1, -2)
        twidth = gTWIDTH(text)
    end
    if align == "right" then
        gMOVE(width - twidth, 0)
    elseif align == "centre" then
        gMOVE((width - twidth) // 2, 0)
    end
    gPRINT(text)
    return #text
end

function gXPRINT(text, flags)
    local context = runtime:getGraphicsContext()
    local _, _, ascent = gTWIDTH(text)
    -- gXPRINT always behaves like mode is replace
    runtime:drawText(text, context.pos.x, context.pos.y - ascent, KtModeReplace, flags)
    -- Note, doesn't increment context.pos.x
end

function gTWIDTH(text, fontId, style)
    local context = runtime:getGraphicsContext()
    -- fontId and style param are an opolua extension
    local font
    if fontId then
        font = assert(runtime:getFont(fontId), "Bad font id!")
        if style == nil then
            style = 0
        end
    else
        font = runtime:getFont()
        style = context.style
    end
    local bold = (style & KgStyleBold) ~= 0
    local doubleHeight = (style & KgStyleDoubleHeight) ~= 0
    local mono = (style & KgStyleMonoFont) ~= 0
    local height, ascent, descent = font.height, font.ascent, font.descent
    if doubleHeight then
        height = height * 2
        ascent = ascent * 2
        descent = descent * 2
    end
    local width = 0
    for i = 1, #text do
        local chpos = 1 + string_byte(text, i)
        if font.lpad then
            width = width + font.lpad[chpos]
        end
        local chw = font.widths[chpos]
        if mono and chw > 0 then
            -- How are zero-width chars handled? Don't know!
            chw = font.widths[1 + string.byte("O")]
        end
        width = width + chw
        if bold and chw > 0 then
            width = width + 1
        end
        if font.rpad then
            width = width + font.rpad[chpos]
        end
    end
    return width, height, ascent, descent
end

local function drawLine(x1, y1, x2, y2)
    if runtime:isSeries3() then
        -- If necessary, swap 1 and 2 so the line is going rightwards/downwards, to abstract out the series 3
        -- differences from the "don't draw the end pixel" logic in the native backend.
        if x2 < x1 or y2 < y1 then
            x1, y1, x2, y2 = x2, y2, x1, y1
        end
    end
    runtime:drawCmd("line", { x = x1, y = y1, x2 = x2, y2 = y2 })
end

function gLINEBY(dx, dy)
    local context = runtime:getGraphicsContext()
    local x2 = context.pos.x + dx
    local y2 = context.pos.y + dy
    drawLine(context.pos.x, context.pos.y, x2, y2)
    context.pos.x = x2
    context.pos.y = y2
end

function gBOX(width, height)
    runtime:drawCmd("box", { width = width, height = height })
end

function gCIRCLE(radius, fill)
    runtime:drawCmd("circle", { r = radius, fill = fill })
end

function gELLIPSE(hRadius, vRadius, fill)
    runtime:drawCmd("ellipse", { hradius = hRadius, vradius = vRadius, fill = fill })
end

function gFILL(width, height, mode)
    -- printf("gFILL %d,%d %dx%d\n", gX(), gY(), width, height)
    runtime:drawCmd("fill", { width = width, height = height, mode = mode })
end

function gBORDER(flags, w, h)
    -- gBORDER(...) is equivalent to gXBORDER(0, ...)
    gXBORDER(0, flags, w, h)
end

function gXBORDER(type, flags, w, h)
    local context = runtime:getGraphicsContext()
    local x = context.pos.x
    local y = context.pos.y
    if not w then
        x = 0
        y = 0
        w = context.width
        h = context.height
    end
    -- printf("gXBorder type=%d flags=%x %dx%d\n", type, flags, w, h)

    -- KBordLosePixel has no effect on ANY border type, that I can see. The docs suggest it's supposed to make a less
    -- rounded corner (contrasting with KBordRoundCorners) on series 3 style buttons (type=0 or type=1), but it does
    -- not appear to be implemented - at least on my Series 5.
    flags = flags & ~KBordLosePixel

    if type == 0 then
        if flags & KBordGapAllRound > 0 then
            -- This flag is a straighforward "inset everything by one pixel" so doesn't require distinguishing native-side
            flags = flags & ~KBordGapAllRound
            x = x + 1
            y = y + 1
            w = w - 2
            h = h - 2
        end
        runtime:drawCmd("border", { x = x, y = y, width = w, height = h, btype = flags })
    elseif type == 1 then
        flags = flags & ~(KBordGapAllRound) -- The only flag that has an effect on type 1 is KBordRoundCorners
        runtime:drawCmd("border", { x = x, y = y, width = w, height = h, btype = (type << 16) | flags })
    elseif type == 2 and not runtime:isSeries3() then
        if flags == 0 then
            return -- It's a no-op
        end
        if flags & KBordRoundCorners > 0 and flags ~= 0x294 then
            -- It doesn't make any sense logically for the round corners variants to be the same as the "gap all round"
            -- variant. I think it's likely to be a drop-through in a switch statement in the original implementation,
            -- or something like that. It makes even LESS sense that "deep raised with outline" (0x94) is only border
            -- type where 194 and 294 are completely different.
            flags = (flags & ~KBordRoundCorners) | KBordGapAllRound
        end
        runtime:drawCmd("border", { x = x, y = y, width = w, height = h, btype = (type << 16) | flags })
    else
        error(KErrInvalidArgs)
    end
end

function gBUTTON(text, type, width, height, state, bmpId, maskId, layout)
    local s = runtime:saveGraphicsState()
    gUPDATE(false)

    -- The Series 5 appears to ignore type and treat 1 as 2 the same
    -- printf("gBUTTON %s type=%d state=%d\n", text, type, state)
    if not runtime:isSeries3() then
        type = KButtS5
    end

    local textw = 0
    local texth = 0
    local _, descent, lineh
    for line in text:gmatch("[^\n]*") do
        local w, h, _, d = gTWIDTH(line)
        textw = math.max(textw, w)
        texth = texth + h
        descent = d
        lineh = h
    end

    gCOLORBACKGROUND(0xFF, 0xFF, 0xFF)
    if runtime:isColor() then
        gCOLOR(0x99, 0x99, 0xCC)
    elseif type == KButtS3 then
        -- Doesn't look like S3 buttons are drawable with gBORDER commands
        black()
        gFILL(width, height, KgModeClear)
        -- Draw the button 'shadow'
        gMOVE(width - 2, 1)
        gLINEBY(0, 0)
        gMOVE(1, 1)
        gLINEBY(0, height - 3)
        gLINEBY(0, 0)
        gLINEBY(-(width - 3), 0)
        gMOVE(-1, -1)
        gLINEBY(0, 0)

        gAT(s.pos.x + state, s.pos.y + state)
        gBOX(width - 2, height - 2)
        gAT(s.pos.x + width - 2 + state, s.pos.y + height - 2 + state)

        local textx = s.pos.x + state + (width - textw) // 2
        -- The -2 is because of the extra two pixels at the bottom for the button 'shadow'
        local texty = s.pos.y + state + (height - 2 - texth) // 2
        runtime:drawText(text, textx, texty) 
        return
    elseif type == KButtS3a then
        -- There's no gXBORDER that exactly matches the S3a buttons either.
        gGREY(2)
        gFILL(width, height, KgModeClear)

        -- Button rect minus the corner pixels (except the bottom right one)
        black()
        gMOVE(1, 0)
        gLINEBY(width - 3, 0)
        gMOVE(0, 1)
        gLINEBY(0, height - 3)
        gLINEBY(0, 0)
        gLINEBY(-(width - 3), 0)
        gMOVE(-1, 0)
        gLINEBY(0, -(height - 3))

        -- Shadow
        gAT(s.pos.x + 2, s.pos.y + height - 1)
        gLINEBY(width - 3, 0)
        gAT(s.pos.x + width - 1, s.pos.y + 2)
        gLINEBY(0, height - 3)

        -- button background
        gAT(s.pos.x + 2, s.pos.y + 2)
        lightGrey()
        gFILL(width - 4, height - 4)

        black()
        local textx = s.pos.x + state + (width - textw) // 2
        local texty = s.pos.y + state + (height - 1 - texth) // 2
        runtime:drawText(text, textx, texty)
        return
    else
        lightGrey()
    end

    if state == 0 then
        gXBORDER(2, 0x84, width, height)
        gMOVE(3, 3)
        gFILL(width - 6, height - 6)
    elseif state == 1 then
        gXBORDER(2, 0x42, width, height)
        gMOVE(2, 2)
        if isColor then
            gCOLOR(0x88, 0x88, 0x88)
        else
            white()
        end
        gFILL(width - 4, height - 4)
    elseif state == 2 then
        if isColor then
            gCOLOR(0x66, 0x66, 0x99)
        end
        gXBORDER(2, 0x54, width, height)
        gMOVE(3, 3)
        gFILL(width - 5, height - 5)
    end

    -- state 1 should offset the button contents by 1 pixel, and state 2 by 2, so just add the state to the coords
    local textX = s.pos.x + 4 + state
    if bmpId and bmpId > 0 then
        gUSE(bmpId)
        local bmpWidth = gWIDTH()
        local bmpHeight = gHEIGHT()
        gUSE(s.id)
        local bmpOffset = (height - bmpHeight) // 2
        gAT(textX, s.pos.y + bmpOffset + state)
        if maskId and maskId > 0 then
            gUSE(maskId)
            -- There is no guarantee the mask is the same size as the bitmap, backends just have to deal with it.
            -- Examples exist of masks that are a few pixels larger, and a few pixels smaller.
            gUSE(s.id)
            runtime:drawCmd("copy", {
                srcid = bmpId,
                mask = maskId,
                srcx = 0,
                srcy = 0,
                width = bmpWidth,
                height = bmpHeight,
                mode = KtModeReplace,
            })
        else
            gCOPY(bmpId, 0, 0, bmpWidth, bmpHeight, KtModeReplace)
        end
        textX = textX + bmpWidth + 1
    end

    if bmpId == nil then
        layout = KButtTextTop
    end

    local pos = (layout or 0) & 0xF
    -- note, we don't actually support centering when there actually is an image, yet.
    local shouldCentre = (pos == KButtTextTop or pos == KButtTextBottom)
    local textY = s.pos.y + ((height - texth + descent) // 2) + state
    black()
    for line in text:gmatch("[^\n]*") do
        if shouldCentre then
            local linew = gTWIDTH(line)
            textX = s.pos.x + state + (width - linew) // 2
        end
        runtime:drawText(line, textX, textY, KgModeSet)
        textY = textY + lineh
    end

    runtime:restoreGraphicsState(s) -- also restores gUPDATE state
end

function gCOPY(id, x, y, w, h, mode)
    -- printf("gCOPY from %d(%d,%d %dx%d) to %d(%d,%d %dx%d)\n",
    --     id, x, y, w, h, gIDENTITY(), gX(), gY(), w, h)
    runtime:drawCmd("copy", {
        srcid = id,
        srcx = x,
        srcy = y,
        width = w,
        height = h,
        mode = mode
    })
end

function gSCROLL(dx, dy, x, y, w, h)
    local rect
    if x then
        rect = { x = x, y = y, w = w, h = h }
    else
        local ctx = runtime:getGraphicsContext()
        rect = { x = 0, y = 0, w = ctx.width, h = ctx.height }
    end
    -- printf("gSCROLL(dx=%d dy=%d x=%d y=%d w=%d h=%d)\n", dx, dy, rect.x, rect.y, rect.w, rect.h)
    runtime:drawCmd("scroll", { dx = dx, dy = dy, rect = rect })
end

function gPATT(id, width, height, mode)
    runtime:drawCmd("patt", {
        srcid = id,
        width = width,
        height = height,
        mode = mode
    })
end

function gUPDATE(flag)
    -- printf("gUPDATE %s\n", flag)
    local prevState = runtime:getGraphicsAutoFlush()
    if flag == nil then
        -- gUPDATE
        runtime:flushGraphicsOps()
    else
        -- gUPDATE ON/OFF
        runtime:setGraphicsAutoFlush(flag)
    end
    return prevState
end

function gLINETO(x, y)
    local context = runtime:getGraphicsContext()
    drawLine(context.pos.x, context.pos.y, x, y)
    context.pos.x = x
    context.pos.y = y
end

function gCOLOR(red, green, blue)
    -- printf("gCOLOR(id=%d, r=%x, g=%x, b=%x)\n", gIDENTITY(), red, green, blue)
    local ctx = runtime:getGraphicsContext()
    -- Any call to gCOLOR should reset any grey mode
    if ctx.greyMode then
        ctx.greyMode = 0
    end
    ctx.color = { r = red, g = green, b = blue }
end

function gCOLORBACKGROUND(red, green, blue)
    runtime:getGraphicsContext().bgcolor = { r = red, g = green, b = blue }
end

function gGREY(mode)
    if runtime:isSibo() then
        local ctx = runtime:getGraphicsContext()
        ctx.greyMode = mode
        ctx.color = { r = 0, g = 0, b = 0 }
    else
        local val = mode == 1 and 0xAA or 0
        runtime:gCOLOR(val, val, val)
    end
end

function gSETWIN(x, y, w, h)
    -- printf("gSETWIN id=%d %d,%d %sx%s\n", gIDENTITY(), x, y, w, h)
    -- runtime:flushGraphicsOps()
    local ctx = runtime:getGraphicsContext()
    ctx.winX = x
    ctx.winY = y
    if w then
        ctx.width = w
        ctx.height = h
    end
    if w == 0 then w = 1 end
    if h == 0 then h = 1 end
    runtime:incrementOpCount(ctx)
    runtime:iohandler().graphicsop("setwin", ctx.id, x, y, w, h)
end

function gCREATE(x, y, w, h, visible, flags)
    -- printf("gCREATE w=%d h=%d flags=%X", w, h, flags or 0)
    local ctx = runtime:newGraphicsContext(w, h, true, (flags or 0) & 0xF)
    local id = ctx.id
    -- Since neither backend (Swift/CoreGraphics or Qt) likes zero-sized bitmaps or windows, we're going to fudge it
    -- here.
    if w == 0 then w = 1 end
    if h == 0 then h = 1 end

    local err = runtime:iohandler().createWindow(id, x, y, w, h, flags or KColorgCreate2GrayMode) or KErrNone
    if err ~= KErrNone then
        runtime:closeGraphicsContext(id)
        error(err)
    end
    -- printf(" id=%d\n", id)
    ctx.winX = x
    ctx.winY = y
    if visible then
        runtime:iohandler().graphicsop("show", id, true)
    end
    gUSE(id) -- Creating new window sets it as current
    return id
end

function gCREATEBIT(w, h, mode)
    -- printf("gCREATEBIT w=%d h=%d mode=%X", w, h, mode or 0)
    -- Mask mode here because some apps incorrectly include shadow flags as per gCREATE
    mode = (mode or 0) & 0xF
    local ctx = runtime:newGraphicsContext(w, h, false, mode)
    local id = ctx.id
    -- See comment in gCREATE
    if w == 0 then w = 1 end
    if h == 0 then h = 1 end

    local err = runtime:iohandler().createBitmap(id, w, h, mode) or KErrNone
    if err ~= KErrNone then
        runtime:closeGraphicsContext(id)
        error(err)
    end
    -- printf(" id=%d\n", id)
    gUSE(id) -- Creating new bitmap sets it as current
    return id
end

function gLOADBIT(path, writable, index)
    -- We implement this in 3 phases:
    -- (1) Get the mbm data and decode it
    -- (2) Tell iohandler to create an empty bitmap
    -- (3) Tell iohandler to blit the decoded MBM data into it

    -- (1)
    -- printf("gLOADBIT %s index=%d", path, 1 + index)
    local iohandler = runtime:iohandler()
    local absPath = runtime:abs(path)
    if not EXIST(absPath) and runtime:isSibo() then
        -- It's allowed to omit the .pic
        absPath = absPath .. ".PIC"
    end
    local data, err = iohandler.fsop("read", absPath)
    assert(data, err)

    local gSetOffset = runtime:getResource("gSetOpenAddress")
    if gSetOffset then
        data = data:sub(1 + gSetOffset)
        -- I assume we should clear it now...?
        runtime:setResource("gSetOpenAddress", nil)
    end

    local bitmaps
    -- Apparently loading an AIF file is allowed using gLOADBIT!
    -- https://github.com/inseven/opolua/issues/443
    local uid1, uid2, uid3, checksum = string.unpack("<I4I4I4I4", data)
    if uid1 == KUidDirectFileStore and uid2 == KUidAppInfoFile8 then
        bitmaps = require("aif").parseAif(data).icons
    else
        bitmaps = mbm.parseMbmHeader(data)
    end

    assert(bitmaps, KErrGenFail)
    local bitmap = bitmaps[1 + index]
    assert(bitmap, KErrNotExists)
    -- (2)
    local id = gCREATEBIT(bitmap.width, bitmap.height, bitmap.mode)
    -- printf(" %dx%d drawableid=%d\n", bitmap.width, bitmap.height, id)
    -- (3)
    runtime:drawCmd("bitblt", { bitmap = bitmap:toNative(), mode = KtModeReplace })
    -- runtime:flushGraphicsOps()
    return id
end

function gSAVEBIT(path, w, h)
    runtime:flushGraphicsOps()
    local context = runtime:getGraphicsContext()
    local rect
    if w then
        rect = { x = context.pos.x, y = context.pos.y, w = w, h = h }
    else
        rect = { x = 0, y = 0, w = context.width, h = context.height }
    end
    local absPath = runtime:abs(path)
    if runtime:isSibo() then
        if not absPath:lower():match("%.pic") then
            absPath = absPath .. ".pic"
        end
    end
    printf("gSAVEBIT %s -> %s %dx%d mode=%d\n", path, absPath, rect.w, rect.h, context.displayMode)
    local data = runtime:iohandler().graphicsop("getimg", context.id, rect)
    local bmp = {
        width = rect.w,
        height = rect.h,
        mode = context.displayMode,
        normalizedImgData = data,
    }
    local mbmData = require("mbm").makeMbm(KUidOplFile, { bmp })
    local err = runtime:iohandler().fsop("write", absPath, mbmData)
    if err ~= KErrNone then
        error(err)
    end
end

function gIDENTITY()
    return runtime:getGraphicsContext().id
end

function gX()
    return runtime:getGraphicsContext().pos.x
end

function gY()
    return runtime:getGraphicsContext().pos.y
end

function gWIDTH()
    return runtime:getGraphicsContext().width
end

function gHEIGHT()
    return runtime:getGraphicsContext().height
end

function gORIGINX()
    local context = runtime:getGraphicsContext()
    assert(context.isWindow, KErrInvalidWindow)
    return context.winX
end

function gORIGINY()
    local context = runtime:getGraphicsContext()
    assert(context.isWindow, KErrInvalidWindow)
    return context.winY
end

function gPOLY(array)
    local flush = runtime:getGraphicsAutoFlush()
    runtime:setGraphicsAutoFlush(false)
    local prevX, prevY = gX(), gY()
    gAT(array[KgPolyAStartX], array[KgPolyAStartY])
    local n = array[KgPolyANumPairs]
    for i = 0, n-1 do
        local dx, dy = array[KgPolyANumDx1 + i*2], array[KgPolyANumDy1 + i*2]
        if dx & 1 > 0 then
            -- printf("gmove %d %d\n", (dx - 1) // 2, dy)
            gMOVE((dx - 1)// 2, dy)
        else
            -- printf("glineby %d %d\n", (dx // 2), dy)
            gLINEBY(dx // 2, dy)
        end
    end
    runtime:setGraphicsAutoFlush(flush)
end

function gINVERT(w, h)
    if w == 0 then
        w = 1
    end
    if h == 0 then
        h = 1
    end
    runtime:drawCmd("invert", { width = w, height = h })
end

function gSETPENWIDTH(width)
    -- printf("gSETPENWIDTH %d\n", width)
    runtime:getGraphicsContext().penwidth = width
end

function gCLOCK(mode, offset, format, font, style)
    -- printf("gCLOCK(%s, %s, %s, %s, %s)\n", mode, offset, format, font, style)
    local context = runtime:getGraphicsContext()
    assert(context.isWindow, KErrInvalidWindow)
    local info = nil
    if mode then
        if mode == 10 or mode == 11 then
            if font == nil then
                font = runtime:getDeviceInfo().defaultFont
            end
            if style == nil then
                style = 0
            end
        end
        info = {
            mode = mode,
            offset = offset or 0,
            position = {
                x = context.pos.x,
                y = context.pos.y,
            },
            format = format,
            font = font,
            style = style,
        }
    end
    runtime:iohandler().graphicsop("clock", context.id, info)
end

-- Screen APIs

local function drawInfoPrint(drawable, text, corner)
    local sibo = runtime:isSeries3()
    gUPDATE(false)
    gUSE(drawable)
    gFONT(runtime:getDeviceInfo().iprintFont)
    local screenWidth, screenHeight = runtime:getScreenInfo()
    local winHeight, cornerInset, inset
    if sibo then
        local _, h = gTWIDTH("")
        cornerInset = 0
        inset = 2
        winHeight = h + inset * 2
    else
        winHeight = 23 -- 15 plus 4 pixels top and bottom
        cornerInset = 5
        inset = 6
    end

    local textWidth, textHeight, ascent = gTWIDTH(text)
    local w = math.min(screenWidth - 2 * cornerInset, textWidth + inset * 2)
    local actualTextWidth = w - 2 * inset

    local x, y
    if corner == KBusyTopLeft then
        x = cornerInset
        y = cornerInset
    elseif corner == KBusyBottomLeft then
        x = cornerInset
        y = screenHeight - winHeight - cornerInset
    elseif corner == KBusyTopRight then
        x = screenWidth - w - cornerInset
        y = cornerInset
    elseif corner == KBusyBottomRight then
        x = screenWidth - w - cornerInset
        y = screenHeight - winHeight - cornerInset
    else
        error("Bad corner")
    end
    gSETWIN(x, y, w, winHeight)
    local textx = inset
    local texty
    if sibo then
        gFILL(w, winHeight, KgModeClear)
        texty = inset
        gAT(textx, texty + ascent)
        gPRINTCLIP(text, actualTextWidth)
        gAT(0, 0)
        gINVERT(w, winHeight)
    else
        gCOLOR(0, 0, 0)
        gAT(0, 0)
        gFILL(w, winHeight)
        gXBORDER(2, 0x94)
        gCOLOR(255, 255, 255)
        texty = 4
        gAT(textx, texty + ascent)
        gPRINTCLIP(text, actualTextWidth)
    end
    return { x = textx, y = texty, w = actualTextWidth, h = textHeight }
end

function gIPRINT(text, corner)
    if text == "" then
        runtime:iohandler().graphicsop("giprint", 0)
        return
    end
    local state = runtime:saveGraphicsState()
    local infoWinId = runtime:getResource("infowin")
    if not infoWinId then
        infoWinId = gCREATE(0, 0, 1, 1, false, KColorgCreate4GrayMode)
        runtime:setResource("infowin", infoWinId)
    end
    drawInfoPrint(infoWinId, text, corner or KBusyBottomRight)
    runtime:flushGraphicsOps()
    runtime:iohandler().graphicsop("giprint", infoWinId)
    runtime:restoreGraphicsState(state)
end

function BUSY(text, corner, delay)
    local bmp = require("opx.bmp")
    local busyWinInfo = runtime:getResource("busy")
    if busyWinInfo then
        runtime:iohandler().graphicsop("busy", 0)
        runtime:setResource("busy", nil)
        bmp.SPRITEDELETE(runtime, busyWinInfo.sprite)
        gCLOSE(busyWinInfo.win)
    end
    if not text then
        return
    end

    local state = runtime:saveGraphicsState()
    local busyWinId = gCREATE(0, 0, 1, 1, false, KColorgCreate4GrayMode)
    local textRect = drawInfoPrint(busyWinId, text, corner or KBusyBottomLeft)

    local sprite = bmp.SPRITECREATE(runtime, busyWinId, textRect.x, textRect.y, 0)
    local blackBmp = gCREATEBIT(textRect.w, textRect.h, KColorgCreate2GrayMode)
    -- fudge blackBmp into being a bmp.opx bitmap because the bmp.opx sprite APIs don't let you generate your own
    -- sprite bitmaps, you have to load them from a file...
    runtime:getGraphicsContext().bmpRefCount = 1 -- Congrats, you're now a bitmap
    gCOLOR(0, 0, 0)
    gFILL(gWIDTH(), gHEIGHT())
    gUSE(busyWinId)
    runtime:flushGraphicsOps()
    -- I swear the invert flags should be the opposite way round here, but it displays right, so...
    bmp.SPRITEAPPEND(runtime, 0.8, blackBmp, blackBmp, false, 0, 0)
    bmp.SPRITEAPPEND(runtime, 0.8, blackBmp, blackBmp, true, 0, 0)
    bmp.SPRITEDRAW(runtime)
    bmp.BITMAPUNLOAD(runtime, blackBmp) -- Now owned by the sprite

    if delay and delay > 0 then
        runtime:iohandler().graphicsop("busy", busyWinId, delay)
    else
        -- Jusy show it now
        gVISIBLE(true)
    end
    runtime:restoreGraphicsState(state)
    runtime:setResource("busy", { win = busyWinId, sprite = sprite })
end

function INPUT(var, initVal)
    local trapped = runtime:getTrap()
    local isint = var:type() == DataTypes.EWord
    local islong = var:type() == DataTypes.ELong
    local isfloat = var:type() == DataTypes.EReal
    local maxChars
    if isint then
        maxChars = 6
    elseif islong then
        maxChars = 11
    elseif isfloat then
        maxChars = 23 -- Or something like that
    else
        maxChars = var:stringMaxLen()
    end

    -- Special case for defaultiohandler
    local iohandlerInput = runtime:iohandler().input
    if iohandlerInput then
        while true do
            local result = iohandlerInput(initVal)
            if result == nil and trapped then
                error(KErrEsc)
            elseif isint or islong or isfloat then
                local n = tonumber(result)
                if n then
                    var(n)
                    break
                elseif trapped then
                    error(KErrGenFail)
                end
            elseif result then
                var(result)
                break
            else
                printf("? ")
            end
        end
        return
    end

    local screen = runtime:getGraphics().screen
    local origx, origy = runtime:getTextCursorXY()
    local editor = require("editor").Editor()
    local lastLen = 0
    local function onEditorChanged()
        CURSOR(nil)
        AT(origx, origy)
        if #editor.value < lastLen then
            PRINT(string.rep(" ", lastLen))
            AT(origx, origy)
        end
        -- Easiest way to figure out where the cursor should be is to print up to the cursor, then check where we are,
        -- then print the rest (this handles the printed text wrapping onto a new line).
        PRINT(editor.value:sub(1, editor.cursorPos - 1))
        local cursorx, cursory = runtime:getTextCursorXY()
        PRINT(editor.value:sub(editor.cursorPos))
        local finalx, finaly = runtime:getTextCursorXY()
        -- Well, nearly anyway
        if cursorx == screen.w + 1 then
            cursorx = 1
            cursory = math.min(cursory + 1, screen.h)
        end
        AT(cursorx, cursory)
        CURSOR(true)
        AT(finalx, finaly)
        lastLen = #editor.value
    end
    editor.view = {
        canUpdate = function(_, newVal)
            return #newVal <= maxChars
        end,
        onEditorChanged = onEditorChanged,
    }
    CURSOR(true)
    if initVal then
        editor:setValue(initVal)
    end
    while true do
        local k = GET()
        if k == KKeyEnter then
            CURSOR(nil)
            PRINT(KLineBreakStr)
            if isint or islong then
                local n = tonumber(editor.value, 10)
                if n and ((islong and n >= KMinLong and n <= KMaxLong) or (isint and n >= KMinInt and n <= KMaxInt)) then
                    break
                end
            elseif isfloat then
                if tonumber(editor.value) then
                    break
                end
            else
                break
            end
            -- Only reach here if input was not valid
            if trapped then
                error(KErrGenFail)
            else
                PRINT("?")
                origx, origy = runtime:getTextCursorXY()
                editor:setValue("")
            end
        elseif k == KKeyEsc then
            if editor.value == "" and trapped then
                CURSOR(nil)
                error(KErrEsc)
            else
                editor:setValue("")
            end
        else
            editor:handleKeyPress(k, 0)
        end
    end

    if isint or islong then
        var(tonumber(editor.value, 10))
    elseif isfloat then
        var(tonumber(editor.value))
    else
        var(editor.value)
    end
end

-- Unlike the OPL CURSOR command, the x and y coordinates are explicit and indicate the top left of the cursor.
-- Therefore, no ascent parameter is necessary.
function CURSOR(id, x, y, w, h, t)
    -- printf("CURSOR id=%s, x=%s, y=%s, w=%s, h=%s, t=%s\n", id, x, y, w, h, t)
    runtime:flushGraphicsOps()

    local isTextCursor = false
    if id == true then
        -- CURSOR(true) means text cursor, in the default window, at the current text cursor position
        local screen = runtime:getGraphics().screen
        id = KDefaultWin
        x = screen.x + (screen.cursorx * screen.charw)
        y = screen.y + (screen.cursory * screen.charh)
        w = screen.charw
        h = screen.charh
        isTextCursor = true
    end

    local cursor = runtime:getResource("cursor")
    if not id then
        runtime:iohandler().graphicsop("cursor", nil)
        runtime:setResource("cursor", nil)
    else
        local win = assert(runtime:getGraphicsContext(id), "Bad id for CURSOR")
        assert(win.isWindow, "Cannot call CURSOR on a bitmap")

        if t == nil then
            t = 0
        end

        if cursor and id == cursor.id
            and x == cursor.rect.x and y == cursor.rect.y
            and w == cursor.rect.w and h == cursor.rect.h and t == cursor.flags then
            -- Cursor has not moved or changed, don't interrupt the timing
            return
        end

        if not cursor then
            cursor = {}
            runtime:setResource("cursor", cursor)
        end
        cursor.id = id
        cursor.rect = {
            x = x,
            y = y,
            w = w,
            h = h,
        }
        cursor.flags = t
        cursor.isText = isTextCursor
        runtime:iohandler().graphicsop("cursor", cursor)
    end
end

function FONT(id, style)
    -- printf("FONT(0x%08X, %d)\n", id, style)
    local defaultWin = runtime:getGraphicsContext(KDefaultWin)
    
    if runtime:isSeries3() and id == -0x3FFF and style == 0 then
        -- This is a weird bit of magic to resize the default win to account for the status window
        local prev = gIDENTITY()
        local w = 0
        local statuswin = runtime:getResource("statuswin")
        if statuswin then
            w = runtime:getDeviceInfo().statusWinSizes[statuswin.type]
        end
        local graphics = runtime:getGraphics()
        gUSE(KDefaultWin)
        gSETWIN(0, 0, graphics.screenWidth - w, graphics.screenHeight)
        SCREEN(gWIDTH() // graphics.screen.charw, gHEIGHT() // graphics.screen.charh, 1, 1)
        gUSE(prev)
        return
    end

    local font = runtime:getFont(id)
    assert(font, KErrFontNotLoaded)

    -- Font keyword always resets text window size, position and text pos
    local charw = font.widths[1 + string.byte("0")]
    local charh = font.height
    local numcharsx = defaultWin.width // charw
    local numcharsy = defaultWin.height // charh
    runtime:getGraphics().screen = {
        x = (defaultWin.width - numcharsx * charw) // 2,
        y = (defaultWin.height - numcharsy * charh) // 2,
        w = numcharsx,
        h = numcharsy,
        cursorx = 0,
        cursory = 0,
        charh = charh,
        charw = charw,
        fontUid = font.uid,
    }
    STYLE(style)
end

function STYLE(style)
    -- Only underline or inverse are supported (but not both)
    style = style & (KgStyleUnder|KgStyleInverse)
    if style == (KgStyleUnder|KgStyleInverse) then
        style = KgStyleInverse
    end
    runtime:getGraphics().screen.style = style
end

function SCREEN(widthInChars, heightInChars, xInChars, yInChars)
    -- printf("SCREEN %d %d %s %s\n", widthInChars, heightInChars, xInChars, yInChars)

    -- (x,y) being (0,0) means centre the screen, whereas 1,1 means put it in top left (well, the top left char pos
    -- if the screen were full width)
    
    local graphics = runtime:getGraphics()
    local screen = graphics.screen
    local defaultWin = runtime:getGraphicsContext(KDefaultWin)

    -- Both of these are in chars too
    local maxScreenWidth = graphics.screenWidth // screen.charw
    local maxScreenHeight = graphics.screenHeight // screen.charh

    if xInChars == 0 and yInChars == 0 then
        xInChars = ((maxScreenWidth - widthInChars) // 2) + 1
        yInChars = ((maxScreenHeight - heightInChars) // 2) + 1
    end

    if xInChars < 1 or yInChars < 1 or widthInChars < 1 or heightInChars < 1
        or xInChars - 1 + widthInChars > maxScreenWidth
        or yInChars - 1 + heightInChars > maxScreenHeight then
        error(KErrInvalidArgs)
    end
    screen.w = widthInChars
    screen.h = heightInChars

    local marginx = (defaultWin.width % screen.charw) // 2
    local marginy = (defaultWin.height % screen.charh) // 2
    screen.x = marginx + (xInChars - 1) * screen.charw
    screen.y = marginy + (yInChars - 1) * screen.charh

    -- Note, calling SCREEN does not modify cursor position (other than to cap it if necessary...)
    screen.cursorx = math.min(screen.cursorx, screen.w - 1)
    screen.cursory = math.min(screen.cursory, screen.h - 1)
end

function SCREENINFO()
    local screen = runtime:getGraphics().screen
    local result = {
        [1] = screen.x, -- Left margin in pixels
        [2] = screen.y, -- Top margin in pixels
        [3] = screen.w, -- text screen width in chars
        [4] = screen.h, -- text screen height in chars
        [5] = 1, -- text win window id (ie default window)
        [7] = screen.charw, -- screen font char width
        [8] = screen.charh, -- screen font char height
    }

    if runtime:isSibo() then
        assert(screen.fontUid <= 0x7FFF) -- Font id must fit in a word in SIBO-land
        result[6] = screen.fontUid
        result[9] = 0 -- reserved
        result[10] = 0 -- reserved
    else
        result[6] = 0 -- unused
        result[9] = screen.fontUid & 0xFFFF
        result[10] = (screen.fontUid >> 16) & 0xFFFF
    end
    return result
end

function AT(x, y)
    local screen = runtime:getGraphics().screen
    assert(x > 0 and y > 0, KErrInvalidArgs)
    screen.cursorx = x - 1
    screen.cursory = y - 1
    -- TODO cursor
end

function CLS()
    local prev = gIDENTITY()
    gUSE(KDefaultWin)
    local state = runtime:saveGraphicsState()
    local screen = runtime:getGraphics().screen
    gAT(screen.x, screen.y)
    gFILL(screen.w * screen.charw, screen.h * screen.charh, KgModeClear)
    screen.cursorx = 0
    screen.cursory = 0
    runtime:restoreGraphicsState(state)
    gUSE(prev)
    runtime:flushGraphicsOps()
end

function PRINT(str)
    local handlerPrint = runtime:iohandler().iohPrint
    if handlerPrint then
        handlerPrint(str)
        return
    end

    local prevId = gIDENTITY()
    gUSE(KDefaultWin)
    local state = runtime:saveGraphicsState()
    gUPDATE(false)
    local screen = runtime:getGraphics().screen
    gCOLOR(0, 0, 0)
    gFONT(screen.fontUid)
    local style = screen.style | KgStyleMonoFont -- mono style needed on series 3 where the console font isn't monospaced by default
    gSTYLE(style)
    gTMODE(KtModeReplace)
    local strPos = 1
    local strLen = #str
    local charX = screen.cursorx
    local charY = screen.cursory
    local maxX = screen.w
    local maxY = screen.h
    while strPos <= strLen do
        local lineEnd = str:find(KLineBreakStr, strPos, true)
        local endPos = lineEnd
        if not endPos then
            endPos = #str + 1
        end
        local remaining = endPos - strPos
        local lineSpace = maxX - charX
        if lineSpace ~= 0 and lineSpace < remaining then
            remaining = lineSpace
        end
        local frag = str:sub(strPos, strPos + remaining - 1)
        strPos = strPos + #frag
        if #frag > 0 then
            while charY >= maxY do
                gSCROLL(0, -screen.charh, screen.x, screen.y, screen.w * screen.charw, screen.h * screen.charh)
                charY = charY - 1
            end
            drawText(frag, screen.x + charX * screen.charw, screen.y + charY * screen.charh, KtModeReplace)
            charX = charX + #frag
        end
        if strPos == lineEnd or charX == maxX then
            charX = 0
            charY = charY + 1
            if strPos == lineEnd then
                -- Skip the newline char
                strPos = strPos + 1
            end
        end
    end
    screen.cursorx = charX
    screen.cursory = charY
    -- Restore drawable 1's state
    runtime:restoreGraphicsState(state)
    -- and switch back to prev
    gUSE(prevId)
end

function drawText(str, x, y, mode, xflags)
    local s = runtime:saveGraphicsState()
    gUPDATE(false)
    local ctx = runtime:getGraphicsContext()
    local font = runtime:getFont(ctx.fontUid)
    if x == nil then
        x = ctx.pos.x
    end
    if y == nil then
        y = ctx.pos.y
    end
    if mode == nil then
        mode = ctx.tmode
    end
    local bold = (ctx.style & KgStyleBold) ~= 0
    local underlined = (ctx.style & KgStyleUnder) ~= 0
    local italic = (ctx.style & KgStyleItalic) ~= 0
    local inverse = (ctx.style & KgStyleInverse) ~= 0 -- Note, different to KtModeInvert
    local doubleHeight = (ctx.style & KgStyleDoubleHeight) ~= 0
    local mono = (ctx.style & KgStyleMonoFont) ~= 0
    local xflagsInverse = xflags and xflags >= KgXPrintInverse and xflags <= KgXPrintThinInverseRound
    local thin = xflags == KgXPrintThinInverse or xflags == KgXPrintThinInverseRound or xflags == KgXPrintThinUnderlined

    if xflagsInverse then
        -- Yes, if both gSTYLE inverse and gXPRINT inverse are set, they cancel each other out
        inverse = not inverse
    end

    if xflags == KgXPrintThinUnderlined then
        -- This smells like a bug, but gSTYLE inverse doesn't apply on KgXPrintThinUnderlined, despite the fact that it
        -- does with KgXPrintUnderlined and normal...
        inverse = false
    end

    local fgcol, bgcol = ctx.color, ctx.bgcolor
    if inverse then
        -- The inverse style appears to completely override the mode.
        mode = KtModeReplace
        fgcol, bgcol = bgcol, fgcol
    end

    gCOLOR(fgcol.r, fgcol.g, fgcol.b)
    gCOLORBACKGROUND(bgcol.r, bgcol.g, bgcol.b)

    -- In order to support drawing in something other than black we cannot just do a plain KgModeSet or KtModeReplace
    -- gCOPY here. We have to exploit KgModeClear which fills with the background colour only the pixels that were
    -- black in the src image. And fix up the actual background if necessary. KtModeInvert is just baffling in behaviour
    -- so we're going to ignore that for now.

    if mode == KtModeReplace then
        local function drawRoundedRect(w, h)
            gMOVE(1, 0)
            gLINEBY(w - 2, 0)
            gMOVE(0, 1)
            gLINEBY(0, h - 2)
            gMOVE(-1, 0)
            gLINEBY(-(w - 2), 0)
            gMOVE(0, -1)
            gLINEBY(0, -(h - 2))
            gMOVE(0, -1)
        end

        local bx, by, bw, bh = x, y, gTWIDTH(str)

        gGMODE(KgModeClear)
        -- Non-thin gXPRINT styles draw an extra pixel all round (except for underlined which for padding purposes also
        -- counts as thin...)
        if xflags == KgXPrintThinInverseRound then
            gAT(bx, by)
            drawRoundedRect(bw, bh)
            gAT(bx + 1, by + 1)
            gFILL(bw - 2, bh - 2, KgModeClear)
        elseif xflags == KgXPrintNormal or xflags == KgXPrintInverseRound then
            -- +1 pixel, with rounded corners
            gAT(bx - 1, by - 1)
            drawRoundedRect(bw + 2, bh + 2)
            gAT(bx, by)
            gFILL(bw, bh, KgModeClear)
        elseif xflags == KgXPrintInverse then
            -- +1 pixel, not rounded
            gAT(bx - 1, by - 1)
            gFILL(bw + 2, bh + 2, KgModeClear)
        elseif xflags == nil or xflags == KgXPrintUnderlined or xflags == KgXPrintThinUnderlined or xflags == KgXPrintThinInverse then
            gAT(bx, by)
            gFILL(bw, bh, KgModeClear)
        end
    end
    gGMODE(mode)

    local opcol = (mode == KgModeClear) and bgcol or fgcol
    local startx = x
    local h, maxwidth, widths = font.height, font.maxwidth, font.widths

    local op = {
        srcid = font.id,
        mode = mode == KgModeInvert and KgModeInvert or KgModeClear,
        bgcolor = opcol,
        x = x,
        y = y,
    }        

    local function opadd(srcx, srcy, w, h, x, y)
        local n = #op
        op[n + 1] = srcx
        op[n + 2] = srcy
        op[n + 3] = w
        op[n + 4] = h
        op[n + 5] = x
        op[n + 6] = y
        -- runtime:drawCmd("copy", {
        --     x = x,
        --     y = y,
        --     srcid = font.id,
        --     srcx = srcx,
        --     srcy = srcy,
        --     width = w,
        --     height = h,
        --     mode = op.mode,
        --     bgcolor = opcol,
        -- })
    end
    local function addDbl(srcx, srcy, w, h, x, y)
        -- We have to rasterise the character into rows, and draw each row twice
        for i = 0, h - 1 do
            opadd(srcx, srcy + i, w, 1, x, y + (i * 2))
            opadd(srcx, srcy + i, w, 1, x, y + (i * 2) + 1)
        end
    end
    local addChar = doubleHeight and addDbl or opadd
    for i = 1, #str do
        local ch = string_byte(str, i)
        local bmpx = (ch % 32) * maxwidth
        local bmpy = (ch // 32) * h
        if font.lpad then
            x = x + font.lpad[1 + ch]
        end
        local chw = mono and font.widths[1 + string.byte("O")] or font.widths[1 + ch]
        if chw > 0 then
            addChar(bmpx, bmpy, chw, h, x, y)
            if bold then
                addChar(bmpx, bmpy, chw, h, x + 1, y)
                x = x + 1
            end
            x = x + chw
        end
        if font.rpad then
            x = x + font.rpad[1 + ch]
        end
    end
    runtime:drawCmd("mcopy", op)

    if underlined then
        gAT(startx, y + font.ascent + 1)
        gLINEBY(x - startx, 0)
    end

    -- Yes these stack with gSTYLE underlined, and are drawn in a slightly different y offset
    if xflags == KgXPrintUnderlined then
        gAT(startx, y + font.height)
        gLINEBY(x - startx, 0)
    elseif xflags == KgXPrintThinUnderlined then
        -- local uy = y + font.height - 1
        gAT(startx, y + font.height - 1)
        gLINEBY(x - startx, 0)
    end
    runtime:restoreGraphicsState(s)
end

function gINFO()
    local context = runtime:getGraphicsContext()
    local font = runtime:getFont()
    local cursor = runtime:getResource("cursor")

    local ginfo = {
        fontHeight = font.height,
        fontDescent = font.descent,
        fontAscent = font.ascent,
        fontZeroWidth = font.widths[1 + string.byte("0")],
        fontMaxWidth = font.maxwidth,
        fontUid = font.uid,
        gmode = context.mode,
        tmode = context.tmode,
        style = context.style,
        cursorVibible = cursor ~= nil,
        cursorWidth = cursor and cursor.rect.w,
        cursorHeight = cursor and cursor.rect.h,
        cursorAscent = cursor and cursor.rect.h, -- We will say the ascent is always the height
        cursorWindow = cursor and (cursor.isText and -1 or cursor.id),
        cursorX = cursor and cursor.rect.x,
        cursorY = cursor and (cursor.rect.y + cursor.rect.h),
        isWindow = context.isWindow,
        cursorFlags = cursor and cursor.flags,
        displayMode = context.displayMode,
    }
    return ginfo
end

function TESTEVENT()
    local result = runtime:iohandler().testEvent()
    -- I assume the reason for only doing this if there's no event is that if there is an event, the program will be
    -- expected to call GETEVENT etc which will do the flush there?
    if not result then
        runtime:flushGraphicsOps()
    end
    return result
end

function KEY()
    -- It's annoying that calling TESTEVENT() then GET() doesn't _quite_ have the right semantics (because that will
    -- still block if there's say a keydown event and no keypress events in the queue)

    local eventsWaiting = TESTEVENT()
    if not eventsWaiting then
        return 0
    end

    local stat = runtime:makeTemporaryVar(DataTypes.EWord)
    local ev = runtime:makeTemporaryVar(DataTypes.ELongArray, 16)
    local evAddr = ev:addressOf()
    local result = 0
    while eventsWaiting do
        GETEVENTA32(stat, evAddr)
        runtime:waitForRequest(stat)
        if ev[KEvAType]() & KEvNotKeyMask == 0 then
            runtime:setResource("kmod", ev[KEvAKMod]())
            result = keycodeToCharacterCode(ev[KEvAType]())
            break
        end
        eventsWaiting = TESTEVENT()
    end
    ev:free()
    stat:free()
    return result
end

function KEYA(stat, keyArrayAddr)
    -- This is identical to GETEVENTA32 except for keyfilter=true, and the completion fn translating the event data
    local function completion(code, data)
        stat(code)
        if data then
            local code, timestamp, scancode, modifiers, rep = string.unpack("i4i4i4I4i4", data)
            local keyArrayData = string.pack("i2I2",
                keycodeToCharacterCode(code),
                modifiers | ((rep == 0) and 0 or 0x100))
            keyArrayAddr:write(keyArrayData)
        end
    end
    local consume = true
    local keyfilter = true
    runtime:iohandler().asyncRequest("event", stat:getAddress(), completion, consume, keyfilter)

    -- It's safest to just always do this here
    runtime:flushGraphicsOps()
end

function KEYSTR()
    -- Yep, this is what the Psion does, meaning for eg that the menu key
    -- (charcode 0x122) gets returned as 0x22 which is double-quote...
    local code = KEY() & 0xFF
    if code >= 32 then
        return string.char(code)
    else
        return ""
    end
end

function PAUSE(val)
    local period = val * 50 -- now in ms
    local sleepVar, keyVar
    if period ~= 0 then
        sleepVar = runtime:makeTemporaryVar(DataTypes.EWord)
        sleepVar(KErrFilePending)
        runtime:iohandler().asyncRequest("after", sleepVar:getAddress(), sleepVar, math.abs(period))
    end

    if period <= 0 then
        keyVar = runtime:makeTemporaryVar(DataTypes.EWord)
        local consume = false
        local keyfilter = true
        runtime:iohandler().asyncRequest("event", keyVar:getAddress(), keyVar, consume, keyfilter)
    end

    runtime:waitForRequest(sleepVar or keyVar, sleepVar and keyVar)

    if sleepVar then
        if sleepVar:isPending() then
            runtime:cancelRequest(sleepVar)
            runtime:waitForRequest(sleepVar)
        end
        sleepVar:free()
    end

    if keyVar then
        if keyVar:isPending() then
            runtime:cancelRequest(keyVar)
            runtime:waitForRequest(keyVar)
        end
        keyVar:free()
    end
end

function GET()
    -- GET() is the synchronous version of KEYA(). KEY(), by comparison, is a non-blocking poll function
    -- which returns 0 if no key has been pressed since the last event fetch.

    -- Special case for defaultiohandler
    local getch = runtime:iohandler().getch
    if getch then
        return getch()
    end

    local stat = runtime:makeTemporaryVar(DataTypes.EWord)
    local k = runtime:makeTemporaryVar(DataTypes.EWordArray, 2)
    KEYA(stat, k:addressOf())
    runtime:waitForRequest(stat)
    stat:free()

    local modifiers = k[2]() & 0xFF
    runtime:setResource("kmod", modifiers)
    local result = k[1]()
    k:free()
    return result
end

function GETSTR()
    local code = GET() & 0xFF
    return string.char(code)
end

function GETEVENTA32(stat, evAddr)
    local function completion(code, data)
        stat(code)
        if data then
            evAddr:write(data)
        end
    end
    local consume = true
    local keyfilter = false
    runtime:iohandler().asyncRequest("event", stat:getAddress(), completion, consume, keyfilter)

    -- It's safest to just always do this here
    runtime:flushGraphicsOps()
end

function ESCAPE(flag)
    runtime:iohandler().system("escape", flag)
end

-- Menu APIs

function mINIT()
    runtime:setMenu({
        cascades = {},
    })
end

-- File APIs

function EXIST(path)
    if path == "" then
        -- This shouldn't error; the call to runtime:abs() otherwise would
        return false
    end
    local ret = runtime:iohandler().fsop("exists", runtime:abs(path))
    -- printf("EXIST(%q) = %d\n", path, ret)
    return ret == KErrNone
end

function MKDIR(path)
    path = assertPathValid(runtime:abs(path))
    local err = runtime:iohandler().fsop("mkdir", path)
    if err ~= KErrNone then
        error(err)
    end
end

function RMDIR(path)
    path = assertPathValid(runtime:abs(path))
    local err = runtime:iohandler().fsop("rmdir", path)
    if err ~= KErrNone then
        error(err)
    end
end

function IOOPEN(path, mode)
    if path == "TIM:" then
        local f = runtime:newFileHandle()
        f.timer = true
        return f.h
    elseif path == "SND:" and runtime:isSeries3() then
        local f = runtime:newFileHandle()
        f.sound = true
        return f.h
    end

    path = runtime:abs(path)
    -- printf("IOOPEN %s mode=%d\n", path, mode)

    local openMode = mode & KIoOpenModeMask
    if openMode == KIoOpenModeUnique then
        local dir = oplpath.split(path)
        local i = 0
        repeat
            path = string.format("%stemp%03d", dir, i)
            i = i + 1
        until not EXIST(path)

    end

    local ok, err = checkPathValid(path)
    if not ok then
        return nil, err
    end

    local data

    if openMode == KIoOpenModeOpen or openMode == KIoOpenModeAppend then
        data, err = runtime:iohandler().fsop("read", path)
        if not data then
            return nil, err, nil
        end
    elseif openMode == KIoOpenModeCreate then
        if EXIST(path) then
            return nil, KErrExists
        end
        mode = mode | KIoOpenAccessUpdate -- Not sure about this...
    elseif openMode == KIoOpenModeReplace then
        mode = mode | KIoOpenAccessUpdate -- Not sure about this...
    end

    local f = runtime:newFileHandle()
    f.path = path
    f.pos = openMode == KIoOpenModeAppend and #data or 1
    f.mode = mode
    f.data = data or ""
    if openMode == KIoOpenModeUnique then
        return f.h, nil, path
    else
        return f.h
    end
end

-- return `nil, err` in some errors, and `data, err` in the event of "valid but truncated..."
function IOREAD(h, maxLen)
    local f = runtime:getFile(h)
    if not f then
        return nil, KErrInvalidArgs
    end
    assert(f.pos, "Cannot IOREAD a non-file handle!")

    if f.pos > #f.data then
        return nil, KErrEof
    end

    if f.mode & KIoOpenFormatText > 0 then
        local startPos, endPos = f.data:find("\r?\n", f.pos)
        if startPos then
            local data = f.data:sub(f.pos, startPos - 1)
            f.pos = endPos + 1
            if #data > maxLen then
                -- Yes returning both data and an error is a weird way to do things, it's what the API requires...
                return data:sub(1, maxLen), KErrRecord
            end
            -- printf("text IOREAD len=%d data=%s\n", #data, hexEscape(data))
            return data
        else
            f.pos = #f.data + 1
            return ""
        end
    else
        local data = f.data:sub(f.pos, f.pos + maxLen - 1)
        -- printf("IOREAD pos=%d len=%d data=%s\n", f.pos, #data, hexEscape(data))
        if #data == 0 then
            f.pos = #f.data + 1 -- So we error next read
        else
            f.pos = f.pos + #data
        end
        return data
    end
end

function IOWRITE(h, data)
    local f = runtime:getFile(h)
    if not f then
        return KErrInvalidArgs
    end
    -- What's the right actual error code for this? KErrWrite? KOplErrReadOnly? KErrAccess?
    assert(f.mode & KIoOpenAccessUpdate > 0, "Cannot write to a readonly file handle!")
    assert(f.pos, "Cannot IOWRITE a non-file handle!")
    -- printf("IOWRITE h=%d pos=%d len=%d data='%s'\n", h, f.pos, #data, hexEscape(data))
    -- Not the most efficient operation, oh well
    f.data = f.data:sub(1, f.pos - 1)..data..f.data:sub(f.pos + #data)

    if f.mode & KIoOpenFormatText > 0 then
        f.data = f.data.."\r\n"
    end
    f.pos = #f.data + 1
    return KErrNone
end

function IOSEEK(h, mode, offset)
    local f = runtime:getFile(h)
    if not f then
        printf("Invalid handle to IOSEEK!\n")
        return KErrInvalidArgs
    end
    assert(f.mode & KIoOpenAccessRandom > 0, KErrInvalidArgs)
    assert(f.pos, "Cannot IOSEEK a non-file handle!")
    local newPos
    -- printf("IOSEEK(%d, %d, %d)\n", h, mode, offset)
    if mode == KIoSeekFromStart or mode == 0 then
        newPos = 1 + offset
    elseif mode == KIoSeekFromEnd then
        newPos = 1 + #f.data + offset -- I think it's plus...?
    elseif mode == KIoSeekFromCurrent then
        newPos = f.pos + offset
    elseif mode == KIoSeekFirstRecord then
        newPos = 1
    else
        error("Unknown mode to IOSEEK!")
    end

    assert(newPos >= 1 and newPos <= #f.data + 1) -- Not sure what the right error here is
    f.pos = newPos
    return KErrNone, newPos - 1
end

function IOCLOSE(h)
    if h == 0 then
        return KErrNone
    end
    local err = KErrNone
    local f = runtime:getFile(h)
    if f then
        if f.pos and f.mode & KIoOpenAccessUpdate > 0 then
            err = runtime:iohandler().fsop("write", f.path, f.data)
        end
        IOCANCEL(h)
        -- OPL doesn't worry about consuming any potential signal here, so we won't either
        runtime:closeFile(h)
    else
        err = KErrInvalidArgs
    end
    return err
end

local KFnTimerRelative = 1
local KFnTimerAbsolute = 2
local KConsoleRequestHandle = -2
local KIoConsoleRequestSense = 8
local KIoConsoleRequestInquire = 12
local KFnSoundChannel1 = 1
local KFnSoundChannel2 = 2
local KFnSoundDtmf = 10

local KDtmfTones = {
    ["1"] = { 697, 1209 },
    ["2"] = { 697, 1336 },
    ["3"] = { 697, 1633 },
    ["4"] = { 770, 1209 },
    ["5"] = { 770, 1336 },
    ["6"] = { 770, 1633 },
    ["7"] = { 852, 1209 },
    ["8"] = { 852, 1336 },
    ["9"] = { 852, 1633 },
    ["*"] = { 941, 1209 },
    ["0"] = { 941, 1336 },
    ["#"] = { 941, 1633 },
}

function IOA(h, fn, stat, a, b)
    -- See CIOCollection::HandleConsoleRequest()
    if h == KConsoleRequestHandle then
        if fn == KIoConsoleRequestSense then
            local screen = runtime:getGraphics().screen
            -- rect_tl, rect_br, point_pos
            a:write(string.pack("hhhhhh",
                0,
                0,
                screen.w,
                screen.h,
                screen.cursorx,
                screen.cursory))
        elseif fn == KIoConsoleRequestInquire then
            local screen = runtime:getGraphics().screen
            a:write(string.pack("hhhh",
                1, -- console window handle
                0, -- font handle...?
                screen.charh,
                screen.charw))                
        else
            error("TODO console request"..tostring(fn))
        end
        runtime:requestComplete(stat, KErrNone)
        return KErrNone
    end

    local f = runtime:getFile(h)
    if not f or (not f.timer and not f.sound) then
        return KErrInvalidArgs
    end
    
    if f.timer then
        assert(f.stat == nil or not f.stat:isPending(), "Cannot have 2 outstanding timer requests at once!")
        a = a:asVariable(DataTypes.ELong)
        if fn == KFnTimerRelative then
            -- relative timer period is 1/10 second, and period should be in ms
            local period = a() * 100
            stat(KErrFilePending)
            runtime:iohandler().asyncRequest("after", stat:getAddress(), stat, period)
            f.stat = stat
        elseif fn == KFnTimerAbsolute then
            -- a is time in seconds since epoch
            stat(KErrFilePending)
            runtime:iohandler().asyncRequest("at", stat:getAddress(), stat, a())
        else
            error("Unknown IOA timer operation")
        end
    elseif f.sound then
        if fn == KFnSoundChannel1 or fn == KFnSoundChannel2 then
            a = a:asVariable(DataTypes.EWordArray)
            b = b:asVariable(DataTypes.EWord)

            local notes = {}
            for i = 1, b() * 2, 2 do
                notes[i] = a[i]() -- freq
                notes[i + 1] = a[i + 1]() / 60 -- duration
            end
            PlaySoundNotes(stat, notes, fn)
        elseif fn == KFnSoundDtmf then
            -- Hmm do we have a way to read zero-terminated strings without reading the entire possible size?
            local str = string.unpack("z", a:read(24))
            local delayLen, toneLen, pauseLen = string.unpack("<BBI2", b:read(4))
            delayLen = delayLen / 32
            toneLen = toneLen / 32
            pauseLen = pauseLen / 32
            local notes_ch1 = {}
            local notes_ch2 = {}
            local tinsert = table.insert
            for ch in str:gmatch(".") do
                if ch == "," then
                    tinsert(notes_ch1, 0)
                    tinsert(notes_ch1, pauseLen)
                    tinsert(notes_ch2, 0)
                    tinsert(notes_ch2, pauseLen)
                else
                    local tones = assert(KDtmfTones[ch], "Bad DTMF key")
                    tinsert(notes_ch1, tones[1])
                    tinsert(notes_ch1, toneLen)
                    tinsert(notes_ch1, 0)
                    tinsert(notes_ch1, delayLen)

                    tinsert(notes_ch2, tones[2])
                    tinsert(notes_ch2, toneLen)
                    tinsert(notes_ch2, 0)
                    tinsert(notes_ch2, delayLen)
                end
            end

            local stat2 = runtime:makeTemporaryVar(DataTypes.EWord)
            PlaySoundNotes(stat, notes_ch1, 1)
            PlaySoundNotes(stat2, notes_ch2, 2, function()
                -- Need to consume the signal for stat2
                runtime:waitForRequest(stat2)
                stat2:free()
            end)
        else
            error("Unhandled SND operation")
        end

    else
        error("Unknown IOA operation")
    end
    return 0
end

function IOCANCEL(h)
    local f = runtime:getFile(h)
    if not f or not f.timer then
        return KErrInvalidArgs
    end

    if f.timer and f.stat and f.stat:isPending() then
        runtime:cancelRequest(f.stat)
    end
    return KErrNone
end

-- system OPX stuff

function DisplayTaskList()
    printf("system.DisplayTaskList()\n")
    runtime:iohandler().system("displayTaskList")
end

function SetForeground()
    printf("system.SetForeground()\n")
    runtime:iohandler().system("setForeground")
end

function SetBackground()
    printf("system.SetBackground()\n")
    runtime:iohandler().system("setBackground")
end

function LoadRsc(path)
    -- printf("LoadRsc(%s)\n", path)
    path = runtime:abs(path)
    local data, err = runtime:iohandler().fsop("read", path)
    assert(data, err)
    local resourceFile = require("rsc").parseRsc(data)
    local loadedResources = runtime:getResource("rsc")
    if not loadedResources then
        loadedResources = { nextHandle = 1 }
        runtime:setResource("rsc", loadedResources)
    end
    resourceFile.handle = loadedResources.nextHandle
    resourceFile.path = path
    loadedResources.nextHandle = loadedResources.nextHandle + 1
    table.insert(loadedResources, resourceFile)
    loadedResources[path] = resourceFile
    return resourceFile.handle
end

function UnLoadRsc(handle)
    local loadedResources = runtime:getResource("rsc")
    local resourceFileIdx, path
    for i, r in ipairs(loadedResources or {}) do
        if r.handle == handle then
            resourceFileIdx = i
            path = r.path
            break
        end
    end
    assert(resourceFileIdx, KErrNotExists)
    table.remove(loadedResources, resourceFileIdx)
    loadedResources[path] = nil

end

local eikonRscPath = [[Z:\System\Data\Eikon.rsc]]
local eikonRscOffset = 0x00F3B001

function ReadRsc(id)
    local loadedResources = runtime:getResource("rsc")

    -- Some apps out there assume eikon.rsc is always loaded https://github.com/inseven/opolua/issues/457
    if id & 0xFFFFF000 == 0x00F3B000 and (loadedResources == nil or loadedResources[eikonRsc] == nil) then
        LoadRsc(eikonRscPath)
        loadedResources = runtime:getResource("rsc") -- in case it was nil previously
    end

    for i, resourceFile in ipairs(loadedResources or {}) do
        local result
        if resourceFile.idOffset then
            result = resourceFile[id - resourceFile.idOffset + 1]
        end
        if not result then
            -- Some apps seem to ask for the id directly - are they series 3 era predating the idOffset stuff?
            result = resourceFile[id]
        end
        if result then
            return result
        end
    end

    printf("ReadRsc 0x%x not found\n", id)
    error(KErrNotExists)
end

-- date OPX

function LCClockFormat()
    local fmt = runtime:iohandler().getConfig("clockFormat")
    return fmt == "1" and 1 or 0
end

function LCSetClockFormat(fmt)
    runtime:iohandler().setConfig("clockFormat", tostring(fmt))
end

-- Sound

function PlaySoundA(var, path)
    local path = runtime:abs(path)

    local data, err = runtime:iohandler().fsop("read", path)
    if not data then
        runtime:requestComplete(var, err)
        return
    end

    local sndData, err = require("sound").parseWveFile(data)
    if not sndData then
        print("Failed to decode sound data, not playing anything!")
        runtime:requestComplete(var, err)
        return
    end

    PlaySoundPcm16(var, sndData, 1)
    if var() == KErrInUse then
        runtime:waitForRequest(var) -- Consume the signal
        error(KErrInUse)
    end
end

function PlaySoundPcm16(var, data, channel, customCompletionFn)
    local rscName = "sound" .. tostring(channel or 1)
    if runtime:getResource(rscName) then
        runtime:requestComplete(var, KErrInUse)
        return
    end
    var:setPending()

    runtime:setResource(rscName, var)
    local function completion(code)
        if code == KErrIOCancelled then
            -- Apparently, StopSound() completes with KErrNone
            code = KErrNone
        end
        var(code)
        runtime:setResource(rscName, nil)
        if customCompletionFn then
            customCompletionFn(code)
        end
    end
    runtime:iohandler().asyncRequest("playsound", var:getAddress(), completion, data, channel)
end

function PlaySoundNotes(stat, array, channel, customCompletionFn)
    -- Array odd elements are frequency in hertz, even elements duration in seconds
    -- ie [freq, duration, freq, duration, ...]

    local data = {}
    local sampleRate = 8000
    local twoPi = math.pi * 2
    local sin, floor, ch, tinsert = math.sin, math.floor, string.char, table.insert
    -- Iterate the notes
    for i = 0, (#array // 2) - 1 do
        local freq = array[1 + i*2]
        local duration = array[1 + i*2 + 1]
        -- print("freq", freq, "duration", duration)

        local numSamples = floor(sampleRate * duration)
        local phase = 0
        local delta = twoPi * freq / sampleRate
        -- Construct data of the appropriate length for this note
        for j = 1, numSamples do
            local val = sin(phase)
            phase = phase + delta
            if phase > twoPi then
                phase = phase - twoPi
            end
            local scaledVal = floor(16384 * val) -- Would be 32768 to play at full vol
            local unsignedVal = scaledVal % 65536
            tinsert(data, ch(unsignedVal & 0xFF, (unsignedVal >> 8) & 0xFF))
        end
    end
    local dataStr = table.concat(data)
    PlaySoundPcm16(stat, dataStr, channel, customCompletionFn)
end

function StopSound()
    local var = runtime:getResource("sound1")
    local didStop = false
    if var then
        runtime:cancelRequest(var)
        didStop = true
    end
    return didStop
end

-- misc

function checkPathValid(path)
    if not oplpath.isValid(path) then
        return nil, KErrName
    end

    return path
end

function assertPathValid(path)
    return assert(checkPathValid(path))
end

local kSecsFrom1900to1970 = 2208988800 -- runtime:iohandler().utctime({ year = 1900, month = 1, day = 1 })

function DAYS(day, month, year)
    local t = runtime:iohandler().utctime({ year = year, month = month, day = day })
    -- Result needs to be days since 1900. Only the old sibo-era APIs use 1900, date.opx uses 1970. Ugh.
    t = (t + kSecsFrom1900to1970) // (24 * 60 * 60)
    return t
end

function DAYSTODATE(days)
    local t = (days * 24 * 60 * 60) - kSecsFrom1900to1970
    local result = os.date("!*t", t)
    return result.year, result.month, result.day
end

-- Note, takes a time in seconds rather than day,month,year like the OPL DOW fn
function DOW(t)
    -- Lua (and C) use 1 to mean Sunday, OPL 1 is Monday...
    local result = os.date("!*t", t).wday - 1
    if result == 0 then
        result = 7
    end
    return result
end

-- Series 3 status window

local function redrawStatusWindow()
    local state = runtime:saveGraphicsState()
    local win = runtime:getResource("statuswin")
    gUSE(win.id)
    gUPDATE(false)
    gCLS()
    gAT(1, 0)
    if runtime:getDeviceName() == "psion-series-3" then
        gBORDER(KBordRoundCorners, gWIDTH() - 1, gHEIGHT())
    else
        gBORDER(0, gWIDTH() - 1, gHEIGHT())
        local _, texth, ascent = gTWIDTH("")
        gAT(3, 2 + ascent)
        gPRINTCLIP(runtime:getAppName(), gWIDTH() - 4, "centre")
        gAT(1, 2 + texth + 1)
        gLINEBY(gWIDTH(), 0)

        if win.diamList then
            local diamw = gTWIDTH("\x04 ")
            gAT(3, gY() + 2 + ascent)
            for i, item in ipairs(win.diamList) do
                if win.diamPos == i then
                    gPRINT("\x04 ")
                else
                    gMOVE(diamw, 0)
                end
                gPRINTCLIP(item, gWIDTH() - 5 - diamw)
                gAT(3, gY() + texth)
            end
            gMOVE(-2, -ascent + 1)
            gLINEBY(gWIDTH(), 0)
        end
    end

    gAT(3, gHEIGHT() - 50)
    -- TODO series 3 clock support
    -- gCLOCK(3)

    runtime:restoreGraphicsState(state)
end

function STATUSWIN(opt)
    local win = runtime:getResource("statuswin")
    if (win == nil or win.id == nil) and opt == false then
        return
    end
    
    local prev = gIDENTITY()
    local type
    if opt == true then
        type = 2
    else
        type = opt
    end

    local deviceInfo = DeviceInfo[runtime:getDeviceName()]
    if deviceInfo.statusWinSizes[type] == nil then
        type = 1
    end

    local graphics = runtime:getGraphics()
    if win == nil then
        win = {}
        runtime:setResource("statuswin", win)
    end

    if win.id == nil then
        local w = deviceInfo.statusWinSizes[type]
        win.id = gCREATE(graphics.screenWidth - w, 0, w, graphics.screenHeight, true, KColorgCreate4GrayMode)
        win.type = type
        gFONT(KFontSwiss11)
        -- Status win is always below everything else
        gORDER(win.id, KgRankBackGround)
    else
        gUSE(win.id)
    end

    if opt == false then
        gCLOSE(win.id)
        win.id = nil
        gUSE(prev)
        return
    end

    if type ~= win.type then
        local w = deviceInfo.statusWinSizes[type]
        gSETWIN(graphics.screenWidth - w, 0, w, graphics.screenHeight)
    end
    gUSE(prev)

    redrawStatusWindow()
end

function DIAMINIT(list, pos)
    local statuswin = runtime:getResource("statuswin")
    if statuswin == nil then
        if list == nil then
            return
        else
            statuswin = {}
            runtime:setResource("statuswin")
        end
    end

    statuswin.diamList = list
    statuswin.diamPos = pos
    redrawStatusWindow()
end

function DIAMPOS(pos)
    local statuswin = runtime:getResource("statuswin")
    if statuswin == nil or statuswin.diamList == nil then
        return
    end

    statuswin.diamPos = 1 + ((pos - 1) % #statuswin.diamList) 
    redrawStatusWindow()
end

return _ENV
