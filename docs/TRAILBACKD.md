# trailbackd

`trailbackd`는 Trailback의 계산 핵심을 화면 없이 돌리는 프로그램이다. Windows와 Linux 앱(`windows-app/`, Tauri)이 이걸 자식 프로세스로 띄워 쓴다. Mac 앱은 `JourneyCore`를 직접 부르고, trailbackd와 같은 코드를 쓴다. 코드는 `Sources/trailbackd`(진입점)와 `Sources/TrailbackService`(메서드)에 있다.

## 실행

```
trailbackd [--resources <폴더>] [--language en|ko]
```

- `--resources`: 시간대, 공항, 글꼴, 번역, 모델이 든 폴더. Mac 체크아웃에서는 `Sources/Journey/Resources`. 환경변수 `TRAILBACK_RESOURCES`로도 준다. 없으면 날이 사진이 찍힌 곳이 아니라 여행의 시간대를 따른다.
- `--language`: 답의 언어. Mac 밖에서만 쓰고, Mac은 시스템 언어를 따른다. 환경변수 `TRAILBACK_LANGUAGE`.
- 표준 출력에는 JSON 메시지만 나온다. 사람이 읽을 로그는 표준 오류로 간다.

| 환경변수 | 쓰임 |
|---|---|
| `TRAILBACKD_STATE_DIR` | 폴더 감시 허용 기록 같은 프로그램 상태를 둘 곳 |
| `TRAILBACKD_PLACE_STORE` | 장소 저장소 파일. 있으면 역·정류장 검색이 된다 |
| `TRAILBACK_PHOTO_MODEL`, `TRAILBACK_ONNXRUNTIME` | 사진 비교 모델과 ONNX Runtime 위치(Mac 밖) |
| `TRAILBACK_HEIC`, `TRAILBACK_LIBHEIF` | HEIC 읽기 방식과 libheif 위치(Mac 밖) |
| `TRAILBACK_BOOK_TRACE` | 책 레이아웃 기록을 쓸 파일(플랫폼끼리 레이아웃을 비교할 때 쓴다) |

## 메시지

한 줄에 JSON-RPC 2.0 메시지 하나(줄바꿈으로 구분). 시작하면 `hello`를 불러 `protocol`(지금 1)과 메서드 목록을 확인한다. 프로토콜이 맞지 않으면 `protocolMismatch`로 거절한다.

오류는 `error.code`, `error.message`, `error.data.kind`로 온다. 화면은 `kind`로 분기하고 `message`는 사용자에게 그대로 보여 준다. 잘 쓰는 kind는 `notFound`, `invalidParams`, `unknownMethod`, `protocolMismatch`, `core`다.

요청은 동시에 여러 개를 보낼 수 있다. 보관함은 하나의 actor가 지키므로 보관함을 건드리는 요청은 차례로 처리된다.

### 오래 걸리는 일

가져오기, 경로 계산, 책 만들기, 내보내기는 바로 `{jobID}`를 돌려주고 알림으로 진행을 알린다. 끝나는 알림 `job.done`에 결과가 실린다. 중단은 `job.cancel`.

| 알림 | 내용 |
|---|---|
| `job.progress` | `jobID`, `activity`, `help`, `fraction`, `canCancel` |
| `job.done` | `jobID`, `outcome`(`done`, `cancelled`, `failed`), `status`, `failure`, 일에 따른 결과(`report`, `book`, `question`, `analyzesTrip`, `tripID`, `semantic`, `aiJob`…) |
| `sources.watchChanged`, `photos.arrived` | 감시 중인 사진 폴더에 새 사진이 왔다 |
| `scenes.activity` | 쉬는 동안 장면 읽기의 상태(`activity`, `paused`, `applied`, `notice`) |

### 핵심이 화면에 묻는 것

`map.snapshot`: 책에 넣을 지도 그림을 화면이 그려 준다. 핵심이 보내는 요청이고 `id`는 `"core-N"` 꼴이다. `frame`(0~1 범위의 상자), `width`, `height`, `style`, `poi`를 받아 `{path, frame, attribution}`으로 답한다. 그릴 수 없으면 `error`로 답하고, 책은 도식 지도를 쓴다.

## 메서드

아래 표는 코드에서 뽑은 것이다. 파라미터 이름 뒤 `?`는 생략할 수 있다는 뜻이다. 결과의 모양은 처리하는 쪽 코드(`Sources/TrailbackService/TrailbackService*.swift`)와 화면의 `windows-app/src/core/api.ts`에 있다.

<!-- methods:begin -->

136 methods.

### hello

| Method | Parameters |
|---|---|
| `hello` | `protocolVersion`: number?, `locale`: text? |

### library

| Method | Parameters |
|---|---|
| `library.open` | `path`: text |
| `library.close` | none |
| `library.summary` | none |
| `library.create` | `path`: text, `title`: text? |
| `library.backup` | `path`: text |

### trips

| Method | Parameters |
|---|---|
| `trips.list` | none |

### trip

| Method | Parameters |
|---|---|
| `trip.open` | `tripID`: id |
| `trip.map` | `tripID`: id, `day`: text? |
| `trip.draft` | `tripID`: id?, `aroundPhotoID`: id? |
| `trip.periodPhotos` | `tripID`: id?, `saved`: ids?, `zone`: text?, `start`: text?, `end`: text?, `startZone`: text?, `endZone`: text?, `included`: ids?, `excluded`: ids?, `followsPeriod`: yes/no?, `datesChanged`: yes/no?, `draftStart`: time?, `draftEnd`: time?, `toggle`: id?, `clear`: yes/no?, `revert`: yes/no? |
| `trip.save` | `tripID`: id?, `title`: text, `start`: text, `end`: text, `zone`: text?, `startZone`: text?, `endZone`: text?, `photoIDs`: ids, `sourceIDs`: ids, `unusedModes`: texts?, `draftStart`: time?, `draftEnd`: time? |
| `trip.delete` | `tripID`: id |
| `trip.removal` | `tripID`: id |
| `trip.analyze` | `tripID`: id, `sendsToPublicServer`: yes/no?, `day`: text?, `photoIDs`: ids? |
| `trip.removePhotos` | `tripID`: id, `photoIDs`: ids |
| `trip.export` | `tripID`: id, `path`: text |
| `trip.import` | `path`: text |
| `trip.setTray` | `tripID`: id, `photoIDs`: ids, `held`: yes/no |

### day

| Method | Parameters |
|---|---|
| `day.photos` | `tripID`: id, `day`: text |
| `day.itinerary` | `tripID`: id, `day`: text |
| `day.modes` | `tripID`: id, `day`: text |
| `day.setUnusedMode` | `tripID`: id, `day`: text, `mode`: text, `unused`: yes/no |

### photo

| Method | Parameters |
|---|---|
| `photo.preview` | `photoID`: id, `maxPixelSize`: number? |
| `photo.info` | `photoID`: id |
| `photo.setTime` | `photoID`: id, `time`: time, `zone`: text, `tripID`: id? |
| `photo.shiftTimes` | `photoIDs`: ids, `seconds`: number, `tripID`: id? |
| `photo.setPlaces` | `places`: [PhotoPlaceParams], `name`: text? |
| `photo.restoreClock` | `revisionID`: id |
| `photo.restoreLocation` | `revisionID`: id |
| `photo.restoreGPS` | `photoID`: id, `maxPixelSize`: number? |
| `photo.subjects` | `photoID`: id |
| `photo.recordSubject` | `photoID`: id, `name`: text |
| `photo.removeSubject` | `photoID`: id, `subjectID`: id |
| `photo.subjectReview` | `photoID`: id, `subjectID`: id |
| `photo.timeZoneCandidates` | `photoID`: id, `tripID`: id? |
| `photo.setClockZone` | `photoID`: id, `timeZoneID`: text?, `repeatedTime`: text?, `tripID`: id? |
| `photo.clockZones` | `photoID`: id, `tripID`: id? |
| `photo.hide` | `tripID`: id, `photoIDs`: ids, `hidden`: yes/no |
| `photo.decideEstimate` | `tripID`: id, `photoID`: id, `decision`: text, `reopening`: text? |
| `photo.choosePlacement` | `tripID`: id, `photoID`: id, `choice`: text?, `previous`: text? |

### photos

| Method | Parameters |
|---|---|
| `photos.days` | `sourceID`: id?, `month`: text?, `day`: text?, `photoIDs`: ids?, `search`: text?, `semanticMatches`: [SemanticMatchParam]?, `groupsRAWCompanions`: yes/no? |
| `photos.semanticPolicy` | none |
| `photos.setSemanticPolicy` | `policy`: text |
| `photos.semanticSearch` | `query`: text, `photoIDs`: ids?, `confirmed`: yes/no?, `acknowledgePressure`: yes/no? |

### sources

| Method | Parameters |
|---|---|
| `sources.add` | `path`: text |
| `sources.rescan` | `sourceID`: id |
| `sources.remove` | `sourceID`: id |
| `sources.removal` | `sourceID`: id |
| `sources.relink` | `sourceID`: id, `path`: text |
| `sources.watch` | `sourceID`: id, `enabled`: yes/no |
| `sources.watchStatus` | none |
| `sources.watchReport` | `sourceID`: id |

### job

| Method | Parameters |
|---|---|
| `job.cancel` | `jobID`: id |

### journal

| Method | Parameters |
|---|---|
| `journal.insert` | `tripID`: id, `day`: text, `beforePhotoID`: id?, `title`: text?, `text`: text, `expectedRevisionID`: id? |
| `journal.setText` | `tripID`: id, `day`: text, `cellID`: id, `title`: text?, `text`: text, `expectedRevisionID`: id? |
| `journal.move` | `tripID`: id, `day`: text, `cellID`: id, `beforePhotoID`: id?, `toEnd`: yes/no?, `by`: number?, `expectedRevisionID`: id? |
| `journal.remove` | `tripID`: id, `day`: text, `cellID`: id, `expectedRevisionID`: id? |
| `journal.runOptions` | `tripID`: id, `day`: text, `photoID`: id, `picked`: ids? |
| `journal.runRefusal` | `tripID`: id, `day`: text, `firstPhotoID`: id, `lastPhotoID`: id, `expectedRevisionID`: id? |
| `journal.makeRun` | `tripID`: id, `day`: text, `firstPhotoID`: id, `lastPhotoID`: id, `expectedRevisionID`: id? |
| `journal.mergeRun` | `tripID`: id, `day`: text, `photoID`: id, `expectedRevisionID`: id? |
| `journal.unmakeRun` | `tripID`: id, `day`: text, `cellID`: id, `expectedRevisionID`: id? |
| `journal.setCover` | `tripID`: id, `day`: text, `cellID`: id, `photoID`: id, `expectedRevisionID`: id? |
| `journal.realign` | `tripID`: id, `day`: text, `expectedRevisionID`: id? |
| `journal.restorePoints` | `tripID`: id, `day`: text, `sessionStartRevisionID`: id? |
| `journal.restore` | `tripID`: id, `day`: text, `revisionID`: id, `expectedRevisionID`: id |
| `journal.attach` | `ext`: text, `name`: text?, `files`: texts?, `blobs`: [Blob]? |
| `journal.attachment` | `id`: text |
| `journal.groups` | `tripID`: id, `day`: text?, `photoIDs`: ids? |

### map

| Method | Parameters |
|---|---|
| `map.photoGroups` | `tripID`: id, `day`: text?, `viewport`: MapViewport |
| `map.places` | `tripID`: id, `day`: text?, `includedDays`: texts?, `until`: number? |

### places

| Method | Parameters |
|---|---|
| `places.search` | `text`: text, `tripID`: id?, `viewport`: SearchViewport? |

### settings

| Method | Parameters |
|---|---|
| `settings.localAI` | none |
| `settings.setLocalAI` | `sceneReading`: yes/no? |
| `settings.maps` | none |
| `settings.setMaps` | `fetchesFromInternet`: yes/no?, `offlineStorePath`: text?, `placeStorePath`: text? |
| `settings.deleteAutomaticAreas` | none |
| `settings.clearRouteCache` | none |
| `settings.models` | none |
| `settings.setModel` | `model`: text |
| `settings.rereadScenes` | none |

### hop

| Method | Parameters |
|---|---|
| `hop.setMode` | `tripID`: id, `movementID`: id, `mode`: text?, `name`: text?, `reverting`: yes/no? |
| `hop.revert` | `tripID`: id, `movementID`: id, `requestID`: text?, `start`: time?, `end`: time? |
| `hop.otherNames` | none |

### edit

| Method | Parameters |
|---|---|
| `edit.undo` | `token`: id |
| `edit.answer` | `followUpID`: id, `accept`: yes/no |

### route

| Method | Parameters |
|---|---|
| `route.draft` | `tripID`: id, `startPhotoID`: id?, `endPhotoID`: id?, `movementID`: id?, `routeID`: id? |
| `route.leg` | `tripID`: id?, `from`: [Double], `to`: [Double], `mode`: text |
| `route.save` | `tripID`: id, `startPhotoID`: id, `endPhotoID`: id, `waypoints`: [[Double]], `legs`: [RecallOwnerRoute.Leg], `routeID`: id?, `dayKey`: text? |
| `route.erase` | `routeID`: id |
| `route.followMissing` | `tripID`: id |

### maps

| Method | Parameters |
|---|---|
| `maps.estimate` | `tripID`: id, `quietly`: yes/no?, `asks`: yes/no? |
| `maps.fetch` | `tripID`: id, `publicServer`: yes/no, `thenAsk`: yes/no?, `quietly`: yes/no? |

### files

| Method | Parameters |
|---|---|
| `files.panel` | `kind`: text, `tripID`: id? |

### evidence

| Method | Parameters |
|---|---|
| `evidence.import` | `path`: text, `tripID`: id? |

### book

| Method | Parameters |
|---|---|
| `book.composition` | `tripID`: id, `day`: text? |
| `book.saveComposition` | `tripID`: id, `title`: text, `layout`: BookLayout, `includesMap`: yes/no, `includesRetainedPreviews`: yes/no?, `order`: ids, `selected`: ids, `captions`: [BookCaptionValue]?, `expectedRevisionID`: id? |
| `book.render` | `tripID`: id, `title`: text, `layout`: BookLayout, `includesMap`: yes/no, `includesRetainedPreviews`: yes/no?, `order`: ids, `selected`: ids, `captions`: [BookCaptionValue]?, `expectedRevisionID`: id? |
| `book.savePDF` | `pdfPath`: text, `to`: text |

### signs

| Method | Parameters |
|---|---|
| `signs.suggestions` | `tripID`: id |
| `signs.read` | `tripID`: id |
| `signs.accept` | `tripID`: id, `photoID`: id, `wholeBlock`: yes/no? |
| `signs.dismiss` | `tripID`: id, `photoID`: id, `wholeBlock`: yes/no? |

### block

| Method | Parameters |
|---|---|
| `block.rename` | `tripID`: id, `name`: text, `namerID`: id?, `photoID`: id?, `start`: time? |

### landmark

| Method | Parameters |
|---|---|
| `landmark.visits` | `tripID`: id |
| `landmark.answer` | `tripID`: id, `visitID`: id, `decision`: text, `alternativeKey`: Int64? |

### placeStop

| Method | Parameters |
|---|---|
| `placeStop.save` | `tripID`: id, `id`: id?, `name`: text?, `latitude`: number?, `longitude`: number?, `time`: time?, `timeIsEstimate`: yes/no?, `kind`: text? |
| `placeStop.remove` | `tripID`: id, `id`: id |

### move

| Method | Parameters |
|---|---|
| `move.join` | `tripID`: id, `start`: time, `end`: time, `apart`: yes/no, `takesPhotos`: yes/no? |

### ai

| Method | Parameters |
|---|---|
| `ai.state` | `photoID`: id, `tripID`: id? |
| `ai.models` | none |
| `ai.setPolicy` | `feature`: text, `policy`: text, `model`: text? |
| `ai.readPhoto` | `photoID`: id, `tripID`: id?, `includeText`: yes/no?, `forceNew`: yes/no?, `confirmed`: yes/no?, `acknowledgePressure`: yes/no? |
| `ai.correlate` | `resultID`: id, `forceNew`: yes/no?, `confirmed`: yes/no?, `acknowledgePressure`: yes/no? |
| `ai.run` | `jobID`: id, `acknowledgePressure`: yes/no? |
| `ai.cancelQueued` | `jobID`: id |
| `ai.review` | `resultID`: id, `decision`: text, `text`: text, `reason`: text? |
| `ai.restoreReview` | `reviewID`: id |
| `ai.raw` | `resultID`: id |

### suggestions

| Method | Parameters |
|---|---|
| `suggestions.list` | `tripID`: id, `day`: text? |
| `suggestions.acceptAll` | `tripID`: id, `day`: text? |

### suggestion

| Method | Parameters |
|---|---|
| `suggestion.accept` | `tripID`: id, `id`: text |
| `suggestion.dismiss` | `tripID`: id, `id`: text |

### network

| Method | Parameters |
|---|---|
| `network.import` | `path`: text, `origin`: text?, `attribution`: text?, `license`: text?, `includeTransportWays`: yes/no? |

### scenes

| Method | Parameters |
|---|---|
| `scenes.status` | none |
| `scenes.setIdle` | `on`: yes/no |
| `scenes.pause` | none |
| `scenes.resume` | none |

### roadFile

| Method | Parameters |
|---|---|
| `roadFile.datasets` | none |
| `roadFile.choices` | `tripID`: id |
| `roadFile.setChoices` | `tripID`: id, `choices`: [RoadChoiceValue] |
| `roadFile.legs` | `tripID`: id, `day`: text?, `through`: time? |

### clock

| Method | Parameters |
|---|---|
| `clock.doubts` | `tripID`: id |
| `clock.answerDoubt` | `tripID`: id, `camera`: text, `dismissed`: yes/no |

### air

| Method | Parameters |
|---|---|
| `air.stops` | `tripID`: id, `day`: text? |

<!-- methods:end -->
