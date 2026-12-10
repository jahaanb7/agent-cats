import AppKit

/// Opens what a cat points you to: a file in its default app, or a link in your browser.
enum Opener {
    static var autoOpenEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "cats.autoOpen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "cats.autoOpen") }
    }

    static func open(_ target: String) {
        if target.hasPrefix("http://") || target.hasPrefix("https://") {
            if let url = URL(string: target) { NSWorkspace.shared.open(url) }
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: target))
        }
    }
}
