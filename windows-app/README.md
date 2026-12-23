# Trailback Windows·Linux 앱 (Tauri)

Windows와 Linux용 Trailback이다. 설치와 빌드는 [docs/WINDOWS_LINUX.ko.md](../docs/WINDOWS_LINUX.ko.md)에 있다. 화면은 Tauri 안의 웹 화면(Windows에서는 WebView2)이고, 지도는 MapLibre GL로 그린다. 계산은 Mac 앱과 같은 Swift 핵심이 맡는다. 핵심은 `trailbackd`라는 별도 프로그램으로 돌고, 표준 입출력으로 한 줄에 하나씩 JSON-RPC 2.0 메시지를 주고받는다(`Sources/trailbackd`, `Sources/TrailbackService`).

화면은 핵심이 준 값을 보여 주기만 한다. 선 모양, 날짜 색, 일정 줄, 표시 문구는 핵심이 정하고, 그래서 Mac과 결과가 같다.

## 폴더

| 폴더 | 하는 일 |
|---|---|
| `src/platform/` | Tauri를 아는 유일한 곳. trailbackd 시작과 줄 전달, 썸네일 파일 주소, 폴더 고르기. 나중에 Linux용으로 Electron을 쓰면 여기에 파일 하나만 더한다. |
| `src/core/` | JSON-RPC 클라이언트(`rpc.ts`)와 명령별 형식(`api.ts`). `Sources/TrailbackService/Messages.swift`와 맞춘다. |
| `src/map/` | MapLibre 지도. 선 굵기와 점선은 Mac의 `RecallMapStyle`을 따르고, 선마다 `style`과 `day`는 핵심이 정한다. |
| `src/ui/` | 화면들. 파일 이름은 대응하는 Mac 화면 이름을 따른다. |
| `src-tauri/` | Rust 껍데기. `core.rs`는 trailbackd를 띄우고 줄을 양쪽으로 넘길 뿐, JSON-RPC 내용은 모른다. |
| `dev/mock-trailbackd.mjs` | 꾸민 보관함으로 답하는 가짜 핵심. 화면만 고칠 때 쓴다. |

## 배경 지도

기본값은 [OpenFreeMap](https://openfreemap.org)(OpenStreetMap 벡터 타일, 무료, 키·계정 없음)이고 `src/map/tiles.ts`에서 바꾼다. 한 번 본 지도는 이 PC에 저장해 두어(`src/map/tileCache.ts`, 최대 200MB, 미리 받지 않음) 인터넷이 없어도 보인다. 본 적 없는 곳은 경로만 무늬 없는 바탕에 그린다.

## 실행

```
npm install
npm run dev        # 브라우저 http://localhost:1420 에서 화면만, 가짜 핵심 사용
npx tauri dev      # 앱으로 실행, 핵심은 TRAILBACKD가 가리키는 것
npx tauri build    # 설치 파일(NSIS): src-tauri/target/release/bundle
```

앱은 자기 실행 파일 옆의 `trailbackd(.exe)`를 찾는다. 개발할 때는 `TRAILBACKD`로 핵심을, `TRAILBACKD_ARGS`로 인자(예: `--resources ../Sources/Journey/Resources`)를 준다. 가짜 핵심을 쓰려면 `TRAILBACKD=node TRAILBACKD_ARGS=dev/mock-trailbackd.mjs`. `npm run dev`는 `TRAILBACKD`가 없으면 가짜 핵심을 쓴다.

보관함 경로를 첫 인자로 주면 그 보관함을 연다(`trailback.exe D:\Travel.trailback`). 브라우저에서는 `?library=<경로>`.

## Windows 설치 파일

설치 파일에는 trailbackd와 Swift 런타임 DLL이 함께 들어간다(`src-tauri/tauri.windows.conf.json`). `npx tauri build` 전에 한 번 만든다.

```
powershell -File scripts/windows-core.ps1 -Sqlite <sqlite3.h 폴더> -SqliteLib <sqlite3.lib 폴더>   # vcvars64 셸, SDKROOT 설정 후
```

- `src-tauri/binaries/trailbackd-x86_64-pc-windows-msvc.exe`: 앱 옆에 `trailbackd.exe`로 설치된다.
- `src-tauri/binaries/swift-runtime/`: 런타임 DLL. 앱이 trailbackd를 띄울 때 이 폴더를 PATH 앞에 둔다.
- `src-tauri/binaries/onnx/onnxruntime.dll`: 사진 유사도용 ONNX Runtime 1.29.0. 앱 옆에 설치된다(Windows 11의 System32 판이 먼저 잡히지 않도록).
- `src-tauri/binaries/Models/dinov2-small-int8.onnx`: 사진 유사도 모델. 둘 다 해시를 고정해 내려받는다.
- 모두 저장소에 올리지 않는다(`.gitignore`).

## Linux 패키지

Linux(WSL 포함)에서는 `npx tauri build` 한 번으로 deb, rpm, AppImage가 나온다. 그 전에 핵심을 먼저 빌드해 둔다.

```
scripts/linux-core.sh   # trailbackd 릴리스 빌드 → src-tauri/binaries/trailbackd-<triple>
npx tauri build
scripts/appimage-strip-hevc.sh   # AppImage에서 HEVC 디코더와 GPL JBIG 라이브러리를 뺀다
```

- 스크립트는 사진 비교용 ONNX Runtime(1.29.0)과 DINOv2-small int8 모델을 내려받아 해시를 확인한 뒤 함께 넣는다. 받은 파일은 `src-tauri/binaries/download-cache`에 남겨 다시 쓴다.
- Swift 런타임은 trailbackd 안에 정적으로 들어간다. 빌드하는 쪽에는 `libcurl4-openssl-dev`, `libxml2-dev`, `libheif-dev`, `libsqlite3-dev`가 있어야 한다.
- 설정은 `src-tauri/tauri.linux.conf.json`에 있고, Linux에서만 기본 설정에 덧씌워진다. Windows 빌드에는 영향이 없다.
- libheif 1.17.6과 그 libde265 플러그인은 `scripts/build-libheif.sh`로 직접 빌드해 패키지에 함께 싣는다(22.04의 libheif 1.12로는 부족하다. 빌드하는 컴퓨터에 `libde265-dev`가 필요하다). HEVC 디코더 libde265는 특허 때문에 싣지 않고 시스템 것을 쓴다. deb는 `libde265-0`을 의존성으로 받는다. deb와 rpm은 글자 인식용 Tesseract(한국어·영어 데이터 포함)를 의존성으로 받는다. Tesseract는 실행할 때 불러오므로 빌드에는 필요 없다. Tesseract(라이브러리와 한국어·영어 데이터)는 세 패키지 모두 안에 담고 있어 일반 `tauri build`만으로 들어간다. 시스템에 Tesseract가 있으면 그것을 쓰고, 없을 때만 안에 든 것을 불러온다. trailbackd가 실행 파일 옆 `lib/Trailback/lib/heif-plugins`로 libheif 플러그인 경로를 맞춘다. 안에 넣을 파일은 `linux-core.sh`가 빌드하는 컴퓨터의 `libtesseract5`, `tesseract-ocr-kor`, `tesseract-ocr-eng`에서 복사하므로 그 패키지가 깔려 있어야 한다.

## 문구 검사

- `npm run check:strings`: 화면 문구(한국어 키가 영어 표에 있는지, 한국어 화면에 영어가 새지 않는지)와 코어 문구(Swift 소스의 `String(localized:)`가 Mac 영어 표에 있는지)를 소스만 읽고 검사한다. 앱이나 코어를 띄우지 않는다.
- 예외는 `dev/check-strings.allow`, `dev/check-strings-english.allow`, `dev/check-core-strings.allow`에 한 줄씩 적는다.
