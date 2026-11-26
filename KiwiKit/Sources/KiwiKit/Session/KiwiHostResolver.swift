import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Finds a numeric IP address for a host, for the local-receiver exemption
/// (spec §10.2: decide from the address actually connected to).
///
/// `URLSessionWebSocketTask` does not expose its peer address while the
/// connection is open (task metrics, which hold it, arrive only when the task
/// ends). So `URLSessionKiwiTransport` resolves the host again with
/// `getaddrinfo` right after the upgrade succeeds. The system DNS cache
/// normally answers instantly with the same records URLSession used. For a
/// host with several addresses the first one is reported; in practice they
/// share the same locality (all public, or all on the LAN). IP literals are
/// returned unchanged.
enum KiwiHostResolver {

    /// A numeric address for `host`, or nil if it cannot be resolved.
    /// Blocking: call it off the main thread.
    static func firstNumericAddress(for host: String) -> String? {
        let bare = KiwiServer.stripBrackets(host)
        if SessionLimitPolicy.parseIPv4(bare) != nil || SessionLimitPolicy.parseIPv6(bare) != nil {
            return bare
        }
        #if canImport(Darwin)
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(bare, nil, &hints, &list) == 0, let first = list else {
            return nil
        }
        defer { freeaddrinfo(first) }
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let address = info.pointee.ai_addr {
                let capacity = Int(NI_MAXHOST)
                var buffer = [CChar](repeating: 0, count: capacity)
                let status = getnameinfo(
                    address,
                    info.pointee.ai_addrlen,
                    &buffer,
                    socklen_t(capacity),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if status == 0 {
                    let text: String = buffer.withUnsafeBufferPointer { pointer in
                        guard let base = pointer.baseAddress else { return "" }
                        return String(cString: base)
                    }
                    if !text.isEmpty {
                        return text
                    }
                }
            }
            cursor = info.pointee.ai_next
        }
        return nil
        #else
        return nil
        #endif
    }
}
