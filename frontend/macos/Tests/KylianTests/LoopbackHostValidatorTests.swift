import Testing
@testable import Kylian

@Suite("Loopback host validation")
struct LoopbackHostValidatorTests {
    @Test(
        "Accepts only explicit loopback host forms",
        arguments: [
            "localhost",
            "LOCALHOST",
            "::1",
            "[::1]",
            "127.0.0.1",
            "127.1.2.3",
            "127.255.255.255"
        ]
    )
    func acceptsLoopbackHost(_ host: String) {
        #expect(LoopbackHostValidator.isAllowed(host))
    }

    @Test(
        "Rejects hostnames and malformed or non-loopback addresses",
        arguments: [
            "127.evil.example",
            "127.0.0.1.evil.example",
            "localhost.example",
            "localhost.",
            "127.0.0",
            "127.0.0.1.",
            "127..0.1",
            "127.0.0.256",
            "127.00.0.1",
            "127.0.0.-1",
            "126.255.255.255",
            "128.0.0.1",
            "0:0:0:0:0:0:0:1"
        ]
    )
    func rejectsNonLoopbackHost(_ host: String) {
        #expect(!LoopbackHostValidator.isAllowed(host))
    }
}
