#!/usr/bin/env lua

-- Copyright (c) 2021-2026 Jason Morley, Tom Sutcliffe
-- See LICENSE file for license information.

dofile(arg[0]:match("^(.-)[a-z]+%.lua$").."cmdline.lua")

function main()
    local args = getopt({
        "filename",
        "index",
        output = string, o = "output",
        json = string, j = "json",
        unicode = true, u = "unicode",
        ascii = true, a = "ascii",
        help = true, h = "help",
    })

    if args.help or args.filename == nil then
        print([[
Syntax: dumpfont.lua [options] <filename> [<index>]

Parse a SIBO (.FON) or EPOC (.GDR) font file. If <index> is specified and the
file is a .GDR supporting multiple fonts, only render/output the font at that
index in the file (the first font in the file is index 1).

Options:
    --output <path>, -o <path>
        If specified, write a .bmp of the font to this path. If the file
        contains multiple font bitmaps (and <index> isn't specified) they will
        be written to <path_basename>_N.<path_ext>.

    --json <path>, -j <path>
        If specified, write a JSON manifest describing the font(s) to this path.

    --ascii, -a
        Render the font(s) to stdout using ASCII characters for each pixel.

    --unicode, -u
        Render the font(s) to stdout using unicode box-drawing characters for each
        pixel.
]])
        os.exit(true)
    end

    local font = require("font")
    local index = args.index and tonumber(args.index)
    local data = readFile(args.filename)
    local fonts = font.parseFont(data)
    local allMetrics = {}
    for i, font in ipairs(fonts) do
        allMetrics[i] = font:getMetrics()
    end
    if args.output then
        if #fonts > 1 and index == nil then
            local base, ext = path_splitext(args.output)
            for i, font in ipairs(fonts) do
                local bitmap = font:getBitmap()
                local path = string.format("%s_%d%s", base, i, ext)
                local bmpFile = assert(bitmap:toBmp())
                assert(bmpFile)
                writeFile(path, bmpFile)
            end
        else
            local bmpFileData = assert(fonts[index or 1]:getBitmap():toBmp())
            assert(bmpFileData)
            writeFile(args.output, bmpFileData)
        end
    end
    if args.json then
        writeFile(args.json, json.encode(allMetrics))
    end

    if args.ascii or args.unicode then
        if index then
            renderFont(fonts[index]:getMetrics(), fonts[index]:getBitmap(), args.unicode)
        else
            for _, font in ipairs(fonts) do
                renderFont(font:getMetrics(), font:getBitmap(), args.unicode)
            end
        end
    end

    if args.output == nil and args.json == nil then
        if index then
            printFontInfo(allMetrics[index], index)
        else
            for i, metrics in ipairs(allMetrics) do
                printFontInfo(metrics, i)
            end
        end
    end
end

function printFontInfo(metrics, index)
    local m = {}
    for k, v in pairs(metrics) do m[k] = v end
    m.uid = string.format("0x%08X", metrics.uid)
    m.widths = nil
    m.lpad = nil
    m.rpad = nil
    printf("%d: %s\n", index, dump(m, "minimal"))
end

function renderFont(metrics, bmp, unicode)
    printf("%s:\n", metrics.name)
    for y = 0, bmp.height - 1 do
        for x = 0, bmp.width - 1 do
            -- Figure out what character this pixel is representing, so we can be fancy and draw character bounds
            local chIdx = ((y // metrics.charh) * 32) + (x // metrics.maxwidth)
            local chx = x % metrics.maxwidth
            local charw = metrics.widths[1 + chIdx]
            local b = string.byte(bmp.data, 1 + (y * bmp.stride) + x)
            if b == 0 then
                io.stdout:write(unicode and "\u{2588}" or "X")
            -- elseif charw == 0 then
            --     io.stdout:write("-")
            elseif chx >= charw then
                io.stdout:write(" ")
            else
                io.stdout:write(".")
            end
            if (x + 1) % metrics.maxwidth == 0 then
                io.stdout:write("|")
            end
        end
        io.stdout:write("\n")
        if (y + 1) % metrics.charh == 0 then
            io.stdout:write(string.rep(unicode and "\u{2500}" or "-", 32 * (metrics.maxwidth + 1)).."\n")
        end
    end
end

pcallMain()
