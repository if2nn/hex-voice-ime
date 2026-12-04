import Foundation

/// The App Group this build was signed with. Sideloading tools re-sign with a personal team
/// and rename the group (SideStore and AltStore append the team's ID), so the identifier in
/// the source isn't always the one iOS grants: the signed one is read from this bundle's
/// provisioning profile, and the source's is the fallback (simulator, Xcode builds).
nonisolated enum AppGroupID {
    static let base = "group.anomaly.hex.mobile"

    static let resolved: String = {
        let signed = groups(inProfile: Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) })
        return pick(from: signed, base: base) {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        }
    }()

    /// The profile's own group for `base` (the same identifier, or one a tool renamed from it)
    /// that iOS gives a container for, else any it does, else `base`.
    static func pick(from signed: [String], base: String, hasContainer: (String) -> Bool) -> String {
        if signed.contains(base), hasContainer(base) { return base }
        let renamed = signed.filter { $0.hasPrefix(base) || $0.contains(base.dropFirst("group.".count)) }
        return renamed.first(where: hasContainer) ?? signed.first(where: hasContainer) ?? base
    }

    /// The application groups in a provisioning profile: a CMS envelope around an XML plist.
    static func groups(inProfile data: Data?) -> [String] {
        guard let data,
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data[start.lowerBound..<end.upperBound], format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
}
