import Darwin
import Foundation
import JourneyCore

/// `JourneyTool build-place-store`: builds the offline place store once from an OpenStreetMap planet (or
/// any .osm.pbf) with osmium, which only this step needs: public-transport lines and stops, airports,
/// place names and landmark footprints. Rerunning the same command resumes after the last osmium step
/// that finished; every file it makes is listed in `state.json`, and only those are removed.
///
/// No step needs a node index on disk: the rail and ferry routes, stations and places are small enough
/// for osmium's in-memory index (checked before each step), and bus routes are taken as relations only.
enum BuildPlaceStore {
    static let usage = "build-place-store --planet <file.osm.pbf> [--out <file.sqlite>] [--work <folder>] [--osmium <path>] [--pilot <west,south,east,north>] [--keep-filtered] [--no-register] [--restart] [--allow-contention]"

    struct Options {
        var planet: URL, out: URL, work: URL
        var osmium: String
        var pilot: [Double]?
        var keepFiltered = false, register = true, restart = false, allowContention = false
    }

    struct State: Codable {
        var builderFormat = 2
        var planetPath = "", planetSize: Int64 = 0, planetModified = 0.0, planetMD5 = ""
        var osmiumVersion = "", osmBase = ""
        var combined = false, linesR = false, split = false
        var created: [String] = []
    }

    enum Failure: LocalizedError {
        case usage(String), refused(String), command(String)
        var errorDescription: String? {
            switch self {
            case .usage(let text): "\(text)\nUsage: JourneyTool \(BuildPlaceStore.usage)"
            case .refused(let text), .command(let text): text
            }
        }
    }

    /// What the build has done and made, saved after each step.
    final class Ledger {
        var state: State
        let file: URL?
        init(state: State, file: URL?) { self.state = state; self.file = file }
        func record(_ url: URL) { if !state.created.contains(url.path) { state.created.append(url.path) } }
        func save() throws { if let file { try JSONEncoder().encode(state).write(to: file, options: .atomic) } }
    }

    // MARK: Options

    static func options(_ arguments: [String]) throws -> Options {
        var values: [String: String] = [:], flags = Set<String>()
        var position = 0
        while position < arguments.count {
            let argument = arguments[position]
            switch argument {
            case "--planet", "--out", "--work", "--osmium", "--pilot":
                guard position + 1 < arguments.count else { throw Failure.usage("\(argument)에 값이 없습니다.") }
                values[argument] = arguments[position + 1]; position += 2
            case "--keep-filtered", "--no-register", "--restart", "--allow-contention": flags.insert(argument); position += 1
            default: throw Failure.usage("알 수 없는 인자: \(argument)")
            }
        }
        func url(_ path: String, folder: Bool = false) -> URL {
            URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: folder).standardizedFileURL
        }
        guard let planetPath = values["--planet"] else { throw Failure.usage("--planet이 필요합니다.") }
        let planet = url(planetPath)
        let out = values["--out"].map { url($0) } ?? planet.deletingLastPathComponent().appending(path: OfflinePlaceStore.fileName)
        let work = values["--work"].map { url($0, folder: true) } ?? out.deletingLastPathComponent().appending(path: "journey-place-build")
        let osmium = values["--osmium"] ?? (FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/osmium") ? "/opt/homebrew/bin/osmium" : BuildRoadStore.which("osmium") ?? "osmium")
        var pilot: [Double]?
        if let text = values["--pilot"] {
            let numbers = text.split(separator: ",").compactMap { Double($0) }
            guard numbers.count == 4, numbers[0] < numbers[2], numbers[1] < numbers[3] else { throw Failure.usage("--pilot은 서,남,동,북 순서의 도(degree) 넷입니다.") }
            pilot = numbers
        }
        return Options(planet: planet, out: out, work: work, osmium: osmium, pilot: pilot, keepFiltered: flags.contains("--keep-filtered"),
            register: !flags.contains("--no-register"), restart: flags.contains("--restart"), allowContention: flags.contains("--allow-contention"))
    }

    // MARK: Safety

    /// The road store's build is left alone: its folder and its store are never written to.
    static func refuseRoadBuildPaths(_ options: Options) throws {
        for url in [options.out, options.work] {
            if url.pathComponents.contains("journey-road-build") || url.lastPathComponent == OfflineRoadStore.fileName
                || url.lastPathComponent == OfflineRoadStore.fileName + ".part" {
                throw Failure.refused("도로 자료의 파일이나 작업 폴더에는 쓰지 않습니다: \(url.path)")
            }
        }
        guard options.out.pathExtension == "sqlite" else { throw Failure.refused("--out은 .sqlite 파일 경로입니다: \(options.out.path)") }
    }

    /// Two builds reading the planet at once slow each other down and may fill the drive.
    static func refuseContention() throws {
        let text = (try? BuildRoadStore.output("/bin/ps", ["-Ao", "pid=,comm=,args="])) ?? ""
        let me = getpid()
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count >= 2, let pid = Int32(fields[0]), pid != me else { continue }
            let command = String(fields[1]), arguments = fields.count > 2 ? String(fields[2]) : ""
            let name = (command as NSString).lastPathComponent
            if (name == "JourneyTool" && arguments.contains("build-road-store")) || name == "osmium" || name == "aria2c" {
                throw Failure.refused("도로 자료를 만드는 중이라 끝난 뒤에 시작합니다. (pid \(pid) \(name))")
            }
        }
    }

    // MARK: Run

    static func run(_ arguments: [String]) async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let options = try options(arguments)
        let files = FileManager.default
        guard files.fileExists(atPath: options.planet.path) else { throw Failure.refused("planet 파일이 없습니다: \(options.planet.path)") }
        try refuseRoadBuildPaths(options)
        try BuildRoadStore.refuseWhileDownloading(options.planet)
        print("[0/6] 확인 중…")
        if !options.allowContention { try refuseContention() }
        let osmiumVersion = try BuildRoadStore.checkOsmium(options.osmium)
        BuildRoadStore.keepAwake()

        let stateFile = options.work.appending(path: "state.json")
        if options.restart, let old = try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile)) {
            BuildRoadStore.removeCreated(old.created, keeping: [])
            try? files.removeItem(at: stateFile)
            print("이전 작업에서 만든 파일 \(old.created.count)개를 지웠습니다.")
        }
        let ledger = Ledger(state: (try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile))) ?? State(), file: stateFile)
        func record(_ path: URL) { ledger.record(path) }
        func save() throws { try ledger.save() }
        let workExisted = files.fileExists(atPath: options.work.path)
        try files.createDirectory(at: options.work, withIntermediateDirectories: true)
        if !workExisted { record(options.work) }
        record(stateFile)

        let attributes = try files.attributesOfItem(atPath: options.planet.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        if ledger.state.planetPath != options.planet.path || ledger.state.planetSize != size || ledger.state.planetModified != modified || ledger.state.planetMD5.isEmpty {
            print("[0/6] planet 파일 확인 중 (md5, 몇 분 걸립니다)…")
            let md5 = try BuildRoadStore.output("/sbin/md5", ["-q", options.planet.path]).trimmingCharacters(in: .whitespacesAndNewlines)
            let sidecar = URL(fileURLWithPath: options.planet.path + ".md5")
            if let expected = (try? String(contentsOf: sidecar, encoding: .utf8))?.split(whereSeparator: \.isWhitespace).first.map(String.init),
               expected.lowercased() != md5.lowercased() {
                throw Failure.refused("md5가 맞지 않습니다: \(md5), \(sidecar.lastPathComponent)에는 \(expected). 아무것도 지우지 않았습니다.")
            }
            let same = ledger.state.planetPath == options.planet.path && ledger.state.planetSize == size && ledger.state.planetModified == modified
            if !same { ledger.state.combined = false; ledger.state.linesR = false; ledger.state.split = false }
            ledger.state.planetPath = options.planet.path; ledger.state.planetSize = size; ledger.state.planetModified = modified; ledger.state.planetMD5 = md5
        }
        ledger.state.osmiumVersion = osmiumVersion
        ledger.state.osmBase = (try? BuildRoadStore.output(options.osmium, ["fileinfo", "-g", "header.option.osmosis_replication_timestamp", options.planet.path]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try save()
        try BuildRoadStore.requireRoom(options.work, 40 * BuildRoadStore.gigabyte, "작업 폴더")

        if let pilot = options.pilot {
            let folder = options.work.appending(path: "pilot")
            record(folder); try save()
            let extract = folder.appending(path: "pilot.osm.pbf"), cutBox = folder.appending(path: "pilot-box.txt")
            let boxText = pilot.map { String($0) }.joined(separator: ",")
            let cutStarted = Date()
            // A cut of the same box that a failed pilot left is used again; everything else in the folder is made anew.
            if (try? String(contentsOf: cutBox, encoding: .utf8)) == boxText, files.fileExists(atPath: extract.path) {
                for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name != extract.lastPathComponent && name != cutBox.lastPathComponent {
                    try? files.removeItem(at: folder.appending(path: name))
                }
            } else {
                try? files.removeItem(at: folder)
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                print("[pilot] 시험 영역 잘라내는 중…")
                try BuildRoadStore.runOsmium(options.osmium, ["extract", "-b", boxText, "-s", "smart",
                    options.planet.path, "-f", "pbf,add_metadata=false", "-o", extract.path, "--overwrite"])
                try boxText.write(to: cutBox, atomically: true, encoding: .utf8)
            }
            let cutSeconds = Date().timeIntervalSince(cutStarted)
            let box = "\(Int64((pilot[1] * 1e7).rounded())),\(Int64((pilot[0] * 1e7).rounded())),\(Int64((pilot[3] * 1e7).rounded())),\(Int64((pilot[2] * 1e7).rounded()))"
            let pilotLedger = Ledger(state: State(), file: nil)
            let store = folder.appending(path: OfflinePlaceStore.fileName)
            let started = Date()
            let (counts, times) = try pipeline(options, input: extract, work: folder, out: store, ledger: pilotLedger,
                meta: meta(ledger.state, coverage: box))
            let seconds = Date().timeIntervalSince(started)
            try check(store, counts: counts)
            let inputBytes = ((try? files.attributesOfItem(atPath: extract.path))?[.size] as? NSNumber)?.int64Value ?? 1
            let storeBytes = ((try? files.attributesOfItem(atPath: store.path))?[.size] as? NSNumber)?.int64Value ?? 0
            let ratio = Double(size) / Double(max(1, inputBytes))
            print("시험 영역 · 입력 \(BuildRoadStore.gigabytes(inputBytes)) (잘라내기 \(BuildRoadStore.duration(cutSeconds))) · 자료 \(BuildRoadStore.gigabytes(storeBytes)) · \(BuildRoadStore.duration(seconds))")
            print("단계별 · " + times.map { "\($0.0) \(BuildRoadStore.duration($0.1))" }.joined(separator: " · "))
            print("전체 추정 · 자료 약 \(BuildRoadStore.gigabytes(Int64(Double(storeBytes) * ratio))) · 읽기·묶기 약 \(BuildRoadStore.duration((seconds - (times.first?.1 ?? 0) - (times.dropFirst().first?.1 ?? 0)) * ratio)) + planet 두 번 읽기 (각 10–30분)")
            if options.keepFiltered {
                print("시험 자료를 남겼습니다: \(folder.path)")
            } else {
                try? files.removeItem(at: folder)
                ledger.state.created.removeAll { $0 == folder.path }; try save()
            }
            return
        }

        let started = Date()
        let coverage = BuildRoadStore.headerCoverage(options.osmium, options.planet) ?? "-900000000,-1800000000,900000000,1800000000"
        let outFolder = options.out.deletingLastPathComponent()
        if !files.fileExists(atPath: outFolder.path) { try files.createDirectory(at: outFolder, withIntermediateDirectories: true); record(outFolder) }
        record(options.out); record(URL(fileURLWithPath: options.out.path + ".part")); try save()
        let (counts, _) = try pipeline(options, input: options.planet, work: options.work, out: options.out, ledger: ledger,
            meta: meta(ledger.state, coverage: coverage))
        try check(options.out, counts: counts)
        try writeSearchList(OfflinePlaceStore.open(options.out), to: nil)
        if options.register, let defaults = JourneyToolPreferences.app() {
            OfflinePlaceStore.register(options.out, in: defaults)
            defaults.synchronize()
            print("앱에 등록했습니다: \(options.out.path)")
        }
        let storeBytes = ((try? files.attributesOfItem(atPath: options.out.path))?[.size] as? NSNumber)?.int64Value ?? 0
        var keep = [options.out.path]
        if options.keepFiltered { keep += ["combined.osm.pbf", "lines-r.osm.pbf", "transit.osm.pbf", "places.osm.pbf", "areas.osm.pbf"].map { options.work.appending(path: $0).path } + [options.work.path] }
        BuildRoadStore.removeCreated(ledger.state.created, keeping: keep)
        let k = BuildRoadStore.korean
        print("장소·노선 자료를 만들었습니다: \(options.out.path) · \(BuildRoadStore.gigabytes(storeBytes)) · 노선 \(k(counts.lines)) · 정류장 \(k(counts.stops)) · 명소 \(k(counts.landmarks)) · 공항 \(k(counts.airports)) · \(BuildRoadStore.duration(Date().timeIntervalSince(started)))")
    }

    static let searchUsage = "build-place-search [--store <file.sqlite>] [--out <file.sqlite>]"

    /// `JourneyTool build-place-search`: the name list the app's place search reads, for a store built
    /// before the list was part of the build. Beside the store unless `--out` says otherwise (the app
    /// looks only beside the store).
    static func runSearchList(_ arguments: [String]) throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        var values: [String: String] = [:]
        var position = 0
        while position < arguments.count {
            let argument = arguments[position]
            guard ["--store", "--out"].contains(argument), position + 1 < arguments.count else {
                throw Failure.refused("알 수 없는 인자: \(argument)\nUsage: JourneyTool \(searchUsage)")
            }
            values[argument] = (arguments[position + 1] as NSString).expandingTildeInPath; position += 2
        }
        let store: OfflinePlaceStore
        if let path = values["--store"] {
            store = try OfflinePlaceStore.open(URL(fileURLWithPath: path))
        } else if let found = OfflinePlaceStore.resolve(JourneyToolPreferences.reading()) {
            store = found
        } else { throw Failure.refused("장소·노선 자료를 찾지 못했습니다. --store로 알려 주세요.") }
        try writeSearchList(store, to: values["--out"].map { URL(fileURLWithPath: $0) })
    }

    static func writeSearchList(_ store: OfflinePlaceStore, to out: URL?) throws {
        let url = out ?? PlaceSearchIndex().location(for: store)
        print("장소 찾기 목록 만드는 중: \(url.path)")
        let started = Date()
        let summary = try PlaceSearchIndex.write(store, to: url) { entries in print("  장소 \(BuildRoadStore.korean(entries))") }
        print("장소 찾기 목록을 만들었습니다: 장소 \(BuildRoadStore.korean(summary.entries)) · 열쇠말 \(BuildRoadStore.korean(summary.keys)) · \(String(format: "%.0fMB", Double(summary.bytes) / 1e6)) · \(BuildRoadStore.duration(Date().timeIntervalSince(started)))")
    }

    // MARK: Hosted pack

    static let packUsage = "export-place-pack --store <places.sqlite> --out <new folder> [--part-bytes <n>] [--chunk-log2 <n>] [--samples <n>]"

    static func packOptions(_ arguments: [String]) throws -> (store: URL, out: URL, options: HostedPlacePack.ExportOptions) {
        func refuse(_ text: String) -> Failure { .refused("\(text)\nUsage: JourneyTool \(packUsage)") }
        var values: [String: String] = [:]
        var position = 0
        while position < arguments.count {
            let argument = arguments[position]
            guard ["--store", "--out", "--part-bytes", "--chunk-log2", "--samples"].contains(argument) else { throw refuse("알 수 없는 인자: \(argument)") }
            guard position + 1 < arguments.count else { throw refuse("\(argument)에 값이 없습니다.") }
            values[argument] = arguments[position + 1]; position += 2
        }
        guard let store = values["--store"], let out = values["--out"] else { throw refuse("--store와 --out이 필요합니다.") }
        var options = HostedPlacePack.ExportOptions()
        // The export checks every option again before it writes anything; a count it cannot use is
        // refused here with the usage.
        func number(_ flag: String, _ path: WritableKeyPath<HostedPlacePack.ExportOptions, Int>, _ allowed: ClosedRange<Int>) throws {
            guard let text = values[flag] else { return }
            guard let value = Int(text), allowed.contains(value) else { throw refuse("\(flag)은 \(allowed.lowerBound)…\(allowed.upperBound)의 정수입니다.") }
            options[keyPath: path] = value
        }
        try number("--part-bytes", \.partBytes, 1...Int.max); try number("--chunk-log2", \.chunkLog2, HostedPlacePack.chunkLog2s)
        try number("--samples", \.samples, HostedPlacePack.sampleCounts)
        return (URL(fileURLWithPath: (store as NSString).expandingTildeInPath).standardizedFileURL,
                URL(fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL, options)
    }

    /// `JourneyTool export-place-pack`: lays a place store's places and airports out as the static files a
    /// host serves with range requests (`HostedPlacePack`), with their Korean and English names beside
    /// them, checks every row and a number of spots against the store, and uploads nothing. The store is
    /// only read. A difference between the pack and the store ends the command with an error and leaves
    /// `<out>.part`.
    static func runExportPack(_ arguments: [String]) throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let (store, out, options) = try packOptions(arguments)
        BuildRoadStore.keepAwake()
        let started = Date()
        let report: HostedPlacePack.ExportReport
        do { report = try HostedPlacePack.export(store: store, to: out, options: options) { print($0) } }
        catch let error as OfflinePlaceStore.Unavailable { throw Failure.refused("장소·노선 자료나 만든 장소 묶음을 읽지 못했습니다 (\(error)): \(store.path)") }
        print("장소 묶음을 만들었습니다: \(out.path) · \(report.packID) · \(BuildRoadStore.duration(Date().timeIntervalSince(started)))")
    }

    static let checkPackUsage = "check-place-pack --store <places.sqlite> --cache <folder> --box <south,west,north,east> [--box …] [--spots <n per side>] | check-place-pack --library <journey library> [--store <places.sqlite> | --pack <folder>] [--language <code>]"

    /// `JourneyTool check-place-pack`: fetches from the stand-in place pack this run names in its
    /// environment (`JOURNEY_ROAD_PACK_URL` and `JOURNEY_PLACE_PACK_ID`, this Mac's own address only)
    /// what naming a grid of spots in each box reads, keeps it in `--cache`, and compares what the kept
    /// chunks answer with what the store answers: the name of each spot, the landmarks to visit and the
    /// airports around it, and the landmarks and airports of each whole box. The store is only read and
    /// no other host is asked. A difference, or anything that could not be fetched, ends the command
    /// with an error.
    static func runCheckPack(_ arguments: [String]) async throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        func refuse(_ text: String) -> Failure { .refused("\(text)\nUsage: JourneyTool \(checkPackUsage)") }
        if arguments.first == "--library" {
            // `--language <code>` reads names as a reader of that language would (a BCP 47 identifier, "ja-JP").
            var arguments = arguments, reader: String?
            if let at = arguments.firstIndex(of: "--language"), at > 1, at + 1 < arguments.count {
                reader = arguments[at + 1]; arguments.removeSubrange(at...(at + 1))
            }
            guard arguments.count == 2 || (arguments.count == 4 && ["--store", "--pack"].contains(arguments[2])) else {
                throw refuse("--library에는 보관함 하나와, 고른다면 --store나 --pack 하나, --language 하나만 줍니다.")
            }
            let names = reader.map { AppLanguage.placeNameLanguages(english: $0.hasPrefix("en"), preferred: [$0]) } ?? AppLanguage.placeNameLanguages
            let packLanguages = (names.first == "en" ? ["en"] : ["ko", "en"]) + names.filter(OfflineNames.otherLanguages.contains)
            if let reader { print("읽는 언어: \(reader) → \(names.joined(separator: ", "))") }
            let given = arguments.count == 4 ? URL(fileURLWithPath: (arguments[3] as NSString).expandingTildeInPath).standardizedFileURL : nil
            let source: PlaceStoreSource?
            do {
                source = try given.map { url in
                    arguments[2] == "--store" ? PlaceStoreSource(store: try OfflinePlaceStore.open(url, languages: names), languages: packLanguages)
                        : PlaceStoreSource(store: try OfflinePlaceStore.open(pack: url, languages: packLanguages), languages: packLanguages)
                }
            } catch { throw Failure.refused("\(arguments[2])로 준 자료를 열지 못했습니다 (\(error)): \(arguments[3])") }
            return try await runCheckPackLibrary(arguments[1], source: source)
        }
        var values: [String: String] = [:], boxes: [E7Box] = []
        var position = 0
        while position < arguments.count {
            let argument = arguments[position]
            guard ["--store", "--cache", "--box", "--spots"].contains(argument) else { throw refuse("알 수 없는 인자: \(argument)") }
            guard position + 1 < arguments.count else { throw refuse("\(argument)에 값이 없습니다.") }
            let value = arguments[position + 1]; position += 2
            guard argument == "--box" else { values[argument] = value; continue }
            let ends = value.split(separator: ",").compactMap { Double($0) }
            guard ends.count == 4, ends[0] < ends[2], ends[1] < ends[3], ends[0] >= -90, ends[2] <= 90, ends[1] >= -180, ends[3] <= 180 else { throw refuse("--box는 남,서,북,동 순서의 도입니다: \(value)") }
            let low = E7Point(latitude: ends[0], longitude: ends[1]), high = E7Point(latitude: ends[2], longitude: ends[3])
            boxes.append(E7Box(south: Int64(low.lat), west: Int64(low.lon), north: Int64(high.lat), east: Int64(high.lon)))
        }
        guard let storePath = values["--store"], let cachePath = values["--cache"], !boxes.isEmpty else { throw refuse("--store, --cache와 --box가 필요합니다.") }
        let side = try values["--spots"].map { text -> Int in
            guard let value = Int(text), (1...40).contains(value) else { throw refuse("--spots는 1…40의 정수입니다.") }
            return value
        } ?? 6
        guard let named = HostedPlacePackHost.launchStandIn else {
            throw refuse("이 Mac의 대역 장소 묶음을 환경 변수로 알려 주세요: \(HostedRoadPackHost.addressVariable)=http://127.0.0.1:<port>/<path> \(HostedPlacePackHost.idVariable)=<pack id>")
        }
        let cache = URL(fileURLWithPath: (cachePath as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        guard let client = HostedPlacePackClient(baseURL: named.baseURL, packID: named.packID, cacheRoot: cache) else { throw refuse("장소 묶음의 주소나 id를 쓸 수 없습니다.") }
        let store: OfflinePlaceStore
        do { store = try OfflinePlaceStore.open(URL(fileURLWithPath: (storePath as NSString).expandingTildeInPath).standardizedFileURL) }
        catch { throw Failure.refused("장소·노선 자료를 읽지 못했습니다 (\(error)): \(storePath)") }

        // A grid of spots in each box, and the boxes each kind of question about them puts to the rows:
        // what naming a spot reads (`PlaceStoreSource.nameAsks`), landmarks 1 km around a spot and in
        // the whole box, airports 50 km around a spot and in the whole box.
        let languages = ["ko", "en"]
        var spots: [E7Point] = [], landmarkBoxes = boxes, airportBoxes = boxes
        for box in boxes {
            for row in 0..<side {
                for column in 0..<side {
                    let lat = Double(box.south) + Double(box.north - box.south) * (Double(row) + 0.5) / Double(side)
                    let lon = Double(box.west) + Double(box.east - box.west) * (Double(column) + 0.5) / Double(side)
                    let spot = E7Point(lat: Int32(lat.rounded()), lon: Int32(lon.rounded()))
                    spots.append(spot)
                    landmarkBoxes.append(OfflinePlaceGeometry.box(around: spot, metres: 1_000))
                    airportBoxes.append(OfflinePlaceGeometry.box(around: spot, metres: 50_000))
                }
            }
        }
        func keptBytes() -> (files: Int, bytes: Int) {
            let files = (try? FileManager.default.contentsOfDirectory(at: client.cache.folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return (files.count, files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) })
        }
        var asks: [HostedPlacePackClient.Ask] = PlaceStoreSource.nameAsks(spots.compactMap(\.coordinate))
        asks.append((landmarkBoxes, [.landmark])); asks.append((airportBoxes, [.airport]))
        let before = keptBytes()
        var clock = Date()
        let fetched = try await client.prepare(asks, languages: languages)
        let first = Date().timeIntervalSince(clock), after = keptBytes()
        print(String(format: "받기: %@ · %.2f초 · 둔 파일 %d개 %d바이트 (새로 %d개 %d바이트) · 상자 %d개, 지점 %d곳", fetched ? "모두 받음" : "받지 못한 것이 있음", first,
                     after.files, after.bytes, after.files - before.files, after.bytes - before.bytes, boxes.count, spots.count))
        clock = Date()
        let again = try await client.prepare(asks, languages: languages)
        print(String(format: "다시 받기: %@ · %.2f초 · 둔 파일 %d개", again ? "모두 있음" : "없는 것이 있음", Date().timeIntervalSince(clock), keptBytes().files))
        guard fetched, again, let kept = client.store(languages: languages) else { throw Failure.command("장소 묶음에서 받지 못한 것이 있습니다.") }

        // The same questions of the store and of the kept chunks.
        var different: [String] = [], names = 0, byArea = 0, landmarks = 0, airports = 0, questions = 0
        var storeSeconds = 0.0, packSeconds = 0.0
        func compare<T: Equatable>(_ what: String, _ count: (T) -> Int, _ ask: (OfflinePlaceStore.Reader) throws -> T) throws -> Int {
            var clock = Date()
            let fromStore = try ask(storeReader)
            storeSeconds += Date().timeIntervalSince(clock); clock = Date()
            let fromPack = try ask(packReader)
            packSeconds += Date().timeIntervalSince(clock)
            questions += 1
            if fromStore != fromPack { different.append(what) }
            return count(fromStore)
        }
        let storeReader = try store.reader(), packReader = try kept.reader()
        do {
            for spot in spots {
                guard let coordinate = spot.coordinate else { continue }
                names += try compare("이름 \(spot.latitude),\(spot.longitude)", { (name: OfflinePlaceName?) in
                    if let name, OfflinePlaceClass.areaClasses.contains(name.placeClass.rawValue) || name.placeClass == .aerodrome { byArea += 1 }
                    return name == nil ? 0 : 1
                }) { try $0.placeName(at: coordinate, languages: languages) }
                let near = OfflinePlaceGeometry.box(around: spot, metres: 1_000), wide = OfflinePlaceGeometry.box(around: spot, metres: 50_000)
                landmarks += try compare("명소 \(spot.latitude),\(spot.longitude)", \.count) { try $0.landmarks(in: near, minRank: 15, squares: true) }
                airports += try compare("공항 \(spot.latitude),\(spot.longitude)", \.count) { try $0.airports(in: wide) }
            }
            for box in boxes {
                landmarks += try compare("상자의 명소 \(box)", \.count) { try $0.landmarks(in: box, minRank: 15, squares: true) }
                airports += try compare("상자의 공항 \(box)", \.count) { try $0.airports(in: box) }
            }
        } catch { throw Failure.command("물음에 답하지 못했습니다 (\(error)).") }
        print(String(format: "물음 %d개: 다른 답 %d개 · 이름 있는 지점 %d곳 (그중 공항·섬·보호구역·행정구역 이름 %d곳), 명소 %d곳, 공항 %d곳 · 자료 %.2f초, 묶음 %.2f초",
                     questions, different.count, names, byArea, landmarks, airports, storeSeconds, packSeconds))
        guard different.isEmpty else { throw Failure.command("자료와 묶음의 답이 다릅니다: \(different.prefix(8).joined(separator: " · "))") }
    }

    /// `JourneyTool check-place-pack --library`: runs the place steps of a route calculation on each trip
    /// of a library as the app does, with the place source the app would use in this run's environment:
    /// the place store when one opens, else the hosted place pack (a stand-in on this Mac named by
    /// `JOURNEY_ROAD_PACK_URL` and `JOURNEY_PLACE_PACK_ID`; `JOURNEY_NO_OFFLINE_STORES=1` goes without
    /// the stores). The pack's chunks are kept where the app keeps them, under this run's home folder.
    /// Prints what each trip's library holds afterwards and what was kept. The library is written to,
    /// so it is given a copy or a synthetic one. A host that cannot be reached is not an error: the
    /// line says so and the library keeps what it had. With `--store` or `--pack` the place steps read
    /// that store file, or the pack in that folder, instead, and nothing in Settings is read or changed.
    static func runCheckPackLibrary(_ path: String, source given: PlaceStoreSource? = nil) async throws {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let library: LibrarySession, trips: [(id: UUID, title: String)]
        do { library = try LibrarySession.open(at: url); trips = try await library.snapshot().trips.trips.map { ($0.trip.id, $0.trip.title) } }
        catch { throw Failure.refused("보관함을 열지 못했습니다 (\(error)): \(url.path)") }
        let source: PlaceStoreSource
        if let given { source = given } else { source = await PlaceStoreSource.currentWithin() }
        func keptBytes() -> (files: Int, bytes: Int) {
            guard let folder = source.pack?.cache.folder else { return (0, 0) }
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return (files.count, files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) })
        }
        if let store = source.store { print("장소·노선 자료에서 읽습니다: \(store.url.path) · \(store.buildID)") }
        else if let pack = source.pack { print("장소 묶음에서 받습니다: \(pack.base.absoluteString) · 언어 \(source.languages.joined(separator: ",")) · 두는 곳 \(pack.cache.folder.path)") }
        else if let block = source.block { print("장소·노선 자료의 디스크가 답하지 않았거나 읽기가 허용되지 않아 묻지 않습니다 (\(block)).") }
        else { print("장소·노선 자료도, 받을 장소 묶음도 없습니다 (인터넷에서 받기가 꺼져 있거나 묶음을 알리지 않음).") }
        for trip in trips {
            let before = keptBytes(), clock = Date()
            let complete = try await source.fill(tripID: trip.id, in: library)
            let after = keptBytes()
            let held = try await library.placesHeld(tripID: trip.id)
            func some(_ texts: [String]) -> String { texts.isEmpty ? "" : " (\(texts.prefix(4).joined(separator: ", ")))" }
            print(String(format: "%@ · %@ · %.2f초 · 둔 파일 %d개 %d바이트 (새로 %d개 %d바이트)", trip.title,
                         source.answers ? (complete ? "모두 있음" : "받지 못한 것이 있음") : "묻지 않음", Date().timeIntervalSince(clock),
                         after.files, after.bytes, after.files - before.files, after.bytes - before.bytes))
            print("  이름 붙은 곳 \(held.names.count)곳\(some(held.names)) · 공항 \(held.airports.count)곳\(some(held.airports))"
                  + " · 명소 후보 \(held.landmarkCandidates.count)곳\(some(held.landmarkCandidates)) · 방문한 명소 \(held.visits.count)곳\(some(held.visits))")
        }
        source.pack?.prune()
    }

    /// `fill-place-names --osm-names`: the objects with a name in another language are taken from each file
    /// with osmium (`tags-filter`, then `cat` as OPL), their names read by key, and added to the store.
    static func fillOtherNames(_ store: URL, from inputs: [URL], work: URL, osmium: String, started: Date) throws {
        _ = try BuildRoadStore.checkOsmium(osmium)
        var keys = Set<String>()
        for code in OfflineNames.otherLanguages {
            keys.insert("name:\(code)")
            let parts = code.split(separator: "-")
            if parts.count == 2, parts[1].count == 4 { keys.insert("name:\(parts[0])-\(parts[1].prefix(1).uppercased())\(parts[1].dropFirst())") }
        }
        let expressions = work.appending(path: "other-names.txt")
        try (keys.sorted().map { "nwr/\($0)" }.joined(separator: "\n") + "\n").write(to: expressions, atomically: true, encoding: .utf8)
        var names: [(key: Int64, language: String, name: String)] = []
        var objects = 0
        for input in inputs {
            guard FileManager.default.fileExists(atPath: input.path) else { throw Failure.refused("파일이 없습니다: \(input.path)") }
            let filtered = work.appending(path: "other-names-\(input.deletingPathExtension().deletingPathExtension().lastPathComponent).osm.pbf")
            print("다른 언어 이름이 있는 것 고르는 중: \(input.lastPathComponent)")
            try BuildRoadStore.runOsmium(osmium, ["tags-filter", input.path, "-e", expressions.path, "-R", "-f", "pbf,add_metadata=false", "--overwrite", "-o", filtered.path])
            var pending = Data()
            try stream(osmium, ["cat", filtered.path, "-f", "opl,add_metadata=false", "-o", "-"], log: work.appending(path: "osmium-other-names.log"), record: { _ in }) { chunk in
                pending.append(chunk)
                guard let last = pending.lastIndex(of: 10) else { return }
                pending[pending.startIndex...last].withUnsafeBytes { raw in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    var start = 0
                    for index in 0..<bytes.count where bytes[index] == 10 {
                        if let found = OfflinePlaceStoreBuilder.otherNames(oplLine: UnsafeBufferPointer(rebasing: bytes[start..<index])) {
                            objects += 1
                            for (language, name) in found.names { names.append((found.key, language, name)) }
                        }
                        start = index + 1
                    }
                }
                pending = Data(pending[(last + 1)...])
            }
            try? FileManager.default.removeItem(at: filtered)
        }
        print("다른 언어 이름: 개체 \(BuildRoadStore.korean(objects)) · 이름 \(BuildRoadStore.korean(names.count))")
        let kept = try OfflinePlaceStoreBuilder.addOtherNames(store, names: names, source: inputs.map(\.lastPathComponent).joined(separator: ","), temporaryFolder: work)
        print("장소·공항에 붙인 이름: " + kept.sorted { $0.key < $1.key }.map { "\($0.key) \(BuildRoadStore.korean($0.value))" }.joined(separator: " · "))
        print("다른 언어 이름을 채웠습니다 · \(BuildRoadStore.duration(Date().timeIntervalSince(started)))")
        try writeSearchList(OfflinePlaceStore.open(store), to: nil)
    }

    static let demoStoreUsage = "make-place-store-demo <new folder>"

    /// `JourneyTool make-place-store-demo`: writes a small place store of made-up places around the
    /// positions of the `make-route-demo` trip (a park and a monument at its photo, a town, two
    /// airfields, hamlets and sights around them, and some thousands of villages three degrees away
    /// that the trip never asks for), with the builder the real store is made with. For trying the hosted place pack
    /// on this Mac without the real store: `export-place-pack` lays it out, any static server on this
    /// Mac's own address serves it, and `check-place-pack --library` reads a demo library through it.
    static func runDemoStore(_ arguments: [String]) throws {
        guard arguments.count == 1 else { throw Failure.refused("Usage: JourneyTool \(demoStoreUsage)") }
        let folder = URL(fileURLWithPath: (arguments[0] as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        guard !FileManager.default.fileExists(atPath: folder.path) else { throw Failure.refused("이미 있는 곳에는 만들지 않습니다: \(folder.path)") }
        let work = folder.appending(path: "work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        func feature(_ type: String, _ id: Int, _ tags: [String: String], at point: (Double, Double), half: Double? = nil) throws -> String {
            var properties: [String: Any] = ["@type": type, "@id": id]
            for (key, value) in tags { properties[key] = value }
            let geometry: [String: Any]
            if let half {
                let (s, w, n, e) = (point.0 - half, point.1 - half, point.0 + half, point.1 + half)
                geometry = ["type": "MultiPolygon", "coordinates": [[[[w, s], [e, s], [e, n], [w, n], [w, s]]]]]
            } else { geometry = ["type": "Point", "coordinates": [point.1, point.0]] }
            return String(decoding: try JSONSerialization.data(withJSONObject: ["type": "Feature", "geometry": geometry, "properties": properties], options: [.sortedKeys]), as: UTF8.self)
        }
        // The demo trip's photo with a position is at 37.001, 127.001; its track runs a few hundred metres around.
        let photo = (37.001, 127.001)
        let sight = ["historic": "monument", "wikipedia": "en:Demo"]
        var features = [
            try feature("way", 7, ["leisure": "park", "name": "Demo Park", "name:ko": "데모 공원", "name:en": "Demo Park"], at: photo, half: 0.002),
            try feature("way", 21, sight.merging(["name": "Demo Monument", "name:ko": "데모 기념탑", "wikidata": "Q1"]) { $1 }, at: photo, half: 0.0002),
            try feature("node", 9, ["place": "town", "name": "Demoville", "name:ko": "데모 마을"], at: (photo.0 + 0.01, photo.1 + 0.01)),
            try feature("way", 58, ["aeroway": "aerodrome", "iata": "QDA", "icao": "QQDA", "name": "Demo Airport", "name:ko": "데모 공항", "aerodrome:type": "international"],
                        at: (photo.0 + 0.1, photo.1 + 0.1), half: 0.01),
            try feature("way", 59, ["aeroway": "aerodrome", "iata": "QDB", "icao": "QQDB", "name": "Demo Airfield", "aerodrome:type": "international"],
                        at: (photo.0 - 0.2, photo.1 + 0.2), half: 0.01),
        ]
        for index in 0..<400 {
            let step = (0.002 * Double(index % 20), 0.002 * Double(index / 20))
            features.append(try feature("node", 1_000 + index, ["place": "hamlet", "name": "Demo Hamlet \(index)", "name:ko": "데모 작은 마을 \(index)"],
                                        at: (photo.0 + 0.05 + step.0, photo.1 - 0.09 + step.1)))
            features.append(try feature("node", 2_000 + index, sight.merging(["name": "Demo Sight \(index)", "name:ko": "데모 명소 \(index)", "wikidata": "Q\(2_000 + index)"]) { $1 },
                                        at: (photo.0 + 0.3 + step.0, photo.1 + 0.3 + step.1)))
        }
        // Three degrees away, where nothing of the demo trip reaches: most of the pack, and never fetched for it.
        for index in 0..<6_000 {
            features.append(try feature("node", 10_000 + index, ["place": "village", "name": "Demo Far Village \(index)", "name:ko": "데모 먼 마을 \(index)"],
                                        at: (photo.0 + 3 + 0.002 * Double(index % 100), photo.1 + 3 + 0.002 * Double(index / 100))))
        }
        let url = folder.appending(path: OfflinePlaceStore.fileName)
        let builder = try OfflinePlaceStoreBuilder(store: url, temporaryFolder: work)
        try builder.finishTransit()
        try builder.feedPlaces(Data(features.joined(separator: "\n").utf8))
        let counts = try builder.finish(meta: ["coverage": "-900000000,-1800000000,900000000,1800000000", "osm_base": "2000-01-01T00:00:00Z"])
        print("만든 장소 \(counts.places)곳, 공항 \(counts.airports)곳 (지어낸 자료)")
        print(url.path)
    }

    static func meta(_ state: State, coverage: String) -> [String: String] {
        ["source_file": URL(fileURLWithPath: state.planetPath).lastPathComponent, "source_size": String(state.planetSize),
         "source_md5": state.planetMD5, "osm_base": state.osmBase, "coverage": coverage, "osmium_version": state.osmiumVersion,
         "builder": "build-place-store 1", "built_at": ISO8601DateFormatter().string(from: Date())]
    }

    // MARK: Filters

    static let transitFilter = """
        r/route=subway,train,light_rail,tram,monorail,ferry
        r/public_transport=stop_area
        nw/railway=station,halt,tram_stop,subway_entrance
        nw/public_transport=station,stop_position,platform
        n/highway=bus_stop
        nw/amenity=ferry_terminal
        """
    static let placeFilter = """
        nwr/aeroway=aerodrome
        n/place=city,town,village,hamlet,borough,suburb,quarter,neighbourhood,locality,square,island,islet
        w/place=square,islet
        nwr/tourism=attraction,museum,viewpoint,theme_park,zoo,aquarium,gallery,artwork
        nwr/historic
        nwr/leisure=park,garden,stadium,water_park
        nwr/amenity=place_of_worship,theatre,arts_centre,marketplace
        nwr/man_made=tower,lighthouse,obelisk,observatory
        nwr/building=cathedral,church,temple,mosque,shrine,synagogue,castle,palace
        n/natural=peak,volcano,waterfall
        """
    /// The outlines that name a spot by holding it: administrative and protected-area boundaries,
    /// nature reserves, islands, islets and archipelagos (`OfflinePlaceClass.area`).
    static let areaFilter = """
        wr/boundary=protected_area,national_park,administrative
        wr/leisure=nature_reserve
        wr/place=island,islet,archipelago
        """
    static let areaExportConfig = """
        {"attributes":{"type":true,"id":true},"include_tags":["name","name:*","wikidata","wikipedia","boundary","admin_level","protect_class","place","leisure"]}
        """
    static let exportConfig = """
        {"attributes":{"type":true,"id":true},"include_tags":["name","name:*","wikidata","wikipedia","tourism","historic","heritage","memorial","leisure","amenity","man_made","building","natural","place","population","aeroway","aerodrome:type","iata","icao"]}
        """

    /// Stages 1–6 on one input. The two filtered copies of the input are kept between runs; reading and
    /// packing run in one go.
    static func pipeline(_ options: Options, input: URL, work: URL, out: URL, ledger: Ledger, meta: [String: String]) throws -> (OfflinePlaceStoreBuilder.Counts, [(String, Double)]) {
        let files = FileManager.default
        func record(_ url: URL) { ledger.record(url) }
        func save() throws { try ledger.save() }
        var times: [(String, Double)] = []
        func timed<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
            let started = Date()
            defer { times.append((name, Date().timeIntervalSince(started))) }
            return try body()
        }
        let combined = work.appending(path: "combined.osm.pbf"), linesR = work.appending(path: "lines-r.osm.pbf")
        let transit = work.appending(path: "transit.osm.pbf"), places = work.appending(path: "places.osm.pbf"), areas = work.appending(path: "areas.osm.pbf")
        let pass1 = work.appending(path: "pass1.txt"), transitText = work.appending(path: "transit.txt"), placeText = work.appending(path: "places.txt")
        let areaText = work.appending(path: "areas.txt")
        let config = work.appending(path: "export.json"), areaConfig = work.appending(path: "areas-export.json")
        for (url, text) in [(pass1, transitFilter + "\n" + placeFilter + "\n" + areaFilter), (transitText, transitFilter), (placeText, placeFilter),
                            (areaText, areaFilter), (config, exportConfig), (areaConfig, areaExportConfig)] {
            record(url)
            try (text + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        let pbf = "pbf,pbf_compression=lz4,add_metadata=false"
        func filter(_ name: String, _ source: URL, _ arguments: [String], into target: URL) throws {
            let part = URL(fileURLWithPath: target.path + ".part")
            record(part); record(target); try save()
            try BuildRoadStore.runOsmium(options.osmium, ["tags-filter", source.path] + arguments + ["-f", pbf, "--progress", "--overwrite", "-o", part.path])
            try? files.removeItem(at: target)
            try files.moveItem(at: part, to: target)
        }
        // Stage 1: every rail and ferry route, station, stop, airport, place, landmark and named outline, with what they reference.
        if !ledger.state.combined || (!files.fileExists(atPath: combined.path) && !ledger.state.split) {
            print("[1/6] 노선·장소 고르는 중 (osmium tags-filter)…")
            try timed("[1/6]") { try filter("[1/6]", input, ["-e", pass1.path], into: combined) }
            ledger.state.combined = true; try save()
        }
        // Stage 2: bus routes and route masters as relations only; their ways are matched by id, never drawn.
        if !ledger.state.linesR || !files.fileExists(atPath: linesR.path) {
            print("[2/6] 버스 노선 고르는 중 (osmium tags-filter -R)…")
            try timed("[2/6]") {
                try filter("[2/6]", input, ["r/route=bus,trolleybus", "r/route_master=subway,train,light_rail,tram,monorail,bus,trolleybus,ferry", "-R"], into: linesR)
            }
            ledger.state.linesR = true; try save()
        }
        // Stage 3: the transit, place and area parts, each with the nodes and members it needs.
        let transitInfo = work.appending(path: "transit.fileinfo.json"), placeInfo = work.appending(path: "places.fileinfo.json")
        let areaInfo = work.appending(path: "areas.fileinfo.json")
        if !ledger.state.split || !files.fileExists(atPath: transit.path) || !files.fileExists(atPath: places.path) || !files.fileExists(atPath: areas.path) {
            print("[3/6] 나누는 중…")
            try timed("[3/6]") {
                try filter("[3/6]", combined, ["-e", transitText.path], into: transit)
                try filter("[3/6]", combined, ["-e", placeText.path], into: places)
                try filter("[3/6]", combined, ["-e", areaText.path], into: areas)
                for (file, info) in [(transit, transitInfo), (places, placeInfo), (areas, areaInfo)] {
                    record(info)
                    try BuildRoadStore.output(options.osmium, ["fileinfo", "-e", "-j", file.path]).write(to: info, atomically: true, encoding: .utf8)
                }
            }
            ledger.state.split = true; try save()
            if !options.keepFiltered { try? files.removeItem(at: combined) }
        }
        let transitCounts = try objectCounts(transitInfo), placeCounts = try objectCounts(placeInfo), areaCounts = try objectCounts(areaInfo)
        print("나눈 자료 · 노선 쪽 점 \(BuildRoadStore.korean(transitCounts.nodes)) 선 \(BuildRoadStore.korean(transitCounts.ways)) 관계 \(BuildRoadStore.korean(transitCounts.relations)) · 장소 쪽 점 \(BuildRoadStore.korean(placeCounts.nodes)) 선 \(BuildRoadStore.korean(placeCounts.ways)) 관계 \(BuildRoadStore.korean(placeCounts.relations))")
        // No disk index and no swapping: each half's node locations must fit in memory.
        let memory = Double(ProcessInfo.processInfo.physicalMemory)
        print("지역 경계 쪽 점 \(BuildRoadStore.korean(areaCounts.nodes)) 선 \(BuildRoadStore.korean(areaCounts.ways)) 관계 \(BuildRoadStore.korean(areaCounts.relations))")
        for counts in [transitCounts, placeCounts, areaCounts] {
            let needed = Double(counts.nodes) * 16
            guard needed <= memory * 0.35 else {
                throw Failure.refused(String(format: "점이 너무 많아 메모리에 담을 수 없습니다 (필요 %.1fGB)", needed / 1e9))
            }
        }

        // Stage 4: lines and stops.
        let builder = try OfflinePlaceStoreBuilder(store: out, temporaryFolder: work)
        record(work.appending(path: "place-stage.sqlite"))
        do {
            try timed("[4/6]") {
                let progress = BuildRoadStore.Progress(stage: "[4/6] 노선·정류장 읽는 중", total: transitCounts.total, unit: "개체")
                try stream(options.osmium, ["add-locations-to-ways", transit.path, "--keep-member-nodes", "--ignore-missing-nodes", "-i", "flex_mem",
                                            "-f", "opl,add_metadata=false,locations_on_ways=true", "-o", "-"], log: work.appending(path: "osmium-transit.log"), record: record) { chunk in
                    try builder.feedTransit(chunk)
                    progress.show(builder.counts.nodesIn + builder.counts.waysIn + builder.counts.relationsIn, nodes: 0)
                }
                progress.finish()
                try stream(options.osmium, ["cat", linesR.path, "-f", "opl,add_metadata=false", "-o", "-"], log: work.appending(path: "osmium-lines.log"), record: record) { chunk in
                    try builder.feedTransit(chunk)
                }
                print("[4/6] 노선 잇는 중…")
                try builder.finishTransit()
                let c = builder.counts
                print("노선 \(c.lines) (" + OfflineTransitMode.allCases.map { "\($0) \(c.linesByMode[String(describing: $0)] ?? 0)" }.joined(separator: ", ")
                    + ") · 버린 노선 \(c.linesDropped) · 정류장 \(c.stops) · 역 묶음 \(c.stopAreas) · 노선 정류장 \(c.lineStops) · 노선 선 \(c.lineWays) · 위치 없는 선 \(c.missingWays) · 위치 없는 정류장 \(c.missingStops)")
            }
            // Stage 5: places and landmarks; osmium assembles every area.
            try timed("[5/6]") {
                let progress = BuildRoadStore.Progress(stage: "[5/6] 장소·명소 읽는 중", total: nil, unit: "개체")
                try stream(options.osmium, ["export", places.path, "-c", config.path, "-f", "geojsonseq", "-x", "print_record_separator=false",
                                            "--geometry-types=point,polygon", "-i", "flex_mem", "-o", "-"], log: work.appending(path: "osmium-places.log"), record: record) { chunk in
                    try builder.feedPlaces(chunk)
                    progress.show(builder.counts.featuresIn, nodes: 0)
                }
                progress.finish()
                // The outlines on their own, after the places, so their node index is not held beside the places'.
                let areaProgress = BuildRoadStore.Progress(stage: "[5/6] 지역 경계 읽는 중", total: nil, unit: "개체")
                try stream(options.osmium, ["export", areas.path, "-c", areaConfig.path, "-f", "geojsonseq", "-x", "print_record_separator=false",
                                            "--geometry-types=polygon", "-i", "flex_mem", "-o", "-"], log: work.appending(path: "osmium-areas.log"), record: record) { chunk in
                    try builder.feedAreas(chunk)
                    areaProgress.show(builder.counts.areas, nodes: 0)
                }
                areaProgress.finish()
            }
            // Stage 6: pack.
            print("[6/6] 묶고 확인하는 중…")
            let counts = try timed("[6/6]") { try builder.finish(meta: meta) }
            return (counts, times)
        } catch {
            builder.discard()
            throw error
        }
    }

    struct ObjectCounts { var nodes = 0, ways = 0, relations = 0; var total: Int { nodes + ways + relations } }
    static func objectCounts(_ url: URL) throws -> ObjectCounts {
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let count = (object?["data"] as? [String: Any])?["count"] as? [String: Any]
        func value(_ key: String) -> Int { (count?[key] as? NSNumber)?.intValue ?? 0 }
        return ObjectCounts(nodes: value("nodes"), ways: value("ways"), relations: value("relations"))
    }

    /// Runs osmium and hands its output to `feed` in 4 MiB reads; osmium's warnings go to a log file.
    static func stream(_ osmium: String, _ arguments: [String], log: URL, record: (URL) -> Void, feed: (Data) throws -> Void) throws {
        record(log)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: osmium)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = try FileHandle(forWritingTo: log)
        try process.run()
        let reader = pipe.fileHandleForReading
        do {
            while true {
                let chunk = try reader.read(upToCount: 4 << 20) ?? Data()
                if chunk.isEmpty { break }
                try feed(chunk)
            }
        } catch {
            process.terminate(); process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let tail = (try? String(contentsOf: log, encoding: .utf8))?.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " / ") ?? ""
            throw Failure.command("osmium \(arguments[0])이 \(process.terminationStatus)로 끝났습니다: \(tail). 같은 명령으로 다시 실행하면 이어서 합니다.")
        }
        let warnings = (try? String(contentsOf: log, encoding: .utf8))?.split(whereSeparator: \.isNewline).count ?? 0
        if warnings > 0 { print("osmium \(arguments[0]) 알림 \(warnings)줄 (\(log.lastPathComponent))") }
    }

    /// Opens the new store as the app does, reconciles its counts and times its questions.
    static func check(_ url: URL, counts: OfflinePlaceStoreBuilder.Counts) throws {
        let store = try OfflinePlaceStore.open(url)
        print("장소 \(counts.featuresIn) 읽음 = 장소 \(counts.places) + 공항 \(counts.airports) + 이름 없음 \(counts.droppedUnnamed) + 작은 것 \(counts.droppedMinor) + 분류 밖 \(counts.droppedUnclassified) + 읽을 수 없음 \(counts.droppedInvalid) + 겹침 \(counts.droppedDuplicate) · 명소 \(counts.landmarks) · 넓은 지역 \(counts.regions) · 지역 경계 \(counts.areas)")
        if counts.featuresAccounted != counts.featuresIn { print("주의: 읽은 장소와 나눈 장소의 수가 다릅니다.") }
        let points = try store.randomPoints(200)
        let report = try store.measure(at: points)
        let p = OfflinePlaceStore.SampleReport.percentile
        print(String(format: "표본 %d곳 · 이름 p50 %.3f초 p95 %.3f초 · 명소 p50 %.3f초 p95 %.3f초 · 정류장 p50 %.3f초 p95 %.3f초 · 이름 찾음 %d곳",
            report.samples, p(report.nameSeconds, 0.5), p(report.nameSeconds, 0.95), p(report.landmarkSeconds, 0.5), p(report.landmarkSeconds, 0.95),
            p(report.stopSeconds, 0.5), p(report.stopSeconds, 0.95), report.named))
    }
}

// MARK: - Names from Wikidata

extension BuildPlaceStore {
    static let wikidataUsage = "fill-place-names --wikidata <wikidata-…-all.json.bz2> [--store <file.sqlite>] [--work <folder>] [--workers <n>] [--by-name [--save-matches <file>]] | fill-place-names --from-matches <file> [--store <file.sqlite>] | fill-place-names --osm-names <file.osm.pbf>[,<file.osm.pbf>…] --store <file.sqlite> [--work <folder>] [--osmium <path>]"

    /// `JourneyTool fill-place-names`: gives the store's places without a Korean or English name the
    /// Wikidata label of their `wikidata` item, read from a local JSON dump (nothing is asked online),
    /// then writes the place search list again. The dump is a chain of bzip2 streams, so each worker
    /// decompresses its own run of streams with /usr/bin/bzip2; lines cut at a run's edge are joined.
    /// With `--by-name`, places without a `wikidata` tag take the names of the item whose label is their
    /// name and whose point (P625) is within two kilometres of theirs (or their size), when one is. With
    /// `--save-matches` the matches are written to a file instead, and `--from-matches` fills from such a file.
    /// With `--osm-names`, the store's places and airports take their names in the other languages
    /// (`OfflineNames.otherLanguages`) from the `name:<code>` tags of the OpenStreetMap files the build
    /// read (its kept `places.osm.pbf` and `areas.osm.pbf`), by key; nothing else in the store changes.
    static func runWikidataNames(_ arguments: [String]) throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        var values: [String: String] = [:]
        var position = 0
        let byName = arguments.contains("--by-name")
        let arguments = arguments.filter { $0 != "--by-name" }
        while position < arguments.count {
            let argument = arguments[position]
            guard ["--wikidata", "--store", "--work", "--workers", "--save-matches", "--from-matches", "--osm-names", "--osmium"].contains(argument), position + 1 < arguments.count else {
                throw Failure.refused("알 수 없는 인자: \(argument)\nUsage: JourneyTool \(wikidataUsage)")
            }
            values[argument] = (arguments[position + 1] as NSString).expandingTildeInPath; position += 2
        }
        let store: URL
        if let path = values["--store"] { store = URL(fileURLWithPath: path) }
        else if let found = OfflinePlaceStore.resolve(JourneyToolPreferences.reading()) { store = found.url }
        else { throw Failure.refused("장소·노선 자료를 찾지 못했습니다. --store로 알려 주세요.") }
        let work = values["--work"].map { URL(fileURLWithPath: $0) } ?? store.deletingLastPathComponent().appending(path: "wikidata-work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let workers = max(1, Int(values["--workers"] ?? "") ?? max(1, ProcessInfo.processInfo.activeProcessorCount - 2))
        BuildRoadStore.keepAwake()
        let started = Date()
        /// Gives the places the names of the matches taken (`resolve`), and writes the search list again.
        func fillByName(_ matched: [OfflinePlaceWikidataNames.NameMatch], source: String) throws {
            let resolved = OfflinePlaceWikidataNames.resolve(matched, classes: try OfflinePlaceWikidataNames.classes(in: store, of: matched))
            print("이름과 위치가 맞는 장소 \(BuildRoadStore.korean(resolved.count))곳 (한국어 \(BuildRoadStore.korean(resolved.filter { $0.names.ko != nil }.count)) · 영어 \(BuildRoadStore.korean(resolved.filter { $0.names.en != nil }.count)))")
            let filled = try OfflinePlaceWikidataNames.fill(store, byName: resolved, source: source, temporaryFolder: work)
            print("이름과 위치로 채웠습니다: 한국어 \(BuildRoadStore.korean(filled.ko)) · 영어 \(BuildRoadStore.korean(filled.en)) · \(BuildRoadStore.duration(Date().timeIntervalSince(started)))")
            try writeSearchList(OfflinePlaceStore.open(store), to: nil)
        }
        if let paths = values["--osm-names"] {
            guard values["--store"] != nil else { throw Failure.usage("--osm-names에는 --store가 필요합니다.") }
            let osmium = values["--osmium"] ?? (FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/osmium") ? "/opt/homebrew/bin/osmium" : BuildRoadStore.which("osmium") ?? "osmium")
            return try fillOtherNames(store, from: paths.split(separator: ",").map { URL(fileURLWithPath: String($0)) }, work: work, osmium: osmium, started: started)
        }
        if let path = values["--from-matches"] {
            let file = URL(fileURLWithPath: path)
            let matched = String(decoding: try Data(contentsOf: file), as: UTF8.self).split(separator: "\n").compactMap(OfflinePlaceWikidataNames.NameMatch.init(line:))
            print("읽은 짝 \(BuildRoadStore.korean(matched.count))개")
            return try fillByName(matched, source: file.lastPathComponent)
        }
        guard let dumpPath = values["--wikidata"] else { throw Failure.usage("--wikidata가 필요합니다.") }
        let dump = URL(fileURLWithPath: dumpPath)

        let wanted = try OfflinePlaceWikidataNames.wanted(in: store)
        let unlinked = byName ? try OfflinePlaceWikidataNames.unlinked(in: store) : nil
        print("이름이 빈 장소의 Wikidata 항목 \(BuildRoadStore.korean(wanted.count))개")
        if let unlinked { print("Wikidata 번호 없이 이름이 빈 장소 \(BuildRoadStore.korean(unlinked.count))곳") }
        @Sendable func read(_ line: some Collection<UInt8>, into found: inout [Int64: OfflinePlaceWikidataNames.Names],
                  _ matched: inout [OfflinePlaceWikidataNames.NameMatch]) {
            if let unlinked { matched += OfflinePlaceWikidataNames.matches(line: line, unlinked: unlinked) }
            if let (item, names) = OfflinePlaceWikidataNames.names(line: line, wanted: wanted) { found[item] = names }
        }
        let offsets = try streamOffsets(dump)
        let size = ((try FileManager.default.attributesOfItem(atPath: dump.path))[.size] as? NSNumber)?.int64Value ?? 0
        print("bzip2 묶음 \(BuildRoadStore.korean(offsets.count))개 · \(BuildRoadStore.gigabytes(size))")
        guard offsets.first == 0 else { throw Failure.refused("bzip2 파일이 아닙니다: \(dump.path)") }
        // Runs of streams of about equal size, one per worker.
        var runs: [(Int64, Int64)] = []
        var start: Int64 = 0
        for offset in offsets.dropFirst() where offset - start >= size / Int64(workers) {
            runs.append((start, offset)); start = offset
        }
        runs.append((start, size))
        // One stream (as Wikidata writes it): cut it at its blocks instead, each run made a stream of its own.
        var blockRuns: [BZip2BlockRun] = []
        if runs.count == 1, workers > 1 {
            blockRuns = try BZip2BlockRun.runs(dump, size: size, count: workers)
            print("bzip2 블록 묶음 \(blockRuns.count)개로 나눔 · \(BuildRoadStore.duration(Date().timeIntervalSince(started)))")
        }
        let jobs = blockRuns.isEmpty ? runs.count : blockRuns.count
        print("나눠 읽기 \(jobs)개")
        signal(SIGPIPE, SIG_IGN)

        let shared = WikidataRead(runs: jobs)
        DispatchQueue.concurrentPerform(iterations: jobs) { index in
            var local: [Int64: OfflinePlaceWikidataNames.Names] = [:], localMatches: [OfflinePlaceWikidataNames.NameMatch] = []
            var carry: [UInt8] = [], head: [UInt8]? = index == 0 ? [] : nil, localLines = 0, sinceReport: Int64 = 0
            let process = Process()
            let pipe = Pipe()
            process.standardOutput = pipe
            var feeder: Pipe?
            if blockRuns.isEmpty {
                let (from, to) = runs[index]
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = ["-c", "tail -c +\(from + 1) \"$0\" | head -c \(to - from) | /usr/bin/bzip2 -dc", dump.path]
            } else {
                process.executableURL = URL(fileURLWithPath: "/usr/bin/bzip2")
                process.arguments = ["-dc"]
                feeder = Pipe()
                process.standardInput = feeder
            }
            do { try process.run() } catch { shared.withLock { $0.failures.append("\(index): \(error)") }; return }
            if let feeder {
                let run = blockRuns[index]
                Thread.detachNewThread {
                    do { try run.write(from: dump, to: feeder.fileHandleForWriting) }
                    catch { shared.withLock { $0.failures.append("\(index): \(error)") } }
                    try? feeder.fileHandleForWriting.close()
                }
            }
            let reader = pipe.fileHandleForReading
            while true {
              let more: Bool = autoreleasepool {
                guard let chunk = try? reader.read(upToCount: 8 << 20), !chunk.isEmpty else { return false }
                sinceReport += Int64(chunk.count)
                carry.append(contentsOf: chunk)
                var lineStart = 0
                carry.withUnsafeBufferPointer { buffer in
                    var cursor = 0
                    while cursor < buffer.count, let newline = memchr(buffer.baseAddress! + cursor, 10, buffer.count - cursor) {
                        let end = buffer.baseAddress!.distance(to: newline.assumingMemoryBound(to: UInt8.self))
                        let line = UnsafeBufferPointer(rebasing: buffer[lineStart..<end])
                        if head == nil { head = Array(line) }
                        else { read(line, into: &local, &localMatches) }
                        localLines += 1
                        lineStart = end + 1; cursor = end + 1
                    }
                }
                carry.removeFirst(lineStart)
                if sinceReport > 4 << 30 {
                    shared.withLock {
                        $0.readBytes += sinceReport; $0.lines += localLines
                        print("  읽음 \(BuildRoadStore.gigabytes($0.readBytes)) · 줄 \(BuildRoadStore.korean($0.lines)) · \(BuildRoadStore.duration(Date().timeIntervalSince(started)))")
                    }
                    sinceReport = 0; localLines = 0
                }
                return true
              }
              if !more { break }
            }
            process.waitUntilExit()
            let status = process.terminationStatus, edge = (head ?? [], carry)
            shared.withLock {
                if status != 0 { $0.failures.append("\(index): bzip2 \(status)") }
                $0.found.merge(local) { $1 }
                $0.matches += localMatches
                $0.edges[index] = edge
                $0.readBytes += sinceReport; $0.lines += localLines
            }
        }
        var found = shared.withLock { $0.found }, matched = shared.withLock { $0.matches }
        let (edges, failures) = shared.withLock { ($0.edges, $0.failures) }
        guard failures.isEmpty else { throw Failure.command("dump를 읽지 못했습니다: \(failures.joined(separator: ", "))") }
        // A line cut where one run ends and the next begins.
        for index in edges.indices {
            let joined = edges[index].tail + (index + 1 < edges.count ? edges[index + 1].head : [])
            read(joined, into: &found, &matched)
        }
        print("Wikidata 이름을 찾은 항목 \(BuildRoadStore.korean(found.count))개 (한국어 \(BuildRoadStore.korean(found.values.filter { $0.ko != nil }.count)) · 영어 \(BuildRoadStore.korean(found.values.filter { $0.en != nil }.count)))")
        let filled = try OfflinePlaceWikidataNames.fill(store, with: found, source: dump.lastPathComponent, temporaryFolder: work)
        print("장소 이름을 채웠습니다: 한국어 \(BuildRoadStore.korean(filled.ko)) · 영어 \(BuildRoadStore.korean(filled.en)) · \(BuildRoadStore.duration(Date().timeIntervalSince(started)))")
        try writeSearchList(OfflinePlaceStore.open(store), to: nil)
        guard byName else { return }
        if let path = values["--save-matches"] {
            try Data(matched.map(\.line).joined(separator: "\n").utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            print("이름과 위치가 맞는 짝 \(BuildRoadStore.korean(matched.count))개를 적어 두었습니다: \(path)")
        } else {
            try fillByName(matched, source: dump.lastPathComponent)
        }
    }

    /// What the workers reading the dump share, behind one lock.
    final class WikidataRead: @unchecked Sendable {
        struct State {
            var found: [Int64: OfflinePlaceWikidataNames.Names] = [:]
            var matches: [OfflinePlaceWikidataNames.NameMatch] = []
            var edges: [(head: [UInt8], tail: [UInt8])]
            var failures: [String] = []
            var readBytes: Int64 = 0, lines = 0
        }
        private let lock = NSLock()
        private var state: State
        init(runs: Int) { state = State(edges: Array(repeating: ([], []), count: runs)) }
        func withLock<T>(_ body: (inout State) -> T) -> T { lock.withLock { body(&state) } }
    }

    /// Where each bzip2 stream of a file starts ("BZh" level, then the first block's magic).
    static func streamOffsets(_ file: URL) throws -> [Int64] {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let magic = Array("BZh".utf8), block: [UInt8] = [0x31, 0x41, 0x59, 0x26, 0x53, 0x59]
        var offsets: [Int64] = [], base: Int64 = 0, previous: [UInt8] = []
        while true {
          let more: Bool = try autoreleasepool {
            guard let chunk = try handle.read(upToCount: 256 << 20), !chunk.isEmpty else { return false }
            let bytes = previous + chunk
            let origin = base - Int64(previous.count)
            bytes.withUnsafeBufferPointer { buffer in
                var cursor = 0
                while cursor + 10 <= buffer.count, let hit = memmem(buffer.baseAddress! + cursor, buffer.count - cursor, magic, 3) {
                    let at = buffer.baseAddress!.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                    guard at + 10 <= buffer.count else { break }
                    if (0x31...0x39).contains(buffer[at + 3]), Array(buffer[(at + 4)..<(at + 10)]) == block {
                        let offset = origin + Int64(at)
                        if offsets.last != offset { offsets.append(offset) }
                    }
                    cursor = at + 1
                }
            }
            base += Int64(chunk.count)
            previous = Array(chunk.suffix(9))
            return true
          }
          if !more { break }
        }
        return offsets
    }
}

/// A run of whole blocks of a one-stream bzip2 file, written out as a stream of its own: the blocks'
/// bits moved to a byte boundary after a "BZh" header, then the end-of-stream mark and the run's own
/// combined CRC (each block keeps its CRC), so /usr/bin/bzip2 decompresses each run on its own.
struct BZip2BlockRun: Sendable {
    static let blockMagic: UInt64 = 0x3141_5926_5359, endMagic: UInt64 = 0x1772_4538_5090
    var level: UInt8, start: Int64, end: Int64, crc: UInt32, blocks: Int

    /// Bits [p, p + n) of `bytes`, n ≤ 48, big-endian.
    static func bits(_ bytes: UnsafeBufferPointer<UInt8>, _ p: Int, _ n: Int) -> UInt64 {
        let first = p >> 3, last = (p + n - 1) >> 3
        var value: UInt64 = 0
        for index in first...last { value = value << 8 | UInt64(bytes[index]) }
        return (value >> UInt64((last - first + 1) * 8 - (p & 7) - n)) & ((1 << UInt64(n)) - 1)
    }

    /// For each byte value, the bit offsets s at which a block (low byte) or end mark (high byte) starting
    /// s bits into the previous byte would put that value in the following byte.
    static let candidates: [UInt16] = {
        var table = [UInt16](repeating: 0, count: 256)
        for s in 0..<8 {
            table[Int((blockMagic >> UInt64(32 + s)) & 0xFF)] |= 1 << UInt16(s)
            table[Int((endMagic >> UInt64(32 + s)) & 0xFF)] |= 1 << UInt16(8 + s)
        }
        return table
    }()

    /// `count` runs of about equal size, found by reading the file once in parallel.
    static func runs(_ file: URL, size: Int64, count: Int) throws -> [BZip2BlockRun] {
        let header = try FileHandle(forReadingFrom: file)
        let head = try header.read(upToCount: 4) ?? Data()
        try header.close()
        guard head.count == 4, head.prefix(3) == Data("BZh".utf8) else { throw BuildPlaceStore.Failure.refused("bzip2 파일이 아닙니다: \(file.path)") }
        let level = head[3]
        let share = size / Int64(count)
        final class Found: @unchecked Sendable {
            let lock = NSLock()
            var runs: [BZip2BlockRun?], failures: [String] = []
            init(_ count: Int) { runs = Array(repeating: nil, count: count) }
        }
        let shared = Found(count)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            do {
                let regionStart = max(4, Int64(index) * share), regionEnd = index == count - 1 ? size : Int64(index + 1) * share
                let run = try scan(file, from: regionStart, to: regionEnd, size: size, level: level)
                shared.lock.withLock { shared.runs[index] = run }
            } catch { shared.lock.withLock { shared.failures.append("\(index): \(error)") } }
        }
        let (found, failures) = shared.lock.withLock { (shared.runs, shared.failures) }
        guard failures.isEmpty else { throw BuildPlaceStore.Failure.command("bzip2 블록을 찾지 못했습니다: \(failures.joined(separator: ", "))") }
        let runs = found.compactMap { $0 }
        // Each run must end where the next begins, and the last at the end mark.
        for (run, next) in zip(runs, runs.dropFirst()) where run.end != next.start {
            throw BuildPlaceStore.Failure.command("bzip2 블록 경계가 맞지 않습니다: \(run.end) ≠ \(next.start)")
        }
        return runs
    }

    /// The blocks that start in [from, to) (bytes), ending where the next block or the end mark starts.
    static func scan(_ file: URL, from: Int64, to: Int64, size: Int64, level: UInt8) throws -> BZip2BlockRun? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var offset = from, start: Int64?, crc: UInt32 = 0, blocks = 0, last: Int64 = -1
        let chunkSize = 32 << 20, overlap = 16
        while offset < size {
            try handle.seek(toOffset: UInt64(offset))
            let chunk = try autoreleasepool { try handle.read(upToCount: chunkSize) ?? Data() }
            if chunk.isEmpty { break }
            let atEnd = offset + Int64(chunk.count) >= size
            var result: BZip2BlockRun?
            chunk.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                let limit = atEnd ? bytes.count - 7 : bytes.count - overlap
                var index = 0
                while index < limit, result == nil {
                    let mask = candidates[Int(bytes[index + 1])]
                    if mask != 0 {
                        for s in 0..<8 where mask & (0x101 << UInt16(s)) != 0 {
                            let p = index * 8 + s
                            let bit = offset * 8 + Int64(p)
                            guard bit > last, p + 48 <= bytes.count * 8 else { continue }
                            let word = bits(bytes, p, 48)
                            if word == endMagic, start != nil {
                                result = BZip2BlockRun(level: level, start: start!, end: bit, crc: crc, blocks: blocks); break
                            }
                            guard word == blockMagic, p + 80 <= bytes.count * 8 else { continue }
                            last = bit
                            if bit >= to * 8 {
                                if let start { result = BZip2BlockRun(level: level, start: start, end: bit, crc: crc, blocks: blocks) }
                                index = limit; break
                            }
                            if start == nil { start = bit }
                            crc = (crc << 1 | crc >> 31) ^ UInt32(bits(bytes, p + 48, 32))
                            blocks += 1
                        }
                    }
                    index += 1
                }
            }
            if let result { return result }
            if start == nil, offset * 8 >= to * 8 { return nil }
            if atEnd { break }
            offset += Int64(chunk.count - overlap)
        }
        if start == nil { return nil }
        throw BuildPlaceStore.Failure.command("bzip2 끝 표시를 찾지 못했습니다")
    }

    /// Writes the run as a stream of its own.
    func write(from file: URL, to output: FileHandle) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try output.write(contentsOf: Data([0x42, 0x5A, 0x68, level]))
        let shift = Int(start & 7), length = end - start
        let fullBytes = length / 8, rest = Int(length % 8)
        try handle.seek(toOffset: UInt64(start / 8))
        var written: Int64 = 0, carry: UInt8? = nil, tail: UInt8 = 0
        while written <= fullBytes {
            let chunk = try autoreleasepool { try handle.read(upToCount: 8 << 20) ?? Data() }
            var input = [UInt8]()
            input.reserveCapacity(chunk.count + 1)
            if let carry { input.append(carry) }
            input.append(contentsOf: chunk)
            if chunk.isEmpty { input.append(0) }
            guard input.count >= 2 else { carry = input.last; continue }
            var out = [UInt8]()
            out.reserveCapacity(input.count)
            for index in 0..<(input.count - 1) {
                let byte = shift == 0 ? input[index] : (input[index] << UInt8(shift)) | (input[index + 1] >> UInt8(8 - shift))
                if written < fullBytes { out.append(byte) } else if written == fullBytes { tail = byte }
                written += 1
                if written > fullBytes { break }
            }
            try output.write(contentsOf: Data(out))
            carry = input.last
        }
        // The last partial byte's bits, the end mark and the CRC, padded to a byte.
        var bitsOut: [Bool] = (0..<rest).map { tail & (0x80 >> UInt8($0)) != 0 }
        bitsOut += (0..<48).map { Self.endMagic & (1 << UInt64(47 - $0)) != 0 }
        bitsOut += (0..<32).map { crc & (1 << UInt32(31 - $0)) != 0 }
        while bitsOut.count % 8 != 0 { bitsOut.append(false) }
        let footer = stride(from: 0, to: bitsOut.count, by: 8).map { at in
            (0..<8).reduce(UInt8(0)) { $0 << 1 | (bitsOut[at + $1] ? 1 : 0) }
        }
        try output.write(contentsOf: Data(footer))
    }
}
