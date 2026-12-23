# CWIC

A small C bridge to Windows Imaging Component, used by JourneyCore on Windows
only. It decodes photos the stb decoders don't read (HEIC/HEIF, TIFF, camera
RAW) with whatever codecs Windows has installed.

- HEIC needs Microsoft's "HEIF Image Extensions" and "HEVC Video Extensions".
  Without them the decode fails and the core falls back to the next backend.
- Pixels come back as stored; the core applies the EXIF orientation, as it does
  for every other backend.
