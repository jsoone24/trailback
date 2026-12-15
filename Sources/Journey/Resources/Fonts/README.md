# Bundled Pretendard

Unmodified official static OTFs from Pretendard v1.3.9 by Kil Hyung-jin.

Source: https://github.com/orioncactus/pretendard/tree/v1.3.9/packages/pretendard/dist/public/static
License: SIL Open Font License 1.1, included in OFL.txt. No system-wide font installation or runtime download is needed.

SHA-256:

- Pretendard-Regular.otf: 3ffbacde6ab8411f1d2db54bb9b1f0b3ee2a738932033722cf0388c06aed1c93
- Pretendard-Medium.otf: d39e50e4bb52b4993b6a4eeb821a171254745bd824446af01e1f616b89fface0
- Pretendard-SemiBold.otf: c89bc43027dc7cde5726e96223376f8eec09302b2fc1f8147fd5b57cfc376118
- Pretendard-Bold.otf: 2e91915fab54df71cc9598ebf608b2bdb54c6fe3c066ac61dff0bc44fca71cc7

## PDF text preservation

PDF rendering uses the unmodified official v1.3.9 TrueType alternatives for Regular/Bold in PDF/. App-owned UI registration continues to use the four OTFs above. On the tested Quartz runtime, CID-OTF subset ToUnicode mapping lost the ampersand during text extraction despite drawing it; the official TTF alternatives preserve Korean, ampersand and copyright text in PDFKit and Poppler. No font outlines/names were modified, no global fonts installed, and OFL.txt applies to both formats.

Source: https://github.com/orioncactus/pretendard/tree/v1.3.9/packages/pretendard/dist/public/static/alternative
Downloaded bytes matched the official tag's Git blob SHA-1. SHA-256:

- PDF/Pretendard-Regular.ttf: 6d0af5258997aec7354a6e340fc2325ba321c410ca48b3af858c8c3d6e92a324
- PDF/Pretendard-Bold.ttf: c16b88c670d23e83fa1170c954cbc4822d3b8dad3c3cde15d798a94b43d97985
