#ifndef CWINOCR_H
#define CWINOCR_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// One line of recognised text. The box is in pixels of the given picture, origin top left.
typedef struct {
    char *text; /* UTF-8, owned by the result */
    double x, y, width, height;
} cwinocr_line;

/// The languages Windows OCR reads on this PC as BCP-47 tags separated by commas ("ko,en-US"),
/// written into `buffer`. Returns the length written, 0 when OCR is not available.
int cwinocr_languages(char *buffer, int capacity);

/// Recognises text in 8-bit RGBA pixels (upright, row by row from the top) with the OCR engine for
/// `language`. Returns the number of lines (0 when none) and sets `*lines`; -1 when the engine
/// could not run. Free with `cwinocr_free`.
int cwinocr_recognize(const unsigned char *rgba, int width, int height, const char *language, cwinocr_line **lines);

void cwinocr_free(cwinocr_line *lines, int count);

#ifdef __cplusplus
}
#endif

#endif
