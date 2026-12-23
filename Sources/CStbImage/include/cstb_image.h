#ifndef CSTB_IMAGE_H
#define CSTB_IMAGE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Decodes a JPEG, PNG, BMP or GIF (first frame) to 8-bit RGBA. Free the result with `cstb_free`.
unsigned char *cstb_decode_rgba(const unsigned char *bytes, int length, int *width, int *height);

/// A baseline or progressive JPEG (YCbCr or grey) decoded at a quarter of its size, RGBA, rounded up. NULL for anything else
/// or on failure: decode in full then. Free with `cstb_free`.
unsigned char *cstb_decode_jpeg_quarter(const unsigned char *bytes, int length, int *width, int *height);

/// Only the size, without decoding the pixels. 1 when the header was read.
int cstb_info(const unsigned char *bytes, int length, int *width, int *height);

/// Resizes 8-bit sRGB RGBA pixels into `output` (`output_width` x `output_height`). 1 on success.
int cstb_resize_rgba(const unsigned char *input, int width, int height,
                     unsigned char *output, int output_width, int output_height);

/// Encodes 8-bit RGBA (alpha ignored) as a baseline JPEG at `quality` (1-100). Free with `cstb_free`.
unsigned char *cstb_encode_jpeg(const unsigned char *rgba, int width, int height, int quality, size_t *length);

void cstb_free(void *pointer);

#ifdef __cplusplus
}
#endif

#endif
