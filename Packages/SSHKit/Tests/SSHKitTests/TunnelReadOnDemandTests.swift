import Foundation
import Testing
import NIOCore
import NIOEmbedded
@testable import Citadel
@testable import SSHKit

@Suite("Tunnel read on demand")
struct TunnelReadOnDemandTests {
    /// The tunnel finds the exec channel inside `TTYStdinWriter` by
    /// reflection. This test fails when Citadel renames the field.
    @Test func findsTheChannelOfTheStdinWriter() {
        let channel = EmbeddedChannel()
        let writer = TTYStdinWriter(channel: channel)
        let found = Tunnel.channel(of: writer)
        #expect(found === channel)
    }
}
