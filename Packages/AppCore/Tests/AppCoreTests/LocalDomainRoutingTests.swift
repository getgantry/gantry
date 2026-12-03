import Foundation
import Testing
import DockerKit
@testable import AppCore

@Suite("Local domain names")
struct LocalDomainNameTests {
    @Test func labelsAreValidDNSLabels() {
        #expect(LocalDomainName.label("web") == "web")
        #expect(LocalDomainName.label("My_App.v2") == "my-app-v2")
        #expect(LocalDomainName.label("--a__b--") == "a-b")
        #expect(LocalDomainName.label("___") == nil)
        #expect(LocalDomainName.label("") == nil)
        #expect(LocalDomainName.label("café") == "caf")
        let long = String(repeating: "a", count: 62) + "-bbbb"
        #expect(LocalDomainName.label(long) == String(repeating: "a", count: 62))
    }

    @Test func hostNames() {
        #expect(LocalDomainName.containerHost("Web_1") == "web-1.gantry.localhost")
        #expect(LocalDomainName.serviceHost(service: "api", project: "Shop") == "api-shop.gantry.localhost")
        #expect(LocalDomainName.serviceHost(service: "api_", project: "_shop") == "api-shop.gantry.localhost")
        let long = LocalDomainName.serviceHost(service: String(repeating: "s", count: 40), project: String(repeating: "p", count: 40))
        #expect(long == String(repeating: "s", count: 40) + "-" + String(repeating: "p", count: 22) + ".gantry.localhost")
        #expect(LocalDomainName.serviceHost(service: "api", project: "__") == nil)
    }

    @Test func hostHeaderNormalization() {
        #expect(LocalDomainName.normalizeHostHeader("Web.Gantry.Localhost") == "web.gantry.localhost")
        #expect(LocalDomainName.normalizeHostHeader("web.gantry.localhost:8080") == "web.gantry.localhost")
        #expect(LocalDomainName.normalizeHostHeader("web.gantry.localhost.") == "web.gantry.localhost")
        #expect(LocalDomainName.normalizeHostHeader("web.gantry.localhost.:80") == "web.gantry.localhost")
        #expect(LocalDomainName.normalizeHostHeader("[::1]:80") == "::1")
        #expect(LocalDomainName.normalizeHostHeader("  ") == nil)
    }

    @Test func urls() {
        #expect(LocalDomainName.url(host: "web.gantry.localhost", https: false, port: 80)?.absoluteString == "http://web.gantry.localhost")
        #expect(LocalDomainName.url(host: "web.gantry.localhost", https: false, port: 8080)?.absoluteString == "http://web.gantry.localhost:8080")
        #expect(LocalDomainName.url(host: "web.gantry.localhost", https: true, port: 443)?.absoluteString == "https://web.gantry.localhost")
        #expect(LocalDomainName.url(host: "web.gantry.localhost", https: true, port: 8443)?.absoluteString == "https://web.gantry.localhost:8443")
    }
}

@Suite("Local domain routing")
struct LocalDomainRoutingTests {
    let apple = UUID()
    let docker = UUID()
    let remote = UUID()

    func candidate(
        _ host: UUID, _ source: LocalDomainCandidate.Source, _ name: String,
        ports: [PortBinding], labels: [String: String] = [:], ip: String? = nil, forwards: [Int: Int] = [:]
    ) -> LocalDomainCandidate {
        LocalDomainCandidate(
            key: .init(hostID: host, containerID: "id-\(name)"), source: source, name: name,
            labels: labels, ports: ports, containerIP: ip, forwards: forwards
        )
    }

    @Test func localDockerUsesThePublishedPortOnLoopback() {
        let c = candidate(docker, .localDocker, "web", ports: [
            PortBinding(ip: "0.0.0.0", privatePort: 80, publicPort: 49153),
            PortBinding(ip: "::", privatePort: 80, publicPort: 49153)
        ])
        #expect(LocalDomainRouting.upstream(for: c) == LocalDomainUpstream(host: "127.0.0.1", port: 49153))
    }

    @Test func localDockerKeepsAConcreteBindAddress() {
        let c = candidate(docker, .localDocker, "web", ports: [PortBinding(ip: "127.0.0.2", privatePort: 80, publicPort: 8080)])
        #expect(LocalDomainRouting.upstream(for: c) == LocalDomainUpstream(host: "127.0.0.2", port: 8080))
    }

    @Test func unpublishedDockerPortHasNoRoute() {
        let c = candidate(docker, .localDocker, "web", ports: [PortBinding(privatePort: 80)])
        #expect(LocalDomainRouting.upstream(for: c) == nil)
    }

    @Test func appleUsesTheContainerIPAndPort() {
        let c = candidate(apple, .apple, "web", ports: [PortBinding(ip: "0.0.0.0", privatePort: 8080, publicPort: 18080)], ip: "192.168.64.26/24")
        #expect(LocalDomainRouting.upstream(for: c) == LocalDomainUpstream(host: "192.168.64.26", port: 8080))
    }

    @Test func appleWithoutIPUsesThePublishedPort() {
        let c = candidate(apple, .apple, "web", ports: [PortBinding(ip: "0.0.0.0", privatePort: 8080, publicPort: 18080)])
        #expect(LocalDomainRouting.upstream(for: c) == LocalDomainUpstream(host: "127.0.0.1", port: 18080))
    }

    @Test func labelSelectsThePort() {
        let ports = [
            PortBinding(privatePort: 3000, publicPort: 3000),
            PortBinding(privatePort: 9000, publicPort: 9000)
        ]
        let c = candidate(docker, .localDocker, "web", ports: ports, labels: ["gantry.http-port": "9000"])
        #expect(LocalDomainRouting.upstream(for: c)?.port == 9000)
        let missing = candidate(docker, .localDocker, "web", ports: ports, labels: ["gantry.http-port": "7777"])
        #expect(LocalDomainRouting.upstream(for: missing) == nil)
    }

    @Test func appleLabelWorksWithoutAPublishedPort() {
        let c = candidate(apple, .apple, "web", ports: [], labels: ["gantry.http-port": "8000"], ip: "192.168.64.3")
        #expect(LocalDomainRouting.upstream(for: c) == LocalDomainUpstream(host: "192.168.64.3", port: 8000))
    }

    @Test func nonHTTPAndUDPPortsAreSkipped() {
        let c = candidate(docker, .localDocker, "db", ports: [
            PortBinding(privatePort: 5432, publicPort: 5432),
            PortBinding(privatePort: 443, publicPort: 8443),
            PortBinding(privatePort: 53, publicPort: 53, type: "udp"),
            PortBinding(privatePort: 8080, publicPort: 18080)
        ])
        #expect(LocalDomainRouting.upstream(for: c)?.port == 18080)
        let onlyDB = candidate(docker, .localDocker, "db", ports: [PortBinding(privatePort: 5432, publicPort: 5432)])
        #expect(LocalDomainRouting.upstream(for: onlyDB) == nil)
    }

    @Test func lowestPortWins() {
        let c = candidate(docker, .localDocker, "web", ports: [
            PortBinding(privatePort: 8080, publicPort: 1),
            PortBinding(privatePort: 3000, publicPort: 2)
        ])
        #expect(LocalDomainRouting.upstream(for: c)?.port == 2)
    }

    @Test func sshNeedsAnActiveForward() {
        let ports = [PortBinding(ip: "0.0.0.0", privatePort: 80, publicPort: 8080)]
        #expect(LocalDomainRouting.upstream(for: candidate(remote, .ssh, "web", ports: ports)) == nil)
        let forwarded = candidate(remote, .ssh, "web", ports: ports, forwards: [8080: 50123])
        #expect(LocalDomainRouting.upstream(for: forwarded) == LocalDomainUpstream(host: "127.0.0.1", port: 50123))
    }

    @Test func composeContainersGetTheServiceNameToo() {
        let labels = ["com.docker.compose.project": "shop", "com.docker.compose.service": "web"]
        let c = candidate(docker, .localDocker, "shop-web-1", ports: [PortBinding(privatePort: 80, publicPort: 8080)], labels: labels)
        let table = LocalDomainRouting.table([c])
        #expect(Set(table.routes.keys) == ["web-shop.gantry.localhost", "shop-web-1.gantry.localhost"])
        #expect(table.primaryHost(for: c.key) == "web-shop.gantry.localhost")
        #expect(table.route(forHostHeader: "WEB-shop.gantry.localhost:80")?.key == c.key)
    }

    @Test func firstReplicaGetsTheServiceName() {
        let labels = ["com.docker.compose.project": "shop", "com.docker.compose.service": "web"]
        let r2 = candidate(docker, .localDocker, "shop-web-2", ports: [PortBinding(privatePort: 80, publicPort: 8082)], labels: labels)
        let r1 = candidate(docker, .localDocker, "shop-web-1", ports: [PortBinding(privatePort: 80, publicPort: 8081)], labels: labels)
        let table = LocalDomainRouting.table([r2, r1])
        #expect(table.routes["web-shop.gantry.localhost"]?.key == r1.key)
        #expect(table.primaryHost(for: r2.key) == "shop-web-2.gantry.localhost")
        #expect(table.conflicts.isEmpty)
    }

    @Test func firstHostKeepsAName() {
        let a = candidate(apple, .apple, "web", ports: [PortBinding(privatePort: 80, publicPort: 8080)])
        let d = candidate(docker, .localDocker, "web", ports: [PortBinding(privatePort: 80, publicPort: 9090)])
        let table = LocalDomainRouting.table([a, d])
        #expect(table.routes["web.gantry.localhost"]?.key == a.key)
        #expect(table.conflicts[d.key] == "web.gantry.localhost")
        #expect(table.primaryHost(for: d.key) == nil)
    }

    @Test func containersWithoutRouteAreLeftOut() {
        let c = candidate(docker, .localDocker, "worker", ports: [])
        let table = LocalDomainRouting.table([c])
        #expect(table.routes.isEmpty)
        #expect(table.route(forHostHeader: "worker.gantry.localhost") == nil)
    }
}

@Suite("Local domain request head")
struct LocalDomainRequestHeadTests {
    func parse(_ text: String) -> LocalDomainRequestHead.Result {
        LocalDomainRequestHead.parse(Array(text.utf8))
    }

    @Test func readsTheHostHeader() {
        #expect(parse("GET / HTTP/1.1\r\nHost: web.gantry.localhost\r\nAccept: */*\r\n\r\n") == .complete(host: "web.gantry.localhost"))
        #expect(parse("GET / HTTP/1.1\r\nhOsT:   web.gantry.localhost:80  \r\n\r\nbody") == .complete(host: "web.gantry.localhost:80"))
        #expect(parse("GET / HTTP/1.1\nHost: lax\n\n") == .complete(host: "lax"))
    }

    @Test func missingHostAndIncompleteHead() {
        #expect(parse("GET / HTTP/1.0\r\nAccept: */*\r\n\r\n") == .complete(host: nil))
        #expect(parse("GET / HTTP/1.1\r\nHost: web") == .incomplete)
        #expect(parse("") == .incomplete)
    }

    @Test func hostInTheBodyIsIgnored() {
        #expect(parse("POST / HTTP/1.1\r\nContent-Length: 10\r\n\r\nHost: evil\r\n") == .complete(host: nil))
    }

    @Test func largeHeadIsRejected() {
        let big = "GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 70_000)
        #expect(parse(big) == .tooLarge)
        #expect(parse(big + "\r\nHost: a\r\n\r\n") == .tooLarge)
    }

    @Test func responseHasALength() {
        let text = LocalDomainRequestHead.response(status: 404, reason: "Not Found", body: "é")
        #expect(text.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
        #expect(text.contains("Content-Length: 2\r\n"))
        #expect(LocalDomainRequestHead.errorPage(title: "<x>", message: "a&b").contains("&lt;x&gt;"))
    }
}
