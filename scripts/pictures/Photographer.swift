import AppKit
import SwiftUI
import AppCore

// Photographs the panel with made-up data, in windows beside the visible screen: pictures <folder for them> <project> <website|all>
// Nothing here reads, deletes or stops anything real. scripts/pictures.sh builds and starts it.

/// The way macOS offers since then asks for permission to record the screen, even for a program's own windows.
private typealias TakePicture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
private let takePicture = dlsym(dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW), "CGWindowListCreateImageFromArray").map { unsafeBitCast($0, to: TakePicture.self) }

private let output = URL(fileURLWithPath: CommandLine.arguments[1]), project = URL(fileURLWithPath: CommandLine.arguments[2])
/// The settings of the sample models go here, not into the Preferences folder.
private let scratch = FileManager.default.temporaryDirectory.appending(path: "panel-pictures-\(getpid())")

@MainActor private struct Studio {
    /// The website shows the panel on its own background picture. Glass takes on its colours.
    let walls = ["art", "art-dark"].map { NSImage(contentsOf: project.appending(path: "website/public/img/\($0).svg"))! }

    /// Only the panel, with nothing around its corners.
    func take(_ name: String, of model: AppModel, wait: Double = 0.75) async {
        for isDark in [false, true] {
            let size = NSSize(width: Theme.width + 2 * Theme.shadowRoom, height: Theme.height + Theme.shadowRoom + 16), place = NSRect(origin: NSPoint(x: -6000, y: 100), size: size)
            let back = NSWindow(contentRect: place, styleMask: .borderless, backing: .buffered, defer: false)
            let wall = NSImageView(frame: NSRect(origin: .zero, size: size))
            wall.image = walls[isDark ? 1 : 0]
            wall.imageScaling = .scaleAxesIndependently
            back.contentView = wall
            let front = NSPanel(contentRect: place, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            front.isOpaque = false
            front.backgroundColor = .clear
            front.hasShadow = false
            front.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            front.contentView = NSHostingView(rootView: PanelView(model: model).padding(.top, 16).environment(\.controlActiveState, .key))
            back.orderFrontRegardless()
            front.orderFrontRegardless()
            try? await Task.sleep(for: .seconds(wait))
            var windows = [front, back].map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
            if let picture = takePicture?(.null, CFArrayCreate(nil, &windows, windows.count, nil)!, 1)?.takeRetainedValue(), let panel = cutOut(picture) {
                try? NSBitmapImageRep(cgImage: panel).representation(using: .png, properties: [:])?.write(to: output.appending(path: name + (isDark ? "-dark" : "") + ".png"))
            }
            front.orderOut(nil)
            back.orderOut(nil)
        }
    }

    private func cutOut(_ picture: CGImage) -> CGImage? {
        let k = 2.0, box = CGRect(x: Theme.shadowRoom * k, y: 16 * k, width: Theme.width * k, height: Theme.height * k), all = CGRect(origin: .zero, size: box.size)
        guard let panel = picture.cropping(to: box), let context = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.addPath(Path(roundedRect: all.insetBy(dx: 1, dy: 1), cornerRadius: Theme.corner * k - 1, style: .continuous).cgPath)
        context.clip()
        context.draw(panel, in: all)
        return context.makeImage()
    }
}

@main struct Photographer {
    @MainActor static func main() {
        sampleNames = (try? JSONDecoder().decode([String: [String: String]].self, from: Data(contentsOf: project.appending(path: "scripts/pictures/names.json"))))?[Bundle.main.preferredLocalizations.first ?? "en"] ?? [:]
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let studio = Studio()
            await tour(settings: scratch, everything: CommandLine.arguments[3] == "all") { name, panel in
                // The first page builds up slowly.
                await studio.take(name, of: panel, wait: name == "welcome" ? 1.8 : 0.75)
            }
            try? FileManager.default.removeItem(at: scratch)
            exit(0)
        }
        app.run()
    }
}
