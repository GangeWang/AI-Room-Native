import AIROOMCore
import Foundation
import WinSDK

/// Small secrets that Windows ties to the current account (DPAPI).
enum AccountSecret {
    static func wrap(_ data: Data) throws -> Data {
        guard let wrapped = run(data, { CryptProtectData($0, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), $1) }) else {
            throw StateProtectionError.encryptionUnavailable
        }
        return wrapped
    }

    /// A key of 32 bytes, or why Windows does not give it back.
    static func unwrapKey(_ data: Data) throws -> Data {
        guard let key = run(data, { CryptUnprotectData($0, nil, nil, nil, nil, DWORD(CRYPTPROTECT_UI_FORBIDDEN), $1) }) else {
            throw DeviceKeyError.locked(GetLastError())
        }
        guard key.count == 32 else { throw DeviceKeyError.locked(DWORD(ERROR_INVALID_DATA)) }
        return key
    }

    private static func run(_ input: Data, _ call: (UnsafeMutablePointer<DATA_BLOB>, UnsafeMutablePointer<DATA_BLOB>) -> Bool) -> Data? {
        var bytes = [UInt8](input), output = DATA_BLOB()
        let succeeded = bytes.withUnsafeMutableBufferPointer { buffer in
            var blob = DATA_BLOB(cbData: DWORD(buffer.count), pbData: buffer.baseAddress)
            return call(&blob, &output)
        }
        guard succeeded, let data = output.pbData else { return nil }
        defer { LocalFree(data) }
        return Data(bytes: data, count: Int(output.cbData))
    }
}
