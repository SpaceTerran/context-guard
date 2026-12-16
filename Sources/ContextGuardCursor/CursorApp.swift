import AppKit

/// The Cursor app as this Mac has it. From 3.35 it ships as Grok Build: the same app (bundle id,
/// executable `Cursor`, hooks, store), a new name on its bundle.
public enum CursorApp {
    public static let bundleID = "com.todesktop.230313mzl4w4u92"

    /// Its name as Finder and System Settings show it: "Grok Build", or "Cursor" before the rename
    /// and when it isn't installed.
    public static func name(at url: URL? = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)) -> String {
        guard let url, url.pathExtension == "app" else { return "Cursor" }
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? "Cursor" : name
    }
}
