#ifndef CTESS_H
#define CTESS_H
#ifdef __cplusplus
extern "C" {
#endif

/// One line Tesseract read: UTF-8 text (free with ctess_free_lines), confidence 0-100, pixel box.
typedef struct {
    char *text;
    float confidence;
    int left, top, right, bottom;
} ctess_line;

/// 1 when the system Tesseract (libtesseract.so.5 or .4) could be loaded, else 0. Loading happens
/// once, at run time, so building needs no Tesseract install.
int ctess_available(void);

/// Languages with trained data on this machine, comma-separated, into `out`; returns their count or -1.
int ctess_languages(char *out, int out_size);

/// Reads RGBA pixels with `languages` ("kor+eng"). Returns the number of lines (and the lines in
/// `lines`, to free with ctess_free_lines), or -1.
int ctess_recognize(const unsigned char *rgba, int width, int height, const char *languages, ctess_line **lines);

void ctess_free_lines(ctess_line *lines, int count);

#ifdef __cplusplus
}
#endif
#endif
