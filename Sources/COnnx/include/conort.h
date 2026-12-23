#ifndef CONORT_H
#define CONORT_H

#ifdef __cplusplus
extern "C" {
#endif

/// One image model loaded with ONNX Runtime. The runtime library is found at run time
/// (onnxruntime.dll on Windows, libonnxruntime.so.1 on Linux), so nothing links against it.
typedef struct conort_model conort_model;

/// Loads `model_path` (UTF-8). `library_path` may be NULL for the system's search order.
/// On failure returns NULL and writes a message into `error` (at most `error_size` bytes).
conort_model *conort_open(const char *library_path, const char *model_path, char *error, int error_size);

/// Runs the model on one picture as planar floats (1 x 3 x height x width). Writes the image's
/// vector (the first token when the model gives one per token) into `out` and returns its length,
/// or -1. Safe to call from several threads at once.
int conort_embed(conort_model *model, const float *pixels, int height, int width, float *out, int out_size);

void conort_close(conort_model *model);

#ifdef __cplusplus
}
#endif
#endif
