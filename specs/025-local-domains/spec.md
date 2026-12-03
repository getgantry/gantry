<!-- STE deviation: spec-kit template headings, Given-When-Then scenarios, product names, host names, label keys and paths stay verbatim. -->
# Feature Specification: Local Domains for Containers

**Feature Branch**: `feat/local-domains`

**Created**: 2026-12-02

**Status**: Implemented. The Settings tab check passed on 2026-12-03 (T021). Open: the HTTPS trust dialog needs the password of the owner (tasks.md T019).

**Input**: User description: "Feature like OrbStack's `*.orb.local`: each running container with a published HTTP port gets a local name, `<container>.gantry.localhost` (and `<service>.<project>.gantry.localhost` for compose), served by a reverse proxy inside Gantry. Plain HTTP on a configurable port first (default 80 if an unprivileged bind works on macOS, else 8080). HTTPS as a second stage: a local CA created on demand, key in the Keychain, the user trusts it through the system dialog (never trust silently), leaf certificates per name, then :443. Containers list and detail show the URL as a link. Toggle in Settings (off by default). Works for Apple hosts (container IP or published ports) and for local Docker; remote SSH Docker hosts are out of scope unless a port forward already exists. WebSocket upgrade must pass through."

## Context

Today a container web service opens on an address such as `http://192.168.64.26:8080` (Apple `container`) or `http://localhost:49153` (Docker). The address changes when the container is created again, and the user must find it in the Ports section.

OrbStack gives each container a stable name. Gantry can do the same without a change to the DNS setup of the Mac. The names under `.localhost` always point to the Mac itself.

### Research (this Mac, macOS 27.2.1, 2026-12-02)

- Name resolution: `getaddrinfo("foo.gantry.localhost")` and `getaddrinfo("web.app.gantry.localhost")` give `::1` and `127.0.0.1`. `dscacheutil -q host -a name foo.gantry.localhost` gives the same. No resolver file or `/etc/hosts` line is necessary.
- A test HTTP server on `127.0.0.1:8097` received requests from three clients. curl 8.7.1 sent `probe.gantry.localhost:8097` and `api.shop.gantry.localhost:8097`. `URLSession` (CFNetwork) sent `urlsession.gantry.localhost:8097`. Safari sent `safari.gantry.localhost:8097`. Each request had the full name in its `Host` header.
- Ports below 1024: a process without root rights can bind port 80 and port 443 on the wildcard addresses `0.0.0.0` and `::`. The same process cannot bind them on `127.0.0.1` or `::1` (`EACCES`). Thus port 80 is possible without a helper, but only on the wildcard address. Gantry then refuses each connection that does not come from the Mac itself (see FR-010).

## User Scenarios and Testing

### User Story 1 - Open a container by its name (Priority: P1)

The user turns on "Local domains" in Settings. A running container `web` publishes port 8080. The container list and the container detail show `http://web.gantry.localhost`. The user clicks the link and the browser shows the web page of the container.

**Why this priority**: this is the feature. All other stories add to it.

**Independent Test**: Turn on the setting, run an `nginx` container with a published port on this Mac, then run `curl -i http://<name>.gantry.localhost/`. The response comes from nginx.

**Acceptance Scenarios**:

1. **Given** the setting is off, **When** the user looks at a container, **Then** Gantry shows no local domain and listens on no port for this feature.
2. **Given** the setting is on and a running container `web` publishes TCP port 8080, **When** a browser opens `http://web.gantry.localhost/`, **Then** Gantry sends the request to the container and returns its response.
3. **Given** a container name with characters that are not valid in a host name (for example `My_App.v2`), **When** Gantry makes the name, **Then** the name is `my-app-v2.gantry.localhost`.
4. **Given** a request for a name that Gantry does not know, **When** it arrives, **Then** Gantry answers with status 404 and a short page that says that no running container has this name.
5. **Given** the container stops, **When** the browser asks again, **Then** Gantry answers with status 404. When the container cannot be reached, Gantry answers with status 502.
6. **Given** the port is in use by another app, **When** the user turns on the setting, **Then** Settings shows that the port is in use and the user can select another port.

---

### User Story 2 - Compose services get a project name (Priority: P1)

A Compose project `shop` has the services `web` and `api`. The user opens `http://web-shop.gantry.localhost` and `http://api-shop.gantry.localhost`. Each name has one label below `gantry.localhost`, so one wildcard certificate covers all names (decision of 2026-12-02, which replaced `<service>.<project>`).

**Independent Test**: Start a container with the labels `com.docker.compose.project=shop` and `com.docker.compose.service=web` and a published port. `curl http://web-shop.gantry.localhost/` reaches it.

**Acceptance Scenarios**:

1. **Given** a running container with the Compose labels project `shop` and service `web`, **When** Gantry makes the names, **Then** the container gets `web-shop.gantry.localhost` and also `<container name>.gantry.localhost`. The list and the detail show the service name.
2. **Given** the service has two replicas, **When** Gantry makes the names, **Then** the service name goes to the replica with the first name in sort order.

---

### User Story 3 - WebSocket and live reload work (Priority: P1)

A development server in a container uses a WebSocket for live reload. The connection works through the local domain.

**Acceptance Scenarios**:

1. **Given** a request with `Connection: Upgrade` and `Upgrade: websocket`, **When** the container answers with status 101, **Then** Gantry relays the bytes in both directions until one side closes.
2. **Given** a keep-alive connection, **When** the browser sends more requests on it, **Then** each request goes to the same container.

---

### User Story 4 - HTTPS with a local certificate authority (Priority: P2)

The user turns on HTTPS in Settings. Gantry makes a local certificate authority (CA) "Gantry Local Domains CA". The CA signs one server certificate for `*.gantry.localhost` and `gantry.localhost`. Then Gantry discards the CA private key. The Keychain keeps only the CA certificate, the server certificate and the server key. Thus nobody can sign more certificates with the trusted CA. Gantry asks macOS to trust the CA certificate. macOS shows its own dialog, and the user approves it with a password or Touch ID. Then `https://web.gantry.localhost` opens with a valid certificate.

**Why this priority**: many web features (secure cookies, service workers on other names, OAuth redirects) need HTTPS. HTTP alone is useful first.

**Independent Test**: Turn on HTTPS, approve the trust dialog, then `curl https://web.gantry.localhost/` succeeds without `-k`, and `security verify-cert` accepts the leaf certificate.

**Acceptance Scenarios**:

1. **Given** HTTPS is off, **When** the user looks at the Keychain, **Then** Gantry has made no key and no certificate.
6. **Given** the server certificate has expired, **When** the user clicks "Trust Certificate…", **Then** Gantry removes the old CA, makes a new CA and a new server certificate, and macOS shows the trust dialog again. Renewal and reset always need a new trust approval.
2. **Given** the user clicks "Trust Certificate…", **When** macOS shows its trust dialog and the user cancels, **Then** Gantry does not trust the certificate in another way. HTTPS stays off and Settings says that the certificate is not trusted.
3. **Given** the CA is trusted, **When** a browser asks for `https://api-shop.gantry.localhost`, **Then** Gantry gives the wildcard server certificate, signed by the CA, and the browser accepts it for this name.
4. **Given** HTTPS is on and trusted, **When** the list and the detail show the link, **Then** the link starts with `https://`.
5. **Given** the user clicks "Remove Certificate…", **When** the user confirms, **Then** Gantry removes the trust setting, the CA certificate, the server certificate and the server key from the Keychain and stops HTTPS.

---

### User Story 5 - Other hosts (Priority: P3)

1. **Given** a local Docker host with a container that publishes `0.0.0.0:49153->80/tcp`, **When** Gantry makes the route, **Then** the route goes to `127.0.0.1:49153`.
2. **Given** an Apple host and a container with the IP `192.168.64.26` that publishes port 8080, **When** Gantry makes the route, **Then** the route goes to `192.168.64.26:8080` (the container port on the container IP). When the IP is not known, the route goes to the published host port on `127.0.0.1`.
3. **Given** an SSH Docker host, **When** the container has no active port forward, **Then** the container gets no local domain. **When** the user started a port forward for it, **Then** the route goes to the local end of the forward.

### Edge Cases

- Two containers on different hosts have the same name: the first host in the host list keeps the name. The other container gets no local domain for this name, and its detail says that the name is in use.
- A container publishes many ports: Gantry uses the port in the label `gantry.http-port` when it is set. Else Gantry ignores the ports of well-known non-HTTP services (for example 22, 3306, 5432, 6379, 27017) and TLS ports (443, 8443), and uses the lowest remaining TCP port.
- A container publishes only UDP ports or only non-HTTP ports: no local domain.
- The `Host` header has a port (`web.gantry.localhost:8080`), upper case letters or a final dot: Gantry ignores the port, the case and the final dot.
- A request without a `Host` header, or with a header larger than 64 KiB: status 400 or 431.
- A connection from another computer reaches the wildcard listener: Gantry closes it before it reads data.
- A plain container has the same name as a Compose service name (for example `api-shop`): the first claim keeps the name, and the detail of the other container says that the name is in use.
- The setting changes from on to off: Gantry closes the listener and the open connections.

## Requirements

### Functional Requirements

- **FR-001**: Settings MUST have a "Local domains" switch. It is off by default. When it is off, Gantry MUST NOT listen on a port for this feature.
- **FR-002**: The HTTP port MUST be configurable. The default is 80 (the research shows that a bind without root works on the wildcard address).
- **FR-003**: Gantry MUST give each running container with a usable HTTP port the name `<container>.gantry.localhost`, and a Compose container also `<service>-<project>.gantry.localhost`. Each name MUST have exactly one label below `gantry.localhost`. Each label of a name MUST be a valid DNS label: lower case `a-z`, `0-9` and `-`, 1 to 63 characters, no `-` at the start or end.
- **FR-004**: Gantry MUST select the upstream port as the Edge Cases say, with the label `gantry.http-port` first.
- **FR-005**: Gantry MUST route by the `Host` header. The match ignores case, the port and a final dot.
- **FR-006**: Gantry MUST send the request bytes to the container unchanged, and relay the bytes in both directions, so that keep-alive and protocol upgrades (WebSocket) work.
- **FR-007**: Gantry MUST answer 404 for an unknown name, 502 when the container cannot be reached, 400 for a request without a `Host` header and 431 for a request head larger than 64 KiB.
- **FR-008**: The container list and the container detail MUST show the local domain as a link that opens in the default browser, and the detail MUST let the user copy it.
- **FR-009**: Routes MUST follow the container list: a new running container gets a route, and a stopped or removed container loses it, within the refresh interval of the host.
- **FR-010**: Gantry MUST accept connections only from the Mac itself (`127.0.0.0/8` and `::1`). On a port below 1024 Gantry binds the wildcard address and closes other connections at once. On other ports Gantry binds only the loopback addresses.
- **FR-011**: When the listener cannot start (port in use, no permission), Settings MUST show the reason and the list MUST show no links.
- **FR-012**: HTTPS MUST be a separate switch, off by default. Gantry MUST make the CA only when the user turns HTTPS on. Gantry MUST NOT keep the CA private key: it signs the server certificate once and is then discarded.
- **FR-013**: Gantry MUST ask macOS to trust the CA through the system trust dialog, and MUST NOT change trust settings in another way. HTTPS MUST start only when the CA is trusted.
- **FR-014**: Gantry MUST use one server certificate with the subject alternative names `*.gantry.localhost` and `gantry.localhost`, signed by the CA, valid for at most 825 days. The server key MUST stay in the Keychain. Renewal or reset MUST make a new CA and MUST ask for trust again.
- **FR-015**: The HTTPS port MUST be configurable. The default is 443.
- **FR-016**: "Remove Certificate…" MUST use the shared destructive confirmation, and MUST remove the trust setting, the certificate and the key.
- **FR-017**: All new user-facing strings MUST be in the String Catalogs in 28 languages.

### Key Entities

- **Local domain route**: a host name, the container (host session and container ID), the upstream address and port, and the kind (container name or Compose service).
- **Routing table**: all routes, with the names that are in conflict.
- **Local CA**: a CA certificate (its private key is discarded after one signature), one wildcard server certificate and its key in the Keychain, and the trust state.

## Success Criteria

- **SC-001**: With the setting on, `curl http://<name>.gantry.localhost/` on this Mac returns the page of an Apple `container` nginx container.
- **SC-002**: A WebSocket echo through a local domain sends and receives a message.
- **SC-003**: With the setting off, no port of this feature is open (`lsof -iTCP -sTCP:LISTEN` shows none).
- **SC-004**: After the user approves the trust dialog, Safari opens `https://<name>.gantry.localhost` with no certificate warning.
- **SC-005**: `scripts/check-localization.py` shows 0 problems.

## Assumptions

- The proxy is part of the app process. It runs only while Gantry runs.
- Local Docker means a Docker socket on this Mac (for example Colima). This Mac has no Docker, so the local Docker path has unit tests only.
- The upstream is plain HTTP. A container that serves only HTTPS gets no route unless the user sets `gantry.http-port` to a plain HTTP port.
- The proxy does not add `X-Forwarded-*` headers in this version, because it relays the bytes unchanged.
- Remote SSH hosts are in scope only through a port forward that the user started in the Ports section.
