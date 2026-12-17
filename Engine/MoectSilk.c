//
//  MoectSilk.c
//  Moect
//

#include "MoectSilk.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "SKP_Silk_SDK_API.h"

#define MOECT_SILK_SAMPLE_RATE 24000
#define MOECT_SILK_MAX_PACKET 2048
#define MOECT_SILK_MAX_OUT 9600

int MoectSilkDecodeFile(const char *path, int16_t **outPCM, size_t *outSamples, int32_t *outSampleRate) {
    if (!path || !outPCM || !outSamples) return -1;
    *outPCM = NULL;
    *outSamples = 0;
    if (outSampleRate) *outSampleRate = MOECT_SILK_SAMPLE_RATE;

    FILE *file = fopen(path, "rb");
    if (!file) return -2;

    // Header: 0x02 then "#!SILK_V3", or "#!SILK_V3" from byte 0.
    int first = fgetc(file);
    char header[16];
    if (first == 0x02) {
        if (fread(header, 1, 9, file) != 9 || memcmp(header, "#!SILK_V3", 9) != 0) {
            fclose(file);
            return -3;
        }
    } else if (first == '#') {
        if (fread(header, 1, 8, file) != 8 || memcmp(header, "!SILK_V3", 8) != 0) {
            fclose(file);
            return -3;
        }
    } else {
        // Unknown preamble: treat the file as raw length-prefixed packets.
        rewind(file);
    }

    int decSize = 0;
    if (SKP_Silk_SDK_Get_Decoder_Size(&decSize) != 0 || decSize <= 0) {
        fclose(file);
        return -4;
    }
    void *decoder = malloc((size_t)decSize);
    if (!decoder) {
        fclose(file);
        return -4;
    }
    if (SKP_Silk_SDK_InitDecoder(decoder) != 0) {
        free(decoder);
        fclose(file);
        return -5;
    }

    SKP_SILK_SDK_DecControlStruct control;
    memset(&control, 0, sizeof(control));
    control.API_sampleRate = MOECT_SILK_SAMPLE_RATE;
    control.framesPerPacket = 1;

    size_t capacity = (size_t)MOECT_SILK_SAMPLE_RATE * 4;
    int16_t *pcm = (int16_t *)malloc(capacity * sizeof(int16_t));
    if (!pcm) {
        free(decoder);
        fclose(file);
        return -6;
    }
    size_t total = 0;

    unsigned char payload[MOECT_SILK_MAX_PACKET];
    SKP_int16 out[MOECT_SILK_MAX_OUT];
    int failed = 0;

    while (1) {
        unsigned char sizeBytes[2];
        if (fread(sizeBytes, 1, 2, file) != 2) break;
        int nBytes = (int)sizeBytes[0] | ((int)sizeBytes[1] << 8);
        if (nBytes <= 0 || nBytes > MOECT_SILK_MAX_PACKET) break;
        if (fread(payload, 1, (size_t)nBytes, file) != (size_t)nBytes) break;

        int frames = 0;
        do {
            SKP_int16 len = 0;
            int ret = SKP_Silk_SDK_Decode(decoder, &control, 0, payload, nBytes, out, &len);
            if (ret != 0) {
                failed = 1;
                break;
            }
            if (len > 0) {
                if (total + (size_t)len > capacity) {
                    size_t next = capacity * 2;
                    while (next < total + (size_t)len) next *= 2;
                    int16_t *grown = (int16_t *)realloc(pcm, next * sizeof(int16_t));
                    if (!grown) {
                        free(pcm);
                        free(decoder);
                        fclose(file);
                        return -6;
                    }
                    pcm = grown;
                    capacity = next;
                }
                memcpy(pcm + total, out, (size_t)len * sizeof(int16_t));
                total += (size_t)len;
            }
            frames++;
        } while (control.moreInternalDecoderFrames && frames < 16);
        if (failed) break;
    }

    fclose(file);
    free(decoder);
    if (total == 0) {
        free(pcm);
        return -7;
    }
    *outPCM = pcm;
    *outSamples = total;
    if (outSampleRate) *outSampleRate = MOECT_SILK_SAMPLE_RATE;
    return 0;
}

void MoectSilkFree(void *pointer) {
    free(pointer);
}
