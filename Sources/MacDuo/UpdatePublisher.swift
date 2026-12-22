import Foundation
import Security

/// Integrity checks prove that a download is intact, not who made it. An update
/// must also satisfy the running app's own designated requirement, so only the
/// publisher that signed this copy can replace it (C-16, issue #10).
enum UpdatePublisher {
    /// The requirement a replacement must meet, or nil when the reference has no
    /// certificate identity (an ad-hoc development build), which cannot be pinned.
    static func requirement(of reference: URL) -> SecRequirement? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(reference as CFURL,[],&code) == errSecSuccess, let code else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&information) == errSecSuccess,
              let info = information as? [String:Any],
              let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate], !certificates.isEmpty else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(code,[],&requirement) == errSecSuccess else { return nil }
        return requirement
    }

    /// True when `candidate` is validly signed and meets `reference`'s designated
    /// requirement, or when the reference itself is unsigned by any certificate.
    static func matches(_ candidate: URL, reference: URL) -> Bool {
        guard let requirement = requirement(of:reference) else { return true }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(candidate as CFURL,[],&code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue:kSecCSCheckAllArchitectures|kSecCSStrictValidate|kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code,flags,requirement) == errSecSuccess
    }
}
