# CWinOCR

A small C++/WinRT bridge to Windows' built-in OCR (`Windows.Media.Ocr`), used by
JourneyCore on Windows only. It reads text from photos where the Mac uses Vision.

- The languages come from the OCR language packs installed in Windows (Settings,
  Time & language, Language). Korean needs the Korean language pack with its OCR
  feature.
- Windows OCR gives no per-line confidence, so every line is reported with 1.0.
