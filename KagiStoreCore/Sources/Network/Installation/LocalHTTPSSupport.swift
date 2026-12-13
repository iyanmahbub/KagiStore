// Copyright (c) KagiStore. All rights reserved.

import Foundation
import Network
import Security

/// Shared TLS and address construction for the local HTTPS installer.
enum LocalHTTPSSupport {
    static func tlsParameters(identity: sec_identity_t) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(
            tlsOptions.securityProtocolOptions,
            .TLSv12
        )
        sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, identity)
        return NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
    }

    static func serverURL(host: String, port: UInt16) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.port = Int(port)
        components.path = "/"
        return components.url
    }
}
