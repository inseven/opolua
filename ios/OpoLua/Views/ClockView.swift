// Copyright (c) 2021-2026 Jason Morley, Tom Sutcliffe
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import Foundation

#if canImport(UIKit)
import UIKit
#endif

import OpoLuaCore
import OplCore

fileprivate func textWidth(_ text: String, font: BitmapFontInfo, style: Graphics.Style = .init()) -> Int {
    guard let data = text.data(using: font.encoding) else {
        return 0
    }
    let bold = style.contains(.styleBold)
    var w = 0
    for b in data {
        let charw = font.widths[Int(b)]
        w = w + charw
        if bold && charw > 0 {
            w = w + 1
        }
    }
    return w
}

fileprivate func textHeight(font: BitmapFontInfo, style: Graphics.Style) -> Int {
    var height = font.charh
    if style.contains(.styleDoubleHeight) {
        height = height * 2
    }
    return height
}

class ClockView: ViewBase {
    var clockInfo: Graphics.ClockInfo {
        didSet {
            clockInfoUpdated()
        }
    }

    private func clockInfoUpdated() {
        let metrics = oplGetClockMetrics(clockInfo.type)
        if let imgName = metrics.name {
            analogClockImage = CommonImage(resource: .init(name: "clocks/" + String(cString: imgName) + ".png" , bundle: .main))
        } else {
            analogClockImage = nil
        }
        if let img = analogClockImage?.cgImage {
            size = img.size
        }

        if metrics.dateFont != 0 {
            dateFont = BitmapFontInfo(uid: metrics.dateFont)
        } else {
            dateFont = nil
        }

        if metrics.timeFont != 0 {
            timeFont = BitmapFontInfo(uid: metrics.timeFont)
        } else {
            timeFont = nil
        }
        hourHandLen = Double(metrics.hourHandLen)
        minuteHandLen = Double(metrics.minuteHandLen)

        switch clockInfo.type {
        case .invalidClock:
            break
        case .digitalSmall:
            var w = textWidth("10:00", font: timeFont!)
            if clockInfo.showSeconds {
                w += textWidth(":00", font: timeFont!)
            }
            size = .init(width: w, height: timeFont!.charh)
        case .analogSmall:
            if clockInfo.showDate {
                size.height += 1 + dateFont!.charh
            }
        case .digitalMedium:
            // clockInfo.showSeconds = false // This clock never shows seconds
            let w = textWidth("Mon 30", font: timeFont!)
            size = .init(width: w, height: timeFont!.charh * 2)
            if clockInfo.showDate {
                size.height += 1 + dateFont!.charh
            }
        case .analogMediumBlack:
            if clockInfo.showDate {
                size.height += 4 + dateFont!.charh
            }
        case .analogMediumS3a:
            if clockInfo.showDate {
                size.height += 1 + dateFont!.charh
            }
        case .analogMediumS5:
            break
        case .analogMediumColor:
            break
        case .analogLargeS3a:
            break
        case .analogLargeS5:
            break
        case .analogLargeColor:
            break
        case .digitalFont:
            // mInfo.showSeconds = false; // This clock never shows seconds
            size = .init(width: 61, height: 61) // Same as analogMediumS5
        case .digitalFontShadowed:
            // mInfo.showSeconds = false; // This clock never shows seconds
            size = .init(width: 51, height: 51) // Same as analogMediumS5
        case .customFormatS3a, .customFormatS5:
            if let fontId = clockInfo.font {
                timeFont = BitmapFontInfo(uid: fontId)
            }
            break
        }

        self.frame = CGRect(origin: clockInfo.position.cgPoint(), size: size.cgSize())
        updateClock()
    }
    
    private var analogClockImage: CommonImage?
    private var size: Graphics.Size
    private var timeFont: BitmapFontInfo?
    private var dateFont: BitmapFontInfo?
    private var hourHandLen: Double
    private var minuteHandLen: Double
    private var formattedTime: String?

    init(clockInfo: Graphics.ClockInfo) {
        self.analogClockImage = nil
        self.size = Graphics.Size(width: 0, height: 0)
        self.hourHandLen = 0
        self.minuteHandLen = 0
        self.clockInfo = clockInfo
        super.init(frame: CGRect(origin: clockInfo.position.cgPoint(), size: self.size.cgSize()))
#if canImport(UIKit)
        self.isOpaque = false
#endif
        clockInfoUpdated()
    }

#if !canImport(UIKit)
    override var isOpaque: Bool {
        return false
    }
#endif

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateClock() {
        if clockInfo.type == .customFormatS3a || clockInfo.type == .customFormatS5 {
            guard let fmt = clockInfo.format, let timeFont else {
                return
            }
            let d = Date().addingTimeInterval(TimeInterval(clockInfo.offset))
            var tt = Int(d.timeIntervalSince1970) as time_t
            var t = tm()
            localtime_r(&tt, &t)
            let timeSep = ":".utf8CString
            let dateSep = "/".utf8CString
            let df = DateFormatter()
            df.timeStyle = .medium
            df.dateStyle = .none
            let system24hour = !df.dateFormat.contains("a")
            let amText = df.amSymbol.utf8CString
            let pmText = df.pmSymbol.utf8CString
            var text = Data(count: 256)
            formattedTime = nil
            // This is just stupid
            timeSep.withUnsafeBufferPointer { ts in
                dateSep.withUnsafeBufferPointer { ds in
                    amText.withUnsafeBufferPointer { am in
                        pmText.withUnsafeBufferPointer { pm in
                            var settings = OplClockFormatSettings(type: clockInfo.type, dateFormat: .EuropeanFormat,
                                timeSeparator: ts.baseAddress, dateSeparator: ds.baseAddress, amText: am.baseAddress,
                                pmText: pm.baseAddress, system24hour: system24hour ? 1 : 0)
                            text.withUnsafeMutableBytes { textRawPtr in
                                let textPtr = textRawPtr.assumingMemoryBound(to: CChar.self)
                                return fmt.utf8CString.withUnsafeBufferPointer { fmtPtr in
                                    let ok = oplFormatClock(textPtr.baseAddress, CInt(textPtr.count), fmtPtr.baseAddress,
                                        &t, &settings)
                                    if ok {
                                        formattedTime = String(validatingCString: textPtr.baseAddress!)
                                    }
                                }
                            }

                        }
                    }
                }
            }
            if let formattedTime {
                let w = textWidth(formattedTime, font: timeFont, style: clockInfo.style)
                let h = textHeight(font: timeFont, style: clockInfo.style)
                size = .init(width: w, height: h)
            }
        }
        setNeedsDisplay()
    }

#if canImport(UIKit)
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else {
            return
        }
        context.setFillColor(UIColor.black.cgColor)

        let t = Date(timeIntervalSinceNow: TimeInterval(clockInfo.offset))
        let components = Calendar.current.dateComponents([.hour, .minute], from: t)
        guard let hours = components.hour, let minutes = components.minute else {
            print("Date fail!")
            return
        }

        let displayHours = (hours == 12 ? 12 : hours % 12)
        let timeStr = String(format: "%d:%02d", displayHours, minutes)
        var leadingSpace = 0
        if displayHours < 10, let timeFont {
            leadingSpace = textWidth("1", font: timeFont)
        }
        let df = DateFormatter()
        df.dateFormat = "EEE d"
        let dateStr = df.string(from: t)

        let minFrac = Double(minutes) / 60
        let hAngle = Double.pi - 2 * Double.pi * ((Double(hours % 12) + minFrac) / 12)
        let mAngle = Double.pi - 2 * Double.pi * (minFrac)

        if let cgImage = analogClockImage?.cgImage {
            context.saveGState()
            context.scaleBy(x: 1.0, y: -1.0)
            context.translateBy(x: 0, y: -self.bounds.height);
            context.draw(cgImage, in: CGRect(x: 0, y: size.height - cgImage.height, width: cgImage.width, height: cgImage.height))
            context.restoreGState()
        }

        switch clockInfo.type {
        case .invalidClock:
            break
        case .digitalSmall:
            drawText(timeStr, context: context, font: timeFont!, x: leadingSpace, y: 0)
        case .analogSmall:
            context.setLineWidth(1)
            drawHands(context: context, hAngle: hAngle, mAngle: mAngle)
            if clockInfo.showDate {
                drawCenteredText(dateStr, context: context, font: dateFont!, y: size.height - dateFont!.charh)
            }
        case .digitalMedium:
            drawText(timeStr, context: context, font: timeFont!, x: leadingSpace, y: 0, style: .init([.styleDoubleHeight]))
            if clockInfo.showDate {
                drawCenteredText(dateStr, context: context, font: dateFont!, y: size.height - dateFont!.charh)
            }
        case .analogMediumBlack:
            context.setLineWidth(2)
            drawHands(context: context, hAngle: hAngle, mAngle: mAngle)
            if clockInfo.showDate {
                drawCenteredText(dateStr, context: context, font: dateFont!, y: size.height - dateFont!.charh)
            }
        case .analogMediumS3a:
            context.setLineWidth(2)
            context.setFillColor(UIColor.white.cgColor)
            drawHands(context: context, hAngle: hAngle, mAngle: mAngle, shadow: UIColor.black.cgColor)
            if clockInfo.showDate {
                drawCenteredText(dateStr, context: context, font: dateFont!, y: size.height - dateFont!.charh)
            }
        case .analogMediumS5, .analogMediumColor:
            context.setLineWidth(2)
            drawHands(context: context, hAngle: hAngle, mAngle: mAngle)
        case .digitalFont:
            drawCenteredText(timeStr, context: context, font:timeFont!, y: 4)
            drawCenteredText(dateStr, context: context, font:dateFont!, y: 45)
        case .digitalFontShadowed:
            let textw = textWidth(timeStr, font: timeFont!) + 2
            let x = (Int(size.width) - textw) / 2
            let y = 8
            context.setFillColor(Graphics.Color.gray.cgColor())
            drawText(timeStr, context: context, font: timeFont!, x: x, y: y)
        case .analogLargeS3a:
            context.setLineWidth(2)
            context.setFillColor(UIColor.white.cgColor)
            drawHands(context: context, hAngle: hAngle, mAngle: mAngle, shadow: UIColor.black.cgColor)
        case .analogLargeS5, .analogLargeColor:
            context.setLineWidth(7)
            context.setLineCap(.round)
            drawHands(context: context, hAngle: hAngle, mAngle: mAngle)
        case .customFormatS3a, .customFormatS5:
            if let formattedTime, let timeFont {
                drawText(formattedTime, context: context, font: timeFont, x: 0, y: 0, style: clockInfo.style)
            }
        }
    }

    func drawCenteredText(_ text: String, context: CGContext, font: BitmapFontInfo, y: Int) {
        let w = textWidth(text, font: font)
        let x = (self.size.width - w) / 2
        drawText(text, context: context, font: font, x: x, y: y)
    }

    func drawText(_ text: String, context: CGContext, font: BitmapFontInfo, x: Int, y: Int, style: Graphics.Style = .init()) {
        context.saveGState()
        let scale = style.contains(.styleDoubleHeight) ? 2.0 : 1.0
        let bold = style.contains(.styleBold)
        let inverse = style.contains(.styleInverse)
        context.scaleBy(x: 1.0, y: -1.0 * scale)
        context.translateBy(x: 0, y: -self.bounds.height)
        if inverse {
            let textRect = CGRect(
                x: x,
                y: size.height - font.charh - y,
                width: textWidth(text, font: font, style: style),
                height: textHeight(font: font, style: style))
            context.fill(textRect)
            context.setFillColor(UIColor.white.cgColor)
        }
        let renderer = BitmapFontCache.shared.getRenderer(font: font)
        var x = x
        for ch in text {
            context.saveGState()
            if let img = renderer.getImageForChar(ch) {
                let rect = CGRect(x: x, y: size.height - font.charh - y, width: img.width, height: img.height)
                context.clip(to: rect, mask: img)
                context.fill(rect)
                if bold {
                    x = x + 1
                    context.restoreGState()
                    context.saveGState()
                    let boldRect = CGRect(x: x, y: size.height - font.charh - y, width: img.width, height: img.height)
                    context.clip(to: boldRect, mask: img)
                    context.fill(rect)
                }
                x = x + img.width
            }
            context.restoreGState()
        }
        context.restoreGState()
    }

    func drawHands(context: CGContext, hAngle: Double, mAngle: Double, shadow: CGColor? = nil) {
        guard let clockImg = analogClockImage else {
            return
        }
        let centerPos = CGPoint(x: clockImg.size.width / 2, y: clockImg.size.height / 2)

        if let shadow {
            context.saveGState()
            context.setFillColor(shadow)
            let shadowCenter = CGPoint(x: centerPos.x + 1, y: centerPos.y + 1)
            context.move(to: shadowCenter)
            context.addLine(to: CGPoint(x: shadowCenter.x + sin(hAngle) * hourHandLen, y: shadowCenter.y + cos(hAngle) * hourHandLen))
            context.strokePath()
            context.move(to: shadowCenter)
            context.addLine(to: CGPoint(x: shadowCenter.x + sin(mAngle) * minuteHandLen, y: shadowCenter.y + cos(mAngle) * minuteHandLen))
            context.strokePath()
            context.restoreGState()
        }

        context.move(to: centerPos)
        context.addLine(to: CGPoint(x: centerPos.x + sin(hAngle) * hourHandLen, y: centerPos.y + cos(hAngle) * hourHandLen))
        context.strokePath()

        context.move(to: centerPos)
        context.addLine(to: CGPoint(x: centerPos.x + sin(mAngle) * minuteHandLen, y: centerPos.y + cos(mAngle) * minuteHandLen))
        context.strokePath()
    }

#endif

    func clockChanged() {
        self.frame = CGRect(origin: clockInfo.position.cgPoint(), size: self.size.cgSize())
        self.setNeedsDisplay()
    }

}
