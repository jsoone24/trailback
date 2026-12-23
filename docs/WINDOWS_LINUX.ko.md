# Windows·Linux판 Trailback

[README](../README.ko.md) · [English](WINDOWS_LINUX.md)

Windows와 Linux 앱은 시간, 장소, 경로를 Mac 앱과 같은 Swift 핵심으로 계산합니다. 화면은 [`windows-app/`](../windows-app/)에 있는 Tauri 웹 화면입니다.

## 필요한 환경

- Windows 10·11 64비트. Microsoft WebView2가 없으면 설치 프로그램이 내려받습니다.
- Ubuntu 22.04처럼 glibc 2.35 이상을 쓰는 64비트 Linux. 패키지 설치와 핵심 프로그램 실행은 Ubuntu 22.04와 24.04, Debian 12, Fedora 41에서 확인했습니다. 앱 창은 Ubuntu 22.04에서만 확인했습니다.

## 설치

[0.1.0 릴리스](https://github.com/jsoone24/trailback/releases/tag/v0.1.0-windows-linux)에서 파일을 받으세요.

**Windows**: `Trailback_0.1.0_x64-setup.exe`를 실행합니다. 코드 서명이 없어 SmartScreen 경고가 뜰 수 있습니다. 파일의 출처를 신뢰한다면 **추가 정보 → 실행**을 누르세요. 현재 사용자에게만 설치되며 관리자 권한은 필요 없습니다.

**Linux**:

| 파일 | 설치 |
|---|---|
| deb (Ubuntu, Debian) | `sudo apt install ./Trailback_0.1.0_amd64.deb` |
| rpm (Fedora) | `sudo dnf install ./Trailback-0.1.0-1.x86_64.rpm` |
| AppImage | `chmod +x Trailback_0.1.0_amd64.AppImage` 뒤 실행 |

AppImage를 쓰려면 시스템에 `tzdata`, `libwayland-client0`, `libgbm1`, `libegl1`, `libgles2`가 있어야 합니다. 데스크톱 환경에는 대개 들어 있습니다.

받은 파일은 릴리스의 `SHA256SUMS`로 확인할 수 있습니다.

## HEIC 사진

HEIC 사진을 읽으려면 HEVC 디코더가 필요합니다. 특허 때문에 앱에는 넣지 않았습니다.

- **Windows**: Microsoft Store에서 'HEVC 비디오 확장'을 설치하세요.
- **Ubuntu, Debian**: deb는 `libde265-0`을 함께 설치합니다. AppImage를 쓴다면 `sudo apt install libde265-0`을 실행하세요.
- **Fedora**: RPM Fusion을 켜고 `sudo dnf install libheif-freeworld`를 실행하세요.

설치한 뒤 사진 폴더에서 '새 사진 가져오기'를 다시 누르세요.

## Mac 보관함 열기

`.trailback` 또는 `.journeylibrary` 폴더를 통째로 복사한 뒤 '보관함 열기…'로 여세요. 원본 사진 폴더는 따로 복사해야 합니다. 앱이 사진 폴더를 찾지 못하면 그 폴더를 오른쪽 클릭해 새 위치로 다시 연결하세요.

## Mac 앱과 다른 점

| | Mac | Windows·Linux |
|---|---|---|
| 배경 지도 | Apple 지도, 위성 지도 있음 | OpenFreeMap, 위성 지도 없음 |
| 장소 검색 | 오프라인 장소 자료. 일부 예전 여행은 Apple 지도도 사용 | OpenStreetMap 장소 자료 |
| 사진 속 글자 읽기 | Apple Vision | Windows OCR, Linux는 Tesseract |
| 사진 비교 | Apple Vision | ONNX Runtime으로 실행하는 DINOv2-small |
| RAW | macOS가 디코딩 | 파일에 든 미리보기 |
| 단축키 | ⌘ | Ctrl |

글자 읽기와 사진 비교 결과, 책의 줄바꿈은 조금 다를 수 있습니다.

## 알려진 한계

- 사진이 수천 장인 여행에서는 Windows의 **경로 다시 찾기**가 10분 넘게 걸릴 수 있습니다. 이전 빌드에서는 큰 여행 하나가 가끔 오류로 끝났습니다. 원인은 모르며, 이 버전으로 다섯 번 돌렸을 때는 나타나지 않았습니다.
- 느린 외장 드라이브에 둔 큰 보관함은 내장 드라이브에 둔 것보다 늦게 열립니다.
- 사진 가져오기는 Mac보다 느립니다. 만든 사진 2만 장으로 시험했을 때 Mac은 약 9초, Linux는 약 18초, Windows는 약 37초 걸렸습니다.
- 보관함에 저장된 썸네일이 없으면 일부 사진이 썸네일 없이 보일 수 있습니다.
- Linux에서는 이름이 올바른 UTF-8이 아닌 파일을 건너뜁니다. 건너뛴 개수는 가져오기 결과에 나옵니다.
- 네트워크 폴더에 새로 생긴 사진은 알아채는 데 몇 분 걸릴 수 있습니다.

## 개인정보

사진, 위치, 여행기는 이 PC에서 처리합니다. 배경 지도를 보내 주는 OpenFreeMap은 IP 주소와 화면이나 책에 나오는 지역을 알 수 있습니다. 없는 도로·장소 자료는 [README](../README.ko.md#개인정보)에 적은 대로 GitHub Releases에서 받습니다.

ONNX Runtime에 들어 있는 사용 정보 전송 기능은 꺼 두었습니다. 다만 Windows가 ETW 이벤트를 PC에 기록할 수는 있습니다. Windows 진단 기능이 이 이벤트를 Microsoft로 보낼 수 있는지는 확인하지 못했습니다.

## 제거

앱을 제거해도 보관함과 사진은 남습니다. Linux에서는 `~/.cache/com.trailback.app/`, `~/.local/share/io.github.jsoone24.trailback/`, `~/.local/share/Trailback/`도 남으며, 필요 없으면 지워도 됩니다.

## 빌드

Swift 6.3, Node 22, Rust와 Tauri 빌드에 필요한 도구를 준비하세요.

**Windows**: Swift for Windows와 Visual Studio Build Tools를 설치합니다. `SDKROOT`를 설정한 x64 Native Tools PowerShell에서 실행하세요.

```powershell
cd windows-app
npm ci
.\scripts\windows-core.ps1 -Sqlite <sqlite3.h가 있는 폴더> -SqliteLib <sqlite3.lib가 있는 폴더>
npx tauri build
```

**Linux**: [`windows-app/docker/ubuntu2204.Dockerfile`](../windows-app/docker/ubuntu2204.Dockerfile)에 적힌 Ubuntu 22.04 이미지로 빌드한 뒤 `windows-app`에서 `scripts/appimage-strip-hevc.sh`를 실행하세요. AppImage 도구가 함께 넣은 HEVC 디코더와 GPL 라이선스 JBIG 라이브러리를 빼는 과정입니다.

화면만 고칠 때는 `windows-app`에서 `npm run dev`를 실행하세요. 꾸며 낸 자료를 쓰므로 Swift가 필요 없습니다.

핵심 프로그램과 주고받는 메시지는 [TRAILBACKD.md](TRAILBACKD.md)에 있습니다.

## 라이선스

Trailback은 MIT 라이선스입니다. 함께 든 구성요소와 라이선스는 [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md)에 있습니다. 지도 자료 © OpenStreetMap contributors, ODbL 1.0.
