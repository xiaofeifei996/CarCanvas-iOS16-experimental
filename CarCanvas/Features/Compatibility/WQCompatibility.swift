import Foundation

/// Compatibility policy for the worse_query backend.
///
/// The upstream PoC (forcequitOS/worse_query) states support for
/// "iOS 26.0 - 26.7.2 / 27.2". Downstream projects report a slightly wider
/// iOS 27 range in practice (WQFiles: tested on 27.0.1, 27.2.1 and a 27.3
/// beta; Regitela: 27.0 - 27.2). Formal support, used by the status banner,
/// remains limited to:
///
///   * 26.0  – 26.7.2   (contiguous)
///   * 27.0  – 27.2.1   (contiguous)
///
/// Container operations also allow the rest of 27.2.x and all of 27.3.x,
/// including betas. These are author/downstream claims, not an Apple advisory,
/// and no CVE is assigned. Anything outside those ranges fails closed.
enum WQCompatibility {
    private struct Range {
        let lower: OperatingSystemVersion
        let upper: OperatingSystemVersion
    }

    private static let supported: [Range] = [
        Range(lower: OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0),
              upper: OperatingSystemVersion(majorVersion: 26, minorVersion: 7, patchVersion: 2)),
        Range(lower: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 0),
              upper: OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1))
    ]

    static var current: OperatingSystemVersion { ProcessInfo.processInfo.operatingSystemVersion }

    static var versionString: String {
        let v = current
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    private static func isAtLeast(_ a: OperatingSystemVersion, _ b: OperatingSystemVersion) -> Bool {
        if a.majorVersion != b.majorVersion { return a.majorVersion > b.majorVersion }
        if a.minorVersion != b.minorVersion { return a.minorVersion > b.minorVersion }
        return a.patchVersion >= b.patchVersion
    }

    /// Kept opt-in: the normal release never enables an iOS 16 backend.
    static var isIOS16Build: Bool {
#if CARCANVAS_IOS16_TROLLSTORE
        return true
#else
        return false
#endif
    }

    /// This is a route selection, not proof of access or compatibility.
    static var usesIOS16DirectAccess: Bool {
        isIOS16Build && current.majorVersion == 16
    }

    static var backendTitle: String {
        if isIOS16Build { return "TrollStore direct access · experimental" }
        return isSupported ? "worse_query backend ready" : "Backend disabled"
    }

    static var isSupported: Bool {
        guard !isIOS16Build else { return false }
        let v = current
        return supported.contains { isAtLeast(v, $0.lower) && isAtLeast($0.upper, v) }
    }

    static var isOperationAllowed: Bool {
        if isIOS16Build { return usesIOS16DirectAccess }
        let v = current
        return isSupported || (v.majorVersion == 27 && (v.minorVersion == 2 || v.minorVersion == 3))
    }

    static var supportSummary: String {
        if isIOS16Build {
            return "iOS 16 TrollStore experimental; signature and file access must be verified (current: \(versionString))"
        }
        return "iOS 26.0-26.7.2, 27.0-27.2.1 (upstream claim; current: \(versionString))"
    }

    /// Stage one must establish launch and read access before enabling writes.
    static func requireCacheMutationAllowed() throws {
        guard !isIOS16Build else {
            throw NSError(domain: "CarCanvas.IOS16", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "iOS 16 diagnostic build is read-only. Apply, restore, clear and interface reload are disabled pending device validation."])
        }
    }

    /// Called before any container access. The operation gate is independent
    /// of the formal support shown in the banner; other versions fail closed.
    static func requireSupported() throws {
        guard isOperationAllowed else { throw CCError.unsupportedOS(versionString) }
    }
}
