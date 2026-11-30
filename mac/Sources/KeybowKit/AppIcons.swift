import AppKit

/// A key that opens an app shows the app's own icon: drawn square as PNG, so
/// the tree can keep it as an ordinary `icon:` image file.
public enum AppIcon {
    public enum Failure: Error, CustomStringConvertible {
        case noImage(String)
        case cannotRender(String)

        public var description: String {
            switch self {
            case .noImage(let name): return "\(name) has no icon to read."
            case .cannotRender(let name): return "Couldn't draw \(name)'s icon."
            }
        }
    }

    /// Large enough for the editor's preview and for a deck's key, and for a
    /// hand-added image to sit beside.
    public static let size = 512

    /// The app's icon, as PNG data. `NSWorkspace` knows the app's icon however
    /// it's kept — an `.icns` file, an asset catalogue, or a newer style.
    /// Where the icon service answers with an empty picture — in a sandboxed
    /// process, say — the app's own icon file is used instead.
    public static func png(forAppAt url: URL, size: Int = AppIcon.size) throws -> Data {
        let name = url.deletingPathExtension().lastPathComponent
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.noImage(name) }
        let workspace = NSWorkspace.shared.icon(forFile: url.path)
        if !isBlank(workspace) { return try png(for: workspace, size: size, name: name) }
        if let bundled = bundledIcon(forAppAt: url) { return try png(for: bundled, size: size, name: name) }
        throw Failure.noImage(name)
    }

    /// The icon file in the app's own bundle: `CFBundleIconFile`, then
    /// `CFBundleIconName`, then `AppIcon.icns`.
    static func bundledIcon(forAppAt url: URL) -> NSImage? {
        var names: [String] = []
        if let info = Bundle(url: url)?.infoDictionary {
            for key in ["CFBundleIconFile", "CFBundleIconName"] {
                if let value = info[key] as? String, !value.isEmpty { names.append(value) }
            }
        }
        names.append("AppIcon")
        let resources = url.appendingPathComponent("Contents/Resources")
        for name in names {
            let file = name.contains(".") ? name : name + ".icns"
            if let image = NSImage(contentsOf: resources.appendingPathComponent(file)) { return image }
        }
        return nil
    }

    /// Whether an image draws nothing: an icon service without the icon
    /// answers with an almost fully transparent placeholder.
    static func isBlank(_ image: NSImage) -> Bool {
        let side = 16
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return true }
        bitmap.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        // A real icon is a solid shape; a placeholder is a faint wash.
        var solid = 0
        for y in 0..<side {
            for x in 0..<side where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { solid += 1 }
        }
        return solid < 4
    }

    /// Any image, drawn square at `size`, transparent where the picture
    /// doesn't reach — as an app's icon is.
    static func png(for image: NSImage, size: Int = AppIcon.size, name: String = "the image") throws -> Data {
        guard size > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw Failure.cannotRender(name)
        }
        bitmap.size = NSSize(width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .sourceOver,
                   fraction: 1)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure.cannotRender(name)
        }
        return data
    }
}
