//
//  MoectZstd.h
//  Moect
//
//  C shim over the bundled zstd decoder (dictionary + streaming support)
//  and CommonCrypto AES-256-CBC used to unwrap WeChat's MsgDict.zstd.
//

#ifndef MoectZstd_h
#define MoectZstd_h

#include <stddef.h>
#include <stdint.h>

/// Decompresses one or more concatenated zstd frames. `dict` may be NULL/0.
/// On success returns 0 and hands back a malloc'ed buffer (*out / *outLen).
/// Caller frees with free().
int MoectZstdDecompress(const uint8_t *src, size_t srcLen,
                        const uint8_t *dict, size_t dictLen,
                        uint8_t **out, size_t *outLen);

/// zlib crc32 (running value passed in like zlib's crc32()).
uint32_t MoectCRC32(uint32_t crc, const uint8_t *buf, size_t len);

/// AES-256-CBC decrypt with PKCS#7 padding; key must be 32 bytes, iv 16 bytes.
int MoectAES256CBCDecrypt(const uint8_t *src, size_t srcLen,
                          const uint8_t *key, const uint8_t *iv,
                          uint8_t **out, size_t *outLen);

#endif /* MoectZstd_h */
