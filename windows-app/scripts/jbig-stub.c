/* Stand-in for libjbig.so.0 in the AppImage's bundled Tesseract libraries.
 *
 * libtiff (a dependency of Leptonica, which Tesseract uses) links against jbigkit, and jbigkit is GPL-2+. Trailback
 * is MIT, so the packages do not ship jbigkit. Photos never use JBIG-compressed TIFF; every call here reports an error,
 * so a TIFF that does would fail to open and nothing else is affected. Systems with Tesseract installed use their own
 * libraries first and never load this file. Written for Trailback, MIT (same as LICENSE).
 */
#include <stddef.h>
#define API __attribute__((visibility("default")))
API void jbg_dec_init(void *s) { (void)s; }
API int jbg_dec_in(void *s, const unsigned char *d, size_t n, size_t *cnt) { (void)s; (void)d; (void)n; if (cnt) *cnt = 0; return 0x20; }
API unsigned long jbg_dec_getwidth(const void *s) { (void)s; return 0; }
API unsigned long jbg_dec_getheight(const void *s) { (void)s; return 0; }
API unsigned char *jbg_dec_getimage(const void *s, int plane) { (void)s; (void)plane; return NULL; }
API unsigned long jbg_dec_getsize(const void *s) { (void)s; return 0; }
API void jbg_dec_free(void *s) { (void)s; }
API void jbg_enc_init(void *s, unsigned long x, unsigned long y, int planes, unsigned char **p, void (*out)(unsigned char *, size_t, void *), void *file) { (void)s; (void)x; (void)y; (void)planes; (void)p; (void)out; (void)file; }
API void jbg_enc_out(void *s) { (void)s; }
API void jbg_enc_free(void *s) { (void)s; }
API void jbg_enc_options(void *s, int order, int options, unsigned long l0, int mx, int my) { (void)s; (void)order; (void)options; (void)l0; (void)mx; (void)my; }
API int jbg_newlen(unsigned char *p, size_t len, unsigned long newlen) { (void)p; (void)len; (void)newlen; return 0x20; }
API const char *jbg_strerror(int errnum) { (void)errnum; return "JBIG is not supported in this build"; }
