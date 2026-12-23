#include "cwic.h"

#if defined(_WIN32)
#define COBJMACROS
#include <windows.h>
#include <wincodec.h>
#include <ocidl.h>
#include <stdlib.h>

/* GUIDs spelled out so linking needs nothing beyond windowscodecs and ole32. */
static const IID cwic_iid_source_transform = {0x3B16811B, 0x6A43, 0x4EC9, {0xB7, 0x13, 0x3D, 0x5A, 0x0C, 0x13, 0xB9, 0x40}};
/* IWICBitmapSourceTransform, spelled out (older headers lack it): a JPEG frame can decode shrunk inside its inverse transform. */
typedef struct CwicSourceTransform CwicSourceTransform;
typedef struct CwicSourceTransformVtbl {
    HRESULT (STDMETHODCALLTYPE *QueryInterface)(CwicSourceTransform *, REFIID, void **);
    ULONG (STDMETHODCALLTYPE *AddRef)(CwicSourceTransform *);
    ULONG (STDMETHODCALLTYPE *Release)(CwicSourceTransform *);
    HRESULT (STDMETHODCALLTYPE *CopyPixels)(CwicSourceTransform *, const WICRect *, UINT, UINT, WICPixelFormatGUID *, WICBitmapTransformOptions, UINT, UINT, BYTE *);
    HRESULT (STDMETHODCALLTYPE *GetClosestSize)(CwicSourceTransform *, UINT *, UINT *);
    HRESULT (STDMETHODCALLTYPE *GetClosestPixelFormat)(CwicSourceTransform *, WICPixelFormatGUID *);
    HRESULT (STDMETHODCALLTYPE *DoesSupportTransform)(CwicSourceTransform *, WICBitmapTransformOptions, BOOL *);
} CwicSourceTransformVtbl;
struct CwicSourceTransform { const CwicSourceTransformVtbl *lpVtbl; };
static const GUID cwic_container_jpeg = {0x19E4A5AA, 0x5662, 0x4FC5, {0xA0, 0xC0, 0x17, 0x58, 0x02, 0x8E, 0x10, 0x57}};
static const GUID cwic_pixel_bgr24 = {0x6FDDC324, 0x4E03, 0x4BFE, {0xB1, 0x85, 0x3D, 0x77, 0x76, 0x8D, 0xC9, 0x0C}};

unsigned char *cwic_decode_rgba(const unsigned char *bytes, size_t length, int max_pixel_size,
                                int *width, int *height) {
    if (!bytes || length == 0 || length > 0xFFFFFFFFu || !width || !height) return NULL;
    HRESULT init = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    int uninitialize = SUCCEEDED(init);
    IWICImagingFactory *factory = NULL;
    IWICStream *stream = NULL;
    IWICBitmapDecoder *decoder = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    IWICBitmapSource *source = NULL;
    IWICBitmapScaler *scaler = NULL;
    IWICFormatConverter *converter = NULL;
    unsigned char *pixels = NULL;
    UINT w = 0, h = 0;

    if (FAILED(CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER,
                                &IID_IWICImagingFactory, (void **)&factory))) goto done;
    if (FAILED(IWICImagingFactory_CreateStream(factory, &stream))) goto done;
    if (FAILED(IWICStream_InitializeFromMemory(stream, (BYTE *)bytes, (DWORD)length))) goto done;
    if (FAILED(IWICImagingFactory_CreateDecoderFromStream(factory, (IStream *)stream, NULL,
                                                          WICDecodeMetadataCacheOnDemand, &decoder))) goto done;
    if (FAILED(IWICBitmapDecoder_GetFrame(decoder, 0, &frame))) goto done;
    if (FAILED(IWICBitmapFrameDecode_GetSize(frame, &w, &h)) || w == 0 || h == 0) goto done;
    source = (IWICBitmapSource *)frame;
    IWICBitmapSource_AddRef(source);

    /* A JPEG's decoder can shrink inside the inverse transform (1/2, 1/4, 1/8); ask it for the smallest size that keeps the
       longer side at least the wanted one. The bytes come back as 24-bit BGR and go through the converter below. */
    if (max_pixel_size > 0) {
        CwicSourceTransform *transform = NULL;
        if (SUCCEEDED(IWICBitmapFrameDecode_QueryInterface(frame, &cwic_iid_source_transform, (void **)&transform)) && transform) {
            UINT tw = w, th = h;
            UINT longest = w > h ? w : h;
            for (UINT divisor = 8; divisor >= 2; divisor /= 2) {
                UINT cw = (w + divisor - 1) / divisor, ch = (h + divisor - 1) / divisor;
                UINT shortLongest = cw > ch ? cw : ch;
                if (shortLongest >= (UINT)max_pixel_size && longest >= (UINT)max_pixel_size) { tw = cw; th = ch; break; }
            }
            if (tw < w || th < h) {
                WICPixelFormatGUID format = cwic_pixel_bgr24;
                if (SUCCEEDED(transform->lpVtbl->GetClosestSize(transform, &tw, &th)) &&
                    SUCCEEDED(transform->lpVtbl->GetClosestPixelFormat(transform, &format)) &&
                    (tw >= (UINT)max_pixel_size || th >= (UINT)max_pixel_size) && tw < w) {
                    UINT bits = IsEqualGUID(&format, &cwic_pixel_bgr24) ? 24 : (IsEqualGUID(&format, &GUID_WICPixelFormat32bppBGRA) ? 32 : 0);
                    if (bits) {
                        UINT stride = ((tw * bits / 8) + 3) & ~3u;
                        BYTE *raw = (BYTE *)malloc((size_t)stride * th);
                        IWICBitmap *bitmap = NULL;
                        if (raw && SUCCEEDED(transform->lpVtbl->CopyPixels(transform, NULL, tw, th, &format, WICBitmapTransformRotate0,
                                                                                  stride, stride * th, raw)) &&
                            SUCCEEDED(IWICImagingFactory_CreateBitmapFromMemory(factory, tw, th, &format, stride, stride * th, raw, &bitmap))) {
                            IWICBitmapSource_Release(source);
                            source = (IWICBitmapSource *)bitmap;
                            w = tw; h = th;
                            /* the bitmap copied the bytes */
                        }
                        free(raw);
                    }
                }
            }
            transform->lpVtbl->Release(transform);
        }
    }

    if (max_pixel_size > 0 && (w > (UINT)max_pixel_size * 2 || h > (UINT)max_pixel_size * 2)) {
        // Halve while the longer side stays at least twice the wanted size; the core finishes the resize.
        UINT sw = w, sh = h;
        while ((sw > sh ? sw : sh) / 2 >= (UINT)max_pixel_size * 2) { sw /= 2; sh /= 2; }
        if (sw == 0) sw = 1;
        if (sh == 0) sh = 1;
        if (SUCCEEDED(IWICImagingFactory_CreateBitmapScaler(factory, &scaler)) &&
            SUCCEEDED(IWICBitmapScaler_Initialize(scaler, source, sw, sh, WICBitmapInterpolationModeFant))) {
            IWICBitmapSource_Release(source);
            source = (IWICBitmapSource *)scaler;
            IWICBitmapSource_AddRef(source);
            w = sw; h = sh;
        }
    }

    if (FAILED(IWICImagingFactory_CreateFormatConverter(factory, &converter))) goto done;
    if (FAILED(IWICFormatConverter_Initialize(converter, source, &GUID_WICPixelFormat32bppRGBA,
                                              WICBitmapDitherTypeNone, NULL, 0.0, WICBitmapPaletteTypeCustom))) goto done;
    if ((size_t)w * h > (size_t)0x7FFFFFFF / 4) goto done;
    pixels = (unsigned char *)malloc((size_t)w * h * 4);
    if (!pixels) goto done;
    if (FAILED(IWICFormatConverter_CopyPixels(converter, NULL, w * 4, w * h * 4, pixels))) {
        free(pixels);
        pixels = NULL;
        goto done;
    }
    *width = (int)w;
    *height = (int)h;

done:
    if (converter) IWICFormatConverter_Release(converter);
    if (scaler) IWICBitmapScaler_Release(scaler);
    if (source) IWICBitmapSource_Release(source);
    if (frame) IWICBitmapFrameDecode_Release(frame);
    if (decoder) IWICBitmapDecoder_Release(decoder);
    if (stream) IWICStream_Release(stream);
    if (factory) IWICImagingFactory_Release(factory);
    if (uninitialize) CoUninitialize();
    return pixels;
}

unsigned char *cwic_encode_jpeg(const unsigned char *rgba, int width, int height, int quality, size_t *length) {
    if (!rgba || width <= 0 || height <= 0 || !length) return NULL;
    HRESULT init = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    int uninitialize = SUCCEEDED(init);
    IWICImagingFactory *factory = NULL;
    IStream *stream = NULL;
    IWICBitmapEncoder *encoder = NULL;
    IWICBitmapFrameEncode *frame = NULL;
    IPropertyBag2 *props = NULL;
    unsigned char *result = NULL;
    size_t stride = ((size_t)width * 3 + 3) & ~(size_t)3;
    BYTE *bgr = (BYTE *)malloc(stride * (size_t)height);
    if (!bgr) goto done;
    for (int y = 0; y < height; y++) {
        const unsigned char *in = rgba + (size_t)y * width * 4;
        BYTE *out = bgr + (size_t)y * stride;
        for (int x = 0; x < width; x++) { out[x * 3] = in[x * 4 + 2]; out[x * 3 + 1] = in[x * 4 + 1]; out[x * 3 + 2] = in[x * 4]; }
    }
    if (FAILED(CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER, &IID_IWICImagingFactory, (void **)&factory))) goto done;
    if (FAILED(CreateStreamOnHGlobal(NULL, TRUE, &stream))) goto done;
    if (FAILED(IWICImagingFactory_CreateEncoder(factory, &cwic_container_jpeg, NULL, &encoder))) goto done;
    if (FAILED(IWICBitmapEncoder_Initialize(encoder, stream, WICBitmapEncoderNoCache))) goto done;
    if (FAILED(IWICBitmapEncoder_CreateNewFrame(encoder, &frame, &props))) goto done;
    {
        PROPBAG2 option;
        VARIANT value;
        memset(&option, 0, sizeof(option));
        memset(&value, 0, sizeof(value));
        option.pstrName = (LPOLESTR)L"ImageQuality";
        value.vt = VT_R4;
        value.fltVal = (float)(quality < 1 ? 1 : quality > 100 ? 100 : quality) / 100.0f;
        if (props) IPropertyBag2_Write(props, 1, &option, &value);
    }
    if (FAILED(IWICBitmapFrameEncode_Initialize(frame, props))) goto done;
    if (FAILED(IWICBitmapFrameEncode_SetSize(frame, (UINT)width, (UINT)height))) goto done;
    {
        WICPixelFormatGUID format = cwic_pixel_bgr24;
        if (FAILED(IWICBitmapFrameEncode_SetPixelFormat(frame, &format)) || !IsEqualGUID(&format, &cwic_pixel_bgr24)) goto done;
    }
    if (FAILED(IWICBitmapFrameEncode_WritePixels(frame, (UINT)height, (UINT)stride, (UINT)(stride * (size_t)height), bgr))) goto done;
    if (FAILED(IWICBitmapFrameEncode_Commit(frame)) || FAILED(IWICBitmapEncoder_Commit(encoder))) goto done;
    {
        STATSTG stat;
        HGLOBAL global = NULL;
        if (FAILED(IStream_Stat(stream, &stat, STATFLAG_NONAME)) || stat.cbSize.QuadPart <= 0 || stat.cbSize.QuadPart > 0x7FFFFFFF) goto done;
        if (FAILED(GetHGlobalFromStream(stream, &global)) || !global) goto done;
        void *locked = GlobalLock(global);
        if (!locked) goto done;
        result = (unsigned char *)malloc((size_t)stat.cbSize.QuadPart);
        if (result) { memcpy(result, locked, (size_t)stat.cbSize.QuadPart); *length = (size_t)stat.cbSize.QuadPart; }
        GlobalUnlock(global);
    }
done:
    free(bgr);
    if (props) IPropertyBag2_Release(props);
    if (frame) IWICBitmapFrameEncode_Release(frame);
    if (encoder) IWICBitmapEncoder_Release(encoder);
    if (stream) IStream_Release(stream);
    if (factory) IWICImagingFactory_Release(factory);
    if (uninitialize) CoUninitialize();
    return result;
}

void cwic_free(void *pointer) { free(pointer); }

#else

unsigned char *cwic_decode_rgba(const unsigned char *bytes, size_t length, int max_pixel_size,
                                int *width, int *height) {
    (void)bytes; (void)length; (void)max_pixel_size; (void)width; (void)height;
    return 0;
}

unsigned char *cwic_encode_jpeg(const unsigned char *rgba, int width, int height, int quality, size_t *length) {
    (void)rgba; (void)width; (void)height; (void)quality; (void)length;
    return 0;
}

void cwic_free(void *pointer) { (void)pointer; }

#endif
