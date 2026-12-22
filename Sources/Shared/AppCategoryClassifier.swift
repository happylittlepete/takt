import Foundation

/// Coarse program class from the bundle ID only. Window titles and URLs are never read.
enum AppCategoryClassifier {
    private static let exact: [String: AppCategory] = [
        // Writing
        "com.apple.iWork.Pages": .writing,
        "com.microsoft.Word": .writing,
        "com.ulyssesapp.mac": .writing,
        "pro.writer.mac": .writing,
        "com.apple.Notes": .writing,
        "md.obsidian": .writing,
        "net.shinyfrog.bear": .writing,
        "com.apple.TextEdit": .writing,
        "com.literatureandlatte.scrivener3": .writing,
        "com.lukilabs.lukiapp": .writing,
        "notion.id": .writing,
        // Coding
        "com.apple.dt.Xcode": .coding,
        "com.microsoft.VSCode": .coding,
        "com.apple.Terminal": .coding,
        "com.googlecode.iterm2": .coding,
        "com.sublimetext.4": .coding,
        "com.panic.Nova": .coding,
        "dev.zed.Zed": .coding,
        "com.todesktop.230313mzl4w4u92": .coding,
        "dev.warp.Warp-Stable": .coding,
        "com.mitchellh.ghostty": .coding,
        // Communication
        "com.apple.mail": .communication,
        "com.apple.MobileSMS": .communication,
        "com.tinyspeck.slackmacgap": .communication,
        "com.microsoft.teams2": .communication,
        "us.zoom.xos": .communication,
        "com.hnc.Discord": .communication,
        "ru.keepcoder.Telegram": .communication,
        "net.whatsapp.WhatsApp": .communication,
        "org.whispersystems.signal-desktop": .communication,
        "com.apple.FaceTime": .communication,
        "com.microsoft.Outlook": .communication,
        "com.readdle.SparkDesktop": .communication,
        // Browser
        "com.apple.Safari": .browser,
        "com.google.Chrome": .browser,
        "org.mozilla.firefox": .browser,
        "company.thebrowser.Browser": .browser,
        "com.microsoft.edgemac": .browser,
        "com.brave.Browser": .browser,
        "com.operasoftware.Opera": .browser,
        "com.vivaldi.Vivaldi": .browser,
        "com.kagi.kagimacOS": .browser,
    ]

    private static let prefixes: [(String, AppCategory)] = [
        ("com.jetbrains.", .coding),
        ("com.microsoft.VSCode", .coding),
        ("com.google.Chrome", .browser),
    ]

    static func category(for bundleID: String?) -> AppCategory {
        guard let bundleID else { return .other }
        if let hit = exact[bundleID] { return hit }
        for (prefix, category) in prefixes where bundleID.hasPrefix(prefix) {
            return category
        }
        return .other
    }
}
