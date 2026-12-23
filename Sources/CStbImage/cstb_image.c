// The one translation unit that compiles the stb image headers (public domain / MIT, see the end of
// each header) and the few calls JourneyCore makes of them.

#include <stdlib.h>
#include <string.h>

#define STBI_NO_STDIO
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#define STB_IMAGE_IMPLEMENTATION
#include "stb_image.h"

#define STBIR_NO_SIMD_ON_UNALIGNED_PLATFORMS
#define STB_IMAGE_RESIZE_IMPLEMENTATION
#include "stb_image_resize2.h"

#define STBI_WRITE_NO_STDIO
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "stb_image_write.h"

#include "cstb_image.h"

unsigned char *cstb_decode_rgba(const unsigned char *bytes, int length, int *width, int *height) {
    int channels = 0;
    return stbi_load_from_memory(bytes, length, width, height, &channels, 4);
}

// A JPEG decoded at a quarter of its size: each 8x8 block of coefficients becomes 2x2 pixels (the lowest two
// frequencies in each direction), so the full-size inverse transform, chroma upsampling and colour conversion are skipped.
// For a thumbnail that is a good part of the time of a large photo. Only baseline and progressive YCbCr or grey files are
// done this way; anything else returns NULL and the caller decodes in full.
typedef struct { stbi__jpeg *z; unsigned char *small[4]; int sw[4]; int sh[4]; int failed; } cstb_quarter;
static _Thread_local cstb_quarter *cstb_quarter_state;

static unsigned char cstb_clamp8(float v) { return v < 0.f ? 0 : v > 255.f ? 255 : (unsigned char)(v + 0.5f); }

static void cstb_quarter_idct(stbi_uc *out, int out_stride, short d[64]) {
    cstb_quarter *q = cstb_quarter_state;
    stbi__jpeg *z = q->z;
    (void)out_stride;
    for (int k = 0; k < z->s->img_n && k < 4; k++) {
        stbi_uc *base = z->img_comp[k].data;
        if (!base) continue;
        ptrdiff_t off = out - base;
        if (off < 0 || off >= (ptrdiff_t)z->img_comp[k].w2 * z->img_comp[k].h2) continue;
        if (!q->small[k]) {
            q->sw[k] = z->img_comp[k].w2 / 4; q->sh[k] = z->img_comp[k].h2 / 4;
            q->small[k] = (unsigned char *)malloc((size_t)q->sw[k] * q->sh[k]);
            if (!q->small[k]) { q->failed = 1; return; }
        }
        int w2 = z->img_comp[k].w2, y0 = (int)(off / w2), x0 = (int)(off % w2);
        // Mean of the cosine basis over each half of the block: zero for the even frequencies above DC, antisymmetric
        // (left half positive, right half negative) for the odd ones. Every term that survives the halving is used, as the
        // reduced-size transforms of libjpeg do, so edges ring less than with the lowest frequencies alone.
        static const float mean[8] = {1.f, 0.6407f, 0.f, -0.2250f, 0.f, 0.1503f, 0.f, -0.1274f};
        float horizontal = 0.f, vertical = 0.f, both = 0.f;
        for (int u = 1; u < 8; u += 2) { horizontal += d[u] * mean[u]; vertical += d[u * 8] * mean[u]; }
        for (int v = 1; v < 8; v += 2) for (int u = 1; u < 8; u += 2) both += d[v * 8 + u] * mean[v] * mean[u];
        const float dc = d[0] * 0.125f, h = horizontal * 0.17678f, v = vertical * 0.17678f, hv = both * 0.25f;
        unsigned char *dst = q->small[k] + (size_t)(y0 / 4) * q->sw[k] + x0 / 4;
        dst[0] = cstb_clamp8(128.f + dc + h + v + hv);
        dst[1] = cstb_clamp8(128.f + dc - h + v - hv);
        dst[q->sw[k]] = cstb_clamp8(128.f + dc + h - v - hv);
        dst[q->sw[k] + 1] = cstb_clamp8(128.f + dc - h - v + hv);
        return;
    }
}

unsigned char *cstb_decode_jpeg_quarter(const unsigned char *bytes, int length, int *width, int *height) {
    stbi__context s;
    stbi__start_mem(&s, bytes, length);
    stbi__jpeg *z = (stbi__jpeg *)malloc(sizeof(stbi__jpeg));
    if (!z) return NULL;
    memset(z, 0, sizeof(stbi__jpeg));
    z->s = &s;
    stbi__setup_jpeg(z);
    z->idct_block_kernel = cstb_quarter_idct;
    cstb_quarter q;
    memset(&q, 0, sizeof(q));
    q.z = z;
    cstb_quarter_state = &q;
    unsigned char *result = NULL;
    z->s->img_n = 0;
    int ok = stbi__decode_jpeg_image(z) && !q.failed;
    cstb_quarter_state = NULL;
    int n = z->s->img_n;
    int is_rgb = n == 3 && (z->rgb == 3 || (z->app14_color_transform == 0 && !z->jfif));
    if (ok && (n == 1 || (n == 3 && !is_rgb)) && q.small[0] && (n == 1 || (q.small[1] && q.small[2]))) {
        int ow = (z->s->img_x + 3) / 4, oh = (z->s->img_y + 3) / 4;
        result = (unsigned char *)malloc((size_t)ow * oh * 4);
        if (result) {
            for (int y = 0; y < oh; y++) {
                for (int x = 0; x < ow; x++) {
                    unsigned char *px = result + ((size_t)y * ow + x) * 4;
                    float c[3];
                    for (int k = 0; k < n; k++) {
                        int cx = x * z->img_comp[k].h / z->img_h_max, cy = y * z->img_comp[k].v / z->img_v_max;
                        if (cx >= q.sw[k]) cx = q.sw[k] - 1;
                        if (cy >= q.sh[k]) cy = q.sh[k] - 1;
                        c[k] = q.small[k][(size_t)cy * q.sw[k] + cx];
                    }
                    if (n == 1) { px[0] = px[1] = px[2] = (unsigned char)c[0]; }
                    else {
                        px[0] = cstb_clamp8(c[0] + 1.402f * (c[2] - 128.f));
                        px[1] = cstb_clamp8(c[0] - 0.344136f * (c[1] - 128.f) - 0.714136f * (c[2] - 128.f));
                        px[2] = cstb_clamp8(c[0] + 1.772f * (c[1] - 128.f));
                    }
                    px[3] = 255;
                }
            }
            *width = ow; *height = oh;
        }
    }
    for (int k = 0; k < 4; k++) free(q.small[k]);
    stbi__cleanup_jpeg(z);
    free(z);
    return result;
}

int cstb_info(const unsigned char *bytes, int length, int *width, int *height) {
    int channels = 0;
    return stbi_info_from_memory(bytes, length, width, height, &channels);
}

// Resizes in the pixels' own (gamma) values, as ImageIO does, which is also the cheaper filter. A picture without transparency
// skips the alpha weighting: half the work again.
static int cstb_finish(const unsigned char *input, int width, int height, unsigned char *output, int output_width, int output_height) {
    size_t count = (size_t)width * height;
    int opaque = 1;
    for (size_t i = 0; i < count; i++) if (input[i * 4 + 3] != 255) { opaque = 0; break; }
    return stbir_resize_uint8_linear(input, width, height, 0, output, output_width, output_height, 0, opaque ? STBIR_4CHANNEL : STBIR_RGBA) != NULL;
}

int cstb_resize_rgba(const unsigned char *input, int width, int height,
                     unsigned char *output, int output_width, int output_height) {
    // A large photo shrunk to a thumbnail: average whole blocks of pixels first (a box filter, cheap), keeping at
    // least twice the output size in both directions, then let stb finish with its filter. The
    // finishing resize then handles a ninth of the pixels or fewer, which is most of the time of a thumbnail.
    int factor = width / (output_width * 2);
    int other = height / (output_height * 2);
    if (other < factor) factor = other;
    if (factor >= 2 && factor <= 64) {
        int small_w = width / factor, small_h = height / factor;
        unsigned char *small = (unsigned char *)malloc((size_t)small_w * small_h * 4);
        if (small) {
            unsigned int area = (unsigned int)(factor * factor);
            for (int y = 0; y < small_h; y++) {
                for (int x = 0; x < small_w; x++) {
                    unsigned int sum[4] = {0, 0, 0, 0};
                    for (int dy = 0; dy < factor; dy++) {
                        const unsigned char *row = input + ((size_t)(y * factor + dy) * width + (size_t)x * factor) * 4;
                        for (int dx = 0; dx < factor; dx++) {
                            sum[0] += row[dx * 4]; sum[1] += row[dx * 4 + 1]; sum[2] += row[dx * 4 + 2]; sum[3] += row[dx * 4 + 3];
                        }
                    }
                    unsigned char *out = small + ((size_t)y * small_w + x) * 4;
                    out[0] = (unsigned char)((sum[0] + area / 2) / area); out[1] = (unsigned char)((sum[1] + area / 2) / area);
                    out[2] = (unsigned char)((sum[2] + area / 2) / area); out[3] = (unsigned char)((sum[3] + area / 2) / area);
                }
            }
            int ok = cstb_finish(small, small_w, small_h, output, output_width, output_height);
            free(small);
            return ok;
        }
    }
    return cstb_finish(input, width, height, output, output_width, output_height);
}

typedef struct { unsigned char *data; size_t length; size_t capacity; int failed; } cstb_buffer;

static void cstb_append(void *context, void *data, int size) {
    cstb_buffer *buffer = (cstb_buffer *)context;
    if (buffer->failed || size <= 0) return;
    if (buffer->length + (size_t)size > buffer->capacity) {
        size_t capacity = buffer->capacity ? buffer->capacity * 2 : 65536;
        while (capacity < buffer->length + (size_t)size) capacity *= 2;
        unsigned char *grown = (unsigned char *)realloc(buffer->data, capacity);
        if (!grown) { buffer->failed = 1; return; }
        buffer->data = grown; buffer->capacity = capacity;
    }
    memcpy(buffer->data + buffer->length, data, (size_t)size);
    buffer->length += (size_t)size;
}

unsigned char *cstb_encode_jpeg(const unsigned char *rgba, int width, int height, int quality, size_t *length) {
    cstb_buffer buffer = {0};
    int written = stbi_write_jpg_to_func(cstb_append, &buffer, width, height, 4, rgba, quality);
    if (!written || buffer.failed) { free(buffer.data); *length = 0; return NULL; }
    *length = buffer.length;
    return buffer.data;
}

void cstb_free(void *pointer) { free(pointer); }
