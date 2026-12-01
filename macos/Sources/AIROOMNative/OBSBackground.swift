import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// AI Room's own live background, drawn in code at the OBS canvas size (no third-party art):
/// the lamplight palette, a stage glow the hosts stand in, a LIVE tag next to the topic,
/// and the chat panel on the right. Geometry matches OBSProtocol's placements.
enum OBSBackground {
    private static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }

    /// The background at the canvas size: lamplight stage on the left, chat panel on the right.
    static func render(width W: Int, height H: Int) -> CGImage? {
        let w = CGFloat(W), h = CGFloat(H), u = h / 1080
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        // CG origin is bottom-left; work in top-left coordinates.
        ctx.translateBy(x: 0, y: h); ctx.scaleBy(x: 1, y: -1)

        // 1. Base: deep warm brown, a little lighter toward the floor.
        let base = CGGradient(colorsSpace: space, colors: [Self.rgb(0x140F0C), Self.rgb(0x1E1612), Self.rgb(0x2A1D15)] as CFArray,
                              locations: [0, 0.6, 1])!
        ctx.drawLinearGradient(base, start: .zero, end: CGPoint(x: 0, y: h), options: [])

        let stageW = w * 0.655
        // 2. Lamp glow behind the hosts.
        let glow = CGGradient(colorsSpace: space, colors: [Self.rgb(0xF2A65A, 0.30), Self.rgb(0xD9823F, 0.10), Self.rgb(0xD9823F, 0)] as CFArray,
                              locations: [0, 0.45, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: stageW * 0.5, y: h * 0.42), startRadius: 0,
                               endCenter: CGPoint(x: stageW * 0.5, y: h * 0.42), endRadius: stageW * 0.62, options: [])
        // A cooler counter-light high on the right of the stage.
        let cool = CGGradient(colorsSpace: space, colors: [Self.rgb(0x7C8CC4, 0.10), Self.rgb(0x7C8CC4, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(cool, startCenter: CGPoint(x: stageW * 0.92, y: h * 0.12), startRadius: 0,
                               endCenter: CGPoint(x: stageW * 0.92, y: h * 0.12), endRadius: h * 0.55, options: [])

        // 3. Soft out-of-focus lights.
        var seed: UInt64 = 0xA1_2001
        func rand() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 33) / CGFloat(1 << 31) }
        for _ in 0..<26 {
            let x = stageW * 0.08 + rand() * stageW * 0.86, y = h * 0.12 + rand() * h * 0.55, r = (8 + rand() * 38) * u, a = 0.025 + rand() * 0.05
            let warm = rand() > 0.15
            let dot = CGGradient(colorsSpace: space, colors: [Self.rgb(warm ? 0xFFC48A : 0xB9C4F0, a), Self.rgb(warm ? 0xFFC48A : 0xB9C4F0, 0)] as CFArray,
                                 locations: [0, 1])!
            ctx.drawRadialGradient(dot, startCenter: CGPoint(x: x, y: y), startRadius: 0, endCenter: CGPoint(x: x, y: y),
                                   endRadius: r, options: [])
        }

        // 4. Stage floor: an ellipse of light the hosts stand on.
        ctx.saveGState()
        let floorRect = CGRect(x: stageW * 0.04, y: h * 0.80, width: stageW * 0.92, height: h * 0.22)
        ctx.addEllipse(in: floorRect); ctx.clip()
        let floor = CGGradient(colorsSpace: space, colors: [Self.rgb(0xF2B070, 0.22), Self.rgb(0xF2B070, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(floor, startCenter: CGPoint(x: floorRect.midX, y: floorRect.midY), startRadius: 0,
                               endCenter: CGPoint(x: floorRect.midX, y: floorRect.midY), endRadius: floorRect.width / 2, options: [])
        ctx.restoreGState()
        // Floor line.
        ctx.setStrokeColor(Self.rgb(0xF2B070, 0.18)); ctx.setLineWidth(1.5 * u)
        ctx.move(to: CGPoint(x: stageW * 0.06, y: h * 0.905)); ctx.addLine(to: CGPoint(x: stageW * 0.94, y: h * 0.905)); ctx.strokePath()

        // 5. Caption band at the foot of the stage.
        let band = CGGradient(colorsSpace: space, colors: [Self.rgb(0x000000, 0), Self.rgb(0x0B0807, 0.72)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(band, start: CGPoint(x: 0, y: h * 0.80), end: CGPoint(x: 0, y: h), options: [])

        // 6. Chat panel on the right.
        let panel = CGRect(x: w * 0.68, y: h * 0.065, width: w * 0.295, height: h * 0.87)
        let path = CGPath(roundedRect: panel, cornerWidth: 22 * u, cornerHeight: 22 * u, transform: nil)
        ctx.addPath(path); ctx.setFillColor(Self.rgb(0x0E0A08, 0.62)); ctx.fillPath()
        ctx.addPath(path); ctx.setStrokeColor(Self.rgb(0xF2B070, 0.22)); ctx.setLineWidth(1.5 * u); ctx.strokePath()
        // Header divider.
        ctx.setStrokeColor(Self.rgb(0xF2B070, 0.16)); ctx.setLineWidth(1 * u)
        ctx.move(to: CGPoint(x: panel.minX + 28 * u, y: panel.minY + 74 * u))
        ctx.addLine(to: CGPoint(x: panel.maxX - 28 * u, y: panel.minY + 74 * u)); ctx.strokePath()

        // Text helper (top-left coordinates).
        func text(_ s: String, _ size: CGFloat, _ color: CGColor, at p: CGPoint, weight: String = "PingFangTC-Semibold", kern: CGFloat = 0) {
            let font = CTFontCreateWithName(weight as CFString, size * u, nil)
            let attr = NSAttributedString(string: s, attributes: [kCTFontAttributeName as NSAttributedString.Key: font,
                                                                  kCTForegroundColorAttributeName as NSAttributedString.Key: color,
                                                                  kCTKernAttributeName as NSAttributedString.Key: kern * u])
            let line = CTLineCreateWithAttributedString(attr)
            ctx.saveGState()
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            ctx.textPosition = CGPoint(x: p.x, y: p.y + size * u * 0.8)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        // Panel header: a small live dot and the title.
        ctx.setFillColor(Self.rgb(0xE8574A)); ctx.fillEllipse(in: CGRect(x: panel.minX + 30 * u, y: panel.minY + 33 * u, width: 12 * u, height: 12 * u))
        text("聊天室", 26, Self.rgb(0xF5E6D6), at: CGPoint(x: panel.minX + 52 * u, y: panel.minY + 24 * u))
        text("LIVE CHAT", 15, Self.rgb(0xF2B070, 0.7), at: CGPoint(x: panel.maxX - 128 * u, y: panel.minY + 32 * u), weight: "Avenir-Heavy", kern: 2)

        // 7. LIVE tag top-left; the topic text (from OBS) sits right of it.
        let live = CGRect(x: w * 0.03, y: h * 0.058, width: 74 * u, height: 30 * u)
        ctx.addPath(CGPath(roundedRect: live, cornerWidth: 15 * u, cornerHeight: 15 * u, transform: nil))
        ctx.setFillColor(Self.rgb(0xE8574A)); ctx.fillPath()
        ctx.setFillColor(Self.rgb(0xFFFFFF)); ctx.fillEllipse(in: CGRect(x: live.minX + 12 * u, y: live.midY - 4 * u, width: 8 * u, height: 8 * u))
        text("LIVE", 15, Self.rgb(0xFFFFFF), at: CGPoint(x: live.minX + 26 * u, y: live.minY + 6 * u), weight: "Avenir-Heavy", kern: 1.5)

        // 8. Wordmark bottom-left, quiet.
        text("AI ROOM", 18, Self.rgb(0xF5E6D6, 0.35), at: CGPoint(x: w * 0.03, y: h * 0.955), weight: "Avenir-Heavy", kern: 4)
        return ctx.makeImage()
    }

    /// Writes the PNG next to AI Room's data and returns its path for OBS.
    static func write(width: Int, height: Int) throws -> String {
        guard let image = render(width: width, height: height) else { throw CocoaError(.fileWriteUnknown) }
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AIROOMNative/obs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("live-background-\(width)x\(height).png")
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        return url.path
    }
}
