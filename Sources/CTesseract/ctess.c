#include "ctess.h"
#if defined(__linux__)
#include <dirent.h>
#include <dlfcn.h>
#include <limits.h>
#include <unistd.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* The few Tesseract C API calls used here (tesseract/capi.h), resolved at run time. */
typedef void TessBaseAPI;
typedef void TessResultIterator;
typedef void TessPageIterator;
enum { RIL_TEXTLINE = 2 };

static struct {
    TessBaseAPI *(*create)(void);
    void (*destroy)(TessBaseAPI *);
    int (*init3)(TessBaseAPI *, const char *, const char *);
    void (*end)(TessBaseAPI *);
    void (*set_image)(TessBaseAPI *, const unsigned char *, int, int, int, int);
    int (*recognize)(TessBaseAPI *, void *);
    TessResultIterator *(*iterator)(TessBaseAPI *);
    void (*iterator_delete)(TessResultIterator *);
    TessPageIterator *(*page)(TessResultIterator *);
    char *(*text)(const TessResultIterator *, int);
    void (*delete_text)(const char *);
    int (*box)(const TessPageIterator *, int, int *, int *, int *, int *);
    float (*confidence)(const TessResultIterator *, int);
    int (*next)(TessPageIterator *, int);
    char **(*languages)(const TessBaseAPI *);
    void (*delete_array)(char **);
    int loaded;
} tess;

static pthread_once_t once = PTHREAD_ONCE_INIT;

/* The AppImage carries Tesseract and the libraries it needs in <exe>/../lib/Trailback/lib/tesseract, for
 * computers that have none. The helpers load first (global, so Tesseract's own needs find them by name);
 * a pass that loads nothing new ends the loop. Only used when the system has no Tesseract. */
static void *load_bundled(void) {
    char exe[PATH_MAX], dir[PATH_MAX + 64];
    ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1);
    if (n <= 0) return NULL;
    exe[n] = 0;
    char *slash = strrchr(exe, '/');
    if (!slash) return NULL;
    *slash = 0;
    snprintf(dir, sizeof dir, "%s/../lib/Trailback/lib/tesseract", exe);
    DIR *folder = opendir(dir);
    if (!folder) return NULL;
    char names[64][256];
    int count = 0;
    struct dirent *entry;
    while (count < 64 && (entry = readdir(folder))) {
        if (!strstr(entry->d_name, ".so") || strncmp(entry->d_name, "libtesseract", 12) == 0) continue;
        strncpy(names[count], entry->d_name, 255); names[count][255] = 0; count++;
    }
    closedir(folder);
    int pending[64];
    for (int i = 0; i < count; i++) pending[i] = 1;
    for (int pass = 0, progress = 1; progress && pass < 8; pass++) {
        progress = 0;
        for (int i = 0; i < count; i++) {
            if (!pending[i]) continue;
            char path[PATH_MAX + 320];
            snprintf(path, sizeof path, "%s/%s", dir, names[i]);
            if (dlopen(path, RTLD_NOW | RTLD_GLOBAL)) { pending[i] = 0; progress = 1; }
        }
    }
    char path[PATH_MAX + 320];
    snprintf(path, sizeof path, "%s/libtesseract.so.5", dir);
    void *lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (lib) return lib;
    snprintf(path, sizeof path, "%s/libtesseract.so.4", dir);
    return dlopen(path, RTLD_NOW | RTLD_LOCAL);
}

static void load(void) {
    void *lib = dlopen("libtesseract.so.5", RTLD_NOW | RTLD_LOCAL);
    if (!lib) lib = dlopen("libtesseract.so.4", RTLD_NOW | RTLD_LOCAL);
    if (!lib) lib = dlopen("libtesseract.so", RTLD_NOW | RTLD_LOCAL);
    if (!lib) lib = load_bundled();
    if (!lib) return;
#define GET(field, name) if (!(*(void **)&tess.field = dlsym(lib, name))) return;
    GET(create, "TessBaseAPICreate") GET(destroy, "TessBaseAPIDelete") GET(init3, "TessBaseAPIInit3")
    GET(end, "TessBaseAPIEnd") GET(set_image, "TessBaseAPISetImage") GET(recognize, "TessBaseAPIRecognize")
    GET(iterator, "TessBaseAPIGetIterator") GET(iterator_delete, "TessResultIteratorDelete")
    GET(page, "TessResultIteratorGetPageIterator") GET(text, "TessResultIteratorGetUTF8Text")
    GET(delete_text, "TessDeleteText") GET(box, "TessPageIteratorBoundingBox")
    GET(confidence, "TessResultIteratorConfidence") GET(next, "TessPageIteratorNext")
    GET(languages, "TessBaseAPIGetAvailableLanguagesAsVector") GET(delete_array, "TessDeleteTextArray")
#undef GET
    tess.loaded = 1;
}

int ctess_available(void) { pthread_once(&once, load); return tess.loaded; }

int ctess_languages(char *out, int out_size) {
    if (!ctess_available() || !out || out_size <= 0) return -1;
    TessBaseAPI *api = tess.create();
    if (!api) return -1;
    int count = -1;
    if (tess.init3(api, NULL, "eng") == 0 || tess.init3(api, NULL, "") == 0) {
        char **list = tess.languages(api);
        out[0] = 0;
        count = 0;
        for (char **name = list; name && *name; name++, count++) {
            if (strlen(out) + strlen(*name) + 2 > (size_t)out_size) break;
            if (count) strcat(out, ",");
            strcat(out, *name);
        }
        if (list) tess.delete_array(list);
        tess.end(api);
    }
    tess.destroy(api);
    return count;
}

int ctess_recognize(const unsigned char *rgba, int width, int height, const char *languages, ctess_line **lines) {
    if (!ctess_available() || !rgba || width <= 0 || height <= 0 || !languages || !lines) return -1;
    *lines = NULL;
    TessBaseAPI *api = tess.create();
    if (!api) return -1;
    int count = -1;
    if (tess.init3(api, NULL, languages) != 0) { tess.destroy(api); return -1; }
    tess.set_image(api, rgba, width, height, 4, width * 4);
    if (tess.recognize(api, NULL) == 0) {
        count = 0;
        TessResultIterator *it = tess.iterator(api);
        if (it) {
            int capacity = 0;
            TessPageIterator *page = tess.page(it);
            do {
                char *text = tess.text(it, RIL_TEXTLINE);
                if (!text) continue;
                ctess_line line = {0};
                if (tess.box(page, RIL_TEXTLINE, &line.left, &line.top, &line.right, &line.bottom)) {
                    if (count == capacity) {
                        capacity = capacity ? capacity * 2 : 16;
                        ctess_line *grown = realloc(*lines, sizeof(ctess_line) * (size_t)capacity);
                        if (!grown) { tess.delete_text(text); break; }
                        *lines = grown;
                    }
                    line.text = strdup(text);
                    line.confidence = tess.confidence(it, RIL_TEXTLINE);
                    (*lines)[count++] = line;
                }
                tess.delete_text(text);
            } while (tess.next(page, RIL_TEXTLINE));
            tess.iterator_delete(it);
        }
    }
    tess.end(api);
    tess.destroy(api);
    return count;
}

void ctess_free_lines(ctess_line *lines, int count) {
    if (!lines) return;
    for (int i = 0; i < count; i++) free(lines[i].text);
    free(lines);
}
#else
int ctess_available(void) { return 0; }
int ctess_languages(char *out, int out_size) { (void)out; (void)out_size; return -1; }
int ctess_recognize(const unsigned char *rgba, int width, int height, const char *languages, ctess_line **lines) {
    (void)rgba; (void)width; (void)height; (void)languages; (void)lines; return -1;
}
void ctess_free_lines(ctess_line *lines, int count) { (void)lines; (void)count; }
#endif
