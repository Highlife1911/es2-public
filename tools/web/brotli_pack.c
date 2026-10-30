/* brotli_pack: the site builder's compressor (docs/web_build.md sections 8.2 and 17).
 *
 *   brotli_pack -c <quality> <input> <output>    the whole input as one Brotli stream
 *   brotli_pack -d <input> <output>              decompress one stream (for the tests)
 *
 * The stream is deterministic: a fixed quality, the window of WINDOW_BITS, generic mode. */
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <brotli/decode.h>
#include <brotli/encode.h>

/* The largest standard window (16 MiB); the decoder in vfs.wasm needs no large-window mode. */
#define WINDOW_BITS 24

static unsigned char *read_file(const char *path, size_t *size)
{
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    long n = -1;
    if (fseek(f, 0, SEEK_END) == 0) n = ftell(f);
    unsigned char *data = NULL;
    if (n >= 0 && n <= 0x7fffffffL && fseek(f, 0, SEEK_SET) == 0) {
        data = malloc(n ? (size_t)n : 1);
        if (data && fread(data, 1, (size_t)n, f) != (size_t)n) {
            free(data);
            data = NULL;
        }
    }
    fclose(f);
    if (data) *size = (size_t)n;
    return data;
}

static int write_file(const char *path, const void *data, size_t size)
{
    FILE *f = fopen(path, "wb");
    if (!f) return 0;
    int ok = fwrite(data, 1, size, f) == size;
    return fclose(f) == 0 && ok;
}

static int compress_file(int quality, const char *input, const char *output)
{
    size_t size = 0;
    unsigned char *src = read_file(input, &size);
    if (!src) {
        fprintf(stderr, "brotli_pack: cannot read %s\n", input);
        return 1;
    }
    size_t bound = BrotliEncoderMaxCompressedSize(size);
    if (!bound) bound = size + 1024;
    unsigned char *dst = malloc(bound);
    size_t got = bound;
    int ok = dst && BrotliEncoderCompress(quality, WINDOW_BITS, BROTLI_MODE_GENERIC, size, src, &got, dst) &&
             write_file(output, dst, got);
    if (ok) printf("brotli_pack: %zu bytes into %zu at quality %d\n", size, got, quality);
    else fprintf(stderr, "brotli_pack: cannot compress %s into %s\n", input, output);
    free(dst);
    free(src);
    return ok ? 0 : 1;
}

static int decompress_file(const char *input, const char *output)
{
    size_t size = 0;
    unsigned char *src = read_file(input, &size);
    BrotliDecoderState *state = src ? BrotliDecoderCreateInstance(NULL, NULL, NULL) : NULL;
    size_t capacity = 1u << 20, total = 0;
    unsigned char *dst = state ? malloc(capacity) : NULL;
    const uint8_t *next_in = src;
    size_t avail_in = size;
    BrotliDecoderResult result = BROTLI_DECODER_RESULT_ERROR;
    while (dst) {
        uint8_t *next_out = dst + total;
        size_t avail_out = capacity - total;
        result = BrotliDecoderDecompressStream(state, &avail_in, &next_in, &avail_out, &next_out, NULL);
        total = capacity - avail_out;
        if (result != BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT) break;
        unsigned char *grown = capacity <= 0x3fffffffu ? realloc(dst, capacity * 2) : NULL;
        if (!grown) {
            free(dst);
            dst = NULL;
            break;
        }
        dst = grown;
        capacity *= 2;
    }
    int ok = dst && result == BROTLI_DECODER_RESULT_SUCCESS && avail_in == 0 && write_file(output, dst, total);
    if (!ok) fprintf(stderr, "brotli_pack: cannot decompress %s\n", input);
    if (state) BrotliDecoderDestroyInstance(state);
    free(dst);
    free(src);
    return ok ? 0 : 1;
}

int main(int argc, char **argv)
{
    if (argc == 5 && strcmp(argv[1], "-c") == 0) {
        char *end;
        long quality = strtol(argv[2], &end, 10);
        if (*end || quality < BROTLI_MIN_QUALITY || quality > BROTLI_MAX_QUALITY) {
            fprintf(stderr, "brotli_pack: bad quality %s\n", argv[2]);
            return 2;
        }
        return compress_file((int)quality, argv[3], argv[4]);
    }
    if (argc == 4 && strcmp(argv[1], "-d") == 0) return decompress_file(argv[2], argv[3]);
    fprintf(stderr, "usage: brotli_pack -c <quality> <input> <output> | brotli_pack -d <input> <output>\n");
    return 2;
}
