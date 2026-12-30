import XCTest
import AIROOMCrypto
#if os(macOS)
import CryptoKit
#else
import Crypto
#endif

final class CryptoTests: XCTestCase {
    func testKnownDigestsAndIndependentStreams() {
        let provider: any SHA256Hashing = PlatformSHA256()
        let first = provider.makeStream()
        let second = provider.makeStream()
        first.update(Data("a".utf8))
        second.update(Data())
        first.update(Data("bc".utf8))
        let abc = first.finalize()
        let empty = second.finalize()
        XCTAssertEqual(abc, provider.hash(Data("abc".utf8)))
        XCTAssertEqual(empty, provider.hash(Data()))
        XCTAssertEqual(abc.map { String(format: "%02x", $0) }.joined(),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(empty.map { String(format: "%02x", $0) }.joined(),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testStreamingAcrossBlockBoundaries() {
        let bytes = Data(repeating: 97, count: 1_000_000)
        let provider = PlatformSHA256()
        let stream = provider.makeStream()
        for i in stride(from: 0, to: bytes.count, by: 4097) {
            stream.update(bytes[i ..< min(i + 4097, bytes.count)])
        }
        let digest = stream.finalize()
        XCTAssertEqual(digest, provider.hash(bytes))
        XCTAssertEqual(digest.map { String(format: "%02x", $0) }.joined(),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testDetachedBoxRejectsChangesToEveryInput() throws {
        // AES-256-GCM, zero key and IV, one block of zeros, no associated data.
        let key = Data(repeating: 0, count: 32)
        let nonce = Data(repeating: 0, count: 12)
        let ciphertext = Data([0xce,0xa7,0x40,0x3d,0x4d,0x60,0x6b,0x6e,0x07,0x4e,0xc5,0xd3,0xba,0xf3,0x9d,0x18])
        let tag = Data([0xd0,0xd1,0xc8,0xa7,0x99,0x99,0x6b,0xf0,0x26,0x5b,0x98,0xb5,0xd4,0x8a,0xb9,0x19])
        func changed(_ data: Data) -> Data {
            var result = data
            result[0] ^= 1
            return result
        }
        XCTAssertEqual(try AuthenticatedCipher.open(ciphertext, nonce: nonce, tag: tag, key: key), Data(repeating: 0, count: 16))
        XCTAssertThrowsError(try AuthenticatedCipher.open(changed(ciphertext), nonce: nonce, tag: tag, key: key))
        XCTAssertThrowsError(try AuthenticatedCipher.open(ciphertext, nonce: changed(nonce), tag: tag, key: key))
        XCTAssertThrowsError(try AuthenticatedCipher.open(ciphertext, nonce: nonce, tag: changed(tag), key: key))
        XCTAssertThrowsError(try AuthenticatedCipher.open(ciphertext, nonce: nonce, tag: tag, key: changed(key)))
    }

    func testOnlyInvalidBoxesAreEligibleForRecovery() throws {
        let key = Data(repeating: 1, count: 32)
        let box = try AuthenticatedCipher.sealCombined(Data("fixture".utf8), key: key)
        let other = Data(repeating: 2, count: 32)
        for invalid in [box, Data(box.prefix(2))] {
            XCTAssertThrowsError(try AuthenticatedCipher.openCombined(invalid, key: other)) {
                XCTAssertTrue(AuthenticatedCipher.rejectsBox($0), String(describing: $0))
            }
        }
        XCTAssertFalse(AuthenticatedCipher.rejectsBox(CocoaError(.fileReadNoPermission)))
        XCTAssertFalse(AuthenticatedCipher.rejectsBox(CryptoKitError.incorrectKeySize))
        XCTAssertFalse(AuthenticatedCipher.rejectsBox(CryptoKitError.underlyingCoreCryptoError(error: -1)))
    }

    func testOpensCombinedMessageWrittenBySwiftCrypto3151() throws {
        // Produced once on Linux with the old package. A round trip using only
        // the current implementation would miss a change to the stored format.
        let box = try XCTUnwrap(Data(base64Encoded: "t4uVcBl5fn8kReIR6hNs9AIat01wndlhqH9FeNB5gzyCpEBYjcjEkXSNOhp+IecHWRAoQQ=="))
        let key = Data(repeating: 7, count: 32)
        let header = Data("fixture-v1".utf8)
        let plaintext = try AuthenticatedCipher.openCombined(box, key: key, authenticating: header)
        XCTAssertEqual(plaintext, Data("AI Room 相容測試 474".utf8))
        XCTAssertThrowsError(try AuthenticatedCipher.openCombined(box, key: key, authenticating: Data("fixture-v2".utf8)))
    }

    func testCombinedMessagesNeedTheirKeyAndHeader() throws {
        let key = Data(repeating: 7, count: 32), text = Data("內容".utf8), header = Data("header".utf8)
        let box = try AuthenticatedCipher.sealCombined(text, key: key, authenticating: header)
        XCTAssertEqual(box.count, 12 + text.count + 16)
        XCTAssertNotEqual(box, try AuthenticatedCipher.sealCombined(text, key: key, authenticating: header))
        XCTAssertEqual(try AuthenticatedCipher.openCombined(box, key: key, authenticating: header), text)
        XCTAssertThrowsError(try AuthenticatedCipher.openCombined(box, key: key))
        XCTAssertThrowsError(try AuthenticatedCipher.openCombined(box, key: Data(repeating: 8, count: 32), authenticating: header))
        XCTAssertThrowsError(try AuthenticatedCipher.openCombined(box.dropLast(), key: key, authenticating: header))
        XCTAssertThrowsError(try AuthenticatedCipher.openCombined(Data(), key: key, authenticating: header))
    }
}
