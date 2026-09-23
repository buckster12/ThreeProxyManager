import AppKit
import CoreGraphics
import Foundation

// Перерисовывает мастер-файл иконки и раскладывает его в ассет-каталог:
//
//   swiftc -O Scripts/make-icon.swift -o /tmp/iconmaker && /tmp/iconmaker /tmp/icon-master.png
//   python3 <app-icon-studio>/scripts/generate_appiconset.py /tmp/icon-master.png \
//       ThreeProxyManager/Assets.xcassets/AppIcon.appiconset --platform macos --replace
//
// 1024×1024 master for the macOS app icon.
//
// Metaphor: traffic that must pass through one gate — the product's rule that nothing leaves
// except through the chosen proxy. A single arrow crosses a ring, and the ring is cut exactly
// where the shaft passes, so the two read as one object rather than overlapping shapes.
// Silhouette is a circle plus a diagonal bar: still legible at 16 px.

let size = 1024.0
let colorSpace = CGColorSpaceCreateDeviceRGB()
guard let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8,
                              bytesPerRow: 0, space: colorSpace,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("no context")
}

func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(colorSpace: colorSpace, components: [r / 255, g / 255, b / 255, a])!
}

// MARK: - Plate

// macOS icon grid: the plate occupies 824 pt of the 1024 canvas, leaving the standard margin.
let plateInset = (size - 824) / 2
let plate = CGRect(x: plateInset, y: plateInset, width: 824, height: 824)

context.saveGState()
context.addPath(CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil))
context.clip()

let backdrop = CGGradient(colorsSpace: colorSpace,
                          colors: [rgb(82, 100, 224), rgb(38, 44, 110), rgb(16, 18, 46)] as CFArray,
                          locations: [0, 0.55, 1])!
context.drawLinearGradient(backdrop,
                           start: CGPoint(x: plate.midX, y: plate.maxY),
                           end: CGPoint(x: plate.midX, y: plate.minY),
                           options: [])

// A soft highlight above the top edge keeps the plate from reading flat.
let sheen = CGGradient(colorsSpace: colorSpace,
                       colors: [rgb(255, 255, 255, 0.20), rgb(255, 255, 255, 0)] as CFArray,
                       locations: [0, 1])!
context.drawRadialGradient(sheen,
                           startCenter: CGPoint(x: plate.midX, y: plate.maxY + 70), startRadius: 0,
                           endCenter: CGPoint(x: plate.midX, y: plate.maxY + 70), endRadius: 640,
                           options: [])
context.restoreGState()

// MARK: - Geometry

let center = CGPoint(x: size / 2, y: size / 2)
let ringRadius = 250.0
let ringWidth = 116.0
let shaftWidth = 124.0

// Everything sits on one 45° axis: entry at lower-left, exit at upper-right.
let angle = Double.pi / 4
let axis = CGPoint(x: cos(angle), y: sin(angle))
let normal = CGPoint(x: -axis.y, y: axis.x)

func point(_ distance: Double, offset: Double = 0) -> CGPoint {
    CGPoint(x: center.x + axis.x * distance + normal.x * offset,
            y: center.y + axis.y * distance + normal.y * offset)
}

let tailDistance = -352.0
let tipDistance = 378.0
let headLength = 200.0
let headHalfWidth = 148.0

// MARK: - Gate

// The two gaps are not the same size: the tail side only has to clear the shaft, the exit side
// has to clear the arrowhead, which is still widening where it crosses the ring.
let clearance = 46.0
let entryGap = asin((shaftWidth / 2 + clearance) / ringRadius)
let headHalfWidthAtRing = headHalfWidth * (tipDistance - ringRadius) / headLength
let exitGap = asin(min((headHalfWidthAtRing + clearance) / ringRadius, 0.92))

context.saveGState()
context.setLineWidth(ringWidth)
context.setLineCap(.round)
context.setStrokeColor(rgb(255, 255, 255))
for (start, end) in [(angle + exitGap, angle + .pi - entryGap),
                     (angle + .pi + entryGap, angle + 2 * .pi - exitGap)] {
    let ring = CGMutablePath()
    ring.addArc(center: center, radius: ringRadius, startAngle: start, endAngle: end, clockwise: false)
    context.addPath(ring)
    context.strokePath()
}
context.restoreGState()

// MARK: - Stream

context.saveGState()
context.setLineCap(.round)
context.setLineWidth(shaftWidth)
context.setStrokeColor(rgb(94, 234, 212))
let shaft = CGMutablePath()
shaft.move(to: point(tailDistance))
shaft.addLine(to: point(tipDistance - headLength * 0.72))
context.addPath(shaft)
context.strokePath()

let head = CGMutablePath()
head.move(to: point(tipDistance))
head.addLine(to: point(tipDistance - headLength, offset: headHalfWidth))
head.addLine(to: point(tipDistance - headLength, offset: -headHalfWidth))
head.closeSubpath()
context.setFillColor(rgb(94, 234, 212))
context.addPath(head)
context.fillPath()
context.restoreGState()

guard let image = context.makeImage() else { fatalError("no image") }
let bitmap = NSBitmapImageRep(cgImage: image)
guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("no png") }
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-master.png"
try! data.write(to: URL(fileURLWithPath: output))
print("написано: \(output)")
