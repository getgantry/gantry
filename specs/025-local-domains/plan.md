<!-- STE deviation: spec-kit template headings, product names, Swift names, API names, label keys and paths stay verbatim. -->
# Implementation Plan: Local Domains for Containers

**Branch**: `feat/local-domains` | **Date**: 2026-12-02 | **Spec**: [spec.md](spec.md)

## Summary

AppCore gets a folder `LocalDomains/` with these parts:

- `LocalDomainName`: makes DNS labels and the names `<container>.gantry.localhost` and `<service>-<project>.gantry.localhost`. Each name has one label below the zone. It also normalizes a `Host` header.
- `LocalDomainRouting`: a pure function from a list of `LocalDomainCandidate` values (one for each running container of each host) to a `LocalDomainRoutingTable`. It selects the HTTP port, the upstream address and the names, and it records the conflicts.
- `LocalDomainRequestHead`: finds the end of the request head in the first bytes of a connection and reads the `Host` header.
- `LocalDomainProxy`: a SwiftNIO server (`NIOPosix`, `NIOSSL`, both already AppCore dependencies). For each connection it reads the request head, finds the route, connects to the upstream and relays the bytes in both directions. The relay does not parse HTTP after the first head. Thus keep-alive and WebSocket upgrades pass through.
- `LocalCertificateAuthority`: makes a CA key in memory (CryptoKit P-256), the CA certificate and one server certificate for `*.gantry.localhost` and `gantry.localhost` with `swift-certificates` (`X509`). Then the CA key goes out of scope, and CryptoKit clears its memory. The CA has a critical name constraint that permits only `gantry.localhost` and its subdomains. The Keychain keeps the CA certificate (certificate item) and the server certificate with its key (one password item, `kSecAttrAccessibleWhenUnlocked`). Trust uses `SecTrustSettingsSetTrustSettings` in the user domain. macOS shows its authorization dialog for this call. The server certificate is valid for 824 days. When it has expired, "Trust Certificate…" makes a new CA, and macOS asks for trust again.
- `LocalDomainsController` (`@MainActor`, `@Observable`): keeps the settings in UserDefaults and starts and stops the listeners. While the feature is on, it rebuilds the table from the host sessions every 2 seconds. It gives the URL of a container to the views. `AppModel` owns one controller.

The app gets a Settings tab "Domains", a link in the container row and a "Local Domain" row in the container Overview.

## Research

- `.localhost` resolution, Safari, curl and `URLSession`: see the Context section of spec.md (checked on macOS 27.2.1).
- Ports below 1024: a bind without root works on `::` and `0.0.0.0`, not on `127.0.0.1` or `::1`. `net.inet6.ip6.v6only` is 0 on this Mac, so a bind on `::` also accepts IPv4 connections. Thus for ports below 1024 the proxy binds `::` and accepts only peers in `127.0.0.0/8`, `::1` and `::ffff:127.0.0.0/104`. It closes all other connections. For other ports it binds `127.0.0.1` and `::1`.
- Dependencies: `swift-certificates` 1.19.1, `swift-asn1` and `swift-crypto` are already in `Package.resolved` of AppCore and of the app (through `async-http-client` and Citadel). AppCore adds the `X509` product as a direct dependency. No new package enters the build.
- `swift-nio-ssl` 2.37: one server configuration with the wildcard certificate and the CA certificate in the chain.
- Why no stored CA key: a trusted CA with a stored key lets any process that reads the key sign certificates for `gantry.localhost`. Without the key, the trusted CA cannot sign anything new. The design also removes a SonarCloud finding (`swift:S6288`, a key without user presence): user presence would ask for Touch ID for each signature.
- `SecTrust` accepts the wildcard `*.gantry.localhost` under the name constraint `gantry.localhost`, and it rejects `a.b.gantry.localhost` (unit test).

## Constitution Check

- Principle I (HIG): a Settings tab with a grouped form; links in the list and the Overview.
- Principle II (logic in packages): names, port selection, routing, conflicts and `Host` matching are pure functions in AppCore with Swift Testing tests. The proxy has a test with a real loopback listener and a real upstream on free ports. The Keychain and trust calls are behind the `LocalCertificateStore` protocol. The tests use an in-memory store.
- Principle III (no required dependencies): the feature works with only Apple `container`. Local Docker and SSH forwards are optional sources of routes.
- Principle IV (safety): the feature is off by default. The CA is made only on demand, trust needs the system dialog, the name constraint limits the CA, and "Remove Certificate…" uses `DestructiveAction`. The listener accepts only local connections.
- Principle V (strings): new strings go to the App and AppCore catalogs in 28 languages.

## Files

- `Packages/AppCore/Package.swift` (`X509` product)
- `Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainName.swift` (new)
- `Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainRouting.swift` (new)
- `Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainRequestHead.swift` (new)
- `Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainProxy.swift` (new)
- `Packages/AppCore/Sources/AppCore/LocalDomains/LocalCertificateAuthority.swift` (new)
- `Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainsController.swift` (new)
- `Packages/AppCore/Sources/AppCore/AppModel.swift`, `DestructiveAction.swift`
- `Packages/AppCore/Tests/AppCoreTests/LocalDomainRoutingTests.swift`, `LocalDomainProxyTests.swift`, `LocalCertificateAuthorityTests.swift` (new)
- `App/Views/Settings/LocalDomainsSettingsView.swift` (new), `App/Views/SettingsView.swift`, `App/Views/Shared/AppleSettingsLink.swift`
- `App/Views/Containers/LocalDomainLink.swift` (new), `ContainerListView.swift`, `ContainerDetailView.swift` (or its Overview)
- `App/Views/Shared/DestructiveActionText.swift`
- `App/Localizable.xcstrings`, `Packages/AppCore/Sources/AppCore/Resources/Localizable.xcstrings`
