#!/usr/bin/env swift
import AppKit

let size = 1024
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("failed to create bitmap\n", stderr)
    exit(1)
}
rep.size = NSSize(width: size, height: size)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: size, height: size).fill()

let inset: CGFloat = 72
let plateRect = NSRect(
    x: inset, y: inset,
    width: CGFloat(size) - inset * 2,
    height: CGFloat(size) - inset * 2
)
let plate = NSBezierPath(roundedRect: plateRect, xRadius: 210, yRadius: 210)
NSColor.white.setFill()
plate.fill()
NSColor(srgbRed: 0xDC / 255, green: 0xE1 / 255, blue: 0xE3 / 255, alpha: 0.9).setStroke()
plate.lineWidth = 6
plate.stroke()

/// One V: charcoal left arm, cyan right arm, round caps, overlapping at the foot.
func strokeArm(from start: NSPoint, to end: NSPoint, color: NSColor, width: CGFloat) {
    let path = NSBezierPath()
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    path.lineWidth = width
    path.move(to: start)
    path.line(to: end)
    color.setStroke()
    path.stroke()
}

let charcoal = NSColor(srgbRed: 0x14 / 255, green: 0x17 / 255, blue: 0x19 / 255, alpha: 1)
let cyan = NSColor(srgbRed: 0x00 / 255, green: 0xD8 / 255, blue: 0xD8 / 255, alpha: 1)
let stroke: CGFloat = 108
let vertex = NSPoint(x: 512, y: 292)
let leftTop = NSPoint(x: 292, y: 712)
let rightTop = NSPoint(x: 732, y: 712)

strokeArm(from: leftTop, to: vertex, color: charcoal, width: stroke)
strokeArm(from: rightTop, to: vertex, color: cyan, width: stroke)

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fputs("failed to encode AppIcon.png\n", stderr)
    exit(1)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1
              ? CommandLine.arguments[1]
              : "Resources/AppIcon.png")
try png.write(to: out)
print("wrote \(out.path)")
