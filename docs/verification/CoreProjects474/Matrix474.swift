import AIROOMCrypto
import Foundation
import XCTest
final class Matrix474: XCTestCase {
    func testStorageInteroperability() throws {
        let examples = [
            ("Mac-315", "Qndqdj1qf7TK5TCqmc5ZmHMMW0VNja1h23zRvMoqRIIbE8X5IyAYAdKJxBRJWzJcSZoqLw=="),
            ("Linux-315", "Lthkc2/5RTu/55XzO/i/uZjADHsYlsaRttz+avMajUuRO4GnBfM+CdWllp4rLS1gZy1bjA=="),
            ("Windows-315", "ZUcIoW0Z7Vxbk6l9kdB+pvf5AD2Cy3PkiQepvXhF3E3L8V14jY8Z7FDtbo9CKRoQTBMOAQ=="),
            ("Mac-54", "KJhaTAjtmbom9gJ4Hn8lW9KsbIbZxH8qulOSh5ph5NNIbmO4r/eh75zJCvgXy7RrhiJW8Q=="),
            ("Linux-54", "gD8VxYTpNOgKAdMNZul/zJ4AZyZTFc/bCpkj4QaA1KW0JK0E+vzXMnmkbSVX9yVEXDHRsw=="),
            ("Windows-54", "5v+ro/VaiiF3MjKlRIhg/6VW4nC7NWgbWvIp/D1YwmfNHqeStY520P55m2GFsxPk8prwJw==")
        ]
        for (name, blob) in examples {
            let body = try XCTUnwrap(Data(base64Encoded: blob))
            let text = try AuthenticatedCipher.openCombined(body, key: Data(repeating: 7, count: 32),
                                                             authenticating: Data("fixture-v1".utf8))
            let expected = Data("AI Room 相容測試 474".utf8)
            XCTAssertEqual(text, expected, name)
            if text == expected { print("SYNTHETIC OK " + name) }
        }
    }
}
