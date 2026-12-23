import Foundation
import TrailbackService
#if !os(macOS)
import JourneyCore
#endif
#if os(Linux) && canImport(LinuxImaging)
import LinuxImaging
#endif

#if os(Linux)
// ONNX Runtime 1.29 for Linux ships Microsoft telemetry: it makes ~/.cache/Microsoft/DeveloperTools/.onnxruntime (device id,
// event database) and tries to reach mobile.events.data.microsoft.com. This switch makes it skip all of that. Set first thing,
// before any other thread exists, so nothing reads the environment while it changes.
setenv("ORT_DISABLE_TELEMETRY", "1", 1)
#endif

// trailbackd: Trailback's core without a screen. It reads one JSON-RPC 2.0 request per line on standard
// input and writes one answer per line on standard output; nothing else is written there. Messages for
// people go to standard error.
//
//   trailbackd [--resources <folder holding TimeZones/>]
//
// The resources folder can also be given as TRAILBACK_RESOURCES. On a Mac checkout it is
// Sources/Journey/Resources.
//
// Off the Mac, photo similarity uses <resources>/Models/dinov2-small-int8.onnx (or TRAILBACK_PHOTO_MODEL)
// through ONNX Runtime: onnxruntime.dll beside the program on Windows, libonnxruntime.so.1 on
// Linux (or TRAILBACK_ONNXRUNTIME). Without them it reports itself unavailable.

func resourcesFolder() -> URL? {
    let arguments = CommandLine.arguments
    if let flag = arguments.firstIndex(of: "--resources"), arguments.indices.contains(flag + 1) {
        return URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
    }
    if let path = ProcessInfo.processInfo.environment["TRAILBACK_RESOURCES"], !path.isEmpty {
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    return nil
}

// The words of the answers: `--language en|ko` (or TRAILBACK_LANGUAGE) decides, else the system's language where the translation
// tables are beside the program. English reads <resources>/Localization/en.lproj; Korean is the text the core is written in.
#if !canImport(Darwin)
do {
    let arguments = CommandLine.arguments
    var language = ProcessInfo.processInfo.environment["TRAILBACK_LANGUAGE"]
    if let flag = arguments.firstIndex(of: "--language"), arguments.indices.contains(flag + 1) { language = arguments[flag + 1] }
    if let language, !language.isEmpty {
        AppLanguageOverride.code = language
        if language.lowercased().hasPrefix("en"), let folder = resourcesFolder() {
            let english = folder.appendingPathComponent("Localization/en.lproj", isDirectory: true)
            if FileManager.default.fileExists(atPath: english.path) { LocalizationSource.bundle = Bundle(path: english.path) }
        }
    }
}
#endif

if CommandLine.arguments.contains("--help") {
    FileHandle.standardError.write(Data("usage: trailbackd [--resources <folder holding TimeZones/>] [--language en|ko]\n".utf8))
    exit(0)
}

#if os(Linux)
// Settings live in UserDefaults (<config>/trailbackd.plist). A run with its own state folder (tests) keeps them
// there too, so it never changes the settings of the installed app.
// Foundation reads the config folder when it starts, so the program starts itself again with it set.
if let state = ProcessInfo.processInfo.environment["TRAILBACKD_STATE_DIR"], !state.isEmpty,
   ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] != state {
    setenv("XDG_CONFIG_HOME", state, 1)
    var arguments: [UnsafeMutablePointer<CChar>?] = CommandLine.arguments.map { strdup($0) }
    arguments.append(nil)
    execv("/proc/self/exe", &arguments)
}
#endif

#if os(Linux) && canImport(LinuxImaging)
// The packages carry libheif's libde265 plugin beside the core (<prefix>/lib/Trailback/lib/heif-plugins; the same path
// inside an AppImage). The plugin loads the system's libde265.so.0, which is not shipped. libheif only looks in its
// built-in folder unless told otherwise.
if ProcessInfo.processInfo.environment["LIBHEIF_PLUGIN_PATH"] == nil,
   let exe = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe") {
    let plugins = URL(fileURLWithPath: exe).deletingLastPathComponent().appendingPathComponent("../lib/Trailback/lib/heif-plugins").standardized.path
    if FileManager.default.fileExists(atPath: plugins) { setenv("LIBHEIF_PLUGIN_PATH", plugins, 1) }
}
ImageDecodingBackends.register(HeifImageBackend())
// The AppImage also carries the Korean and English text data, found beside the program.
if ProcessInfo.processInfo.environment["TESSDATA_PREFIX"] == nil,
   let exe = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe") {
    let data = URL(fileURLWithPath: exe).deletingLastPathComponent().appendingPathComponent("../lib/Trailback/tessdata").standardized.path
    if FileManager.default.fileExists(atPath: data + "/eng.traineddata") { setenv("TESSDATA_PREFIX", data, 1) }
}
if let ocr = TesseractTextEngine.available { TextRecognitionEngines.register(ocr) }
#endif

#if os(Windows)
// HEIC without Microsoft's HEIF/HEVC extensions: the libheif shipped beside the program, tried after WIC.
func registerHeifFallback() {
    let program = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    let library = ProcessInfo.processInfo.environment["TRAILBACK_LIBHEIF"].map { URL(fileURLWithPath: $0) }
        ?? ["heif.dll", "libheif.dll"].map { program.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
    guard let library else { return }
    var error = ""
    guard let heif = HeifRuntimeBackend.load(library, error: &error) else {
        FileHandle.standardError.write(Data("trailbackd: HEIC fallback unavailable: \(error)\n".utf8)); return
    }
    // TRAILBACK_HEIC=libheif tries it before WIC (to check it on a PC that has the extensions).
    if ProcessInfo.processInfo.environment["TRAILBACK_HEIC"] == "libheif" { ImageDecodingBackends.register(heif) }
    else { ImageDecodingBackends.registerFallback(heif) }
}
registerHeifFallback()
#endif

#if !os(macOS) && canImport(COnnx)
func makeOnnxEngine(side: Int = OnnxPhotoFeatureEngine.defaultSide) -> OnnxPhotoFeatureEngine? {
    let environment = ProcessInfo.processInfo.environment
    // The apps ship the int8 model; the full one is used when it is the one given or the only one there.
    let candidates: [(URL, OnnxPhotoFeatureEngine.Model)] = environment["TRAILBACK_PHOTO_MODEL"].map { path in
        [(URL(fileURLWithPath: path), path.contains("int8") || path.contains("quantized") ? .dinov2SmallInt8 : .dinov2Small)]
    } ?? (resourcesFolder().map { folder in
        [(folder.appendingPathComponent("Models/dinov2-small-int8.onnx"), .dinov2SmallInt8),
         (folder.appendingPathComponent("Models/dinov2-small.onnx"), .dinov2Small)]
    } ?? [])
    guard let (model, kind) = candidates.first(where: { FileManager.default.fileExists(atPath: $0.0.path) }) else { return nil }
    var runtime = environment["TRAILBACK_ONNXRUNTIME"].map { URL(fileURLWithPath: $0) }
    // The app's own copy, by full path, so an older system copy (Windows ML's in System32, a distro
    // package) is never picked up instead; else the system's.
    if runtime == nil {
        let program = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        #if os(Windows)
        let own = [program.appendingPathComponent("onnxruntime.dll")]
        #else
        let own = ["libonnxruntime.so.1", "../lib/Trailback/libonnxruntime.so.1", "../lib/Trailback/lib/libonnxruntime.so.1"]
            .map { program.appendingPathComponent($0) }
        #endif
        runtime = own.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    var error = ""
    if let engine = OnnxPhotoFeatureEngine(modelURL: model, model: kind, runtimeLibrary: runtime, side: side, error: &error) {
        return engine
    }
    FileHandle.standardError.write(Data("trailbackd: photo similarity unavailable: \(error)\n".utf8))
    return nil
}

func registerPhotoFeatureEngine() {
    // The model is loaded when the first photo feature is asked for, not before every answer (Windows: most of a start).
    PhotoFeatureEngines.registerLazily { makeOnnxEngine() }
}
registerPhotoFeatureEngine()
// A timing of the engine alone: TRAILBACK_BENCH_FEATURES=<folder of preview JPEGs> trailbackd
if let folder = ProcessInfo.processInfo.environment["TRAILBACK_BENCH_FEATURES"] {
    #if !os(macOS) && canImport(COnnx)
    // TRAILBACK_BENCH_SIDES=224,168,154,140: the same photos at each input size, compared with the 224 answer.
    if let sides = ProcessInfo.processInfo.environment["TRAILBACK_BENCH_SIDES"] {
        print(FeatureBench.sweep(folder: URL(fileURLWithPath: folder), sides: sides.split(separator: ",").compactMap { Int($0) }) { makeOnnxEngine(side: $0) })
        exit(0)
    }
    #endif
    print(FeatureBench.run(folder: URL(fileURLWithPath: folder)))
    exit(0)
}
#endif

// Answers and the core's own notifications (a job's progress) share standard output, one whole line at a time.
final class LineWriter: @unchecked Sendable {
    private let lock = NSLock()
    func write(_ line: Data) {
        lock.lock(); defer { lock.unlock() }
        // The other end may have closed the pipe: that is a quiet end, not a crash (Windows: error 232).
        try? FileHandle.standardOutput.write(contentsOf: line + Data("\n".utf8))
    }
}
let writer = LineWriter()
let service = TrailbackService(resources: resourcesFolder(), notify: { writer.write($0) })

// Requests are answered as they come: a slow one (a road found for a saved mode, a place search over a pack that
// is still being fetched) must not hold up the photo window or the map beside it. The library is one actor, so
// the work itself still takes turns; only the waiting for the answer is not in line. Standard input ending
// stops the program once every answer is written.
let traceRequests = ProcessInfo.processInfo.environment["TRAILBACK_RPC_TRACE"] == "1"
let inflight = Inflight()
final class Inflight: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var next = 0
    func add(_ make: (Int) -> Task<Void, Never>) {
        lock.lock(); defer { lock.unlock() }
        let id = next; next += 1
        tasks[id] = make(id)
    }
    func finish(_ id: Int) { lock.lock(); tasks[id] = nil; lock.unlock() }
    func all() -> [Task<Void, Never>] { lock.lock(); defer { lock.unlock() }; return Array(tasks.values) }
}
// Detached: the top-level code runs on the main actor and is blocked in `readLine`, so a plain `Task` here would wait
// for that thread (on Windows nothing was answered, not even hello).
let answering = service, lines = writer, waiting = inflight
while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
    let data = Data(line.utf8)
    waiting.add { id in
        Task.detached {
            if traceRequests {
                // TRAILBACK_RPC_TRACE=1: how long each request took to answer and to write, on standard error.
                let started = DispatchTime.now().uptimeNanoseconds
                let method = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["method"] as? String ?? "?"
                if let answer = await answering.handle(data) {
                    let handled = DispatchTime.now().uptimeNanoseconds
                    lines.write(answer)
                    let written = DispatchTime.now().uptimeNanoseconds
                    FileHandle.standardError.write(Data("rpc \(method) handle \(Int((Double(handled - started) / 1e6).rounded())) ms, write \(Int((Double(written - handled) / 1e6).rounded())) ms, \(answer.count / 1024) KB\n".utf8))
                }
            } else if let answer = await answering.handle(data) { lines.write(answer) }
            // corelibs UserDefaults only reaches the disk on synchronize() (Apple's does it by itself), so a
            // setting the request changed would be gone after a restart.
            #if !canImport(Darwin)
            UserDefaults.standard.synchronize()
            #endif
            waiting.finish(id)
        }
    }
}
for task in inflight.all() { await task.value }
