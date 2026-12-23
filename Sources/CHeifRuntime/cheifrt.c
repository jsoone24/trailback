#include "cheifrt.h"
#if defined(__linux__) || defined(_WIN32)
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <dlfcn.h>
#endif

/* The few libheif C calls used here (libheif/heif.h, heif_properties.h; 1.17 or later), resolved at run
   time so the program runs without libheif and loads the copy shipped beside it. Only stable parts of
   the ABI are spelled out. */
typedef uint32_t heif_item_id;
typedef uint32_t heif_property_id;
struct heif_error { int code; int subcode; const char *message; };
struct heif_decoding_options { uint8_t version; uint8_t ignore_transformations; };
enum { heif_error_Ok = 0, heif_error_Invalid_input = 2, heif_suberror_Nonexisting_item_referenced = 2000 };
enum { heif_colorspace_RGB = 1, heif_chroma_interleaved_RGBA = 11, heif_channel_interleaved = 10 };
#define CLAP (((uint32_t)'c' << 24) | ((uint32_t)'l' << 16) | ((uint32_t)'a' << 8) | (uint32_t)'p')

static struct {
    void *(*context_alloc)(void);
    void (*context_free)(void *);
    struct heif_error (*read)(void *, const void *, size_t, const void *);
    struct heif_error (*primary)(void *, void **);
    void (*handle_release)(const void *);
    struct heif_decoding_options *(*options_alloc)(void);
    void (*options_free)(struct heif_decoding_options *);
    struct heif_error (*decode)(const void *, void **, int, int, const struct heif_decoding_options *);
    void (*image_release)(const void *);
    int (*image_width)(const void *, int);
    int (*image_height)(const void *, int);
    const uint8_t *(*plane)(const void *, int, int *);
    int (*ispe_width)(const void *);
    int (*ispe_height)(const void *);
    heif_item_id (*item_id)(const void *);
    int (*transformations)(const void *, heif_item_id, heif_property_id *, int);
    uint32_t (*property_type)(const void *, heif_item_id, heif_property_id);
    void (*crop_borders)(const void *, heif_item_id, heif_property_id, int, int, int *, int *, int *, int *);
    int loaded;
} heif;

static void say(char *error, int size, const char *text) {
    if (error && size > 0) snprintf(error, (size_t)size, "%s", text);
}

int cheifrt_available(void) { return heif.loaded; }

int cheifrt_open(const char *library_path, char *error, int error_size) {
    if (heif.loaded) return 1;
#if defined(_WIN32)
    HMODULE lib = NULL;
    if (library_path) {
        wchar_t wide[1024];
        /* By full path, with that folder searched for its own DLLs (libde265). */
        if (MultiByteToWideChar(CP_UTF8, 0, library_path, -1, wide, 1024) > 0) lib = LoadLibraryExW(wide, NULL, LOAD_WITH_ALTERED_SEARCH_PATH);
    } else {
        lib = LoadLibraryW(L"heif.dll");
        if (!lib) lib = LoadLibraryW(L"libheif.dll");
    }
#define SYM(name) (void *)GetProcAddress(lib, name)
#else
    void *lib = dlopen(library_path ? library_path : "libheif.so.1", RTLD_NOW | RTLD_LOCAL);
#define SYM(name) dlsym(lib, name)
#endif
    if (!lib) { say(error, error_size, "libheif not found"); return 0; }
#define GET(field, name) if (!(*(void **)&heif.field = SYM(name))) { say(error, error_size, "libheif lacks " name " (needs 1.17 or later)"); return 0; }
    GET(context_alloc, "heif_context_alloc") GET(context_free, "heif_context_free")
    GET(read, "heif_context_read_from_memory_without_copy") GET(primary, "heif_context_get_primary_image_handle")
    GET(handle_release, "heif_image_handle_release") GET(options_alloc, "heif_decoding_options_alloc")
    GET(options_free, "heif_decoding_options_free") GET(decode, "heif_decode_image") GET(image_release, "heif_image_release")
    GET(image_width, "heif_image_get_width") GET(image_height, "heif_image_get_height") GET(plane, "heif_image_get_plane_readonly")
    GET(ispe_width, "heif_image_handle_get_ispe_width") GET(ispe_height, "heif_image_handle_get_ispe_height")
    GET(item_id, "heif_image_handle_get_item_id") GET(transformations, "heif_item_get_transformation_properties")
    GET(property_type, "heif_item_get_property_type") GET(crop_borders, "heif_item_get_property_transform_crop_borders")
#undef GET
#undef SYM
    heif.loaded = 1;
    return 1;
}

int cheifrt_decode(const void *bytes, size_t length, int *width, int *height, unsigned char **rgba, int *missing_reference) {
    if (missing_reference) *missing_reference = 0;
    if (!heif.loaded || !bytes || !width || !height || !rgba) return -1;
    *rgba = NULL;
    int result = -1;
    void *context = heif.context_alloc(), *handle = NULL, *image = NULL;
    struct heif_decoding_options *options = NULL;
    if (!context) return -1;
    struct heif_error status = heif.read(context, bytes, length, NULL);
    if (status.code != heif_error_Ok) {
        if (missing_reference) *missing_reference = status.code == heif_error_Invalid_input && status.subcode == heif_suberror_Nonexisting_item_referenced;
        goto done;
    }
    if (heif.primary(context, &handle).code != heif_error_Ok || !handle) goto done;
    if (!(options = heif.options_alloc())) goto done;
    /* As ImageIO gives it: the core turns the picture by its EXIF orientation itself. */
    options->ignore_transformations = 1;
    if (heif.decode(handle, &image, heif_colorspace_RGB, heif_chroma_interleaved_RGBA, options).code != heif_error_Ok || !image) goto done;
    {
        /* The coded planes can run past the picture (coding blocks, grid tiles): the picture is the
           'ispe' size, less a crop that comes before any rotation or mirror. */
        int plane_width = heif.image_width(image, heif_channel_interleaved), plane_height = heif.image_height(image, heif_channel_interleaved);
        int ispe_width = heif.ispe_width(handle), ispe_height = heif.ispe_height(handle);
        int left = 0, top = 0, right = 0, bottom = 0;
        heif_item_id item = heif.item_id(handle);
        int count = heif.transformations(context, item, NULL, 0);
        if (count > 0 && count < 64) {
            heif_property_id properties[64];
            heif.transformations(context, item, properties, count);
            if (heif.property_type(context, item, properties[0]) == CLAP)
                heif.crop_borders(context, item, properties[0], ispe_width, ispe_height, &left, &top, &right, &bottom);
        }
        int w = (plane_width < ispe_width ? plane_width : ispe_width) - left - right;
        int h = (plane_height < ispe_height ? plane_height : ispe_height) - top - bottom;
        int stride = 0;
        const uint8_t *plane = heif.plane(image, heif_channel_interleaved, &stride);
        if (w <= 0 || h <= 0 || left < 0 || top < 0 || !plane) goto done;
        size_t row = (size_t)w * 4;
        unsigned char *out = malloc(row * (size_t)h);
        if (!out) goto done;
        for (int y = 0; y < h; y++) memcpy(out + (size_t)y * row, plane + (size_t)(y + top) * (size_t)stride + (size_t)left * 4, row);
        *rgba = out; *width = w; *height = h;
        result = 0;
    }
done:
    if (image) heif.image_release(image);
    if (options) heif.options_free(options);
    if (handle) heif.handle_release(handle);
    heif.context_free(context);
    return result;
}

void cheifrt_free(unsigned char *rgba) { free(rgba); }

#else
int cheifrt_open(const char *library_path, char *error, int error_size) { (void)library_path; if (error && error_size > 0) error[0] = 0; return 0; }
int cheifrt_available(void) { return 0; }
int cheifrt_decode(const void *bytes, size_t length, int *width, int *height, unsigned char **rgba, int *missing_reference) {
    (void)bytes; (void)length; (void)width; (void)height; (void)rgba; (void)missing_reference; return -1;
}
void cheifrt_free(unsigned char *rgba) { (void)rgba; }
#endif
