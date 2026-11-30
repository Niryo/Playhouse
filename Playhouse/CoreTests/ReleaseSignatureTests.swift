import PlayhouseCore
import XCTest

final class ReleaseSignatureTests: XCTestCase {
    func testEd25519UsesExactSignedBytes() throws {
        // RFC 8032 section 7.1, test 2, with the one-byte message 0x72.
        let key = try XCTUnwrap(Data(base64Encoded: "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw="))
        let signature = try XCTUnwrap(Data(base64Encoded: "kqAJqfDUyrhyDoILX2QlQKKye1QWUD+Ps3YiI+vbadoIWsHkPhWZbkWPNhPQ8R2MOHsurrQwKu6wDSkWErsMAA=="))
        let payload = Data([0x72])
        XCTAssertTrue(ReleaseSignature.isValid(signature, for: payload, publicKey: key))
        XCTAssertFalse(ReleaseSignature.isValid(signature, for: Data([0x73]), publicKey: key))
        XCTAssertFalse(ReleaseSignature.isValid(signature.dropLast(), for: payload, publicKey: key))
        XCTAssertFalse(ReleaseSignature.isValid(signature, for: payload, publicKey: key.dropLast()))
    }
}
