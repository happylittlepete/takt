import Foundation
import Security

/// Reads the real entitlements of all three Takt binaries from their code
/// signatures, so the app can show what each part is allowed to do.
enum EntitlementInspector {
    struct Report: Identifiable, Sendable {
        var name: String
        var path: String
        var entitlements: [String: String]
        var signed: Bool
        var id: String { name }

        var hasNetwork: Bool { entitlements.keys.contains { $0.hasPrefix("com.apple.security.network") } }
        var sandboxed: Bool { entitlements["com.apple.security.app-sandbox"] == "true" }
        var camera: Bool { entitlements["com.apple.security.device.camera"] == "true" }
    }

    static func inspectAll() -> [Report] {
        let app = Bundle.main.bundleURL
        let agent = app.appending(path: "Contents/Library/LoginItems/TaktAgent.app")
        let vision = agent.appending(path: "Contents/XPCServices/TaktVision.xpc")
        return [
            inspect(name: "Takt (app)", url: app),
            inspect(name: "TaktAgent (sensors)", url: agent),
            inspect(name: "TaktVision (camera analysis)", url: vision),
        ]
    }

    static func inspect(name: String, url: URL) -> Report {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return Report(name: name, path: url.path, entitlements: [:], signed: false)
        }
        var info: CFDictionary?
        let status = SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        guard status == errSecSuccess, let dict = info as? [String: Any] else {
            return Report(name: name, path: url.path, entitlements: [:], signed: false)
        }
        let raw = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        var flat: [String: String] = [:]
        for (key, value) in raw {
            switch value {
            case let b as Bool: flat[key] = b ? "true" : "false"
            case let a as [Any]: flat[key] = a.map { "\($0)" }.joined(separator: ", ")
            default: flat[key] = "\(value)"
            }
        }
        return Report(name: name, path: url.path, entitlements: flat, signed: true)
    }
}
