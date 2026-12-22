#include "Core/NeteaseCrypto.h"

#include <windows.h>
#include <bcrypt.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <random>
#include <vector>

namespace pm {

namespace {

constexpr uint8_t kIv[16] = {
    '0', '1', '0', '2', '0', '3', '0', '4', '0', '5', '0', '6', '0', '7', '0', '8'};
constexpr uint8_t kPresetKey[16] = {
    '0', 'C', 'o', 'J', 'U', 'm', '6', 'Q', 'y', 'w', '8', 'W', '8', 'j', 'u', 'd'};
constexpr char kBase62[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
constexpr char kBase64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
constexpr char kHex[] = "0123456789abcdef";

constexpr uint8_t kRsaExp[3] = {0x01, 0x00, 0x01};
constexpr uint8_t kRsaModulus[128] = {
    0xe0, 0xb5, 0x09, 0xf6, 0x25, 0x9d, 0xf8, 0x64, 0x2d, 0xbc, 0x35, 0x66, 0x29, 0x01, 0x47, 0x7d,
    0xf2, 0x26, 0x77, 0xec, 0x15, 0x2b, 0x5f, 0xf6, 0x8a, 0xce, 0x61, 0x5b, 0xb7, 0xb7, 0x25, 0x15,
    0x2b, 0x3a, 0xb1, 0x7a, 0x87, 0x6a, 0xea, 0x8a, 0x5a, 0xa7, 0x6d, 0x2e, 0x41, 0x76, 0x29, 0xec,
    0x4e, 0xe3, 0x41, 0xf5, 0x61, 0x35, 0xfc, 0xcf, 0x69, 0x52, 0x80, 0x10, 0x4e, 0x03, 0x12, 0xec,
    0xbd, 0xa9, 0x25, 0x57, 0xc9, 0x38, 0x70, 0x11, 0x4a, 0xf6, 0xc9, 0xd0, 0x5c, 0x4f, 0x7f, 0x0c,
    0x36, 0x85, 0xb7, 0xa4, 0x6b, 0xee, 0x25, 0x59, 0x32, 0x57, 0x5c, 0xce, 0x10, 0xb4, 0x24, 0xd8,
    0x13, 0xcf, 0xe4, 0x87, 0x5d, 0x3e, 0x82, 0x04, 0x7b, 0x97, 0xdd, 0xef, 0x52, 0x74, 0x1d, 0x54,
    0x6b, 0x8e, 0x28, 0x9d, 0xc6, 0x93, 0x5b, 0x3e, 0xce, 0x04, 0x62, 0xdb, 0x0a, 0x22, 0xb8, 0xe7,
};

struct CryptoHandles {
  BCRYPT_ALG_HANDLE aesAlg = nullptr;
  BCRYPT_ALG_HANDLE rsaAlg = nullptr;
  BCRYPT_KEY_HANDLE rsaKey = nullptr;

  CryptoHandles() {
    BCryptOpenAlgorithmProvider(&aesAlg, BCRYPT_AES_ALGORITHM, nullptr, 0);
    BCryptSetProperty(
        aesAlg,
        BCRYPT_CHAINING_MODE,
        reinterpret_cast<PUCHAR>(const_cast<wchar_t*>(BCRYPT_CHAIN_MODE_CBC)),
        sizeof(BCRYPT_CHAIN_MODE_CBC),
        0);

    BCryptOpenAlgorithmProvider(&rsaAlg, BCRYPT_RSA_ALGORITHM, nullptr, 0);
    std::vector<uint8_t> blob(sizeof(BCRYPT_RSAKEY_BLOB) + sizeof(kRsaExp) + sizeof(kRsaModulus));
    auto* hdr = reinterpret_cast<BCRYPT_RSAKEY_BLOB*>(blob.data());
    hdr->Magic = BCRYPT_RSAPUBLIC_MAGIC;
    hdr->BitLength = 1024;
    hdr->cbPublicExp = sizeof(kRsaExp);
    hdr->cbModulus = sizeof(kRsaModulus);
    hdr->cbPrime1 = 0;
    hdr->cbPrime2 = 0;
    uint8_t* dst = blob.data() + sizeof(BCRYPT_RSAKEY_BLOB);
    std::memcpy(dst, kRsaExp, sizeof(kRsaExp));
    std::memcpy(dst + sizeof(kRsaExp), kRsaModulus, sizeof(kRsaModulus));
    BCryptImportKeyPair(
        rsaAlg,
        nullptr,
        BCRYPT_RSAPUBLIC_BLOB,
        &rsaKey,
        blob.data(),
        static_cast<ULONG>(blob.size()),
        0);
  }

  ~CryptoHandles() {
    if (rsaKey) BCryptDestroyKey(rsaKey);
    if (rsaAlg) BCryptCloseAlgorithmProvider(rsaAlg, 0);
    if (aesAlg) BCryptCloseAlgorithmProvider(aesAlg, 0);
  }
};

CryptoHandles& handles() {
  static CryptoHandles h;
  return h;
}

std::string base64Encode(const uint8_t* data, size_t len) {
  std::string out;
  out.reserve(((len + 2) / 3) * 4);
  for (size_t i = 0; i < len; i += 3) {
    uint32_t v = static_cast<uint32_t>(data[i]) << 16;
    if (i + 1 < len) v |= static_cast<uint32_t>(data[i + 1]) << 8;
    if (i + 2 < len) v |= static_cast<uint32_t>(data[i + 2]);
    out.push_back(kBase64[(v >> 18) & 0x3F]);
    out.push_back(kBase64[(v >> 12) & 0x3F]);
    out.push_back(i + 1 < len ? kBase64[(v >> 6) & 0x3F] : '=');
    out.push_back(i + 2 < len ? kBase64[v & 0x3F] : '=');
  }
  return out;
}

std::vector<uint8_t> aesCbcEncrypt(const uint8_t* plain, size_t plainLen, const uint8_t key[16]) {
  auto& h = handles();
  BCRYPT_KEY_HANDLE keyHandle = nullptr;
  BCryptGenerateSymmetricKey(
      h.aesAlg,
      &keyHandle,
      nullptr,
      0,
      const_cast<PUCHAR>(key),
      16,
      0);

  uint8_t ivCopy[16];
  std::memcpy(ivCopy, kIv, 16);

  ULONG cipherLen = 0;
  BCryptEncrypt(
      keyHandle,
      const_cast<PUCHAR>(plain),
      static_cast<ULONG>(plainLen),
      nullptr,
      ivCopy,
      16,
      nullptr,
      0,
      &cipherLen,
      BCRYPT_BLOCK_PADDING);

  std::vector<uint8_t> cipher(cipherLen);
  std::memcpy(ivCopy, kIv, 16);
  ULONG written = 0;
  BCryptEncrypt(
      keyHandle,
      const_cast<PUCHAR>(plain),
      static_cast<ULONG>(plainLen),
      nullptr,
      ivCopy,
      16,
      cipher.data(),
      cipherLen,
      &written,
      BCRYPT_BLOCK_PADDING);

  BCryptDestroyKey(keyHandle);
  cipher.resize(written);
  return cipher;
}

std::string rsaRawEncryptHex(const uint8_t reversedSecret[16]) {
  auto& h = handles();
  std::array<uint8_t, 128> padded{};
  std::memcpy(padded.data() + (128 - 16), reversedSecret, 16);

  std::array<uint8_t, 128> encrypted{};
  ULONG outLen = 0;
  BCryptEncrypt(
      h.rsaKey,
      padded.data(),
      static_cast<ULONG>(padded.size()),
      nullptr,
      nullptr,
      0,
      encrypted.data(),
      static_cast<ULONG>(encrypted.size()),
      &outLen,
      BCRYPT_PAD_NONE);

  std::string hex;
  hex.reserve(outLen * 2);
  for (ULONG i = 0; i < outLen; ++i) {
    hex.push_back(kHex[encrypted[i] >> 4]);
    hex.push_back(kHex[encrypted[i] & 0x0F]);
  }
  return hex;
}

}  // namespace

WeapiPayload NeteaseCrypto::weapi(const Json& payload) {
  std::string jsonStr = payload.dump();
  auto firstCipher = aesCbcEncrypt(
      reinterpret_cast<const uint8_t*>(jsonStr.data()),
      jsonStr.size(),
      kPresetKey);
  std::string firstB64 = base64Encode(firstCipher.data(), firstCipher.size());

  uint8_t secret[16];
  thread_local std::mt19937 rng{std::random_device{}()};
  std::uniform_int_distribution<int> dist(0, 61);
  for (int i = 0; i < 16; ++i) {
    secret[i] = static_cast<uint8_t>(kBase62[dist(rng)]);
  }

  auto secondCipher = aesCbcEncrypt(
      reinterpret_cast<const uint8_t*>(firstB64.data()),
      firstB64.size(),
      secret);
  std::string params = base64Encode(secondCipher.data(), secondCipher.size());

  uint8_t reversed[16];
  for (int i = 0; i < 16; ++i) reversed[i] = secret[15 - i];
  std::string encSecKey = rsaRawEncryptHex(reversed);

  return {std::move(params), std::move(encSecKey)};
}

}  // namespace pm
