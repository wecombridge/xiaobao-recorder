import Foundation

/// The signed bundle is the single identity source for credentials and diagnostics.
/// A private local build injects its bundle identifier without changing source.
enum ApplicationIdentity {
    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "org.xiaobao.recorder"
    }

    static var credentialService: String { bundleIdentifier + ".cloud" }
}
