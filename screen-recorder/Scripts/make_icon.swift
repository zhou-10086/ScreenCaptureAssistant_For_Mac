import AppKit
import Foundation

/// 从 Resources/AppLogo.png 制作 macOS 应用图标（去白边 + 圆角透明蒙版）
/// 用法：swift Scripts/make_icon.swift   （在项目根目录运行）

// 1. 读取 logo 原图
let candidates = ["Resources/AppLogo.png", "AppLogo.png"]
var src: NSImage?
for p in candidates {
    if FileManager.default.fileExists(atPath: p) {
        src = NSImage(contentsOfFile: p)
        if src != nil { break }
    }
}
guard let logo = src,
      let logoCG = logo.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("找不到 Resources/AppLogo.png，无法生成图标\n", stderr)
    exit(1)
}

// 2. 计算「非白底」内容范围，把白边裁掉
let w = logoCG.width, h = logoCG.height
guard let data = logoCG.dataProvider?.data, let ptr = CFDataGetBytePtr(data) else {
    fputs("读取图片数据失败\n", stderr)
    exit(1)
}
let bpr = logoCG.bytesPerRow
let bpp = max(4, logoCG.bitsPerPixel / 8)
func isNearWhite(_ x: Int, _ y: Int) -> Bool {
    let o = y * bpr + x * bpp
    let r = Int(ptr[o]), g = Int(ptr[o+1]), b = Int(ptr[o+2])
    // 真正的内容：任一通道明显深于浅色框/白底（min < 200）
    // 这样能把图片外层那圈浅色「白色框」一起去掉，只留中间的彩色 logo
    return min(r, g, b) >= 200
}
var minX = w, maxX = 0, minY = h, maxY = 0
for y in stride(from: 0, to: h, by: 1) {
    for x in stride(from: 0, to: w, by: 1) {
        if !isNearWhite(x, y) {
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
        }
    }
}
if maxX <= minX || maxY <= minY {
    fputs("图标内容检测失败（整张都是白色？）\n", stderr)
    exit(1)
}
// 留 4% 内边距，避免裁太紧
let pad = max(2, Int(Double(max(w, h)) * 0.02))
minX = max(0, minX - pad)
minY = max(0, minY - pad)
maxX = min(w - 1, maxX + pad)
maxY = min(h - 1, maxY + pad)
let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
guard let cropped = logoCG.cropping(to: cropRect) else {
    fputs("裁剪图片失败\n", stderr)
    exit(1)
}
print("已裁剪内容区域: \(Int(cropRect.width))x\(Int(cropRect.height))")

// 3. 生成各尺寸圆角图标（用位图显式控制像素尺寸，避免 Retina 双倍）
func makeIconBitmap(px: Int) -> NSBitmapImageRep? {
    let size = CGFloat(px)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                     pixelsWide: px, pixelsHigh: px,
                                     bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }
    NSGraphicsContext.current = ctx
    ctx.cgContext.setShouldAntialias(true)
    ctx.cgContext.setAllowsAntialiasing(true)

    // 圆角（连续圆角近似）：约 22.5% 圆角半径
    let radius = size * 0.225
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    path.addClip()

    // 图片按内容比例适配（保持宽高比，居中）
    let imgW = CGFloat(cropped.width), imgH = CGFloat(cropped.height)
    let scale = min(size / imgW, size / imgH) * 0.94
    let drawW = imgW * scale
    let drawH = imgH * scale
    let drawRect = NSRect(x: (size - drawW) / 2, y: (size - drawH) / 2, width: drawW, height: drawH)
    NSImage(cgImage: cropped, size: NSSize(width: imgW, height: imgH))
        .draw(in: drawRect)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let iconset = CommandLine.arguments.dropFirst().first ?? "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)

let entries: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

for (px, name) in entries {
    guard let rep = makeIconBitmap(px: px),
          let png = rep.representation(using: .png, properties: [:]) else {
        fputs("生成图标失败: \(name)\n", stderr)
        exit(1)
    }
    try? png.write(to: URL(fileURLWithPath: "\(iconset)/\(name)"))
}
print("图标已生成: \(iconset)")
