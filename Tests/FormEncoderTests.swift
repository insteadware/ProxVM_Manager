import XCTest
#if SWIFT_PACKAGE
@testable import ProxmoxCore
#else
@testable import ProxVMManager
#endif

final class FormEncoderTests: XCTestCase {
    func testReservedCharactersSpacesAndUnicodeAreEncoded() {
        let data = FormEncoder.encode([
            ("username", "user@pve"),
            ("password", "a+b c/%")
        ])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "username=user%40pve&password=a%2Bb+c%2F%25")

        let unicode = FormEncoder.encode([("password", "pä")])
        XCTAssertEqual(String(decoding: unicode, as: UTF8.self), "password=p%C3%A4")
    }

    func testNewlinesAndSeparatorsCannotCreateAdditionalFields() {
        let data = FormEncoder.encode([("password", "one\r\n&username=other")])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "password=one%0D%0A%26username%3Dother")
    }
}
