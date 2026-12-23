#ifndef CWIC_H
#define CWIC_H

#include <stddef.h>

/// Decodes the first frame of image bytes with Windows Imaging Component (WIC) to
/// 8-bit RGBA, as stored (EXIF orientation not applied). When `max_pixel_size` > 0
/// the codec may return a smaller picture whose longer side is still at least that.
/// Returns NULL when no installed codec reads the bytes. Free with `cwic_free`.
unsigned char *cwic_decode_rgba(const unsigned char *bytes, size_t length, int max_pixel_size,
                                int *width, int *height);

/// Encodes 8-bit RGBA (alpha ignored) as a JPEG at `quality` (1-100) with WIC's own encoder. NULL on failure: the caller
/// encodes another way. Free with `cwic_free`.
unsigned char *cwic_encode_jpeg(const unsigned char *rgba, int width, int height, int quality, size_t *length);

void cwic_free(void *pointer);

#endif
