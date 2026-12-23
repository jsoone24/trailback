#ifndef CTURBOJPEG_H
#define CTURBOJPEG_H

#include <stddef.h>

/// 1 when libturbojpeg could be loaded (Linux: libturbojpeg.so.0 or libturbojpeg.so, found at run time).
int cturbo_available(void);

/// Decodes a baseline or progressive JPEG to 8-bit RGBA, as stored (EXIF orientation not applied). When `max_pixel_size`
/// > 0 the inverse transform itself shrinks the picture (1/2, 1/4 or 1/8) while its longer side stays at least that.
/// NULL when the library is missing, or for a file it does not take (CMYK): the caller decodes it another way.
/// Free with `cturbo_free`.
unsigned char *cturbo_decode_rgba(const unsigned char *bytes, size_t length, int max_pixel_size, int *width, int *height);

/// Encodes 8-bit RGBA (alpha ignored) as a JPEG at `quality` (1-100), 4:2:0. NULL on failure. Free with `cturbo_free_encoded`.
unsigned char *cturbo_encode_jpeg(const unsigned char *rgba, int width, int height, int quality, size_t *length);

void cturbo_free(void *pointer);
void cturbo_free_encoded(void *pointer);

#endif
