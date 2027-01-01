import Foundation
import Security

enum UpdateVerificationError: LocalizedError, Equatable, Sendable {
    case unsigned
    case damaged(OSStatus)
    case otherSigner
    case otherApp(String)
    case notNewer(String)
    case unreadable
    case selfUnsigned

    var errorDescription: String? {
        switch self {
        case .unsigned:
            "The update is not signed, so it was not installed."
        case .damaged:
            "The update does not match its signature, so it was not installed."
        case .otherSigner:
            "The update is not signed by the maker of this copy, so it was not installed."
        case .otherApp(let identifier):
            "The update is a different app (\(identifier)), so it was not installed."
        case .notNewer(let version):
            "The update is version \(version), not newer than this one, so it was not installed."
        case .unreadable:
            "The update's version could not be read, so it was not installed."
        case .selfUnsigned:
            "This copy of Shrinkage is not signed, so it cannot check an update. Download it from the release page instead."
        }
    }
}

/// Decides whether a downloaded Shrinkage.app may replace the running one.
///
/// The bundle must be validly signed, satisfy the running app's designated
/// requirement (so it was signed with the same identity), carry the same
/// bundle identifier and be a newer version. Anything else is refused before
/// the running app is touched.
struct UpdateVerifier: Sendable {
    let bundleIdentifier: String
    let currentVersion: AppVersion
    /// A code requirement in text form, normally the running app's own.
    let requirement: String

    /// Every architecture, nested code and strict resource rules.
    private static let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)

    /// The rules for the app that is running now.
    static func forRunningApp() throws -> UpdateVerifier {
        guard let identifier = Bundle.main.bundleIdentifier,
              let version = AppVersion.current,
              let requirement = runningRequirement() else {
            throw UpdateVerificationError.selfUnsigned
        }
        return UpdateVerifier(bundleIdentifier: identifier, currentVersion: version, requirement: requirement)
    }

    /// The designated requirement of the running code, read from memory
    /// rather than from the bundle on disk.
    private static func runningRequirement() -> String? {
        var running: SecCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running else { return nil }
        var onDisk: SecStaticCode?
        guard SecCodeCopyStaticCode(running, [], &onDisk) == errSecSuccess, let onDisk else { return nil }
        var designated: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(onDisk, [], &designated) == errSecSuccess, let designated else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(designated, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }

    func verify(_ app: URL) throws {
        var created: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &created) == errSecSuccess, let code = created else {
            throw UpdateVerificationError.unsigned
        }

        switch SecStaticCodeCheckValidityWithErrors(code, Self.flags, nil, nil) {
        case errSecSuccess: break
        case errSecCSUnsigned: throw UpdateVerificationError.unsigned
        case let status: throw UpdateVerificationError.damaged(status)
        }

        var compiled: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess,
              let compiled,
              SecStaticCodeCheckValidityWithErrors(code, Self.flags, compiled, nil) == errSecSuccess else {
            throw UpdateVerificationError.otherSigner
        }

        // The identifier in the signature and the one Launch Services reads
        // must both be this app's.
        let info = try Self.infoDictionary(of: app)
        let signed = Self.signingIdentifier(of: code)
        let declared = info["CFBundleIdentifier"] as? String
        guard signed == bundleIdentifier, declared == bundleIdentifier else {
            throw UpdateVerificationError.otherApp(declared ?? signed ?? "unknown")
        }

        guard let text = info["CFBundleShortVersionString"] as? String, let version = AppVersion(text) else {
            throw UpdateVerificationError.unreadable
        }
        guard version > currentVersion else {
            throw UpdateVerificationError.notNewer(text)
        }
    }

    private static func infoDictionary(of app: URL) throws -> [String: Any] {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw UpdateVerificationError.unreadable
        }
        return plist
    }

    private static func signingIdentifier(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let info = info as? [String: Any] else { return nil }
        return info[kSecCodeInfoIdentifier as String] as? String
    }
}
