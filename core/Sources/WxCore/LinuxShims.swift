import Foundation

#if !canImport(Darwin)
extension String {
    /// Linux has no String Catalogs: the English text as written.
    init(localized text: String) { self = text }
}
#endif

#if canImport(Glibc)
import Glibc
#endif

/// Standard output a line at a time, even into a pipe or a Monitor. (On Linux, Swift 6
/// refuses glibc's global `stdout`: the same FILE*, looked up by name.)
public func lineBufferStandardOutput() {
    #if canImport(Glibc)
    if let symbol = dlsym(nil, "stdout"), let out = symbol.assumingMemoryBound(to: UnsafeMutablePointer<FILE>?.self).pointee {
        setvbuf(out, nil, _IOLBF, 0)
    }
    #elseif canImport(Darwin)
    setvbuf(stdout, nil, _IOLBF, 0)
    #endif
    // Android: an app's standard output goes nowhere anyone reads.
}

/// Where this system keeps its certificates, for HTTPS: each Linux has its own place, and the
/// downloadable `wx` (bin/linux-release) carries its own curl, built on only one of them.
/// SSL_CERT_FILE, when it's set, stays. Elsewhere the system knows, and this does nothing.
public func useSystemCertificates() {
    #if canImport(Glibc)
    guard let file = ["/etc/ssl/certs/ca-certificates.crt", "/etc/pki/tls/certs/ca-bundle.crt", "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",
                      "/etc/ssl/ca-bundle.pem", "/etc/ssl/cert.pem"].first(where: FileManager.default.isReadableFile) else { return }
    setenv("SSL_CERT_FILE", file, 0)
    #endif
}

/// "a, b and c", as ListFormatter writes it. (Linux's and Android's Foundation have no ListFormatter: English there.)
public func joinedList(_ items: [String]) -> String {
    #if canImport(Darwin)
    return ListFormatter.localizedString(byJoining: items)
    #else
    guard items.count > 1 else { return items.first ?? "" }
    return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    #endif
}
