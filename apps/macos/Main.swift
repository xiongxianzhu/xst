import AppKit

@main
@MainActor
enum Main {
    static func main() {
        autoreleasepool {
            let delegate = autoreleasepool {
                let application = NSApplication.shared
                application.setActivationPolicy(.regular)
                let helper = Bundle.main.bundleURL.appendingPathComponent(
                    "Contents/Helpers/xst-settings.app/Contents/MacOS/xst-settings")
                let delegate = App(config: Config(), helper: helper)
                application.delegate = delegate
                return delegate
            }
            withExtendedLifetime(delegate) { NSApp.run() }
        }
    }
}
