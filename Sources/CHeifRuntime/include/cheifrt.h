#ifndef CHEIFRT_H
#define CHEIFRT_H
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Loads libheif from `library_path` (UTF-8, full path), or by its usual names when NULL. 1 when it can
/// decode; else 0 with the reason in `error`. Call once, before the first decode.
int cheifrt_open(const char *library_path, char *error, int error_size);

/// 1 once `cheifrt_open` succeeded.
int cheifrt_available(void);

/// The primary picture of a HEIF file as stored (its crop applied, not its rotation or mirroring), as
/// RGBA rows without padding. 0 on success; the caller frees `*rgba` with `cheifrt_free`.
/// `*missing_reference` is 1 when libheif refused the file for an item it references but lacks.
int cheifrt_decode(const void *bytes, size_t length, int *width, int *height, unsigned char **rgba, int *missing_reference);

void cheifrt_free(unsigned char *rgba);

#ifdef __cplusplus
}
#endif
#endif
