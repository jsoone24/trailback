#include "cturbojpeg.h"
#if defined(__linux__)
#include <dlfcn.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* The few TurboJPEG calls used (turbojpeg.h, the API every version from 1.5 to 3.x keeps), resolved at run time so
   the program runs without the library and uses the copy the system or the package provides. */
typedef void *tjhandle;
typedef struct { int num; int denom; } tjscalingfactor;
enum { TJPF_RGBA = 7, TJSAMP_420 = 2, TJCS_CMYK = 3, TJCS_YCCK = 4 };

static struct {
    tjhandle (*init_decompress)(void);
    int (*header)(tjhandle, const unsigned char *, unsigned long, int *, int *, int *, int *);
    int (*decompress)(tjhandle, const unsigned char *, unsigned long, unsigned char *, int, int, int, int, int);
    tjhandle (*init_compress)(void);
    int (*compress)(tjhandle, const unsigned char *, int, int, int, int, unsigned char **, unsigned long *, int, int, int);
    int (*destroy)(tjhandle);
    void (*free_buffer)(unsigned char *);
    tjscalingfactor *(*scaling)(int *);
    int loaded; /* 0 not tried, 1 ready, -1 missing */
} tj;

static int load(void) {
    if (tj.loaded) return tj.loaded > 0;
    void *lib = dlopen("libturbojpeg.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!lib) lib = dlopen("libturbojpeg.so", RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        /* The copy the packages carry: <prefix>/lib/Trailback/lib beside <prefix>/bin (deb, rpm), or inside the AppImage. */
        char exe[PATH_MAX];
        ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
        if (n > 0) {
            exe[n] = 0;
            char *slash = strrchr(exe, '/');
            if (slash) *slash = 0;
            static const char *relative[] = {"%s/libturbojpeg.so.0", "%s/../lib/Trailback/lib/libturbojpeg.so.0", "%s/../lib/libturbojpeg.so.0"};
            for (int i = 0; !lib && i < 3; i++) {
                char path[PATH_MAX + 64];
                snprintf(path, sizeof(path), relative[i], exe);
                lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
            }
        }
    }
    if (lib) {
        tj.init_decompress = (tjhandle (*)(void))dlsym(lib, "tjInitDecompress");
        tj.header = (int (*)(tjhandle, const unsigned char *, unsigned long, int *, int *, int *, int *))dlsym(lib, "tjDecompressHeader3");
        tj.decompress = (int (*)(tjhandle, const unsigned char *, unsigned long, unsigned char *, int, int, int, int, int))dlsym(lib, "tjDecompress2");
        tj.init_compress = (tjhandle (*)(void))dlsym(lib, "tjInitCompress");
        tj.compress = (int (*)(tjhandle, const unsigned char *, int, int, int, int, unsigned char **, unsigned long *, int, int, int))dlsym(lib, "tjCompress2");
        tj.destroy = (int (*)(tjhandle))dlsym(lib, "tjDestroy");
        tj.free_buffer = (void (*)(unsigned char *))dlsym(lib, "tjFree");
        tj.scaling = (tjscalingfactor *(*)(int *))dlsym(lib, "tjGetScalingFactors");
    }
    tj.loaded = (lib && tj.init_decompress && tj.header && tj.decompress && tj.init_compress && tj.compress && tj.destroy && tj.free_buffer && tj.scaling) ? 1 : -1;
    return tj.loaded > 0;
}

int cturbo_available(void) { return load(); }

static int scaled(int value, tjscalingfactor f) { return (value * f.num + f.denom - 1) / f.denom; }

unsigned char *cturbo_decode_rgba(const unsigned char *bytes, size_t length, int max_pixel_size, int *width, int *height) {
    if (!bytes || !length || length > 0x7FFFFFFF || !width || !height || !load()) return NULL;
    tjhandle h = tj.init_decompress();
    if (!h) return NULL;
    unsigned char *pixels = NULL;
    int w = 0, hh = 0, subsamp = 0, cs = 0;
    if (tj.header(h, bytes, (unsigned long)length, &w, &hh, &subsamp, &cs) != 0 || w <= 0 || hh <= 0 || cs == TJCS_CMYK || cs == TJCS_YCCK) goto done;
    int ow = w, oh = hh;
    if (max_pixel_size > 0) {
        int count = 0;
        tjscalingfactor *factors = tj.scaling(&count);
        int longest = w > hh ? w : hh, best = longest;
        for (int i = 0; factors && i < count; i++) {
            if (factors[i].num >= factors[i].denom) continue;
            int s = scaled(longest, factors[i]);
            if (s >= max_pixel_size && s < best) { best = s; ow = scaled(w, factors[i]); oh = scaled(hh, factors[i]); }
        }
    }
    if ((size_t)ow * oh > (size_t)0x7FFFFFFF / 4) goto done;
    pixels = (unsigned char *)malloc((size_t)ow * oh * 4);
    if (!pixels) goto done;
    if (tj.decompress(h, bytes, (unsigned long)length, pixels, ow, 0, oh, TJPF_RGBA, 0) != 0) { free(pixels); pixels = NULL; goto done; }
    *width = ow; *height = oh;
done:
    tj.destroy(h);
    return pixels;
}

unsigned char *cturbo_encode_jpeg(const unsigned char *rgba, int width, int height, int quality, size_t *length) {
    if (!rgba || width <= 0 || height <= 0 || !length || !load()) return NULL;
    tjhandle h = tj.init_compress();
    if (!h) return NULL;
    unsigned char *out = NULL;
    unsigned long size = 0;
    int failed = tj.compress(h, rgba, width, 0, height, TJPF_RGBA, &out, &size, TJSAMP_420, quality, 0);
    tj.destroy(h);
    if (failed || !out) { if (out) tj.free_buffer(out); return NULL; }
    *length = (size_t)size;
    return out;
}

void cturbo_free(void *pointer) { free(pointer); }
void cturbo_free_encoded(void *pointer) { if (pointer && load()) tj.free_buffer((unsigned char *)pointer); }

#else

int cturbo_available(void) { return 0; }
unsigned char *cturbo_decode_rgba(const unsigned char *b, size_t l, int m, int *w, int *h) { (void)b; (void)l; (void)m; (void)w; (void)h; return 0; }
unsigned char *cturbo_encode_jpeg(const unsigned char *r, int w, int h, int q, size_t *l) { (void)r; (void)w; (void)h; (void)q; (void)l; return 0; }
void cturbo_free(void *p) { (void)p; }
void cturbo_free_encoded(void *p) { (void)p; }

#endif
