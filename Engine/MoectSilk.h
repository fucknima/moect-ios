//
//  MoectSilk.h
//  Moect
//
//  SILK v3 (.aud) decoder shim over the bundled Skype/Tencent SILK SDK.
//

#ifndef MoectSilk_h
#define MoectSilk_h

#include <stddef.h>
#include <stdint.h>

/// Decodes a WeChat .aud file (0x02-prefixed or raw SILK v3) to 24 kHz mono
/// 16-bit PCM. On success returns 0 and hands back a malloc'ed sample buffer
/// (*outPCM) with *outSamples samples. Free with MoectSilkFree().
int MoectSilkDecodeFile(const char *path, int16_t **outPCM, size_t *outSamples, int32_t *outSampleRate);

void MoectSilkFree(void *pointer);

#endif /* MoectSilk_h */
