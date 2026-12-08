import CommonCrypto
import Foundation
import Security

enum NeteaseCrypto {
  private static let iv = Data("0102030405060708".utf8)
  private static let presetKey = Data("0CoJUm6Qyw8W8jud".utf8)
  private static let base62 = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
  private static let rsaPublicKeyDER: Data = {
    let b64 =
      "MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDgtQn2JZ34ZC28NWYpAUd98iZ37BUrX/aKzmFbt7clFSs6sXqHauqKWqdtLkF2KexO40H1YTX8z2lSgBBOAxLsvaklV8k4cBFK9snQXE9/DDaFt6Rr7iVZMldczhC0JNgTz+SHXT6CBHuX3e9SdB1Ua44oncaTWz7OBGLbCiK45wIDAQAB"
    return Data(base64Encoded: b64)!
  }()

  private static let rsaPublicKey: SecKey = {
    let attrs: [String: Any] = [
      kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
      kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
      kSecAttrKeySizeInBits as String: 1024
    ]
    var err: Unmanaged<CFError>?
    guard let key = SecKeyCreateWithData(rsaPublicKeyDER as CFData, attrs as CFDictionary, &err) else {
      fatalError("Failed to create NetEase RSA public key: \(String(describing: err?.takeRetainedValue()))")
    }
    return key
  }()

  private static func aesCBCEncrypt(_ plain: Data, key: Data) -> Data {
    let outLength = plain.count + kCCBlockSizeAES128
    var outBytes = [UInt8](repeating: 0, count: outLength)
    var numBytesEncrypted = 0

    let status = plain.withUnsafeBytes { plainPtr in
      key.withUnsafeBytes { keyPtr in
        iv.withUnsafeBytes { ivPtr in
          CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding),
            keyPtr.baseAddress,
            key.count,
            ivPtr.baseAddress,
            plainPtr.baseAddress,
            plain.count,
            &outBytes,
            outLength,
            &numBytesEncrypted
          )
        }
      }
    }
    precondition(status == kCCSuccess, "AES encryption failed: \(status)")
    return Data(outBytes.prefix(numBytesEncrypted))
  }

  private static func rsaRawEncryptHex(_ reversedSecret: Data) -> String {
    // 1024-bit RSA raw block: left-pad with zero bytes to 128 bytes
    let blockSize = SecKeyGetBlockSize(rsaPublicKey)
    var padded = Data(repeating: 0, count: max(0, blockSize - reversedSecret.count))
    padded.append(reversedSecret)

    var err: Unmanaged<CFError>?
    guard let encrypted = SecKeyCreateEncryptedData(rsaPublicKey, .rsaEncryptionRaw, padded as CFData, &err) as Data? else {
      fatalError("RSA encryption failed: \(String(describing: err?.takeRetainedValue()))")
    }
    return encrypted.map { String(format: "%02x", $0) }.joined()
  }

  static func weapi(_ payload: [String: Any]) -> (params: String, encSecKey: String) {
    let jsonData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    let firstPass = aesCBCEncrypt(jsonData, key: presetKey).base64EncodedData()

    var secretChars = [Character]()
    secretChars.reserveCapacity(16)
    for _ in 0..<16 {
      secretChars.append(base62[Int.random(in: 0..<base62.count)])
    }
    let secretKey = Data(String(secretChars).utf8)
    let secondPass = aesCBCEncrypt(firstPass, key: secretKey).base64EncodedString()
    let reversedSecret = Data(String(secretChars.reversed()).utf8)
    let encSecKey = rsaRawEncryptHex(reversedSecret)
    return (secondPass, encSecKey)
  }
}
