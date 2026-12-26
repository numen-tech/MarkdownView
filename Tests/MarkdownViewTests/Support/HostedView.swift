import SwiftUI
import Testing

#if os(macOS)
import AppKit
private typealias PlatformWindow = NSWindow
#else
import UIKit
private typealias PlatformWindow = UIWindow
#endif

/// A SwiftUI view in a window of its own, laid out and drawn as an app draws it.
@MainActor
final class HostedView {
    private let window: PlatformWindow
    #if os(macOS)
    private let host: NSView
    #else
    private let host: UIView
    private let controller: UIViewController
    #endif
    private static let size = CGSize(width: 600, height: 400)

    init(_ view: some View) async {
        let root = view.frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        #if os(macOS)
        host = NSHostingView(rootView: root)
        window = NSWindow(
            contentRect: NSRect(origin: CGPoint(x: -20000, y: -20000), size: Self.size), styleMask: [.borderless],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        #else
        let hosting = UIHostingController(rootView: root)
        hosting.safeAreaRegions = []
        controller = hosting
        host = controller.view
        window = UIWindow(frame: CGRect(origin: .zero, size: Self.size))
        window.rootViewController = controller
        window.isHidden = false
        #endif
        await settle()
    }

    /// Lets pending updates land. The main actor is free meanwhile: the other suites wait for it.
    func settle() async {
        for _ in 0..<3 {
            #if os(macOS)
            host.layoutSubtreeIfNeeded()
            #else
            host.setNeedsLayout()
            host.layoutIfNeeded()
            #endif
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func close() {
        #if os(macOS)
        window.orderOut(nil)
        window.close()
        #else
        window.isHidden = true
        #endif
    }

    /// The bounds of the pixels that hold much more blue than red and green: a blue mark under a
    /// translucent yellow. Points from the top left; nil when there are none.
    func markedPixels(name: String) -> CGRect? {
        guard let image = picture() else {
            Issue.record("no picture of \(name)")
            return nil
        }
        keep(image, name: name)
        let (width, height) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var bounds = CGRect.null
        for y in 0..<height {
            for x in 0..<width {
                let at = (y * width + x) * 4
                let (red, green, blue) = (Int(pixels[at]), Int(pixels[at + 1]), Int(pixels[at + 2]))
                if blue > red + 30, blue > green + 30 { bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1)) }
            }
        }
        guard !bounds.isNull else { return nil }
        let scale = CGFloat(width) / Self.size.width
        return bounds.applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
    }

    private func picture() -> CGImage? {
        #if os(macOS)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.cgImage
        #else
        let renderer = UIGraphicsImageRenderer(size: Self.size)
        return renderer.image { context in
            if !host.drawHierarchy(in: host.bounds, afterScreenUpdates: true) { host.layer.render(in: context.cgContext) }
        }.cgImage
        #endif
    }

    private func keep(_ image: CGImage, name: String) {
        guard let directory = ProcessInfo.processInfo.environment["MARKDOWN_FOCUS_PNG_DIR"] else { return }
        #if os(macOS)
        let platform = "mac"
        let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        #else
        let platform = "ios"
        let data = UIImage(cgImage: image).pngData()
        #endif
        try? data?.write(to: URL(filePath: directory).appending(path: "\(platform)-\(name).png"))
    }
}
