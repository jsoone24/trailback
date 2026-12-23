# Trailback

여행 사진 폴더를 불러오면 사진에 남은 시각과 위치로 하루하루의 이동 경로를 지도에 그려 주는 앱입니다. 잘못 추정한 경로는 고칠 수 있고, 사진 사이에 여행기를 쓰거나 여행을 PDF 책으로 만들 수도 있습니다. 원본 사진은 바꾸지 않습니다.

[내려받기](#내려받기) · [첫 여행 만들기](#첫-여행-만들기) · [사용 안내서](docs/GUIDE.ko.md) · [개인정보](#개인정보) · [English](README.md)

![여행 전체 지도에 표시한 자동차 경로, 곡선으로 그린 항공편과 주요 촬영지](screenshots/trip-map.jpg)

![하루 지도 옆에 촬영 순서대로 정리한 사진과 이동 기록](screenshots/day-map.jpg)

## 내려받기

| 시스템 | 필요한 환경 | 내려받기 |
|---|---|---|
| Mac | Apple Silicon, macOS 14 이상 | [1.0](https://github.com/jsoone24/trailback/releases/tag/v1.0) |
| Windows | Windows 10·11 64비트 | [0.1.0](https://github.com/jsoone24/trailback/releases/tag/v0.1.0-windows-linux) |
| Linux | 64비트, glibc 2.35 이상 (deb, rpm, AppImage) | [0.1.0](https://github.com/jsoone24/trailback/releases/tag/v0.1.0-windows-linux) |

앱은 한국어와 영어로 쓸 수 있습니다.

### Mac에 설치하기

1. `Trailback-1.0.dmg`를 받습니다. 릴리스 목록에 있는 도로·장소 데이터는 따로 받지 않아도 됩니다.
2. DMG를 열고 Trailback을 응용 프로그램 폴더로 옮깁니다.
3. Trailback을 엽니다. Apple Developer ID 서명과 공증이 없어서 macOS가 앱을 확인할 수 없다고 할 수 있습니다. 받은 곳을 믿을 수 있다면 **완료**를 누른 뒤 **시스템 설정 → 개인정보 보호 및 보안**에서 Trailback 옆의 **그래도 열기**를 누르세요.

Intel Mac에서는 실행되지 않습니다. 앱 언어는 Mac의 언어 설정을 따릅니다. Trailback만 다른 언어로 쓰려면 **시스템 설정 → 일반 → 언어 및 지역 → 응용 프로그램**에서 바꾸세요.

### Windows나 Linux에 설치하기

Windows 설치 파일에는 코드 서명이 없어 SmartScreen 경고가 뜰 수 있습니다. 받은 곳을 믿을 수 있다면 **추가 정보 → 실행**을 누르세요.

Linux 패키지 설치, HEIC 사진, Mac 앱과 다른 점은 [Windows·Linux 안내](docs/WINDOWS_LINUX.ko.md)에 있습니다.

## 첫 여행 만들기

Mac 앱을 기준으로 적었습니다. Windows와 Linux에서는 ⌘ 대신 Ctrl을 누르세요.

1. <b>파일 → 새 보관함…</b>을 고릅니다. 보관함에는 사진 정보와 미리보기가 저장되고, 사진 원본은 원래 폴더에 그대로 있습니다.
2. 사이드바에서 <b>사진 폴더 추가…</b>를 누릅니다.
3. 사이드바에서 <b>새 여행…</b>을 누릅니다. 아직 여행에 넣지 않은 사진을 보고 날짜와 사진을 추천해 줍니다.
4. **경로 다시 찾기**를 한 번 누르면 실제 도로를 따라 경로를 그립니다. Windows에서는 큰 여행의 경우 10분 넘게 걸릴 수 있습니다.
5. 하루 지도에서 선을 누르면 일정에서 그 구간을 볼 수 있습니다. 틀린 곳이 있으면 고치세요.

지도 읽는 법, 경로와 사진 고치기, 여행기 쓰기, 책 만들기는 [사용 안내서](docs/GUIDE.ko.md)에 있습니다.

## 개인정보

사진, 촬영 시각, 여행기는 내 컴퓨터에서 처리합니다. 다만 지도를 불러올 때는 인터넷에 연결하며, 이 요청으로 어느 지역을 여행했는지 드러날 수 있습니다.

| 서비스 | 연결하는 때 | 서비스가 알 수 있는 정보 |
|---|---|---|
| Apple 지도 (Mac) | 지도 배경이나 PDF에 넣을 지도를 불러올 때 | 화면이나 책에 나오는 지역. 이전 버전에서 Apple 검색을 허용한 여행은 검색어와 화면에 보이는 지역도 보냅니다. |
| OpenFreeMap (Windows, Linux) | 지도 배경이나 PDF에 넣을 지도를 불러올 때 | IP 주소와 화면이나 책에 나오는 지역 |
| GitHub Releases | 없는 도로·장소 데이터를 받을 때. 기본 설정에서는 자동으로 받습니다. | IP 주소, 파일 이름과 요청 범위. 이것으로 대략적인 지역과 표시 언어를 짐작할 수 있습니다. |
| OpenStreetMap 공개 서버(Overpass) | 도로 데이터가 부족하고 사용자가 동의했을 때만 | 이동 구간을 수백 m에서 1.5km까지 넓힌 위도·경도 범위 |

경로는 내 컴퓨터에서 계산합니다. 경로 좌표 목록을 외부 길찾기 서비스로 보내지 않습니다.

도로·장소 데이터를 자동으로 받지 않게 하려면 설정(⌘,)에서 **오프라인 지도에 없으면 인터넷에서 받기**를 끄세요. 데이터가 없는 구간은 사진 위치를 시간 순서대로 직선으로 잇습니다. 이미 받은 캐시는 **오프라인 지도 (OpenStreetMap) → 자동으로 받은 지역**에서 지역을 지우면 함께 지워집니다.

받는 용량은 [지도 데이터 다운로드와 캐시](docs/MAP_DOWNLOADS.ko.md)에, 요청별 자세한 내용은 [데이터 출처](docs/DATA_SOURCES.md)(영어)에 있습니다.

## 백업

보관함 폴더(`.trailback`, 예전 버전은 `.journeylibrary`)를 통째로 복사하세요. 사진 원본은 들어 있지 않으니 따로 백업해야 합니다.

## 알려진 한계

- 동영상과 사진 앱 보관함은 가져오지 못합니다.
- 위치 기록이 거의 없는 여행은 경로 없이 날짜별 사진만 보여 줍니다.
- 열차 이동은 가까운 선로, 걸린 시간, 사진 속 장면을 보고 추정합니다.
- 책에는 하루에 사진을 40장까지 넣습니다.

전체 목록은 [공통](docs/GUIDE.ko.md#알려진-한계)과 [Windows·Linux](docs/WINDOWS_LINUX.ko.md#알려진-한계)로 나누어 적었습니다.

## 소스에서 빌드하기

Windows와 Linux는 [빌드](docs/WINDOWS_LINUX.ko.md#빌드)를 보세요. Mac 앱을 빌드하려면 Xcode 26 이상(macOS 26 SDK, Swift 6)이 필요하며, Xcode 27.3과 Swift 6.4.4에서 확인했습니다. 만든 앱은 macOS 14 이상에서 실행됩니다.

```sh
swift test
./script/build_and_run.sh --release
```

스크립트가 `dist/Trailback.app`을 만들어 엽니다. Trailback이 실행 중이면 먼저 종료하세요. 이 앱은 빌드한 Mac에서만 쓰도록 ad-hoc 서명을 합니다. 코드의 Swift 모듈에는 작업 이름 Journey가 남아 있습니다.

CI는 `swift test --disable-sandbox --experimental-maximum-parallelization-width 3`을 실행합니다. 테스트에는 합성 데이터만 씁니다. 실제 사진은 저장소에 넣지 마세요. 빌드 스크립트와 시간대 스크립트는 [script/README.md](script/README.md)(영어)에서 설명합니다.

## 라이선스

Trailback 코드는 [MIT 라이선스](LICENSE)입니다. 지도 데이터 © OpenStreetMap contributors, ODbL.

앱에 든 글꼴, 시간대 경계, 공항 데이터는 [데이터 출처](docs/DATA_SOURCES.md)에, Windows·Linux 패키지에 든 구성요소는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다.
