<!-- STE deviation: spec-kit task format, product names, Swift names, label keys, CLI flags and paths stay verbatim. -->
# Tasks: Local Domains for Containers

**Input**: `/specs/025-local-domains/`

## Phase 1: Foundational

- [x] T001 Add `LocalDomainName`: DNS label from a raw name, container and Compose service names under `gantry.localhost`, `Host` header normalization (case, port, final dot, IPv6 literal) (`Packages/AppCore/Sources/AppCore/LocalDomains/LocalDomainName.swift`)
- [x] T002 Add `LocalDomainRouting`: HTTP port selection (`gantry.http-port` label, non-HTTP and TLS ports out, lowest TCP port), upstream per host kind (Apple IP and container port, published port on loopback, SSH forward), names, replicas and conflicts (`LocalDomainRouting.swift`)
- [x] T003 Add `LocalDomainRequestHead`: end of head, `Host` header, 64 KiB limit (`LocalDomainRequestHead.swift`)
- [x] T004 Unit tests for T001–T003 (`Packages/AppCore/Tests/AppCoreTests/LocalDomainRoutingTests.swift`)

## Phase 2: User Story 1, 2 and 3 - HTTP proxy (P1)

- [x] T005 [US1] [US3] Add `LocalDomainProxy`: bind rules (wildcard below 1024 with the loopback peer filter, else loopback only), head read, route, upstream connect, byte relay in both directions, 400/404/431/502 pages (`LocalDomainProxy.swift`)
- [x] T006 [US1] [US3] Proxy tests with a real upstream on a free port: routed GET, unknown name 404, dead upstream 502, upgrade with 101 and bytes after it (`LocalDomainProxyTests.swift`)
- [x] T007 [US1] [US2] Add `LocalDomainsController`: settings, start and stop, state with the bind error, table rebuild from the sessions, inspect of Apple containers without a cached IP, `url(for:in:)` and the conflict text (`LocalDomainsController.swift`); `AppModel.localDomains`
- [x] T008 [US1] Settings tab "Domains": switch, HTTP port, state (`App/Views/Settings/LocalDomainsSettingsView.swift`)
- [x] T009 [US1] Link in the container list row and the "Local Domain" row with copy in the Overview (`App/Views/Containers/LocalDomainLink.swift`)

## Phase 3: User Story 4 - HTTPS (P2)

- [x] T010 [US4] Add `LocalCertificateAuthority` with `LocalCertificateStore` (Keychain implementation and in-memory test implementation): CA key and certificate on demand, name constraint, leaf per name, trust through `SecTrustSettingsSetTrustSettings`, trust check, removal (`LocalCertificateAuthority.swift`). The CA key and the leaf per name were replaced by T022
- [x] T011 [US4] Tests: the leaf has only the requested SAN and is signed by the CA; the CA has the name constraint and `CA:TRUE`; the store keeps one CA (`LocalCertificateAuthorityTests.swift`)
- [x] T012 [US4] TLS listener in `LocalDomainProxy` (since T022 with one wildcard certificate, no server name callback); HTTPS switch, port, "Trust Certificate…" and "Remove Certificate…" in Settings; `https://` links when trusted
- [x] T013 [US4] Proxy test over TLS with the in-memory CA: the client trusts the CA and verifies the host name (since T022 with the wildcard certificate)

## Phase 3b: No stored CA key (decision of 2026-12-02)

- [x] T022 [US4] `LocalCertificateAuthority`: CA key in memory only, one server certificate for `*.gantry.localhost` and `gantry.localhost` (824 days), Keychain store of the CA certificate and of the server certificate with its key, new CA when an expired certificate is trusted again
- [x] T023 [US2] Compose names `<service>-<project>.gantry.localhost` (`LocalDomainName.serviceHost`), and the routing tests
- [x] T024 [US4] Tests: wildcard SAN, 825-day limit, SecTrust accepts `web`, `api-shop` and the zone and rejects `a.b`; name constraint rejects `example.com`; expired certificate gives a new CA; TLS through the proxy
- [x] T025 Change the two Settings texts in 28 languages; Keychain store round trip checked once on this Mac with a temporary test (save, load, remove, no trust change)

## Phase 4: Polish

- [x] T014 Add the new strings in 28 languages to `App/Localizable.xcstrings` and the AppCore catalog; `python3 scripts/check-localization.py` shows 0 problems
- [x] T015 Run the AppCore test suite; build the app
- [x] T016 Check SC-001 on this Mac: a Debug build with the setting on, Apple `container` web servers, `curl http://<name>.gantry.localhost/`. Done 2026-12-02 on apple/container 1.7.1 with `python:3.13-alpine` `http.server` containers (no nginx image on this Mac): `ld-web` (published 18080:8080, routed to the container IP), `ld-api` (Compose labels and `gantry.http-port`, no published port) as `ld-api.gantry.localhost` and `api.ldshop.gantry.localhost` (the Compose name before T023; now `api-ldshop.gantry.localhost`, covered by unit tests), upper case `Host`, IPv4 and IPv6 on port 80, 404 for an unknown name. A request to port 80 on the LAN address of the Mac was reset (FR-010)
- [x] T017 Check SC-002: a WebSocket echo container through the local domain. Done: a small Python WebSocket echo in `ld-ws` answered 101 and echoed two masked frames through `ld-ws.gantry.localhost:80`
- [x] T018 Check SC-003: setting off, `lsof -iTCP -sTCP:LISTEN` shows no port of the feature. Done: the Debug process had no listening TCP socket and curl got "connection refused"
- [ ] T019 Check SC-004: trust dialog and Safari over HTTPS. Open: the screen of this Mac was locked during the work, so nobody could answer the system trust dialog. The TLS path (SNI leaf, CA chain, name constraint) has unit tests with an in-memory CA (`LocalCertificateAuthorityTests`)
  - Still open after the GUI check 2026-12-03 (gui-checks/shots/025/03-trust-dialog.png, 04-trust-cancelled.png): the system trust dialog asks for the password of the owner. The owner must trust the CA and check Safari over HTTPS.
- [x] T020 Check the links in a running Debug build with `scripts/gantry-ctl`: the list rows and the Overview show the names, in English and German (snapshots in `/Volumes/SanDisk2Tb/builds/gantry-031/local-domains/shots/`)
- [x] T021 Check the Settings tab "Domains" in a running Debug build. Open: `gantry-ctl snapshot` renders only the main window, and the locked screen allowed no window capture or clicks
  - GUI check 2026-12-03, gui-checks/shots/025/01-domains-tab.png, 02-https-on.png, 05-safari-http.png to 07-after-remove.png: Domains tab off and on, HTTP in Safari, Remove Certificate.
