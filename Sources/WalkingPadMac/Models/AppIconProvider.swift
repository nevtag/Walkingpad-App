import AppKit

enum AppIconProvider {
    static let bundledImage: NSImage? = {
        let candidates = [
            Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
            Bundle.main.url(forResource: "AppIcon", withExtension: "png")
        ]

        for case let url? in candidates {
            if let image = NSImage(contentsOf: url), image.isValid {
                return image
            }
        }
        return nil
    }()

    static var image: NSImage {
        bundledImage ?? NSApplication.shared.applicationIconImage
    }

    static func installAsApplicationIcon() {
        guard let bundledImage else { return }
        NSApplication.shared.applicationIconImage = bundledImage
    }
}

final class WalkingPadApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        AppIconProvider.installAsApplicationIcon()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
