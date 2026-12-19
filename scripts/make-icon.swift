// Draws the MacNotch icon: a white four-point sparkle under a notch,
// on a dark rounded square. Usage: swift scripts/make-icon.swift <out.png> [size]
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count >= 2 else {
    print("usage: make-icon.swift <out.png> [size]")
    exit(1)
}
let size = CGFloat(args.count >= 3 ? Double(args[2]) ?? 1024 : 1024)
let s = size / 1024 // scale factor; all numbers below are for a 1024 canvas

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8,
                    bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.scaleBy(x: s, y: s)

// 1. Rounded square (macOS icon grid: 824 px body inside 1024, radius ~185).
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28,
              color: CGColor(gray: 0, alpha: 0.45))
ctx.addPath(bodyPath)
ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// Soft top-to-bottom gradient on the body.
ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
let gradient = CGGradient(colorsSpace: space, colors: [
    CGColor(srgbRed: 0.17, green: 0.17, blue: 0.19, alpha: 1),
    CGColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1),
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// 2. The notch: black, flat top, rounded bottom corners, at the top edge.
let notchW: CGFloat = 340, notchH: CGFloat = 110, r: CGFloat = 46
let nx = 512 - notchW / 2, top: CGFloat = 924
let notch = CGMutablePath()
notch.move(to: CGPoint(x: nx, y: top))
notch.addLine(to: CGPoint(x: nx + notchW, y: top))
notch.addLine(to: CGPoint(x: nx + notchW, y: top - notchH + r))
notch.addQuadCurve(to: CGPoint(x: nx + notchW - r, y: top - notchH),
                   control: CGPoint(x: nx + notchW, y: top - notchH))
notch.addLine(to: CGPoint(x: nx + r, y: top - notchH))
notch.addQuadCurve(to: CGPoint(x: nx, y: top - notchH + r),
                   control: CGPoint(x: nx, y: top - notchH))
notch.closeSubpath()
ctx.addPath(notch)
ctx.setFillColor(CGColor(gray: 0, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// 3. Four-point sparkle with concave sides.
func sparkle(center c: CGPoint, radius R: CGFloat, waist w: CGFloat) -> CGPath {
    // Points at N, E, S, W; control points pulled toward the center give the curve.
    let p = CGMutablePath()
    let pts = [CGPoint(x: c.x, y: c.y + R), CGPoint(x: c.x + R, y: c.y),
               CGPoint(x: c.x, y: c.y - R), CGPoint(x: c.x - R, y: c.y)]
    p.move(to: pts[0])
    for i in 0..<4 {
        let a = pts[i], b = pts[(i + 1) % 4]
        let ctrl = CGPoint(x: c.x + (a.x + b.x - 2 * c.x) * w,
                           y: c.y + (a.y + b.y - 2 * c.y) * w)
        p.addQuadCurve(to: b, control: ctrl)
    }
    p.closeSubpath()
    return p
}

let center = CGPoint(x: 512, y: 470)
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 60, color: CGColor(gray: 1, alpha: 0.35)) // glow
ctx.addPath(sparkle(center: center, radius: 250, waist: 0.12))
ctx.setFillColor(CGColor(gray: 0.96, alpha: 1))
ctx.fillPath()
ctx.restoreGState()

// Small companion sparkle, top right.
ctx.addPath(sparkle(center: CGPoint(x: 700, y: 650), radius: 62, waist: 0.12))
ctx.setFillColor(CGColor(gray: 0.96, alpha: 0.85))
ctx.fillPath()

// Save PNG.
let image = ctx.makeImage()!
let rep = NSBitmapImageRep(cgImage: image)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
print("wrote \(args[1]) (\(Int(size)) px)")
