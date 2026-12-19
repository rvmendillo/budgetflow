import Foundation

/// Seller configuration for paid builds. Empty in the public repository: with no public key the app runs as the
/// owner's personal build and every feature is unlocked. To sell, generate a key with `npm run license:keygen`
/// in server/, keep LICENSE_SIGNING_KEY on the server only, and paste the public key and the store URL here
/// (or set them in Info.plist as BFLicensePublicKey / BFStoreURL).
enum LicenseKeys {
    /// kid → raw Ed25519 public key (base64, 32 bytes).
    static var publicKeys: [String: String] {
        if let k = Bundle.main.object(forInfoDictionaryKey: "BFLicensePublicKey") as? String, !k.isEmpty {
            return [(Bundle.main.object(forInfoDictionaryKey: "BFLicenseKeyID") as? String) ?? "k1": k]
        }
        return [:]
    }

    /// The seller's hosted BudgetFlow server (checkout, licenses, developer API).
    static var storeURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "BFStoreURL") as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    static var sellingEnabled: Bool { !publicKeys.isEmpty }
}
