import CryptoKit
import Foundation
import Security

/// The code-signing requirement a client must meet to talk to the helper:
/// the app's bundle identifier AND the certificate the helper itself was
/// signed with. The helper reads its own signature at launch, so nothing
/// is baked in at build time and a re-signed build pins to its own
/// certificate.
///
/// - Developer ID (a team): Apple-anchored, with the leaf's team (OU).
/// - A self-signed identity (no team, NotchTune's local releases): the
///   exact leaf certificate, by SHA-1 hash.
/// - Unsigned or ad-hoc: no requirement can be built; the helper refuses
///   to serve.
public enum FanClientRequirement {
    public static func make(clientIdentifier: String, teamID: String?, leafCertificateSHA1: Data?) -> String? {
        guard FanHelperConstants.isValidIdentifier(clientIdentifier) else { return nil }
        if let teamID, !teamID.isEmpty, FanHelperConstants.isValidIdentifier(teamID) {
            return "anchor apple generic and identifier \"\(clientIdentifier)\" and certificate leaf[subject.OU] = \"\(teamID)\""
        }
        if let hash = leafCertificateSHA1, hash.count == 20 {
            let hex = hash.map { String(format: "%02x", $0) }.joined()
            return "identifier \"\(clientIdentifier)\" and certificate leaf = H\"\(hex)\""
        }
        return nil
    }

    /// The running process's signing identifier, team and leaf certificate
    /// hash, from its own signature. Team and hash are nil when it's
    /// unsigned or ad-hoc signed.
    public static func currentProcessSigning() -> (identifier: String?, teamID: String?, leafCertificateSHA1: Data?) {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return (nil, nil, nil) }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return (nil, nil, nil) }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return (nil, nil, nil) }
        let identifier = dictionary[kSecCodeInfoIdentifier as String] as? String
        let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        var leafHash: Data?
        if let certificates = dictionary[kSecCodeInfoCertificates as String] as? [SecCertificate],
           let leaf = certificates.first {
            let der = SecCertificateCopyData(leaf) as Data
            leafHash = Data(Insecure.SHA1.hash(data: der))
        }
        return (identifier, team, leafHash)
    }

    /// True when `requirement` compiles (a typo would otherwise lock every
    /// client out, or worse, be ignored).
    public static func isWellFormed(_ requirement: String) -> Bool {
        var compiled: SecRequirement?
        return SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess && compiled != nil
    }
}
