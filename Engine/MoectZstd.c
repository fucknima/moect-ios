//
//  MoectZstd.c
//  Moect
//

#include "MoectZstd.h"
#include <stdlib.h>
#include <string.h>
#include <CommonCrypto/CommonCrypto.h>
#include <zlib.h>
#include "zstd.h"

int MoectZstdDecompress(const uint8_t *src, size_t srcLen,
                        const uint8_t *dict, size_t dictLen,
                        uint8_t **out, size_t *outLen) {
    if (!src || srcLen == 0 || !out || !outLen) return -1;
    *out = NULL;
    *outLen = 0;

    ZSTD_DStream *ds = ZSTD_createDStream();
    if (!ds) return -2;
    if (dict && dictLen > 0) {
        size_t lr = ZSTD_DCtx_loadDictionary(ds, dict, dictLen);
        if (ZSTD_isError(lr)) {
            ZSTD_freeDStream(ds);
            return -3;
        }
    }

    size_t cap = 64 * 1024;
    if (srcLen * 2 > cap) cap = srcLen * 2;
    uint8_t *buf = (uint8_t *)malloc(cap);
    if (!buf) {
        ZSTD_freeDStream(ds);
        return -4;
    }

    size_t total = 0;
    size_t frames = 0;
    int done = 0;
    const size_t limit = 64u * 1024u * 1024u; // 64 MB is plenty for a message body
    ZSTD_inBuffer in = { src, srcLen, 0 };

    while (!done) {
        if (cap - total < 4096) {
            if (cap >= limit) { free(buf); ZSTD_freeDStream(ds); return -6; }
            size_t newCap = cap * 2;
            if (newCap > limit) newCap = limit;
            uint8_t *nb = (uint8_t *)realloc(buf, newCap);
            if (!nb) { free(buf); ZSTD_freeDStream(ds); return -4; }
            buf = nb;
            cap = newCap;
        }
        ZSTD_outBuffer ob = { buf + total, cap - total, 0 };
        size_t r = ZSTD_decompressStream(ds, &ob, &in);
        if (ZSTD_isError(r)) {
            free(buf);
            ZSTD_freeDStream(ds);
            return -5;
        }
        total += ob.pos;
        if (r == 0) {
            frames++;
            if (in.pos >= in.size) done = 1;
        } else if (in.pos >= in.size && ob.pos == 0) {
            // Input exhausted in the middle of a frame.
            free(buf);
            ZSTD_freeDStream(ds);
            return -7;
        }
    }
    ZSTD_freeDStream(ds);
    if (total == 0 || frames == 0) {
        free(buf);
        return -8;
    }
    *out = buf;
    *outLen = total;
    return 0;
}

int MoectAES256CBCDecrypt(const uint8_t *src, size_t srcLen,
                          const uint8_t *key, const uint8_t *iv,
                          uint8_t **out, size_t *outLen) {
    if (!src || srcLen == 0 || !key || !iv || !out || !outLen) return -1;
    if (srcLen % kCCBlockSizeAES128 != 0) return -1;
    size_t outCap = srcLen + kCCBlockSizeAES128;
    uint8_t *buf = (uint8_t *)malloc(outCap);
    if (!buf) return -2;
    size_t moved = 0;
    CCCryptorStatus st = CCCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
                                 key, kCCKeySizeAES256, iv,
                                 src, srcLen, buf, outCap, &moved);
    if (st != kCCSuccess) {
        free(buf);
        return -3;
    }
    *out = buf;
    *outLen = moved;
    return 0;
}

uint32_t MoectCRC32(uint32_t crc, const uint8_t *buf, size_t len) {
    if (!buf || len == 0) return crc;
    return (uint32_t)crc32((uLong)crc, (const Bytef *)buf, (uInt)len);
}
