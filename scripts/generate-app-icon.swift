import AppKit
import Foundation
import ImageIO

guard (2...3).contains(CommandLine.arguments.count) else {
    fputs(
        "usage: swift scripts/generate-app-icon.swift <output.iconset> [output.icns]\n",
        stderr
    )
    exit(64)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fileManager = FileManager.default
try fileManager.createDirectory(
    at: outputURL,
    withIntermediateDirectories: true
)

let iconFiles: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1_024),
]

var generatedPNGData: [String: Data] = [:]

for iconFile in iconFiles {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: iconFile.pixels,
        pixelsHigh: iconFile.pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(
            domain: "FloatReaderIcon",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "无法创建 \(iconFile.name)"]
        )
    }

    bitmap.size = NSSize(width: iconFile.pixels, height: iconFile.pixels)
    guard let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(
            domain: "FloatReaderIcon",
            code: 2,
            userInfo: [NSLocalizedDescriptionKey: "无法绘制 \(iconFile.name)"]
        )
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    graphicsContext.imageInterpolation = .high
    graphicsContext.shouldAntialias = true

    let canvas = NSRect(
        x: 0,
        y: 0,
        width: iconFile.pixels,
        height: iconFile.pixels
    )
    NSColor.clear.setFill()
    canvas.fill()

    let scale = CGFloat(iconFile.pixels) / 512
    let backgroundRect = canvas.insetBy(dx: 34 * scale, dy: 34 * scale)
    let backgroundPath = NSBezierPath(
        roundedRect: backgroundRect,
        xRadius: 104 * scale,
        yRadius: 104 * scale
    )
    NSColor.controlAccentColor.setFill()
    backgroundPath.fill()

    let symbolConfiguration = NSImage.SymbolConfiguration(
        pointSize: 230 * scale,
        weight: .medium
    ).applying(
        NSImage.SymbolConfiguration(paletteColors: [.white])
    )
    guard let symbol = NSImage(
        systemSymbolName: "book.pages.fill",
        accessibilityDescription: "FloatReader"
    )?.withSymbolConfiguration(symbolConfiguration) else {
        throw NSError(
            domain: "FloatReaderIcon",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "无法载入书本图标"]
        )
    }

    let symbolRect = NSRect(
        x: canvas.midX - symbol.size.width / 2,
        y: canvas.midY - symbol.size.height / 2,
        width: symbol.size.width,
        height: symbol.size.height
    )
    symbol.draw(
        in: symbolRect,
        from: .zero,
        operation: .sourceOver,
        fraction: 1,
        respectFlipped: true,
        hints: nil
    )

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(
            domain: "FloatReaderIcon",
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "无法编码 \(iconFile.name)"]
        )
    }
    try pngData.write(to: outputURL.appendingPathComponent(iconFile.name))
    generatedPNGData[iconFile.name] = pngData
}

if CommandLine.arguments.count == 3 {
    let icnsOutputURL = URL(fileURLWithPath: CommandLine.arguments[2])
    let icnsData = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
        icnsData,
        "com.apple.icns" as CFString,
        iconFiles.count,
        nil
    ) else {
        throw NSError(
            domain: "FloatReaderIcon",
            code: 5,
            userInfo: [NSLocalizedDescriptionKey: "无法创建 ICNS 输出"]
        )
    }

    for iconFile in iconFiles {
        guard let pngData = generatedPNGData[iconFile.name],
              let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw NSError(
                domain: "FloatReaderIcon",
                code: 6,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "无法读取 ICNS 资源 \(iconFile.name)"
                ]
            )
        }

        let dpi = iconFile.name.contains("@2x") ? 144 : 72
        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        CGImageDestinationAddImage(
            destination,
            image,
            properties as CFDictionary
        )
    }

    guard CGImageDestinationFinalize(destination) else {
        throw NSError(
            domain: "FloatReaderIcon",
            code: 7,
            userInfo: [NSLocalizedDescriptionKey: "无法完成 ICNS 写入"]
        )
    }
    try (icnsData as Data).write(to: icnsOutputURL, options: .atomic)
}

print(outputURL.path)
