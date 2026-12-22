#!/usr/bin/env swift
// Renders the Takt app icon into Resources/App/Assets.xcassets/AppIcon.appiconset.
// Dependency-free: draws the same geometry as docs/brand/takt-icon.svg with
// CoreGraphics. Sizes of 64 px and below drop the dashed ghost tick, which turns
// to mud at that size (same as docs/brand/takt-icon-small.svg).
//
// Usage: swift scripts/render-icons.swift   (from the repository root)

import AppKit
import CoreGraphics

let outDir = URL(fileURLWithPath: "Resources/App/Assets.xcassets/AppIcon.appiconset", isDirectory: true)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

/// Draws in the SVG's 1024 coordinate space (y down), scaled to `pixels`.
func render(pixels: Int) -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: s, y: -s)

    // Rounded-square ground with a vertical ink gradient.
    let ground = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                        cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.addPath(ground)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [rgb(0x1C2430), rgb(0x10141A)] as CFArray,
                              locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    ctx.restoreGState()

    func tick(_ x: CGFloat) -> CGPath {
        CGPath(roundedRect: CGRect(x: x, y: 342, width: 44, height: 340), cornerWidth: 22, cornerHeight: 22,
               transform: nil)
    }

    ctx.setFillColor(rgb(0xF5F1E8))
    for x in [207, 327, 447, 567] as [CGFloat] {
        ctx.addPath(tick(x))
        ctx.fillPath()
    }

    if pixels > 64 {
        ctx.addPath(tick(687))
        ctx.setStrokeColor(rgb(0xF5F1E8, 0.30))
        ctx.setLineWidth(6)
        ctx.setLineDash(phase: 0, lengths: [14, 12])
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    ctx.setFillColor(rgb(0xE9A23B))
    ctx.addPath(tick(773))
    ctx.fillPath()

    let image = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: image)
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(pixels: points * scale).write(to: outDir.appendingPathComponent(name))
        print("wrote \(name)")
    }
}
