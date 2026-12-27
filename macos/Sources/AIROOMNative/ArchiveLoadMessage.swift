import AIROOMCore
import AIROOMWording
import CryptoKit
import Foundation

/// Interpret errors at the Mac boundary. A decoding error also occurs for
/// legacy, unencrypted JSON, so it does not imply a Keychain problem.
struct ArchiveLoadMessage: BilingualPresentation {
    let language: InterfaceLanguage

    func text(_ error: any Error) -> String {
        switch error {
        case is DecodingError:
            return pick("已讀取本機存檔，但無法解析內容，已停止寫入。存檔可能由較新版本建立。請更新 AI Room 或從備份還原。",
                        "AI Room opened the local archive but could not read its contents. Saving stopped. A newer version may have created this file. Update AI Room or restore from a backup.")
        case StateProtectionError.invalidCiphertext, CryptoKitError.incorrectParameterSize:
            return pick("本機存檔不完整或加密格式無法辨識，已停止寫入。請保留原檔並從備份還原。",
                        "The local archive is incomplete or its encryption format is unrecognized. Saving stopped. Keep the original and restore from a backup.")
        case CryptoKitError.authenticationFailure:
            // Authentication failure cannot distinguish a different key from damaged data.
            return pick("無法解密本機資料，已停止寫入。金鑰可能不符，或存檔已損壞。請確認原有鑰匙圈可用，或從備份還原。",
                        "Could not decrypt local data. Saving stopped. The key may not match or the archive may be damaged. Check access to the original keychain or restore from a backup.")
        case is StateProtectionError, is CryptoKitError:
            return pick("無法解密本機資料，已停止寫入。", "Could not decrypt local data. Saving stopped. ") + failure(error)
        default:
            return pick("無法開啟本機存檔，已停止寫入。", "Could not open the local archive. Saving stopped. ") + failure(error)
        }
    }
}
