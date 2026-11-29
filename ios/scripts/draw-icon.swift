// Draws Wiki Reader's icon: a row of encyclopedia volumes on a shelf, the last one leaning. Pure
// black on white, with no alpha channel, which App Store Connect requires. It replaced a serif W
// that looked too much like the Wikipedia app's own icon. One drawing serves both apps:
//   swift ios/scripts/draw-icon.swift ios/App/Assets.xcassets/AppIcon.appiconset/icon-1024.png
//   swift ios/scripts/draw-icon.swift reader/play/icon-512.png 512             (Google Play's icon)
//   swift ios/scripts/draw-icon.swift --android reader/app/src/main/res/drawable/ic_launcher.xml
//   swift ios/scripts/draw-icon.swift --feature reader/play/feature-1024x500.png
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: The drawing, as shapes in a 1024 square, y down, centred on (512, 512)

struct Book { var x: CGFloat; var w: CGFloat; var h: CGFloat; var lean: CGFloat } // lean in degrees, top to the left
struct Shape { var points: [CGPoint]; var black: Bool }

let shelfY: CGFloat = 790
let books = [
    Book(x: 0, w: 118, h: 520, lean: 0),
    Book(x: 132, w: 138, h: 590, lean: 0),
    Book(x: 284, w: 108, h: 480, lean: 0),
    Book(x: 0, w: 118, h: 430, lean: 14), // placed against the third below
]

// Corners of a book whose bottom-right corner is at (rx, shelfY), tilted left by `lean`.
func corners(_ b: Book, rx: CGFloat) -> [CGPoint] {
    let t = b.lean * .pi / 180
    let up = CGPoint(x: -sin(t), y: -cos(t)), left = CGPoint(x: -cos(t), y: sin(t))
    let br = CGPoint(x: rx, y: shelfY)
    let bl = CGPoint(x: br.x + left.x * b.w, y: br.y + left.y * b.w)
    let tl = CGPoint(x: bl.x + up.x * b.h, y: bl.y + up.y * b.h)
    let tr = CGPoint(x: br.x + up.x * b.h, y: br.y + up.y * b.h)
    return [bl, br, tr, tl]
}

func drawing() -> [Shape] {
    // The leaning book rests its top-left corner against the third book's right side.
    let third = books[2], leaning = books[3]
    let t = leaning.lean * .pi / 180
    let rx = third.x + third.w + 3 + leaning.w * cos(t) + leaning.h * sin(t)
    var spines: [[CGPoint]] = books.prefix(3).map { corners($0, rx: $0.x + $0.w) }
    spines.append(corners(leaning, rx: rx))

    // Centre the group (books and shelf) in the square.
    let xs = spines.flatMap { $0.map(\.x) }, ys = spines.flatMap { $0.map(\.y) }
    let shelfPad: CGFloat = 46, shelfH: CGFloat = 34
    let minX = xs.min()! - shelfPad, maxX = xs.max()! + shelfPad
    let minY = ys.min()!, maxY = shelfY + shelfH
    let dx = 512 - (minX + maxX) / 2, dy = 512 - (minY + maxY) / 2
    func moved(_ p: [CGPoint]) -> [CGPoint] { p.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }

    var shapes: [Shape] = []
    for (i, c) in spines.enumerated() {
        shapes.append(Shape(points: moved(c), black: true))
        let h = books[i].h, w = books[i].w
        let (lb, rb, tl) = (c[0], c[1], c[3])
        func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint { // u across 0..1, v up from the bottom in points
            let bx = lb.x + (rb.x - lb.x) * u, by = lb.y + (rb.y - lb.y) * u
            return CGPoint(x: bx + (tl.x - lb.x) / h * v, y: by + (tl.y - lb.y) / h * v)
        }
        func white(_ u0: CGFloat, _ v0: CGFloat, _ u1: CGFloat, _ v1: CGFloat) {
            shapes.append(Shape(points: moved([pt(u0, v0), pt(u1, v0), pt(u1, v1), pt(u0, v1)]), black: false))
        }
        // Two thin bands near each end, as on a bound encyclopedia's spine, and a label between.
        white(0, 46, 1, 60); white(0, 78, 1, 86)
        white(0, h - 86, 1, h - 78); white(0, h - 60, 1, h - 46)
        let mid = h * 0.62, inset = 26 / w
        white(inset, mid - 34, 1 - inset, mid + 34)
    }
    // The shelf.
    shapes.append(Shape(points: moved([CGPoint(x: minX, y: shelfY), CGPoint(x: maxX, y: shelfY),
                                       CGPoint(x: maxX, y: shelfY + shelfH), CGPoint(x: minX, y: shelfY + shelfH)]), black: true))
    return shapes
}

// MARK: Output

func canvas(width: Int, height: Int) -> CGContext {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx
}

/// Draws the shapes with the 1024 square scaled by `scale` and its centre put at `centre`, y down.
func draw(_ shapes: [Shape], in ctx: CGContext, centre: CGPoint, scale: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: 0, y: CGFloat(ctx.height))
    ctx.scaleBy(x: 1, y: -1)
    ctx.translateBy(x: centre.x, y: centre.y)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -512, y: -512)
    for shape in shapes {
        let c: CGFloat = shape.black ? 0 : 1
        ctx.setFillColor(CGColor(red: c, green: c, blue: c, alpha: 1))
        ctx.beginPath(); ctx.addLines(between: shape.points); ctx.closePath(); ctx.fillPath()
    }
    ctx.restoreGState()
}

func save(_ ctx: CGContext, to path: String) {
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
}

/// A line of text, its baseline's left end at `x` and `baseline` down from the top.
func text(_ string: String, size: CGFloat, bold: Bool, in ctx: CGContext, x: CGFloat, baseline: CGFloat) {
    let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)!
    let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1)] as CFDictionary
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, string as CFString, attributes)!)
    ctx.textPosition = CGPoint(x: x, y: CGFloat(ctx.height) - baseline)
    CTLineDraw(line, ctx)
}

/// Android's launcher icon: the same shapes as a vector drawable in the 108 square of an
/// adaptive icon's layer, kept to its middle as the W before it was.
func vector(_ shapes: [Shape]) -> String {
    let scale: CGFloat = 0.088
    func number(_ v: CGFloat) -> String { String(format: "%.2f", v) }
    func data(_ black: Bool) -> String {
        shapes.filter { $0.black == black }.map { shape in
            "M" + shape.points.map { "\(number(54 + ($0.x - 512) * scale)),\(number(54 + ($0.y - 512) * scale))" }.joined(separator: " L") + " Z"
        }.joined(separator: " ")
    }
    return """
    <?xml version="1.0" encoding="utf-8"?>
    <!-- A row of encyclopedia volumes, as on iOS. Drawn by ios/scripts/draw-icon.swift: redraw it there. -->
    <vector xmlns:android="http://schemas.android.com/apk/res/android"
        android:width="108dp"
        android:height="108dp"
        android:viewportWidth="108"
        android:viewportHeight="108">
        <path
            android:fillColor="#FFFFFF"
            android:pathData="M0,0h108v108h-108z" />
        <path
            android:fillColor="#000000"
            android:pathData="\(data(true))" />
        <path
            android:fillColor="#FFFFFF"
            android:pathData="\(data(false))" />
    </vector>

    """
}

let args = Array(CommandLine.arguments.dropFirst())
let shapes = drawing()
switch args.first {
case "--android":
    try! vector(shapes).write(toFile: args[1], atomically: true, encoding: .utf8)
case "--feature":
    // Google Play's feature graphic: the books on the left, the name and what it is on the right.
    let ctx = canvas(width: 1024, height: 500)
    draw(shapes, in: ctx, centre: CGPoint(x: 290, y: 250), scale: 0.47)
    text("Wiki Reader", size: 64, bold: true, in: ctx, x: 540, baseline: 230)
    text("All of English Wikipedia,", size: 34, bold: false, in: ctx, x: 540, baseline: 306)
    text("offline and searchable.", size: 34, bold: false, in: ctx, x: 540, baseline: 356)
    save(ctx, to: args[1])
default:
    let size = args.count > 1 ? Int(args[1])! : 1024
    let ctx = canvas(width: size, height: size)
    draw(shapes, in: ctx, centre: CGPoint(x: CGFloat(size) / 2, y: CGFloat(size) / 2), scale: CGFloat(size) / 1024)
    save(ctx, to: args[0])
}
