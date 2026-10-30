/* The codec of vfs.wasm (docs/web_build.md section 8.2): gamefiles.br's one Brotli stream decoded
 * into a buffer of the content's length, then its SHA-256 compared with the manifest's. web/vfs.mjs
 * keeps the manifest, the overlay and the sparse files; this file only decodes and checks. */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include <brotli/decode.h>

#include "es2/formats/sha256.h"

enum {
    ES2V_OK = 0,
    ES2V_WRONG_SIZE = -2,
    ES2V_CORRUPT = -3,
    ES2V_WRONG_HASH = -4,
};

/* Decodes exactly one stream of `dst_size` bytes that ends with the input and checks it against
 * the 64 hex digits of `sha256_hex`. On any failure the destination is cleared, so no unchecked
 * byte survives. */
int es2v_part_decode(const void *src, size_t src_size, void *dst, size_t dst_size, const char *sha256_hex)
{
    int status = ES2V_CORRUPT;
    BrotliDecoderState *state = BrotliDecoderCreateInstance(NULL, NULL, NULL);
    if (state) {
        const uint8_t *next_in = src;
        size_t avail_in = src_size;
        uint8_t *next_out = dst;
        size_t avail_out = dst_size;
        BrotliDecoderResult result = BrotliDecoderDecompressStream(state, &avail_in, &next_in, &avail_out, &next_out, NULL);
        /* A stream longer than the content needs more output; a shorter one ends early. */
        if (result == BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT ||
            (result == BROTLI_DECODER_RESULT_SUCCESS && avail_out != 0)) {
            status = ES2V_WRONG_SIZE;
        } else if (result == BROTLI_DECODER_RESULT_SUCCESS && avail_in == 0) {
            status = ES2V_OK;
        }
        BrotliDecoderDestroyInstance(state);
    }
    if (status == ES2V_OK) {
        char hex[65];
        es2f_sha256_of(dst, dst_size, hex);
        if (memcmp(hex, sha256_hex, 64) != 0) status = ES2V_WRONG_HASH;
    }
    if (status != ES2V_OK && dst_size) memset(dst, 0, dst_size);
    return status;
}

/* SHA-256 of a buffer as 64 lowercase hex digits and a NUL, for overlay entries. */
void es2v_sha256(const void *data, size_t size, char hex[65])
{
    es2f_sha256_of(data, size, hex);
}
