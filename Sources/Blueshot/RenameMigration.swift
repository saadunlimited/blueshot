import Foundation

/// Blueshot used to be called Snapmark (bundle ID local.snapmark.app). On the first launch of the installed app,
/// carry over the old settings (tool styles, shortcuts, pointer speed, history on/off) and the clipboard history.
enum RenameMigration {
    static let oldDomain = "local.snapmark.app"
    static let doneKey = "migratedFromSnapmark"
    /// One-time prompts and the login item belong to the old app's identity; Blueshot sets these up itself.
    static let skippedKeys: Set<String> = ["didConfigureLaunchAtLogin", "requestedScreenCapture", "askedAccessibilityForPaste"]

    static func run(defaults: UserDefaults = .standard, oldDomain: String = oldDomain, appSupport: URL? = nil) {
        guard Bundle.main.bundleIdentifier == "io.github.saadunlimited.blueshot" || appSupport != nil else { return }
        if !defaults.bool(forKey: doneKey) {
            for (key, value) in defaults.persistentDomain(forName: oldDomain) ?? [:]
            where !key.hasPrefix("NS") && !skippedKeys.contains(key) && defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            defaults.set(true, forKey: doneKey)
        }
        let fm = FileManager.default
        let support = appSupport ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let old = support.appendingPathComponent("Snapmark", isDirectory: true)
        let new = support.appendingPathComponent("Blueshot", isDirectory: true)
        if fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) {
            try? fm.moveItem(at: old, to: new)
        }
    }
}
