import Darwin
import Foundation
import JourneyCore

/// `JourneyTool build-road-store`: builds the offline road store once from an OpenStreetMap planet
/// (or any .osm.pbf) with osmium, which only this step needs. Rerunning the same command resumes;
/// every file it makes is listed in `state.json`, and only those are removed.
enum BuildRoadStore {
    static let usage = "build-road-store --planet <file.osm.pbf> [--out <folder>] [--work <folder>] [--index-dir <folder>] [--osmium <path>] [--pilot <west,south,east,north>] [--coverage <west,south,east,north>] [--keep-filtered] [--no-register] [--restart]"

    struct Options {
        var planet: URL
        var out: URL
        var work: URL
        var index: URL
        var osmium: String
        var pilot: [Double]?
        /// The ground the input holds every road of, for an input that is not the whole planet.
        var coverage: [Double]?
        var keepFiltered = false, register = true, restart = false
    }

    struct State: Codable {
        var builderFormat = 1
        var planetPath = "", planetSize: Int64 = 0, planetModified = 0.0, planetMD5 = ""
        var osmiumVersion = "", osmBase = "", coverage = ""
        var filtered = false
        var created: [String] = []
    }

    enum Failure: LocalizedError {
        case usage(String), refused(String), command(String)
        var errorDescription: String? {
            switch self {
            case .usage(let text): "\(text)\nUsage: JourneyTool \(BuildRoadStore.usage)"
            case .refused(let text), .command(let text): text
            }
        }
    }

    // MARK: Options

    static func options(_ arguments: [String]) throws -> Options {
        var values: [String: String] = [:], flags = Set<String>()
        var position = 0
        while position < arguments.count {
            let argument = arguments[position]
            switch argument {
            case "--planet", "--out", "--work", "--index-dir", "--osmium", "--pilot", "--coverage":
                guard position + 1 < arguments.count else { throw Failure.usage("\(argument)에 값이 없습니다.") }
                values[argument] = arguments[position + 1]; position += 2
            case "--keep-filtered", "--no-register", "--restart": flags.insert(argument); position += 1
            default: throw Failure.usage("알 수 없는 인자: \(argument)")
            }
        }
        guard let planetPath = values["--planet"] else { throw Failure.usage("--planet이 필요합니다.") }
        let planet = URL(fileURLWithPath: (planetPath as NSString).expandingTildeInPath).standardizedFileURL
        let planetSize = ((try? FileManager.default.attributesOfItem(atPath: planet.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let out = values["--out"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? planet.deletingLastPathComponent()
        let work = values["--work"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? out.appending(path: "journey-road-build")
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Journey/road-store-build")
        let index = values["--index-dir"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? ((freeBytes(caches) ?? 0) >= max(gigabyte, planetSize / 20) ? caches : work.appending(path: "index"))
        let osmium = values["--osmium"] ?? (FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/osmium") ? "/opt/homebrew/bin/osmium" : which("osmium") ?? "osmium")
        func box(_ flag: String) throws -> [Double]? {
            guard let text = values[flag] else { return nil }
            let numbers = text.split(separator: ",").compactMap { Double($0) }
            guard numbers.count == 4, numbers[0] < numbers[2], numbers[1] < numbers[3],
                  numbers[0] >= -180, numbers[2] <= 180, numbers[1] >= -90, numbers[3] <= 90 else {
                throw Failure.usage("\(flag)은 서,남,동,북 순서의 도(degree) 넷입니다.")
            }
            return numbers
        }
        let pilot = try box("--pilot")
        return Options(planet: planet, out: out, work: work, index: index, osmium: osmium, pilot: pilot, coverage: try box("--coverage"),
            keepFiltered: flags.contains("--keep-filtered"), register: !flags.contains("--no-register"), restart: flags.contains("--restart"))
    }

    // MARK: Hosted pack

    static let packUsage = "export-road-pack --store <roads.sqlite> --out <new folder> [--part-bytes <n>] [--idx-chunk-log2 <n>] [--blk-chunk-log2 <n>] [--samples <n>]"

    static func packOptions(_ arguments: [String]) throws -> (store: URL, out: URL, options: HostedRoadPack.ExportOptions) {
        func refuse(_ text: String) -> Failure { .refused("\(text)\nUsage: JourneyTool \(packUsage)") }
        var values: [String: String] = [:]
        var position = 0
        while position < arguments.count {
            let argument = arguments[position]
            guard ["--store", "--out", "--part-bytes", "--idx-chunk-log2", "--blk-chunk-log2", "--samples"].contains(argument) else { throw refuse("알 수 없는 인자: \(argument)") }
            guard position + 1 < arguments.count else { throw refuse("\(argument)에 값이 없습니다.") }
            values[argument] = arguments[position + 1]; position += 2
        }
        guard let store = values["--store"], let out = values["--out"] else { throw refuse("--store와 --out이 필요합니다.") }
        var options = HostedRoadPack.ExportOptions()
        // The export checks every option again before it writes anything; a count it cannot use is
        // refused here with the usage.
        func number(_ flag: String, _ path: WritableKeyPath<HostedRoadPack.ExportOptions, Int>, _ allowed: ClosedRange<Int>) throws {
            guard let text = values[flag] else { return }
            guard let value = Int(text), allowed.contains(value) else { throw refuse("\(flag)은 \(allowed.lowerBound)…\(allowed.upperBound)의 정수입니다.") }
            options[keyPath: path] = value
        }
        try number("--part-bytes", \.partBytes, 1...Int.max); try number("--idx-chunk-log2", \.indexChunkLog2, HostedRoadPack.chunkLog2s)
        try number("--blk-chunk-log2", \.blockChunkLog2, HostedRoadPack.chunkLog2s); try number("--samples", \.samples, HostedRoadPack.sampleCounts)
        return (URL(fileURLWithPath: (store as NSString).expandingTildeInPath).standardizedFileURL,
                URL(fileURLWithPath: (out as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL, options)
    }

    /// `JourneyTool export-road-pack`: lays a road store out as the static files a host serves with range
    /// requests (`HostedRoadPack`), checks them against the store, and uploads nothing. A difference
    /// between the pack and the store ends the command with an error and leaves `<out>.part`.
    static func runExportPack(_ arguments: [String]) throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let (store, out, options) = try packOptions(arguments)
        keepAwake()
        let started = Date()
        let report: HostedRoadPack.ExportReport
        do { report = try HostedRoadPack.export(store: store, to: out, options: options) { print($0) } }
        catch let error as OfflineRoadStore.Unavailable { throw Failure.refused("오프라인 지도나 만든 도로 묶음을 읽지 못했습니다 (\(error)): \(store.path)") }
        print("도로 묶음을 만들었습니다: \(out.path) · \(report.packID) · \(duration(Date().timeIntervalSince(started)))")
    }

    // MARK: Run

    static func run(_ arguments: [String]) async throws {
        // Each line reaches a log at once when the output is piped through tee.
        setvbuf(stdout, nil, _IOLBF, 0)
        let options = try options(arguments)
        let files = FileManager.default
        guard files.fileExists(atPath: options.planet.path) else { throw Failure.refused("planet 파일이 없습니다: \(options.planet.path)") }
        try refuseWhileDownloading(options.planet)
        let osmiumVersion = try checkOsmium(options.osmium)
        // The ground the store will claim to hold every road of. A box claimed but not held would be
        // remembered as having no roads, and never asked of the server again: so the whole world only
        // for a planet, and otherwise only the box given with `--coverage`.
        let coverage: String
        if let box = options.coverage {
            coverage = e7Box(box)!
        } else if let header = headerCoverage(options.osmium, options.planet), header == worldCoverage {
            coverage = header
        } else if options.pilot != nil {
            coverage = worldCoverage // Not used: a pilot store covers its own box.
        } else {
            throw Failure.refused("입력 파일이 세계 전체(planet)가 아닙니다. 지역 추출본은 경계 안이 모두 담긴 범위를 --coverage 서,남,동,북으로 알려 주세요. 아무것도 만들지 않았습니다.")
        }
        keepAwake()

        let stateFile = options.work.appending(path: "state.json")
        if options.restart, let old = try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile)) {
            let builder = OfflineRoadStoreBuilder(workFolder: options.work, indexFolder: options.index, joinsLocations: true)
            builder.removeJoinFiles(); builder.removeStaging(); builder.removeIndexFiles()
            removeCreated(old.created, keeping: [])
            try? files.removeItem(at: stateFile)
            print("이전 작업에서 만든 파일 \(old.created.count)개를 지웠습니다.")
        }
        var state = (try? JSONDecoder().decode(State.self, from: Data(contentsOf: stateFile))) ?? State()
        func create(_ folder: URL) throws {
            guard !files.fileExists(atPath: folder.path) else { return }
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            state.created.append(folder.path)
        }
        func record(_ path: URL) { if !state.created.contains(path.path) { state.created.append(path.path) } }
        func save() throws {
            try JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
        }
        let workExisted = files.fileExists(atPath: options.work.path)
        try files.createDirectory(at: options.work, withIntermediateDirectories: true)
        if !workExisted { record(options.work) }
        try create(options.index)
        record(stateFile)

        // Stage 0: the planet is the one the checksum names, and there is room.
        let attributes = try files.attributesOfItem(atPath: options.planet.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        if state.planetPath != options.planet.path || state.planetSize != size || state.planetModified != modified || state.planetMD5.isEmpty {
            print("[0/4] planet 파일 확인 중 (md5, 몇 분 걸립니다)…")
            let md5 = try output("/sbin/md5", ["-q", options.planet.path]).trimmingCharacters(in: .whitespacesAndNewlines)
            let sidecar = URL(fileURLWithPath: options.planet.path + ".md5")
            if let expected = (try? String(contentsOf: sidecar, encoding: .utf8))?.split(whereSeparator: \.isWhitespace).first.map(String.init),
               expected.lowercased() != md5.lowercased() {
                throw Failure.refused("md5가 맞지 않습니다: \(md5), \(sidecar.lastPathComponent)에는 \(expected). 아무것도 지우지 않았습니다.")
            }
            let filtered = state.filtered && state.planetPath == options.planet.path && state.planetSize == size && state.planetModified == modified
            state.planetPath = options.planet.path; state.planetSize = size; state.planetModified = modified; state.planetMD5 = md5
            state.filtered = filtered
        }
        state.osmiumVersion = osmiumVersion
        state.osmBase = (try? output(options.osmium, ["fileinfo", "-g", "header.option.osmosis_replication_timestamp", options.planet.path]))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try save()
        let filtered = options.work.appending(path: "roads.osm.pbf"), fileinfo = options.work.appending(path: "roads.fileinfo.json")
        // For a whole planet (about 96 GB): about 25 GB for the filtered copy, 190 GB at most for the join and
        // staging (freed as it goes), 25 GB for the store; under 5 GB for the node tags.
        let needed = { (share: Double) in max(gigabyte, Int64(Double(size) * share)) }
        try requireRoom(options.work, needed(state.filtered ? 2.0 : 2.3), "작업 폴더")
        try requireRoom(options.index, needed(0.05), "색인 폴더")

        // Stage 1: only what the store keeps: highway ways, the railways asked for, ferry routes, their nodes.
        if !state.filtered || !files.fileExists(atPath: filtered.path) {
            print("[1/4] 도로·철도·페리만 골라내는 중 (osmium tags-filter)…")
            let part = URL(fileURLWithPath: filtered.path + ".part")
            record(part); record(filtered); record(fileinfo); try save()
            try runOsmium(options.osmium, ["tags-filter", options.planet.path, "w/highway", "w/railway=rail,subway,light_rail,tram,monorail,narrow_gauge",
                "w/route=ferry", "-f", "pbf,pbf_compression=lz4,add_metadata=false", "--progress", "--overwrite", "-o", part.path])
            try? files.removeItem(at: filtered)
            try files.moveItem(at: part, to: filtered)
            print("[1/4] 개수 세는 중 (osmium fileinfo)…")
            try output(options.osmium, ["fileinfo", "-e", "-j", filtered.path]).write(to: fileinfo, atomically: true, encoding: .utf8)
            state.filtered = true; try save()
        }
        let info = try FileInfo(fileinfo)

        if let pilot = options.pilot {
            let folder = options.work.appending(path: "pilot")
            // Only a pilot folder this tool made before is cleared; any other is left alone.
            if files.fileExists(atPath: folder.path) {
                guard state.created.contains(folder.path) else { throw Failure.refused("\(folder.path)가 이미 있습니다. 아무것도 지우지 않았습니다.") }
                try files.removeItem(at: folder)
            }
            record(folder); try save()
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let extract = folder.appending(path: "roads.osm.pbf")
            print("[pilot] 시험 영역 잘라내는 중…")
            try runOsmium(options.osmium, ["extract", "-b", pilot.map { String($0) }.joined(separator: ","), "-s", "complete_ways", filtered.path, "-o", extract.path, "--overwrite"])
            let box = "\(Int64((pilot[1] * 1e7).rounded())),\(Int64((pilot[0] * 1e7).rounded())),\(Int64((pilot[3] * 1e7).rounded())),\(Int64((pilot[2] * 1e7).rounded()))"
            let started = Date()
            let store = folder.appending(path: OfflineRoadStore.fileName)
            let counts = try build(options, input: extract, work: folder, index: folder.appending(path: "index"), store: store,
                totalWays: nil, meta: meta(state, coverage: box))
            let seconds = Date().timeIntervalSince(started)
            let storeBytes = ((try? files.attributesOfItem(atPath: store.path))?[.size] as? NSNumber)?.int64Value ?? 0
            try check(store, counts: counts, expectedWays: nil)
            let ratio = Double(info.ways) / Double(max(1, counts.waysIn))
            print("시험 영역 · 선 \(korean(counts.waysIn)) · \(gigabytes(storeBytes)) · \(duration(seconds))")
            print("전체 추정 · 선 \(korean(info.ways)) · 약 \(gigabytes(Int64(Double(storeBytes) * ratio))) · 약 \(duration(seconds * ratio)) (osmium 색인 시간은 따로 늘어날 수 있습니다)")
            try? files.removeItem(at: folder)
            state.created.removeAll { $0 == folder.path }; try save()
            return
        }

        // Stages 2–3: node locations onto ways, streamed into the builder; then the blocks.
        let store = options.out.appending(path: OfflineRoadStore.fileName)
        record(store); record(URL(fileURLWithPath: store.path + ".part")); try save()
        let started = Date()
        let counts = try build(options, input: filtered, work: options.work, index: options.index, store: store,
            totalWays: info.ways, meta: meta(state, coverage: coverage), record: { record($0); try? save() })

        // Stage 4: the counts add up, and areas come back quickly.
        try check(store, counts: counts, expectedWays: info.ways)
        if options.register, let defaults = JourneyToolPreferences.app() {
            OfflineRoadStore.register(store, in: defaults)
            defaults.synchronize()
            print("앱에 등록했습니다: \(store.path)")
        }
        let storeBytes = ((try? files.attributesOfItem(atPath: store.path))?[.size] as? NSNumber)?.int64Value ?? 0
        var keep = [store.path]
        if options.keepFiltered { keep.append(filtered.path); keep.append(options.work.path) }
        removeCreated(state.created, keeping: keep)
        print("오프라인 지도를 만들었습니다: \(store.path) · \(gigabytes(storeBytes)) · 선 \(korean(counts.waysStored)) · 블록 \(korean(counts.blocks)) · \(duration(Date().timeIntervalSince(started)))")
    }

    static func meta(_ state: State, coverage: String) -> [String: String] {
        ["source_file": URL(fileURLWithPath: state.planetPath).lastPathComponent, "source_size": String(state.planetSize),
         "source_md5": state.planetMD5, "osm_base": state.osmBase, "coverage": coverage, "osmium_version": state.osmiumVersion,
         "builder": "build-road-store 1", "built_at": ISO8601DateFormatter().string(from: Date())]
    }

    /// Streams `osmium add-locations-to-ways` into the builder, then packs.
    static func build(_ options: Options, input: URL, work: URL, index: URL, store: URL, totalWays: Int?, meta: [String: String],
                      record: (URL) -> Void = { _ in }) throws -> OfflineRoadStoreBuilder.Counts {
        let files = FileManager.default
        try files.createDirectory(at: index, withIntermediateDirectories: true)
        let builder = OfflineRoadStoreBuilder(workFolder: work, indexFolder: index, joinsLocations: true)
        record(index.appending(path: "nodetags.bin")); record(work.appending(path: "buckets"))
        record(work.appending(path: "ingest-checkpoint.json")); record(work.appending(path: "ingest-done.json"))
        if !builder.isIngested {
            // Node locations are joined to the ways by sorting on disk: a planet's node index does not fit in memory,
            // and looking each node up in one on disk takes days.
            try builder.prepare(resume: true)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: options.osmium)
            process.arguments = ["cat", input.path, "-f", "opl,add_metadata=false", "-o", "-"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.standardError
            try process.run()
            let reader = pipe.fileHandleForReading
            let progress = Progress(stage: "[2/4] 도로·철도 읽는 중", total: totalWays)
            // Each read is released at once: a planet streams about 100 GB of text through here.
            var reading = true
            while reading {
                try autoreleasepool {
                    let chunk = try reader.read(upToCount: 4 << 20) ?? Data()
                    if chunk.isEmpty { reading = false; return }
                    try builder.feed(chunk)
                    progress.show(builder.counts.waysIn, nodes: builder.counts.taggedNodes)
                }
            }
            process.waitUntilExit()
            progress.finish()
            guard process.terminationStatus == 0 else {
                throw Failure.command("osmium cat이 \(process.terminationStatus)로 끝났습니다. 같은 명령으로 다시 실행하면 처음부터 다시 읽습니다.")
            }
            var step = "", stepProgress: Progress?
            builder.joinProgress = { name, done, total in
                if name != step { stepProgress?.finish(); step = name; stepProgress = Progress(stage: "[2/4] \(name)", total: total, unit: name.hasPrefix("선") ? "참조" : "묶음") }
                stepProgress?.show(done, nodes: 0)
            }
            try builder.finishIngest()
            stepProgress?.finish()
            builder.removeIndexFiles()
        }
        print("[3/4] 블록으로 묶는 중…")
        let packing = Progress(stage: "[3/4] 블록으로 묶는 중", total: 4096, unit: "묶음")
        builder.packProgress = { done in packing.show(done, nodes: 0) }
        let counts = try builder.pack(into: store, meta: meta)
        packing.finish()
        builder.removeStaging()
        return counts
    }

    /// Opens the new store as the app does, checks its counts and times answers through the app's parser.
    static func check(_ url: URL, counts: OfflineRoadStoreBuilder.Counts, expectedWays: Int?) throws {
        print("[4/4] 확인 중…")
        let store = try OfflineRoadStore.open(url)
        print("선 \(counts.waysIn) 읽음 = 저장 \(counts.waysStored) + 짧음 \(counts.droppedShort) + 위치 없음 \(counts.droppedMissingLocation) + 분류 밖 \(counts.droppedUnclassified) + 읽을 수 없음 \(counts.droppedInvalid)")
        if counts.waysAccounted != counts.waysIn { print("주의: 읽은 선과 나눈 선의 수가 다릅니다.") }
        if let expectedWays, expectedWays != counts.waysIn { print("주의: osmium fileinfo의 선 \(expectedWays)개와 읽은 선 \(counts.waysIn)개가 다릅니다.") }
        let report = try store.sample(200)
        let p = OfflineRoadStore.SampleReport.percentile
        let averageBytes = report.bytes.isEmpty ? 0 : report.bytes.reduce(0, +) / report.bytes.count
        print(String(format: "표본 %d곳 · 읽기 p50 %.2f초 p95 %.2f초 · 해석 p50 %.2f초 p95 %.2f초 · 평균 %.1fMB · 너무 커서 나눈 곳 %d",
            report.samples, p(report.storeSeconds, 0.5), p(report.storeSeconds, 0.95), p(report.parseSeconds, 0.5), p(report.parseSeconds, 0.95),
            Double(averageBytes) / 1_048_576, report.tooLarge))
    }

    // MARK: Safety

    /// A planet still downloading is not touched: its aria2 control file is there, or aria2c names it.
    static func refuseWhileDownloading(_ planet: URL) throws {
        if FileManager.default.fileExists(atPath: planet.path + ".aria2") {
            throw Failure.refused("아직 받는 중입니다 (\(planet.lastPathComponent).aria2가 있습니다). 다 받은 뒤 다시 실행하세요.")
        }
        let pids = ((try? output("/usr/bin/pgrep", ["-x", "aria2c"])) ?? "").split(whereSeparator: \.isNewline)
        for pid in pids {
            let command = (try? output("/bin/ps", ["-o", "args=", "-p", String(pid)])) ?? ""
            if command.contains(planet.lastPathComponent) || command.contains(planet.deletingLastPathComponent().path) {
                throw Failure.refused("aria2c가 아직 이 파일을 받고 있습니다 (pid \(pid)). 다 받은 뒤 다시 실행하세요.")
            }
        }
    }

    static func checkOsmium(_ path: String) throws -> String {
        guard let text = try? output(path, ["--version"]), let line = text.split(whereSeparator: \.isNewline).first,
              let version = line.split(separator: " ").last else { throw Failure.refused("osmium을 찾지 못했습니다: \(path) (brew install osmium-tool)") }
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2, (parts[0], parts[1]) >= (1, 13) else { throw Failure.refused("osmium \(version)은 너무 오래되었습니다. 1.13 이상이 필요합니다.") }
        return String(version)
    }

    static let gigabyte: Int64 = 1_000_000_000
    static func freeBytes(_ url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" { probe.deleteLastPathComponent() }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
    }
    static func requireRoom(_ url: URL, _ bytes: Int64, _ name: String, unlessFile: URL? = nil) throws {
        if let unlessFile, FileManager.default.fileExists(atPath: unlessFile.path) { return }
        guard let free = freeBytes(url) else { return }
        guard free >= bytes else {
            throw Failure.refused("\(name)(\(url.path))에 \(gigabytes(bytes)) 이상 비어 있어야 합니다. 지금 \(gigabytes(free))입니다.")
        }
    }

    /// Removes only the files and folders this tool recorded; a folder is removed only once empty.
    static func removeCreated(_ paths: [String], keeping: [String]) {
        let files = FileManager.default
        for path in paths.reversed() where !keeping.contains(path) {
            // exFAT keeps each file's extended attributes in a "._" file beside it.
            let url = URL(fileURLWithPath: path)
            try? files.removeItem(at: url.deletingLastPathComponent().appending(path: "._" + url.lastPathComponent))
            var isFolder: ObjCBool = false
            guard files.fileExists(atPath: path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue {
                if path.hasSuffix("/buckets") {
                    for name in (try? files.contentsOfDirectory(atPath: path)) ?? [] where name.hasSuffix(".bin") || name.contains(".bin.") || name.hasPrefix("._") {
                        try? files.removeItem(atPath: path + "/" + name)
                    }
                }
                rmdir(path)
            } else {
                try? files.removeItem(atPath: path)
            }
        }
    }

    /// Keeps the Mac from sleeping while this process runs.
    static func keepAwake() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-ims", "-w", String(getpid())]
        try? process.run()
    }

    // MARK: Commands

    @discardableResult static func output(_ path: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.command("\(path) \(arguments.first ?? "")가 \(process.terminationStatus)로 끝났습니다.") }
        return String(decoding: data, as: UTF8.self)
    }

    static func runOsmium(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardError = FileHandle.standardError
        process.standardOutput = FileHandle.standardError
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.command("osmium \(arguments[0])이 \(process.terminationStatus)로 끝났습니다. 같은 명령으로 다시 실행하면 이어서 합니다.")
        }
    }

    static func which(_ name: String) -> String? {
        for folder in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let path = "\(folder)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    /// The planet's own header box (osmium prints "(minlon,minlat,maxlon,maxlat)"), as e7 "s,w,n,e".
    static let worldCoverage = "-900000000,-1800000000,900000000,1800000000"
    static func headerCoverage(_ osmium: String, _ planet: URL) -> String? {
        guard let text = try? output(osmium, ["fileinfo", "-g", "header.boxes", planet.path]) else { return nil }
        return e7Box(numbers(text))
    }
    static func numbers(_ text: String) -> [Double] {
        text.split(whereSeparator: { !"0123456789.-".contains($0) }).compactMap { Double($0) }
    }
    static func e7Box(_ values: [Double]) -> String? {
        guard values.count >= 4, values[0] < values[2], values[1] < values[3] else { return nil }
        func e7(_ value: Double) -> Int64 { Int64((value * 1e7).rounded()) }
        return "\(e7(values[1])),\(e7(values[0])),\(e7(values[3])),\(e7(values[2]))"
    }

    struct FileInfo {
        let ways: Int
        init(_ url: URL) throws {
            let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
            let data = object?["data"] as? [String: Any]
            ways = ((data?["count"] as? [String: Any])?["ways"] as? NSNumber)?.intValue ?? 0
        }
    }

    // MARK: Progress

    /// One line on standard error, rewritten at most once a second.
    final class Progress {
        let stage: String, total: Int?, unit: String
        let started = Date()
        var last = Date.distantPast
        init(stage: String, total: Int?, unit: String = "선") { self.stage = stage; self.total = total; self.unit = unit }
        func show(_ done: Int, nodes: Int) {
            let now = Date()
            guard now.timeIntervalSince(last) >= 1 else { return }
            last = now
            let elapsed = max(1, now.timeIntervalSince(started))
            var line = "\r\(stage) · "
            if done == 0, nodes > 0 { line += "태그 있는 지점 \(korean(nodes))" }
            else {
                line += "\(unit) \(korean(done))"
                if let total, total > 0 {
                    let fraction = min(1, Double(done) / Double(total))
                    line += "/\(korean(total)) · \(Int(fraction * 100))%"
                    if fraction > 0.01 { line += " · 남은 시간 약 \(duration(elapsed / fraction - elapsed))" }
                }
                if unit == "선" { line += " · \(korean(Int(Double(done) / elapsed)))/초" }
            }
            FileHandle.standardError.write(Data((line + "    ").utf8))
        }
        func finish() { FileHandle.standardError.write(Data("\n".utf8)) }
    }

    static func korean(_ value: Int) -> String {
        if value >= 100_000_000 { return String(format: "%.1f억", Double(value) / 1e8) }
        if value >= 10_000 { return "\(value / 10_000)만" }
        return String(value)
    }
    static func gigabytes(_ bytes: Int64) -> String { String(format: "%.1fGB", Double(bytes) / 1e9) }
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total >= 3600 { return "\(total / 3600)시간 \(total % 3600 / 60)분" }
        if total >= 60 { return "\(total / 60)분" }
        return "\(total)초"
    }
}

/// The app's preferences, where a built store is registered. A Mac that has not opened the renamed app yet
/// still has them under the earlier identifier: registering brings them over first, as the app's first launch
/// would, so the registration is not overwritten by the earlier domain's value later. Reading writes nothing.
enum JourneyToolPreferences {
    static func app() -> UserDefaults? {
        EarlierInstallCarryOver.carryPreferences()
        return UserDefaults(suiteName: AppIdentity.bundleID)
    }
    /// The renamed app's preferences once the earlier ones have come over (or there are none), else the earlier app's.
    static func reading() -> UserDefaults {
        let current = UserDefaults.standard.persistentDomain(forName: AppIdentity.bundleID) ?? [:]
        let earlier = UserDefaults.standard.persistentDomain(forName: AppIdentity.earlierBundleID) ?? [:]
        let carried = current[EarlierInstallCarryOver.preferencesMarker] != nil || earlier.isEmpty
        return UserDefaults(suiteName: carried ? AppIdentity.bundleID : AppIdentity.earlierBundleID) ?? .standard
    }
}
