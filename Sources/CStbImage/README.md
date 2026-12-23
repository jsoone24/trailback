# CStbImage

Sean Barrett's stb single-file libraries, public domain or MIT (the licence text is at the end of each
header): `stb_image.h` v2.30, `stb_image_resize2.h` v2.15, `stb_image_write.h` v1.16. Copied unchanged
from Ubuntu's `libstb-dev_0.0~git20250907.fede005+ds-1` (upstream commit fede005), with one C file
(`cstb_image.c`) that compiles them and exposes the few calls JourneyCore makes.

Only built off Apple platforms (Windows, Linux): there `PhotoImageSource` decodes JPEG and PNG,
resizes and writes JPEG with it. On a Mac ImageIO does this and this target is not linked.
