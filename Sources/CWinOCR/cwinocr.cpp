#include "cwinocr.h"

#if defined(_WIN32)
#define NOMINMAX
#include <windows.h>
#include <winrt/base.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <algorithm>

using namespace winrt;
using namespace winrt::Windows::Globalization;
using namespace winrt::Windows::Graphics::Imaging;
using namespace winrt::Windows::Media::Ocr;

namespace {
void ensure_apartment() {
    try { winrt::init_apartment(winrt::apartment_type::multi_threaded); } catch (...) { /* already set */ }
}

char *duplicate(const std::string &value) {
    char *copy = static_cast<char *>(std::malloc(value.size() + 1));
    if (copy) std::memcpy(copy, value.c_str(), value.size() + 1);
    return copy;
}
}

extern "C" int cwinocr_languages(char *buffer, int capacity) {
    if (!buffer || capacity <= 0) return 0;
    try {
        ensure_apartment();
        std::string joined;
        for (auto const &language : OcrEngine::AvailableRecognizerLanguages()) {
            if (!joined.empty()) joined += ",";
            joined += winrt::to_string(language.LanguageTag());
        }
        if ((int)joined.size() >= capacity) return 0;
        std::memcpy(buffer, joined.c_str(), joined.size() + 1);
        return (int)joined.size();
    } catch (...) {
        return 0;
    }
}

extern "C" int cwinocr_recognize(const unsigned char *rgba, int width, int height, const char *language, cwinocr_line **lines) {
    if (!rgba || width <= 0 || height <= 0 || !language || !lines) return -1;
    *lines = nullptr;
    try {
        ensure_apartment();
        OcrEngine engine = OcrEngine::TryCreateFromLanguage(Language(winrt::to_hstring(language)));
        if (!engine) return -1;
        // Windows OCR takes BGRA; it reads pictures up to MaxImageDimension a side.
        uint32_t limit = OcrEngine::MaxImageDimension();
        if ((uint32_t)width > limit || (uint32_t)height > limit) return -1;
        SoftwareBitmap bitmap(BitmapPixelFormat::Bgra8, width, height, BitmapAlphaMode::Premultiplied);
        {
            std::vector<uint8_t> bgra((size_t)width * height * 4);
            for (size_t i = 0; i < (size_t)width * height; ++i) {
                bgra[4 * i] = rgba[4 * i + 2];
                bgra[4 * i + 1] = rgba[4 * i + 1];
                bgra[4 * i + 2] = rgba[4 * i];
                bgra[4 * i + 3] = 255;
            }
            winrt::Windows::Storage::Streams::Buffer buffer((uint32_t)bgra.size());
            std::memcpy(buffer.data(), bgra.data(), bgra.size());
            buffer.Length((uint32_t)bgra.size());
            bitmap.CopyFromBuffer(buffer);
        }
        OcrResult result = engine.RecognizeAsync(bitmap).get();
        auto found = result.Lines();
        int count = (int)found.Size();
        if (count == 0) return 0;
        cwinocr_line *out = static_cast<cwinocr_line *>(std::calloc((size_t)count, sizeof(cwinocr_line)));
        if (!out) return -1;
        int index = 0;
        for (auto const &line : found) {
            double left = 1e18, top = 1e18, right = -1e18, bottom = -1e18;
            for (auto const &word : line.Words()) {
                auto box = word.BoundingRect();
                left = std::min(left, (double)box.X); top = std::min(top, (double)box.Y);
                right = std::max(right, (double)(box.X + box.Width)); bottom = std::max(bottom, (double)(box.Y + box.Height));
            }
            if (right < left) { left = top = 0; right = bottom = 0; }
            out[index].text = duplicate(winrt::to_string(line.Text()));
            out[index].x = left; out[index].y = top; out[index].width = right - left; out[index].height = bottom - top;
            ++index;
        }
        *lines = out;
        return index;
    } catch (...) {
        return -1;
    }
}

extern "C" void cwinocr_free(cwinocr_line *lines, int count) {
    if (!lines) return;
    for (int i = 0; i < count; ++i) std::free(lines[i].text);
    std::free(lines);
}

#else

extern "C" int cwinocr_languages(char *buffer, int capacity) { (void)buffer; (void)capacity; return 0; }
extern "C" int cwinocr_recognize(const unsigned char *rgba, int width, int height, const char *language, cwinocr_line **lines) {
    (void)rgba; (void)width; (void)height; (void)language; if (lines) *lines = 0; return -1;
}
extern "C" void cwinocr_free(cwinocr_line *lines, int count) { (void)lines; (void)count; }

#endif
