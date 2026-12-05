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

local ch = string.byte

local langNames = {
    en_GB = "UK English",
    fr_FR = "French",
    de_DE = "German",
    es_ES = "Spanish",
    it_IT = "Italian",
    sv_SE = "Swedish",
    da_DK = "Danish",
    no_NO = "Norwegian",
    fi_FI = "Finnish",
    en_US = "American English",
    fr_CH = "Swiss French",
    de_CH = "Swiss German",
    pt_PT = "Portuguese",
    tr_TR = "Turkish",
    is_IS = "Icelandic",
    ru_RU = "Russian",
    hu_HU = "Hungarian",
    nl_NL = "Dutch",
    nl_BE = "Belgian Flemish",
    en_AU = "Australian English",
    fr_BE = "Belgian French",
    de_AT = "Austrian German",
    en_NZ = "New Zealand English",
    fr = "International French",
    cs_CZ = "Czech",
    sk_SK = "Slovak",
    pl_PL = "Polish",
    sl_SI = "Slovenian",
    zh_Hant_TW = "Taiwan Chinese",
    zh_Hant_HK = "Hong Kong Chinese",
    zh_Hant_CN = "PRC Chinese",
    ja_JP = "Japanese",
    th_TH = "Thai",
    af_ZA = "Afrikaans",
    sq_AL = "Albanian",
    am_ET = "Amharic",
    ar = "Arabic",
    hy_AM = "Armenian",
    fil_PH = "Tagalog",
    be_BY = "Belarussian",
    bn = "Bengali",
    bg_BG = "Bulgarian",
    my_MM = "Burmese",
    ca_ES = "Catalan",
    hr_HR = "Croatian",
    en_CA = "Canadian English",
    en_001 = "International English",
    en_ZA = "South African English",
    et_EE = "Estonian",
    fa_IR = "Farsi",
    fr_CA = "Canadian French",
    gd_GB = "Scots Gaelic",
    ka_GE = "Georgian",
    el_GR = "Greek",
    el_CY = "Cyprus Greek",
    gu_IN = "Gujarati",
    he_IL = "Hebrew",
    hi_IN = "Hindi",
    id_ID = "Indonesian",
    ga_IE = "Irish",
    it_CH = "Swiss Italian",
    kn_IN = "Kannada",
    kk_KZ = "Kazakh",
    km_KH = "Khmer",
    ko_KR = "Korean",
    lo_LA = "Laothian",
    lv_LV = "Latvian",
    lt_LT = "Lithuanian",
    mk_MK = "Macedonian",
    ms_MY = "Malay",
    ml_IN = "Malayalam",
    mr_IN = "Marathi",
    ro_MD = "Moldavian",
    mn_MN = "Mongolian",
    nn_NO = "Norwegian-Nynorsk",
    pt_BR = "Brazilian Portuguese",
    pa = "Punjabi",
    ro_RO = "Romanian",
    sr = "Serbian",
    si_LK = "Sinhalese",
    so_SO = "Somali",
    es = "International Spanish",
    es_419 = "Latin American Spanish",
    sw = "Swahili",
    sv_FI = "Finland Swedish",
    ta_LK = "Tamil",
    te_IN = "Telugu",
    bo = "Tibetan",
    ti = "Tigrinya",
    tr_CY = "Cyprus Turkish",
    tk_TM = "Turkmen",
    uk_UA = "Ukrainian",
    ur = "Urdu",
    vi_VN = "Vietnamese",
    cy_GB = "Welsh",
    zu_ZA = "Zulu",
}

local function sisInstallQuery(sisFile, text, queryType)
    text = text:gsub("\r\n", KLineBreakStr)
    local w, h = gTWIDTH("M", kDialogFont)
    local nonTextHeight = 23 + 9 + 1 + 3 -- kButtonDefaultHeight + kButtonYOffset + kDialogLineGap + DialogItemEditMulti:contentSize() space
    local ret = DIALOG {
        title = "",
        flags = KDlgNoTitle | KDlgFillScreen | KDlgDensePack,
        xpos = 0,
        ypos = 0,
        items = {
            {
            type = dItemTypes.dEDITMULTI,
            value = text,
            widthChars = (gWIDTH() // w),
            numLines = (gHEIGHT() - nonTextHeight) // (h + 4), -- See DialogItemEditMulti:lineHeight() for the 4
            readonly = true, -- extension, not part of standard dEDITMULTI
            },
        },
        buttons = {
            { key = KKeyEsc | KDButtonNoLabel, text = "No" },
            { key = KKeyEnter | KDButtonNoLabel, text = "Yes" },
        },
    }
    return ret == KKeyEnter
end

function installSis(hostPath, devicePath, sisData, hostDest, drive, preselectedLang)
    runtime:iohandler().system("setAppTitle", "Installer")

    local sis = require("sis")

    local seenApps = {}
    local sisVersion
    local changeDevice
    local selectedLang

    local function sisInstallBegin(sisFile, info)
        if not info.isRoot then
            return {
                type = "install",
                drive = drive,
                lang = sisFile.languages[1]
            }
        end

        local textLine1
        if info.replacing then
            -- Always upgrade to same drive
            drive = info.replacing.path:sub(1, 1):upper()

            textLine1 = string.format("Replace %s v%d.%02d in",
                oplpath.basename(hostPath), info.replacing.version.major, info.replacing.version.minor)
        else
            textLine1 = string.format("Install %s to", oplpath.basename(hostPath))
        end

        local langQuery
        if #sisFile.languages > 1 then
            langQuery = {
                type = dItemTypes.dCHOICE,
                prompt = "Language",
                choices = {},
                variable = runtime:makeTemporaryVar(DataTypes.EWord),
                index = 1,
            }
            for i, id in ipairs(sisFile.languages) do
                langQuery.choices[i] = langNames[id] or id
            end
        end

        local deviceNames = ({
            epoc16 = {
                "Series 3",
                "Series 3c",
                "Siena",
            },
            epoc32 = {
                "Series 5",
                "Series 7",
                "Geofox One",
                "Revo",
                "Osaris",
            },
        })[sisFile.target]
        local devices = ({
            epoc16 = {
                "psion-series-3",
                "psion-series-3c",
                "psion-siena",
            },
            epoc32 = {
                "psion-series-5",
                "psion-series-7",
                "geofox-one",
                "psion-revo",
                "oregon-osaris",
            },
        })[sisFile.target]
        local deviceVar = runtime:makeTemporaryVar(DataTypes.EWord)
        local currentDevice = runtime:getDeviceName()
        local deviceIdx
        for i, d in ipairs(devices) do
            if d == currentDevice then
                deviceIdx = i
                break
            end
        end
        assert(deviceIdx, "Unhandled device type "..currentDevice)
        deviceVar(deviceIdx)

        local items = {
            {
            type = dItemTypes.dTEXT,
            align = "center",
            value = textLine1,
            },
            {
            type = dItemTypes.dTEXT,
            align = "center",
            value = string.format("'%s'?", hostDest),
            }
        }
        if langQuery then
            table.insert(items, langQuery)
        end
        table.insert(items, {
            type = dItemTypes.dCHOICE,
            prompt = "Device",
            choices = deviceNames,
            variable = deviceVar,
            index = deviceVar(),
        })

        sisVersion = string.format("%d.%02d", sisFile.version.major, sisFile.version.minor)
        local ret = DIALOG {
            title = string.format("Install %s %s",
                sisFile.name[sisFile.languages[1]], sisVersion),
            flags = 0,
            xpos = 0,
            ypos = 0,
            items = items,
            buttons = {
                { key = KKeyEsc | KDButtonNoLabel, text = "Cancel" },
                { key = KKeyEnter | KDButtonNoLabel, text = "OK" },
            },
        }
        selectedLang = sisFile.languages[langQuery and langQuery.variable() or 1]
        deviceIdx = deviceVar()
        deviceVar:free()

        if langQuery then
            langQuery.variable:free()
        end

        if ret == KKeyEnter then
            local selectedDevice = devices[deviceIdx]
            if selectedDevice ~= currentDevice then
                changeDevice = selectedDevice
                -- The usercancel is just so the sis.installSis() logic aborts cleanly, we will call it again once the
                -- native code has switched the runtime device type.
                return { type = "usercancel" }
            end

            ESCAPE(false) -- Don't allow polite interruptions from here on
            return {
                type = "install",
                drive = drive,
                lang = selectedLang,
            }
        else
            return { type = "usercancel" }
        end
    end

    -- This is used after a device type switch, to skip re-showing the initial installation dialog.
    local function sisInstallBeginNoUi(sisFile, info)
        sisVersion = string.format("%d.%02d", sisFile.version.major, sisFile.version.minor)
        return {
            type = "install",
            drive = "C",
            lang = preselectedLang,
        }
    end

    local iohandler = {
        fsop = function(cmd, path, ...)
            if cmd == "write" then
                if path:lower():match([[^.:\system\apps\[^\]+\.+%.app]]) then -- TODO check for an AIF instead
                    table.insert(seenApps, path)
                end
            end
            return runtime:iohandler().fsop(cmd, path, ...)
        end,
        sisInstallBegin = preselectedLang and sisInstallBeginNoUi or sisInstallBegin,
        sisGetStubs = function() return "notimplemented" end,
        sisInstallQuery = sisInstallQuery,
        sisInstallRollback = function()
            print("TODO sisInstallRollback")
        end,
        sisInstallRun = function(sisInfo, path, flags)
            printf("sisInstallRun %s\n", path)
        end,
        sisInstallComplete = function() end,
    }

    local result = sis.installSis(devicePath or hostPath, sisData, iohandler, true)

    if result == nil then
        local items = {}
        local buttons = {
            { key = KKeyEsc | KDButtonNoLabel, text = "Quit" },
        }
        local appNames = {}
        for i, path in ipairs(seenApps) do
            local appNamePos = path:lower():match([[.:\system\apps\[^\]+\().+%.app]])
            appNames[i] = path:sub(appNamePos, -5)
        end
        if #seenApps == 1 then
            table.insert(items, {
                type = dItemTypes.dTEXT,
                align = "center",
                value = string.format("Launch app '%s'?", appNames[1]),
            })
            table.insert(buttons, { key = KKeyEnter | KDButtonNoLabel, text = "Launch" })
        end

        local ret = DIALOG {
            title = "Installation complete",
            flags = 0,
            xpos = 0,
            ypos = 0,
            items = items,
            buttons = buttons,
        }

        local result = { version = sisVersion }

        if ret == KKeyEnter then
            result.launch = seenApps[1]
        else
            -- Success, but no launch
        end
        return result
    elseif changeDevice then
        return { setdevice = changeDevice, lang = selectedLang }
    else
        local errText
        if result.type == "usercancel" then
            errText = "User cancelled."
        elseif result.type == "stub" then
            errText = "Cannot install a stub SIS file."
        else
            errText = string.format("Error %d.", result.code)
        end
        DIALOG {
            title = "Installation failed",
            flags = 0,
            xpos = 0,
            ypos = 0,
            items = {
                {
                type = dItemTypes.dTEXT,
                align = "center",
                value = errText,
                }
            },
            buttons = {
                { key = -KKeyEnter, text = "Quit" },
            },
        }
        return nil
    end
end

function launcher(osName)
    runtime:iohandler().system("setAppTitle", "Launcher")

    local info = SCREENINFO()
    -- Inset by 80px and 10px (or nearest in characters)
    local insetx = 80 // info[KSInfoAPixW]
    local width = info[KSInfoAScrW] - insetx - (10 // info[KSInfoAPixW])
    SCREEN(width, info[KSInfoAScrH], insetx, 1)

    local isMac = osName == "osx" or osName == "macos" -- Qt5 and Qt6 names respectively
    local mod = isMac and "Cmd" or "Ctrl-Alt"
    local function print(str)
        PRINT(str..KLineBreakStr)
    end
    print("Welcome to OpoLua")
    print("")
    print("Install a SIS by:")
    print(string.format("  * selecting File->Install SIS (%s-I), or", mod))
    print(string.format("  * browsing File->Software Index (%s-B), or", mod))
    print("  * double-clicking the SIS file, or")
    print("  * dragging it into this window.")
    print("")
    print("Install multiple SIS files on the same virtual disk by dragging a SIS onto the window of a running app.")
    print("")
    print(string.format("Import an app lacking a SIS file with File->Import App... (%s-Shift-I)", mod))

    local icon = gLOADBIT("C:\\icons_color.mbm", false, 0)
    local w, h = gWIDTH(), gHEIGHT()
    gUSE(1)
    -- gAT((gWIDTH() - w) // 2, (gHEIGHT() - h) // 2)
    gAT(10, 15)
    gCOPY(icon, 0, 0, w, h, KtModeReplace)
    gCLOSE(icon)
end

function selectApp()
    runtime:iohandler().system("setAppTitle", "App selector")

    local aif = require("aif")
    local choices = {}
    local choicePaths = {}
    local function addApp(aifPath)
        local aifData = runtime:iohandler().fsop("read", aifPath)
        local captions = aifData and aif.parseAif(aifData).captions
        local caption = captions[runtime:iohandler().getConfig("locale")]
            or captions["en_GB"] or captions[next(captions)]

        if caption then
            table.insert(choices, caption)
            local appPath = aifPath
            if appPath:lower():match("%.aif$") then
                appPath = aifPath:sub(1, #aifPath - 4)..".app"
            end
            table.insert(choicePaths, appPath)
        end
    end
    local dirs = runtime:ls([[C:\System\Apps]])
    for _, dir in ipairs(dirs or {}) do
        local aifPath = runtime:dir(oplpath.join(dir, "*.aif"))
        if #aifPath > 0 then
            addApp(aifPath)
        else
            -- Look for raw .apps in case it's an app that doesn't install an AIF file or only configures it on first
            -- run rather than in an install step (PsiBall, looking at you)
            local appPath = runtime:dir(oplpath.join(dir, "*.app"))
            if #appPath > 0 then
                table.insert(choices, oplpath.basename(appPath))
                table.insert(choicePaths, appPath)
            end
        end
    end
    if not dirs then
        apps = runtime:ls([[M:\APP]])
        for _, app in ipairs(apps or {}) do
            if app:lower():match("%.opa$") then
                addApp(app)
            end
        end
    end


    if #choices == 0 then
        DIALOG {
            title = "No apps found",
            flags = 0,
            xpos = 0,
            ypos = 0,
            items = {
                {
                type = dItemTypes.dTEXT,
                align = "center",
                value = "No apps were found in this location.",
                }
            },
            buttons = {
                { key = -(KKeyEnter | KDButtonNoLabel), text = "OK" },
            },
        }
        return
    end

    local choiceVar = runtime:makeTemporaryVar(DataTypes.EWord)
    local ret = DIALOG {
        title = "Select app to launch",
        flags = 0,
        xpos = 0,
        ypos = 0,
        items = {
            {
            type = dItemTypes.dCHOICE,
            prompt = "App",
            choices = choices,
            index = 1,
            variable = choiceVar,
            },
        },
        buttons = {
            { key = KKeyEsc | KDButtonNoLabel, text = "Cancel" },
            { key = KKeyEnter | KDButtonNoLabel, text = "Launch" },
        },
    }
    local choice = choiceVar()
    choiceVar:free()

    if ret == KKeyEnter then
        return choicePaths[choice]
    else
        return nil
    end
end

return _ENV
