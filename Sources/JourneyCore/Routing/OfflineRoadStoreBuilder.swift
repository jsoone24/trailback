import Compression
import CryptoKit
import CSQLite
import Darwin
import Foundation

/// Builds the offline road store (`OfflineRoadStore`) from OpenStreetMap OPL lines whose ways carry
/// their node locations (`osmium add-locations-to-ways … -f opl,locations_on_ways=true`).
///
/// The input is a plain byte stream, so the builder needs no osmium: the tool pipes osmium into it and
/// tests feed it strings. Nodes come first (only tagged ones matter: their tags travel with each way that
/// uses them), then ways. Each kept way is staged in one of 4096 bucket files by the Hilbert key of its
/// centre, then the buckets are packed, in Hilbert order, into compressed blocks of nearby whole ways
/// with an R*Tree over each block's extent.
///
/// Only what the public-server query asks for is kept, in the same three groups (`OpenStreetMapAreas.query`):
/// ferry crossings, railways and main roads, and every other way with a highway tag.
public final class OfflineRoadStoreBuilder {
    public struct Counts: Codable, Equatable, Sendable {
        public var waysIn = 0, waysStored = 0
        public var droppedShort = 0, droppedMissingLocation = 0, droppedUnclassified = 0, droppedInvalid = 0
        public var taggedNodes = 0, blocks = 0
        public init() {}
        /// Every way line read is stored or counted as dropped once.
        public var waysAccounted: Int { waysStored + droppedShort + droppedMissingLocation + droppedUnclassified + droppedInvalid }
    }

    public enum BuildError: Error, LocalizedError {
        case unsorted(String), format(String), io(String)
        public var errorDescription: String? {
            switch self {
            case .unsorted(let what): "입력이 ID 순서가 아닙니다: \(what)"
            case .format(let what): "오프라인 지도 자료 형식이 올바르지 않습니다: \(what)"
            case .io(let what): "오프라인 지도를 쓰지 못했습니다: \(what)"
            }
        }
    }

    static let bucketCount = 4096
    static let bufferBytes = 256 * 1024

    public let workFolder: URL, indexFolder: URL
    let checkpointEvery: Int
    /// The input's ways carry only node ids (`osmium cat -f opl`), and their locations are joined here by
    /// sorting on disk rather than looked up one by one: a planet's node index does not fit in memory.
    public let joinsLocations: Bool
    /// Nodes per partition of the join, and node references per bucket of joined locations.
    var partitionSize = 1 << 26
    /// Told the join's progress: which step, how far, out of how many.
    public var joinProgress: ((String, Int, Int) -> Void)?
    /// A bucket larger than this is packed in 16 parts (`(h >> 16) & 0xF`), to bound memory.
    var splitBytes = 1 << 30
    /// How many partitions of the join, or buckets of the packing, are worked side by side. Each one in
    /// flight holds all it works on at once: a partition its nodes (16 bytes each, 1 GiB at the default
    /// partition size) and its answered references (as many bytes as its reference file), a bucket its
    /// file (up to `splitBytes`), its entries and its compressed blocks. So only a few run at a time,
    /// and a run also stops taking more once they add up to `windowBytes`. 1 is the plain loop.
    var workers = min(RoutingTuning.workers, 4)
    /// What the partitions or buckets worked side by side may hold together, roughly; one is always taken.
    var windowBytes = 4 << 30

    public private(set) var counts = Counts()
    /// Told how many of the 4096 buckets are packed.
    public var packProgress: ((Int) -> Void)?
    /// Way lines with an id up to this were staged before an interruption and are skipped.
    public private(set) var resumeAfterWayID: Int64?
    /// The id of the last way line read; a checkpoint records it.
    private var lastWayID: Int64 = .min
    private var lastNodeID: Int64 = .min

    // Staging
    private var buffers: [[UInt8]]
    private var lengths: [UInt64]
    // Tagged nodes
    private var taggedIDs: [Int64] = []
    private var taggedOffsets: [UInt64] = []
    private var taggedBits: [UInt64] = []
    private var tagWriter: [UInt8] = []
    private var tagFileLength: UInt64 = 0
    private var tagMap: UnsafeRawBufferPointer?
    private var inWays = false
    // Line splitting
    private var carry: [UInt8] = []
    // Lines read one at a time, and what they said
    private var reader: LineReader
    private var read = ReadRun()
    // Staging scratch
    private var tagged: [(index: Int, offset: Int, end: Int)] = []
    private var body: [UInt8] = []
    // Join
    private var nodeWriter: [UInt8] = []
    private var nodeCount = 0
    private var partitionStarts: [Int64] = []
    private var refBuffers: [[UInt8]] = []
    private var wayWriter: [UInt8] = []
    private var referenceCount: UInt64 = 0


    public init(workFolder: URL, indexFolder: URL, checkpointEvery: Int = 5_000_000, joinsLocations: Bool = false) {
        self.workFolder = workFolder; self.indexFolder = indexFolder; self.checkpointEvery = max(1, checkpointEvery)
        self.joinsLocations = joinsLocations
        reader = LineReader(joinsLocations: joinsLocations)
        buffers = Array(repeating: [], count: Self.bucketCount)
        lengths = Array(repeating: 0, count: Self.bucketCount)
    }
    deinit { unmapTags() }

    var bucketsFolder: URL { workFolder.appending(path: "buckets") }
    var checkpointFile: URL { workFolder.appending(path: "ingest-checkpoint.json") }
    var ingestedFile: URL { workFolder.appending(path: "ingest-done.json") }
    var tagFile: URL { indexFolder.appending(path: "nodetags.bin") }
    func bucketFile(_ index: Int) -> URL { bucketsFolder.appending(path: String(format: "%04d.bin", index)) }
    var joinNodesFile: URL { workFolder.appending(path: "join-nodes.bin") }
    var joinWaysFile: URL { workFolder.appending(path: "join-ways.bin") }
    func joinReferenceFile(_ index: Int) -> URL { workFolder.appending(path: String(format: "join-refs-%04d.bin", index)) }
    func joinLocatedFile(_ index: Int) -> URL { workFolder.appending(path: String(format: "join-located-%04d.bin", index)) }
    static let joinFiles = 4096

    /// The join's own files, all named here.
    public func removeJoinFiles() {
        for url in [joinNodesFile, joinWaysFile] { try? FileManager.default.removeItem(at: url) }
        for index in 0..<Self.joinFiles {
            try? FileManager.default.removeItem(at: joinReferenceFile(index)); try? FileManager.default.removeItem(at: joinLocatedFile(index))
        }
    }

    /// Whether every line was read before (`finishIngest`), so only packing is left.
    public var isIngested: Bool { FileManager.default.fileExists(atPath: ingestedFile.path) }

    /// Starts reading: from the last checkpoint when `resume` is set and one exists, else from nothing.
    /// Only the files this builder writes are removed or cut back.
    public func prepare(resume: Bool) throws {
        let files = FileManager.default
        try files.createDirectory(at: bucketsFolder, withIntermediateDirectories: true)
        try files.createDirectory(at: indexFolder, withIntermediateDirectories: true)
        if resume, files.fileExists(atPath: ingestedFile.path) {
            counts = try JSONDecoder().decode(Ingested.self, from: Data(contentsOf: ingestedFile)).counts
            return
        }
        try? files.removeItem(at: ingestedFile)
        if joinsLocations { removeJoinFiles() }
        if resume, !joinsLocations, let data = try? Data(contentsOf: checkpointFile), let point = try? JSONDecoder().decode(Checkpoint.self, from: data),
           point.lengths.count == Self.bucketCount {
            counts = point.counts; counts.taggedNodes = 0
            resumeAfterWayID = point.lastWayID; lastWayID = point.lastWayID
            lengths = point.lengths
            for index in 0..<Self.bucketCount {
                let path = bucketFile(index).path
                if files.fileExists(atPath: path) { guard truncate(path, off_t(lengths[index])) == 0 else { throw BuildError.io(path) } }
                else if lengths[index] > 0 { throw BuildError.io("잃어버린 \(path)") }
            }
        } else {
            counts = Counts(); resumeAfterWayID = nil; lengths = Array(repeating: 0, count: Self.bucketCount)
            for index in 0..<Self.bucketCount { try? files.removeItem(at: bucketFile(index)) }
            try? files.removeItem(at: checkpointFile)
        }
        // Tagged nodes come again with the re-read input.
        try? files.removeItem(at: tagFile)
        files.createFile(atPath: tagFile.path, contents: nil)
    }

    // MARK: Reading lines

    /// Takes the next bytes of the stream; lines may be split anywhere between calls. With more than one
    /// worker, the whole lines of the bytes are cut into runs that are read side by side; what each line
    /// says is then applied in order on this thread, so the files and counts are the same. A run holds
    /// what its lines said until it is applied, about as much as the bytes given here.
    public func feed(_ bytes: UnsafeRawBufferPointer) throws {
        let all = bytes.bindMemory(to: UInt8.self)
        var start = 0
        if !carry.isEmpty {
            guard let newline = all.firstIndex(of: 0x0A) else { carry.append(contentsOf: all); return }
            carry.append(contentsOf: all[0..<newline])
            let line = carry; carry.removeAll(keepingCapacity: true)
            try line.withUnsafeBufferPointer { try handleLine($0) }
            start = newline + 1
        }
        guard let base = all.baseAddress else { return }
        if workers <= 1 {
            var cursor = start
            while cursor < all.count {
                guard let found = memchr(base + cursor, 0x0A, all.count - cursor) else {
                    carry.append(contentsOf: all[cursor...]); return
                }
                let end = UnsafePointer<UInt8>(found.assumingMemoryBound(to: UInt8.self)) - base
                try handleLine(UnsafeBufferPointer(start: base + cursor, count: end - cursor))
                cursor = end + 1
            }
            return
        }
        // The whole lines end at the last newline; what follows it waits for the next bytes.
        var whole = all.count
        while whole > start, all[whole - 1] != 0x0A { whole -= 1 }
        var runs: [Range<Int>] = [], cursor = start
        let share = (whole - start) / workers + 1
        while cursor < whole {
            var end = min(whole, cursor + share)
            while all[end - 1] != 0x0A { end += 1 }
            runs.append(cursor..<end); cursor = end
        }
        let joinsLocations = joinsLocations
        let said = try ParallelWork.orderedMap(runs, width: workers, observesTask: false) { range in
            var reader = LineReader(joinsLocations: joinsLocations), run = ReadRun()
            var cursor = range.lowerBound
            while cursor < range.upperBound {
                let found = memchr(base + cursor, 0x0A, range.upperBound - cursor)!
                let end = UnsafePointer<UInt8>(found.assumingMemoryBound(to: UInt8.self)) - base
                reader.read(UnsafeBufferPointer(start: base + cursor, count: end - cursor), into: &run)
                cursor = end + 1
            }
            return run
        }
        for run in said {
            for line in run.lines { try apply(line, of: run) }
        }
        carry.append(contentsOf: all[whole...])
    }

    public func feed(_ data: Data) throws { try data.withUnsafeBytes { try feed($0) } }

    /// Reads the last line, writes out every staged way and records that reading is done.
    @discardableResult public func finishIngest() throws -> Counts {
        if !carry.isEmpty { let line = carry; carry = []; try line.withUnsafeBufferPointer { try handleLine($0) } }
        if !inWays { try startWays() }
        if joinsLocations { try join() }
        try flushAll()
        try JSONEncoder().encode(Ingested(counts: counts, lengths: lengths)).write(to: ingestedFile, options: .atomic)
        try? FileManager.default.removeItem(at: checkpointFile)
        unmapTags()
        return counts
    }

    /// The node-tag index is only needed while reading.
    public func removeIndexFiles() { unmapTags(); try? FileManager.default.removeItem(at: tagFile) }

    /// One line read and applied at once.
    private func handleLine(_ line: UnsafeBufferPointer<UInt8>) throws {
        read.removeAll()
        reader.read(line, into: &read)
        for said in read.lines { try apply(said, of: read) }
    }

    /// What a line said, applied in reading order: the order checks, the counts and everything written.
    private func apply(_ line: ReadLine, of run: ReadRun) throws {
        if line.isWay { try applyWay(line, of: run) } else { try applyNode(line, of: run) }
    }

    private func applyNode(_ line: ReadLine, of run: ReadRun) throws {
        guard !inWays else { throw BuildError.unsorted("선 다음에 지점이 있습니다") }
        guard let id = line.id else { return }
        guard id > lastNodeID else { throw BuildError.unsorted("지점 \(id)") }
        lastNodeID = id
        if let location = line.location {
            if nodeCount % partitionSize == 0 { partitionStarts.append(id) }
            nodeCount += 1
            OfflineRoadBytes.putLE(UInt64(bitPattern: id), &nodeWriter)
            OfflineRoadBytes.putLE(location, &nodeWriter)
            if nodeWriter.count >= 4 << 20 { try Self.append(nodeWriter, to: joinNodesFile.path); nodeWriter.removeAll(keepingCapacity: true) }
        }
        guard let tags = line.tags else { return }
        let offset = tagFileLength + UInt64(tagWriter.count)
        tagWriter.append(contentsOf: run.bytes[tags])
        taggedIDs.append(id); taggedOffsets.append(offset)
        let word = Int(id >> 6)
        if word >= taggedBits.count { taggedBits.append(contentsOf: repeatElement(0, count: max(word + 1 - taggedBits.count, taggedBits.count))) }
        taggedBits[word] |= 1 << UInt64(id & 63)
        counts.taggedNodes += 1
        if tagWriter.count >= 4 << 20 { try flushTags() }
    }

    private func flushTags() throws {
        guard !tagWriter.isEmpty else { return }
        try Self.append(tagWriter, to: tagFile.path)
        tagFileLength += UInt64(tagWriter.count)
        tagWriter.removeAll(keepingCapacity: true)
    }

    /// The tags of every node are in; they are read back through a read-only map of their file.
    private func startWays() throws {
        try flushTags()
        inWays = true
        guard tagFileLength > 0 else { return }
        let descriptor = open(tagFile.path, O_RDONLY)
        guard descriptor >= 0 else { throw BuildError.io(tagFile.path) }
        defer { close(descriptor) }
        guard let pointer = mmap(nil, Int(tagFileLength), PROT_READ, MAP_PRIVATE, descriptor, 0), pointer != MAP_FAILED else {
            throw BuildError.io(tagFile.path)
        }
        tagMap = UnsafeRawBufferPointer(start: pointer, count: Int(tagFileLength))
    }

    private func unmapTags() {
        if let map = tagMap, let base = map.baseAddress { munmap(UnsafeMutableRawPointer(mutating: base), map.count) }
        tagMap = nil
    }

    private func taggedRange(_ id: Int64) -> (Int, Int)? {
        guard id >= 0 else { return nil }
        let word = Int(id >> 6)
        guard word < taggedBits.count, taggedBits[word] & (1 << UInt64(id & 63)) != 0 else { return nil }
        var low = 0, high = taggedIDs.count
        while low < high { let middle = (low + high) / 2; if taggedIDs[middle] < id { low = middle + 1 } else { high = middle } }
        guard low < taggedIDs.count, taggedIDs[low] == id else { return nil }
        let end = low + 1 < taggedOffsets.count ? taggedOffsets[low + 1] : tagFileLength
        return (Int(taggedOffsets[low]), Int(end))
    }

    private func applyWay(_ line: ReadLine, of run: ReadRun) throws {
        if !inWays { try startWays() }
        guard let id = line.id else { counts.waysIn += 1; counts.droppedInvalid += 1; return }
        if let resumeAfterWayID, id <= resumeAfterWayID { return }
        guard id > lastWayID else { throw BuildError.unsorted("선 \(id)") }
        lastWayID = id
        counts.waysIn += 1
        switch line.way {
        case .invalid: counts.droppedInvalid += 1
        case .missing: counts.droppedMissingLocation += 1
        case .short: counts.droppedShort += 1
        case .unclassified: counts.droppedUnclassified += 1
        case .kept(let group):
            let tags = run.bytes[line.tags ?? 0..<0]
            if joinsLocations { try keepForJoin(id: id, group: group, tags: tags, nodes: run.ids[line.nodes]) }
            else { try stage(id: id, group: group, tags: tags, nodeIDs: run.ids[line.nodes], lats: run.lats[line.nodes], lons: run.lons[line.nodes]); counts.waysStored += 1 }
        }
        if !joinsLocations, counts.waysIn % checkpointEvery == 0 { try checkpoint() }
    }

    // MARK: Joining locations

    static let missingLocation: UInt64 = 0x7FFF_FFFF_FFFF_FFFF
    @inline(__always) static func packed(lat: Int32, lon: Int32) -> UInt64 {
        UInt64(UInt32(bitPattern: lat)) << 32 | UInt64(UInt32(bitPattern: lon))
    }

    /// A way waiting for its locations: kept in reading order, and each of its node references filed
    /// under the partition of nodes that holds it.
    private func keepForJoin(id: Int64, group: OfflineRoadGroup, tags: ArraySlice<UInt8>, nodes: ArraySlice<Int64>) throws {
        OfflineRoadBytes.putLE(UInt64(bitPattern: id), &wayWriter)
        wayWriter.append(group.rawValue)
        OfflineRoadBytes.varint(UInt64(tags.count), &wayWriter)
        wayWriter.append(contentsOf: tags)
        OfflineRoadBytes.varint(UInt64(nodes.count), &wayWriter)
        var previous: Int64 = 0
        if refBuffers.isEmpty { refBuffers = Array(repeating: [], count: max(1, partitionStarts.count)) }
        for node in nodes {
            OfflineRoadBytes.zigzag(node &- previous, &wayWriter); previous = node
            var low = 0, high = partitionStarts.count
            while low < high { let middle = (low + high) / 2; if partitionStarts[middle] <= node { low = middle + 1 } else { high = middle } }
            let partition = max(0, low - 1)
            OfflineRoadBytes.putLE(UInt64(bitPattern: node), &refBuffers[partition])
            OfflineRoadBytes.putLE(referenceCount, &refBuffers[partition])
            referenceCount += 1
            if refBuffers[partition].count >= 1 << 20 { try flushReferences(partition) }
        }
        if wayWriter.count >= 4 << 20 { try Self.append(wayWriter, to: joinWaysFile.path); wayWriter.removeAll(keepingCapacity: true) }
    }

    private func flushReferences(_ partition: Int) throws {
        guard !refBuffers[partition].isEmpty else { return }
        try Self.append(refBuffers[partition], to: joinReferenceFile(partition).path)
        refBuffers[partition].removeAll(keepingCapacity: true)
    }

    /// Every way read: their locations found partition by partition, then the ways staged in reading order.
    private func join() throws {
        if !nodeWriter.isEmpty { try Self.append(nodeWriter, to: joinNodesFile.path); nodeWriter = [] }
        if !wayWriter.isEmpty { try Self.append(wayWriter, to: joinWaysFile.path); wayWriter = [] }
        for partition in refBuffers.indices { try flushReferences(partition) }
        refBuffers = []
        try resolve()
        try assemble()
        removeJoinFiles()
    }

    private static func mapped(_ url: URL) throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url, options: .alwaysMapped)
    }

    /// For each partition: its nodes in memory, each reference to them answered with a location, filed by reference number.
    /// With more than one worker, a few partitions are answered side by side, each into its own buckets, and
    /// their buckets are appended to the located files in partition order, so the files hold the same bytes.
    private func resolve() throws {
        let nodes = try Self.mapped(joinNodesFile) ?? Data()
        let referenceBuckets = Int((referenceCount + UInt64(partitionSize) - 1) / UInt64(partitionSize))
        var located = Array(repeating: [UInt8](), count: max(1, referenceBuckets))
        let partitions = max(1, partitionStarts.count)
        let partitionSize = partitionSize, nodeCount = nodeCount, bucketCount = located.count
        func flush(_ bucket: Int, _ bytes: inout [UInt8]) throws {
            try Self.append(bytes, to: joinLocatedFile(bucket).path); bytes.removeAll(keepingCapacity: true)
        }
        if workers <= 1 {
            for partition in 0..<partitions {
                joinProgress?("위치 맞추는 중", partition, partitions)
                guard let references = try Self.mapped(joinReferenceFile(partition)) else { continue }
                try Self.locate(partition, nodes: nodes, nodeCount: nodeCount, references: references, partitionSize: partitionSize,
                                into: &located, flush: flush)
                try? FileManager.default.removeItem(at: joinReferenceFile(partition))
            }
        } else {
            // A run of partitions at a time, at most `workers` and about `windowBytes` together: each holds its
            // nodes and its answered references until the run is written.
            var partition = 0
            while partition < partitions {
                var run: [(partition: Int, references: Data)] = [], held = 0
                while partition < partitions, run.count < workers {
                    let file = joinReferenceFile(partition)
                    let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
                    let cost = 16 * max(0, min(nodeCount, partition * partitionSize + partitionSize) - partition * partitionSize) + size
                    if !run.isEmpty, held + cost > windowBytes { break }
                    joinProgress?("위치 맞추는 중", partition, partitions)
                    if let references = try Self.mapped(file) { run.append((partition, references)); held += cost }
                    partition += 1
                }
                let answered = try ParallelWork.orderedMap(run, width: workers, observesTask: false) { item in
                    var own = Array(repeating: [UInt8](), count: bucketCount)
                    try Self.locate(item.partition, nodes: nodes, nodeCount: nodeCount, references: item.references, partitionSize: partitionSize,
                                    into: &own, flush: nil)
                    return own
                }
                for (item, own) in zip(run, answered) {
                    for (bucket, bytes) in own.enumerated() where !bytes.isEmpty {
                        located[bucket].append(contentsOf: bytes)
                        if located[bucket].count >= 1 << 20 { try flush(bucket, &located[bucket]) }
                    }
                    try? FileManager.default.removeItem(at: joinReferenceFile(item.partition))
                }
            }
        }
        for (bucket, bytes) in located.enumerated() where !bytes.isEmpty { try Self.append(bytes, to: joinLocatedFile(bucket).path) }
        try? FileManager.default.removeItem(at: joinNodesFile)
    }

    /// The references of one partition answered with their nodes' locations, appended to `located` by
    /// reference bucket; `flush` is given each bucket that reaches 1 MiB, and without it the buckets only grow.
    private static func locate(_ partition: Int, nodes: Data, nodeCount: Int, references: Data, partitionSize: Int,
                               into located: inout [[UInt8]], flush: ((Int, inout [UInt8]) throws -> Void)?) throws {
        let first = partition * partitionSize, last = min(nodeCount, first + partitionSize)
        var ids = [Int64](), locations = [UInt64]()
        ids.reserveCapacity(max(0, last - first)); locations.reserveCapacity(max(0, last - first))
        nodes.withUnsafeBytes { raw in
            for index in first..<max(first, last) {
                ids.append(Int64(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: index * 16, as: UInt64.self))))
                locations.append(UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: index * 16 + 8, as: UInt64.self)))
            }
        }
        try references.withUnsafeBytes { raw in
            var previous = 0
            for offset in stride(from: 0, to: raw.count - 15, by: 16) {
                let node = Int64(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)))
                let number = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
                // The nodes of a way mostly follow one another.
                var found = -1
                if previous + 1 < ids.count, ids[previous + 1] == node { found = previous + 1 }
                else if previous < ids.count, ids[previous] == node { found = previous }
                else {
                    var low = 0, high = ids.count
                    while low < high { let middle = (low + high) / 2; if ids[middle] < node { low = middle + 1 } else { high = middle } }
                    if low < ids.count, ids[low] == node { found = low }
                }
                guard found >= 0 else { continue }
                previous = found
                let bucket = Int(number / UInt64(partitionSize))
                OfflineRoadBytes.putLE(number, &located[bucket]); OfflineRoadBytes.putLE(locations[found], &located[bucket])
                if let flush, located[bucket].count >= 1 << 20 { try flush(bucket, &located[bucket]) }
            }
        }
    }

    /// The kept ways in reading order with their locations, staged as if they had come with them.
    private func assemble() throws {
        guard let ways = try Self.mapped(joinWaysFile) else { return }
        var nodeIDs: [Int64] = [], lats: [Int32] = [], lons: [Int32] = []
        var locations = [UInt64](repeating: Self.missingLocation, count: partitionSize)
        var loaded = -1, number: UInt64 = 0
        let total = Int(referenceCount)
        try ways.withUnsafeBytes { raw in
            var at = 0
            func varint() throws -> UInt64 {
                var result: UInt64 = 0, shift: UInt64 = 0
                while true {
                    guard at < raw.count, shift < 64 else { throw BuildError.format("join") }
                    let byte = raw[at]; at += 1
                    result |= UInt64(byte & 0x7F) << shift
                    if byte < 0x80 { return result }
                    shift += 7
                }
            }
            var reported = Date.distantPast
            while at < raw.count {
                guard at + 9 <= raw.count else { throw BuildError.format("join") }
                let id = Int64(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt64.self)))
                guard let group = OfflineRoadGroup(rawValue: raw[at + 8]) else { throw BuildError.format("join") }
                at += 9
                let blobLength = Int(try varint())
                guard at + blobLength <= raw.count else { throw BuildError.format("join") }
                // The sorted tags as the line reader wrote them, checked whole and then staged as they are.
                var blob = OfflineRoadBytes.Reader(Array(raw[at..<(at + blobLength)]))
                at += blobLength
                let tagCount = try blob.count(blobLength)
                for _ in 0..<tagCount { _ = try blob.slice(); _ = try blob.slice() }
                let tags = blob.bytes[0..<blob.at]
                let count = Int(try varint())
                nodeIDs.removeAll(keepingCapacity: true); lats.removeAll(keepingCapacity: true); lons.removeAll(keepingCapacity: true)
                var node: Int64 = 0, missing = false
                for _ in 0..<count {
                    let delta = try varint()
                    node &+= Int64(bitPattern: delta >> 1) ^ -Int64(bitPattern: delta & 1)
                    let bucket = Int(number / UInt64(partitionSize))
                    if bucket != loaded {
                        if loaded >= 0 { try? FileManager.default.removeItem(at: joinLocatedFile(loaded)) }
                        for index in locations.indices { locations[index] = Self.missingLocation }
                        if let data = try Self.mapped(joinLocatedFile(bucket)) {
                            let base = UInt64(bucket) * UInt64(partitionSize)
                            data.withUnsafeBytes { located in
                                for offset in stride(from: 0, to: located.count - 15, by: 16) {
                                    let reference = UInt64(littleEndian: located.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                                    locations[Int(reference - base)] = UInt64(littleEndian: located.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self))
                                }
                            }
                        }
                        loaded = bucket
                    }
                    let location = locations[Int(number % UInt64(partitionSize))]
                    number += 1
                    if location == Self.missingLocation { missing = true; continue }
                    nodeIDs.append(node)
                    lats.append(Int32(bitPattern: UInt32(truncatingIfNeeded: location >> 32)))
                    lons.append(Int32(bitPattern: UInt32(truncatingIfNeeded: location)))
                }
                if missing { counts.droppedMissingLocation += 1; continue }
                try stage(id: id, group: group, tags: tags, nodeIDs: nodeIDs[...], lats: lats[...], lons: lons[...])
                counts.waysStored += 1
                if Date().timeIntervalSince(reported) >= 1 { reported = Date(); joinProgress?("선 모으는 중", Int(number), total) }
            }
        }
    }

    // MARK: Tags

    static let ferryKey = Array("route".utf8), ferryValue = Array("ferry".utf8)
    static let highwayKey = Array("highway".utf8), railwayKey = Array("railway".utf8)
    static let mainRoads = OpenStreetMapAreas.mainRoads.split(separator: "|").map { Array($0.utf8) }
    static let railways = OpenStreetMapAreas.railways.split(separator: "|").map { Array($0.utf8) }

    // MARK: Staging

    /// A way with its sorted tags (as the line reader writes them) and its nodes; the three node slices share their indices.
    private func stage(id: Int64, group: OfflineRoadGroup, tags: ArraySlice<UInt8>, nodeIDs: ArraySlice<Int64>,
                       lats: ArraySlice<Int32>, lons: ArraySlice<Int32>) throws {
        tagged.removeAll(keepingCapacity: true)
        if tagMap != nil {
            for (index, node) in nodeIDs.enumerated() {
                if let (offset, end) = taggedRange(node) { tagged.append((index, offset, end)) }
            }
        }
        body.removeAll(keepingCapacity: true)
        body.append(contentsOf: tags)
        OfflineRoadBytes.varint(UInt64(nodeIDs.count), &body)
        var previousID: Int64 = 0, previousLat: Int32 = 0, previousLon: Int32 = 0
        var bounds = OfflineRoadBounds(lat: lats[lats.startIndex], lon: lons[lons.startIndex])
        var crossing = false
        for index in nodeIDs.indices {
            OfflineRoadBytes.zigzag(nodeIDs[index] &- previousID, &body)
            OfflineRoadBytes.zigzag(Int64(lats[index]) - Int64(previousLat), &body)
            OfflineRoadBytes.zigzag(Int64(lons[index]) - Int64(previousLon), &body)
            if index > nodeIDs.startIndex, abs(Int64(lons[index]) - Int64(previousLon)) > OfflineRoadGeometry.halfTurn { crossing = true }
            previousID = nodeIDs[index]; previousLat = lats[index]; previousLon = lons[index]
            bounds.add(lat: lats[index], lon: lons[index])
        }
        OfflineRoadBytes.varint(UInt64(tagged.count), &body)
        if let map = tagMap {
            for entry in tagged {
                OfflineRoadBytes.varint(UInt64(entry.index), &body)
                body.append(contentsOf: UnsafeRawBufferPointer(rebasing: map[entry.offset..<entry.end]))
            }
        }
        var boxes = [bounds]
        if crossing { boxes = OfflineRoadGeometry.antimeridianBoxes(lats: Array(lats), lons: Array(lons)) }
        let centre = boxes[0]
        let key = OfflineRoadGeometry.hilbert(lat: Int32((Int64(centre.minLat) + Int64(centre.maxLat)) / 2),
                                              lon: Int32((Int64(centre.minLon) + Int64(centre.maxLon)) / 2))
        let bucket = Int(key >> 20)
        var entry = buffers[bucket]
        buffers[bucket] = []
        OfflineRoadBytes.putLE(key, &entry)
        entry.append(group.rawValue)
        entry.append(crossing ? 1 : 0)
        OfflineRoadBytes.putLE(UInt64(bitPattern: id), &entry)
        for box in boxes {
            for value in [box.minLon, box.maxLon, box.minLat, box.maxLat] { OfflineRoadBytes.putLE(UInt32(bitPattern: value), &entry) }
        }
        OfflineRoadBytes.putLE(UInt32(body.count), &entry)
        entry.append(contentsOf: body)
        buffers[bucket] = entry
        if entry.count >= Self.bufferBytes { try flush(bucket) }
    }

    private func flush(_ bucket: Int) throws {
        guard !buffers[bucket].isEmpty else { return }
        let path = bucketFile(bucket).path
        try Self.append(buffers[bucket], to: path)
        lengths[bucket] += UInt64(buffers[bucket].count)
        buffers[bucket].removeAll(keepingCapacity: false)
    }

    private func flushAll() throws { for bucket in 0..<Self.bucketCount { try flush(bucket) } }

    private struct Checkpoint: Codable { let lastWayID: Int64; let counts: Counts; let lengths: [UInt64] }
    private struct Ingested: Codable { let counts: Counts; let lengths: [UInt64] }

    /// Everything staged so far is on disk with the length of each bucket, so a later run can cut the
    /// buckets back to this point and skip the ways already read.
    private func checkpoint() throws {
        try flushAll()
        try JSONEncoder().encode(Checkpoint(lastWayID: lastWayID, counts: counts, lengths: lengths)).write(to: checkpointFile, options: .atomic)
    }

    // MARK: Packing

    /// Packs the staged ways into the store at `store` (written as `<store>.part`, then renamed). An
    /// interrupted pack starts over. `meta` adds the source's keys (source file, coverage, osm_base).
    @discardableResult public func pack(into store: URL, meta: [String: String]) throws -> Counts {
        if counts.waysIn == 0, let data = try? Data(contentsOf: ingestedFile), let done = try? JSONDecoder().decode(Ingested.self, from: data) {
            counts = done.counts
        }
        let part = URL(fileURLWithPath: store.path + ".part")
        try? FileManager.default.removeItem(at: part)
        let writer = try OfflineRoadStoreWriter(part, temporaryFolder: workFolder)
        var packed = 0
        func fileSize(_ file: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0 }
        if workers <= 1 {
            for index in 0..<Self.bucketCount {
                packProgress?(index)
                let file = bucketFile(index)
                let size = fileSize(file)
                guard size > 0 else { continue }
                if size > splitBytes {
                    let parts = try split(file)
                    for sub in parts {
                        defer { try? FileManager.default.removeItem(at: sub) }
                        packed += try packBucket(Data(contentsOf: sub), into: writer)
                    }
                } else {
                    packed += try packBucket(Data(contentsOf: file), into: writer)
                }
            }
        } else {
            // A run of buckets (or parts of a split one) at a time is read, sorted, packed and compressed side
            // by side; the writer then takes them in bucket order, each in its own transaction as before, so the
            // block ids and rows are the same. A bucket in flight holds its file, its entries and its compressed
            // blocks, about three times its size (a bucket up to `splitBytes`, 1 GiB, nearly fills `windowBytes`
            // alone), so a run holds at most `workers` of them and about `windowBytes` together.
            var run: [URL] = [], held = 0
            func packRun() throws {
                guard !run.isEmpty else { return }
                let parts = try ParallelWork.orderedMap(run, width: workers, observesTask: false) { try Self.packedPart(Data(contentsOf: $0)) }
                run = []; held = 0
                for part in parts {
                    try writer.begin()
                    for block in part.blocks { try writer.write(block) }
                    try writer.commit()
                    packed += part.ways
                }
            }
            func take(_ file: URL, size: Int) throws {
                if !run.isEmpty, run.count >= workers || held + 3 * size > windowBytes { try packRun() }
                run.append(file); held += 3 * size
            }
            for index in 0..<Self.bucketCount {
                packProgress?(index)
                let file = bucketFile(index)
                let size = fileSize(file)
                guard size > 0 else { continue }
                if size > splitBytes {
                    // The parts are packed before they are removed.
                    let parts = try split(file)
                    defer { for sub in parts { try? FileManager.default.removeItem(at: sub) } }
                    for sub in parts { try take(sub, size: fileSize(sub)) }
                    try packRun()
                } else {
                    try take(file, size: size)
                }
            }
            try packRun()
        }
        counts.blocks = writer.blocks
        counts.waysStored = packed
        let format = "1"
        var all = meta
        all["format"] = format
        all["builder"] = all["builder"] ?? "build-road-store 1"
        all["built_at"] = all["built_at"] ?? ISO8601DateFormatter().string(from: Date())
        all["ways_in"] = String(counts.waysIn); all["ways_stored"] = String(counts.waysStored)
        all["dropped_short"] = String(counts.droppedShort); all["dropped_missing_location"] = String(counts.droppedMissingLocation)
        all["dropped_unclassified"] = String(counts.droppedUnclassified); all["dropped_invalid"] = String(counts.droppedInvalid)
        all["tagged_nodes"] = String(counts.taggedNodes); all["blocks"] = String(counts.blocks)
        all["coverage"] = all["coverage"] ?? "-900000000,-1800000000,900000000,1800000000"
        all["osm_base"] = all["osm_base"] ?? ""
        let identity = [format, all["source_md5"] ?? "", all["osm_base"] ?? "", String(counts.waysStored), String(counts.blocks)].joined(separator: "|")
        all["build_id"] = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        all.removeValue(forKey: "complete")
        try writer.finish(meta: all)
        if FileManager.default.fileExists(atPath: store.path) { try FileManager.default.removeItem(at: store) }
        try FileManager.default.moveItem(at: part, to: store)
        return counts
    }

    /// Removes the staged buckets and reading records once the store is built.
    public func removeStaging() {
        for index in 0..<Self.bucketCount { try? FileManager.default.removeItem(at: bucketFile(index)) }
        rmdir(bucketsFolder.path)
        try? FileManager.default.removeItem(at: checkpointFile)
        try? FileManager.default.removeItem(at: ingestedFile)
    }

    /// A large bucket cut into 16 files, still in Hilbert order.
    private func split(_ file: URL) throws -> [URL] {
        let data = try Data(contentsOf: file, options: .alwaysMapped)
        let entries = try BucketEntry.read(data)
        var parts = Array(repeating: [UInt8](), count: 16)
        let urls = (0..<16).map { URL(fileURLWithPath: file.path + ".\($0)") }
        for url in urls { try? FileManager.default.removeItem(at: url) }
        data.withUnsafeBytes { raw in
            for entry in entries {
                let sub = Int((entry.h >> 16) & 0xF)
                parts[sub].append(contentsOf: raw[entry.start..<entry.end])
            }
        }
        var written: [URL] = []
        for (index, bytes) in parts.enumerated() where !bytes.isEmpty {
            try Self.append(bytes, to: urls[index].path); written.append(urls[index])
        }
        return written
    }

    private func packBucket(_ data: Data, into writer: OfflineRoadStoreWriter) throws -> Int {
        let entries = try Self.sortedEntries(data)
        try writer.begin()
        let packed = try Self.packBlocks(data, entries) { try writer.write(CompressedBlock($0)) }
        try writer.commit()
        return packed
    }

    /// The blocks of one bucket or part, compressed, and how many ways they hold; made without the writer.
    struct PackedPart { let blocks: [CompressedBlock]; let ways: Int }
    private static func packedPart(_ data: Data) throws -> PackedPart {
        var blocks: [CompressedBlock] = []
        let ways = try packBlocks(data, sortedEntries(data)) { blocks.append(try CompressedBlock($0)) }
        return PackedPart(blocks: blocks, ways: ways)
    }

    private static func sortedEntries(_ data: Data) throws -> [BucketEntry] {
        var entries = try BucketEntry.read(data)
        entries.sort { ($0.h, $0.id) < ($1.h, $1.id) }
        return entries
    }

    /// Each block of the bucket's ways in order, group by group, given to `emit`; returns how many ways were packed.
    private static func packBlocks(_ data: Data, _ entries: [BucketEntry], _ emit: (PackedBlock) throws -> Void) throws -> Int {
        var packed = 0
        try data.withUnsafeBytes { raw in
            for group in OfflineRoadGroup.allCases {
                var packer = BlockPacker(group: group)
                for entry in entries where entry.group == group.rawValue {
                    let body = UnsafeRawBufferPointer(rebasing: raw[entry.bodyStart..<entry.end])
                    for full in packer.add(entry, body: body) { try emit(full) }
                    packed += 1
                }
                if let last = packer.close() { try emit(last) }
            }
        }
        return packed
    }

    // MARK: Small parsers

    static func fieldEnd(_ line: UnsafeBufferPointer<UInt8>, _ start: Int) -> Int {
        var end = start
        while end < line.count, line[end] != 0x20 { end += 1 }
        return end
    }

    static func integer(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> Int64? {
        var cursor = start, negative = false
        if cursor < end, line[cursor] == UInt8(ascii: "-") { negative = true; cursor += 1 }
        guard cursor < end, end - cursor <= 18 else { return nil }
        var value: Int64 = 0
        while cursor < end {
            let digit = line[cursor] &- 0x30
            guard digit < 10 else { return nil }
            value = value * 10 + Int64(digit); cursor += 1
        }
        return negative ? -value : value
    }

    /// A decimal degree with at most seven fractional digits, as an integer of 1e-7 degrees, never through a Double.
    static func e7(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int, limit: Int64) -> Int32? {
        var cursor = start, negative = false
        if cursor < end, line[cursor] == UInt8(ascii: "-") { negative = true; cursor += 1 }
        var whole: Int64 = 0, fraction: Int64 = 0, digits = 0, seen = false
        while cursor < end, line[cursor] != UInt8(ascii: ".") {
            let digit = line[cursor] &- 0x30
            guard digit < 10, whole < 1_000 else { return nil }
            whole = whole * 10 + Int64(digit); cursor += 1; seen = true
        }
        if cursor < end {
            cursor += 1
            while cursor < end {
                let digit = line[cursor] &- 0x30
                guard digit < 10, digits < 7 else { return nil }
                fraction = fraction * 10 + Int64(digit); digits += 1; cursor += 1; seen = true
            }
        }
        guard seen else { return nil }
        for _ in digits..<7 { fraction *= 10 }
        let value = (whole * 10_000_000 + fraction) * (negative ? -1 : 1)
        guard abs(value) <= limit else { return nil }
        return Int32(value)
    }

    static func hex(_ byte: UInt8) -> UInt32? {
        switch byte {
        case 0x30...0x39: UInt32(byte - 0x30)
        case 0x61...0x66: UInt32(byte - 0x61 + 10)
        case 0x41...0x46: UInt32(byte - 0x41 + 10)
        default: nil
        }
    }

    static func less(_ a: [UInt8], _ ra: Range<Int>, _ b: [UInt8], _ rb: Range<Int>) -> Bool {
        a[ra].lexicographicallyPrecedes(b[rb])
    }

    static func append(_ bytes: [UInt8], to path: String) throws {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard descriptor >= 0 else { throw BuildError.io(path) }
        defer { close(descriptor) }
        try bytes.withUnsafeBytes { raw in
            var written = 0
            while written < raw.count {
                let result = write(descriptor, raw.baseAddress! + written, raw.count - written)
                guard result > 0 else { throw BuildError.io(path) }
                written += result
            }
        }
    }
}

// MARK: - Reading lines

/// What one OPL line says, before the builder applies it. Its tags and nodes are ranges into the arrays
/// of the run it was read into.
struct ReadLine {
    enum Way { case invalid, missing, short, unclassified, kept(OfflineRoadGroup) }
    var isWay: Bool
    /// Nil when the line has no readable id.
    var id: Int64?
    /// A node's location, packed, when locations are joined and the line gives one.
    var location: UInt64?
    var way: Way = .invalid
    /// The tags sorted by key and written out (`LineReader.writeSortedTags`): a node's when it has any,
    /// a kept way's.
    var tags: Range<Int>?
    /// A kept way's nodes, in `ids` (and `lats`, `lons` when the line carries locations).
    var nodes: Range<Int> = 0..<0
}

/// Lines read in turn, with the bytes and nodes they point into.
struct ReadRun {
    var lines: [ReadLine] = []
    var bytes: [UInt8] = []
    var ids: [Int64] = [], lats: [Int32] = [], lons: [Int32] = []

    mutating func removeAll() {
        lines.removeAll(keepingCapacity: true); bytes.removeAll(keepingCapacity: true)
        ids.removeAll(keepingCapacity: true); lats.removeAll(keepingCapacity: true); lons.removeAll(keepingCapacity: true)
    }
}

/// Reads OPL lines without the builder's state, so that runs of lines can be read side by side: the
/// order checks, counts and files are left to the builder, which applies the lines in order.
struct LineReader {
    typealias Builder = OfflineRoadStoreBuilder
    struct TagRange { var key: Range<Int>, value: Range<Int> }

    let joinsLocations: Bool
    // Per-line scratch
    private var tagBytes: [UInt8] = []
    private var tagRanges: [TagRange] = []

    init(joinsLocations: Bool) { self.joinsLocations = joinsLocations }

    /// Adds what a node or way line says to `run`; other lines say nothing.
    mutating func read(_ line: UnsafeBufferPointer<UInt8>, into run: inout ReadRun) {
        guard let first = line.first else { return }
        switch first {
        case UInt8(ascii: "n"): readNode(line, into: &run)
        case UInt8(ascii: "w"): readWay(line, into: &run)
        default: return
        }
    }

    /// The fields of a line after its id: each starts with its letter and ends at a space.
    private func fields(_ line: UnsafeBufferPointer<UInt8>, _ body: (UInt8, Int, Int) throws -> Void) rethrows {
        var cursor = 0
        while cursor < line.count, line[cursor] != 0x20 { cursor += 1 }
        while cursor < line.count {
            cursor += 1
            guard cursor < line.count else { return }
            let start = cursor
            while cursor < line.count, line[cursor] != 0x20 { cursor += 1 }
            try body(line[start], start + 1, cursor)
        }
    }

    private mutating func readNode(_ line: UnsafeBufferPointer<UInt8>, into run: inout ReadRun) {
        var said = ReadLine(isWay: false, id: Builder.integer(line, 1, Builder.fieldEnd(line, 1)))
        defer { run.lines.append(said) }
        guard let id = said.id else { return }
        var tags: (Int, Int)?, x: (Int, Int)?, y: (Int, Int)?
        fields(line) { letter, start, end in
            switch letter {
            case UInt8(ascii: "T"): if end > start { tags = (start, end) }
            case UInt8(ascii: "x"): x = (start, end)
            case UInt8(ascii: "y"): y = (start, end)
            default: break
            }
        }
        if joinsLocations, let x, let y, let lon = Builder.e7(line, x.0, x.1, limit: 1_800_000_000), let lat = Builder.e7(line, y.0, y.1, limit: 900_000_000) {
            said.location = Builder.packed(lat: lat, lon: lon)
        }
        guard let tags, id >= 0 else { return }
        guard decodeTags(line, tags.0, tags.1), !tagRanges.isEmpty else { return }
        let start = run.bytes.count
        writeSortedTags(into: &run.bytes)
        said.tags = start..<run.bytes.count
    }

    private mutating func readWay(_ line: UnsafeBufferPointer<UInt8>, into run: inout ReadRun) {
        var said = ReadLine(isWay: true, id: Builder.integer(line, 1, Builder.fieldEnd(line, 1)))
        defer { run.lines.append(said) }
        guard said.id != nil else { return }
        var tagField: (Int, Int)?, nodeField: (Int, Int)?
        fields(line) { letter, start, end in
            if letter == UInt8(ascii: "T") { tagField = (start, end) } else if letter == UInt8(ascii: "N") { nodeField = (start, end) }
        }
        tagRanges.removeAll(keepingCapacity: true); tagBytes.removeAll(keepingCapacity: true)
        if let tagField, !decodeTags(line, tagField.0, tagField.1) { said.way = .invalid; return }
        let first = run.ids.count
        // A way left out keeps none of its nodes in the run.
        func drop(_ reason: ReadLine.Way) {
            said.way = reason
            run.ids.removeSubrange(first...); run.lats.removeSubrange(min(first, run.lats.count)...); run.lons.removeSubrange(min(first, run.lons.count)...)
        }
        if joinsLocations {
            guard nodeField.map({ parseReferences(line, $0.0, $0.1, into: &run) }) ?? true else { return drop(.invalid) }
        } else {
            switch nodeField.map({ parseNodes(line, $0.0, $0.1, into: &run) }) ?? .ok {
            case .invalid: return drop(.invalid)
            case .missing: return drop(.missing)
            case .ok: break
            }
        }
        guard run.ids.count - first >= 2 else { return drop(.short) }
        guard let group = classify() else { return drop(.unclassified) }
        said.way = .kept(group)
        said.nodes = first..<run.ids.count
        let start = run.bytes.count
        writeSortedTags(into: &run.bytes)
        said.tags = start..<run.bytes.count
    }

    /// `n<id>,n<id>,…`: node ids only.
    private func parseReferences(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int, into run: inout ReadRun) -> Bool {
        var cursor = start
        while cursor < end {
            guard line[cursor] == UInt8(ascii: "n") else { return false }
            var stop = cursor + 1
            while stop < end, line[stop] != UInt8(ascii: ",") { stop += 1 }
            guard let id = Builder.integer(line, cursor + 1, stop) else { return false }
            run.ids.append(id)
            cursor = stop + 1
        }
        return true
    }

    private enum NodeParse { case ok, missing, invalid }

    /// `n<id>x<lon>y<lat>,…`; a node without a location reads `n<id>xy`.
    private func parseNodes(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int, into run: inout ReadRun) -> NodeParse {
        var cursor = start, missing = false
        while cursor < end {
            guard line[cursor] == UInt8(ascii: "n") else { return .invalid }
            var x = cursor + 1
            while x < end, line[x] != UInt8(ascii: "x"), line[x] != UInt8(ascii: ",") { x += 1 }
            guard let id = Builder.integer(line, cursor + 1, x) else { return .invalid }
            guard x < end, line[x] == UInt8(ascii: "x") else { return .missing }
            var y = x + 1
            while y < end, line[y] != UInt8(ascii: "y") { y += 1 }
            guard y < end else { return .invalid }
            var stop = y + 1
            while stop < end, line[stop] != UInt8(ascii: ",") { stop += 1 }
            if y == x + 1 || stop == y + 1 { missing = true }
            else {
                guard let lon = Builder.e7(line, x + 1, y, limit: 1_800_000_000), let lat = Builder.e7(line, y + 1, stop, limit: 900_000_000) else { return .invalid }
                run.ids.append(id); run.lons.append(lon); run.lats.append(lat)
            }
            cursor = stop + 1
        }
        return missing ? .missing : .ok
    }

    /// `k=v,k=v`, where `%<hex>%` stands for one Unicode scalar. Decoded into `tagBytes`, ranges sorted by key.
    private mutating func decodeTags(_ line: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int) -> Bool {
        tagRanges.removeAll(keepingCapacity: true); tagBytes.removeAll(keepingCapacity: true)
        guard end > start else { return true }
        var cursor = start, keyStart = 0, keyEnd = -1
        while cursor <= end {
            let byte: UInt8 = cursor < end ? line[cursor] : UInt8(ascii: ",")
            switch byte {
            case UInt8(ascii: "="):
                guard keyEnd < 0 else { return false }
                keyEnd = tagBytes.count; cursor += 1
            case UInt8(ascii: ","):
                guard keyEnd >= 0 else { return false }
                tagRanges.append(TagRange(key: keyStart..<keyEnd, value: keyEnd..<tagBytes.count))
                keyStart = tagBytes.count; keyEnd = -1; cursor += 1
            case UInt8(ascii: "%"):
                var close = cursor + 1, value: UInt32 = 0
                while close < end, line[close] != UInt8(ascii: "%") {
                    guard let digit = Builder.hex(line[close]), close - cursor <= 8 else { return false }
                    value = value << 4 | digit; close += 1
                }
                guard close < end, close > cursor + 1, let scalar = Unicode.Scalar(value) else { return false }
                tagBytes.append(contentsOf: UTF8.encode(scalar)!)
                cursor = close + 1
            default:
                tagBytes.append(byte); cursor += 1
            }
        }
        let bytes = tagBytes
        tagRanges.sort { a, b in Builder.less(bytes, a.key, bytes, b.key) }
        return true
    }

    /// The decoded tags, sorted by key: their count, then each key and value with its length.
    private func writeSortedTags(into out: inout [UInt8]) {
        OfflineRoadBytes.varint(UInt64(tagRanges.count), &out)
        for range in tagRanges {
            OfflineRoadBytes.varint(UInt64(range.key.count), &out); out.append(contentsOf: tagBytes[range.key])
            OfflineRoadBytes.varint(UInt64(range.value.count), &out); out.append(contentsOf: tagBytes[range.value])
        }
    }

    /// The group of the public-server query a way answers to, or nil when the query would not ask for it.
    private func classify() -> OfflineRoadGroup? {
        var highway: Range<Int>?, railway: Range<Int>?, ferry = false
        for range in tagRanges {
            let key = tagBytes[range.key]
            if key.elementsEqual(Builder.ferryKey) { ferry = tagBytes[range.value].elementsEqual(Builder.ferryValue) || ferry }
            else if key.elementsEqual(Builder.highwayKey) { highway = range.value }
            else if key.elementsEqual(Builder.railwayKey) { railway = range.value }
        }
        if ferry { return .ferry }
        if let highway, Builder.mainRoads.contains(where: { tagBytes[highway].elementsEqual($0) }) { return .main }
        if let railway, Builder.railways.contains(where: { tagBytes[railway].elementsEqual($0) }) { return .main }
        return highway != nil ? .street : nil
    }
}

// MARK: - Shared pieces

/// The three groups of the public-server query, kept apart so each kind of area reads exactly its union.
enum OfflineRoadGroup: UInt8, CaseIterable {
    /// Every other way with a highway tag.
    case street = 1
    /// `highway` among the main roads, or `railway` among the railways the query asks for.
    case main = 2
    /// `route=ferry`.
    case ferry = 3

    var tree: String {
        switch self { case .street: "street_box"; case .main: "main_box"; case .ferry: "ferry_box" }
    }
    /// How far a block of this group may spread either way, in 1e-7 degrees.
    var blockLimit: Int64 { self == .street ? 500_000 : 5_000_000 }
}

struct OfflineRoadBounds: Equatable {
    var minLat: Int32, maxLat: Int32, minLon: Int32, maxLon: Int32
    init(lat: Int32, lon: Int32) { minLat = lat; maxLat = lat; minLon = lon; maxLon = lon }
    init(minLat: Int32, maxLat: Int32, minLon: Int32, maxLon: Int32) {
        self.minLat = minLat; self.maxLat = maxLat; self.minLon = minLon; self.maxLon = maxLon
    }
    mutating func add(lat: Int32, lon: Int32) {
        minLat = min(minLat, lat); maxLat = max(maxLat, lat); minLon = min(minLon, lon); maxLon = max(maxLon, lon)
    }
    mutating func add(_ other: OfflineRoadBounds) {
        minLat = min(minLat, other.minLat); maxLat = max(maxLat, other.maxLat)
        minLon = min(minLon, other.minLon); maxLon = max(maxLon, other.maxLon)
    }
    func exceeds(_ limit: Int64) -> Bool {
        Int64(maxLat) - Int64(minLat) > limit || Int64(maxLon) - Int64(minLon) > limit
    }
}

enum OfflineRoadBytes {
    @inline(__always) static func varint(_ value: UInt64, _ out: inout [UInt8]) {
        var rest = value
        while rest >= 0x80 { out.append(UInt8(truncatingIfNeeded: rest) | 0x80); rest >>= 7 }
        out.append(UInt8(rest))
    }
    @inline(__always) static func zigzag(_ value: Int64, _ out: inout [UInt8]) {
        varint(UInt64(bitPattern: (value << 1) ^ (value >> 63)), &out)
    }
    @inline(__always) static func putLE<T: FixedWidthInteger>(_ value: T, _ out: inout [UInt8]) {
        withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
    }

    /// Reads varints from a byte array; a read past the end is a damaged store.
    struct Reader {
        let bytes: [UInt8]
        var at: Int
        init(_ bytes: [UInt8], at: Int = 0) { self.bytes = bytes; self.at = at }
        var isAtEnd: Bool { at >= bytes.count }
        mutating func varint() throws -> UInt64 {
            var result: UInt64 = 0, shift: UInt64 = 0
            while true {
                guard at < bytes.count, shift < 64 else { throw OfflineRoadStore.Unavailable.io }
                let byte = bytes[at]; at += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return result }
                shift += 7
            }
        }
        mutating func zigzag() throws -> Int64 {
            let raw = try varint()
            return Int64(bitPattern: raw >> 1) ^ -Int64(bitPattern: raw & 1)
        }
        mutating func count(_ limit: Int) throws -> Int {
            let value = try varint()
            guard value <= UInt64(limit) else { throw OfflineRoadStore.Unavailable.io }
            return Int(value)
        }
        mutating func slice() throws -> Range<Int> {
            let length = try count(bytes.count - at)
            defer { at += length }
            return at..<(at + length)
        }
    }

    static func lz4(_ raw: [UInt8]) throws -> [UInt8] {
        let capacity = raw.count + raw.count / 255 + 64
        var out = [UInt8](repeating: 0, count: capacity)
        let written = raw.withUnsafeBufferPointer { source in
            out.withUnsafeMutableBufferPointer { target in
                compression_encode_buffer(target.baseAddress!, capacity, source.baseAddress!, raw.count, nil, COMPRESSION_LZ4)
            }
        }
        guard written > 0 else { throw OfflineRoadStoreBuilder.BuildError.io("LZ4") }
        out.removeLast(capacity - written)
        return out
    }

    static func unlz4(_ data: UnsafeRawBufferPointer, rawSize: Int) throws -> [UInt8] {
        guard rawSize > 0, rawSize <= 64 << 20, let source = data.baseAddress, data.count > 0 else { throw OfflineRoadStore.Unavailable.io }
        var out = [UInt8](repeating: 0, count: rawSize)
        let written = out.withUnsafeMutableBufferPointer { target in
            compression_decode_buffer(target.baseAddress!, rawSize, source.assumingMemoryBound(to: UInt8.self), data.count, nil, COMPRESSION_LZ4)
        }
        guard written == rawSize else { throw OfflineRoadStore.Unavailable.io }
        return out
    }
}

enum OfflineRoadGeometry {
    /// 180 degrees in 1e-7 degrees: a segment longer than this east-west runs across the antimeridian.
    static let halfTurn: Int64 = 1_800_000_000

    /// The Hilbert index (order 16) of a point, on a 65536 × 65536 grid over the globe.
    static func hilbert(lat: Int32, lon: Int32) -> UInt32 {
        var x = UInt64((Int64(lon) + 1_800_000_000) * 65_536 / 3_600_000_001)
        var y = UInt64((Int64(lat) + 900_000_000) * 65_536 / 1_800_000_001)
        let n: UInt64 = 65_536
        var d: UInt64 = 0, s = n / 2
        while s > 0 {
            let rx: UInt64 = (x & s) > 0 ? 1 : 0
            let ry: UInt64 = (y & s) > 0 ? 1 : 0
            d += s * s * ((3 * rx) ^ ry)
            if ry == 0 {
                if rx == 1 { x = n - 1 - x; y = n - 1 - y }
                swap(&x, &y)
            }
            s /= 2
        }
        return UInt32(truncatingIfNeeded: d)
    }

    /// The two boxes of a way across the antimeridian: its points east of the prime meridian up to +180,
    /// and from -180 to its points west of it.
    static func antimeridianBoxes(lats: [Int32], lons: [Int32]) -> [OfflineRoadBounds] {
        let minLat = lats.min()!, maxLat = lats.max()!
        let east = lons.filter { $0 >= 0 }, west = lons.filter { $0 < 0 }
        return [OfflineRoadBounds(minLat: minLat, maxLat: maxLat, minLon: east.min() ?? Int32(halfTurn), maxLon: Int32(halfTurn)),
                OfflineRoadBounds(minLat: minLat, maxLat: maxLat, minLon: Int32(-halfTurn), maxLon: west.max() ?? Int32(-halfTurn))]
    }
}

/// One staged way in a bucket file: Hilbert key, group, flags, id, box (two across the antimeridian), body.
struct BucketEntry {
    var h: UInt32, group: UInt8, crossing: Bool, id: Int64
    var boxes: [OfflineRoadBounds]
    var start: Int, bodyStart: Int, end: Int

    static func read(_ data: Data) throws -> [BucketEntry] {
        try data.withUnsafeBytes { raw in
            var entries: [BucketEntry] = [], at = 0
            func load<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
                guard at + MemoryLayout<T>.size <= raw.count else { throw OfflineRoadStoreBuilder.BuildError.format("staged way") }
                defer { at += MemoryLayout<T>.size }
                return T(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: T.self))
            }
            while at < raw.count {
                let start = at
                let h = try load(UInt32.self), group = try load(UInt8.self), flags = try load(UInt8.self)
                let id = Int64(bitPattern: try load(UInt64.self))
                var boxes: [OfflineRoadBounds] = []
                for _ in 0..<(flags & 1 == 1 ? 2 : 1) {
                    let minLon = Int32(bitPattern: try load(UInt32.self)), maxLon = Int32(bitPattern: try load(UInt32.self))
                    let minLat = Int32(bitPattern: try load(UInt32.self)), maxLat = Int32(bitPattern: try load(UInt32.self))
                    boxes.append(OfflineRoadBounds(minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon))
                }
                let length = Int(try load(UInt32.self))
                guard at + length <= raw.count else { throw OfflineRoadStoreBuilder.BuildError.format("staged way") }
                entries.append(BucketEntry(h: h, group: group, crossing: flags & 1 == 1, id: id, boxes: boxes, start: start, bodyStart: at, end: at + length))
                at += length
            }
            return entries
        }
    }
}

/// A finished block: its ways in raw form and its boxes for the R*Tree.
struct PackedBlock {
    let group: OfflineRoadGroup
    let ways: Int
    let raw: [UInt8]
    let boxes: [OfflineRoadBounds]
}

/// A finished block as the store keeps it: compressed, with the size of its raw form.
struct CompressedBlock {
    let group: OfflineRoadGroup
    let ways: Int
    let rawSize: Int
    let data: [UInt8]
    let boxes: [OfflineRoadBounds]

    init(_ block: PackedBlock) throws {
        group = block.group; ways = block.ways; rawSize = block.raw.count; boxes = block.boxes
        data = try OfflineRoadBytes.lz4(block.raw)
    }
}

/// Gathers nearby ways of one group into blocks of at most 256 ways, 64 KiB raw and `blockLimit` across.
struct BlockPacker {
    static let maximumWays = 256
    static let maximumBytes = 64 * 1024
    let group: OfflineRoadGroup
    private var records: [UInt8] = []
    private var count = 0
    private var previousID: Int64 = 0
    private var bounds: OfflineRoadBounds?

    init(group: OfflineRoadGroup) { self.group = group }

    /// Adds a way; returns the blocks it closed, in order. A way too wide for a block, or across the
    /// antimeridian, is a block of its own.
    mutating func add(_ entry: BucketEntry, body: UnsafeRawBufferPointer) -> [PackedBlock] {
        var own = entry.boxes[0]
        for box in entry.boxes.dropFirst() { own.add(box) }
        if entry.crossing || own.exceeds(group.blockLimit) {
            var single = BlockPacker(group: group)
            single.append(entry, body: body, bounds: own)
            var block = single.close()!
            if entry.crossing { block = PackedBlock(group: group, ways: 1, raw: block.raw, boxes: entry.boxes) }
            return (close().map { [$0] } ?? []) + [block]
        }
        var closed: [PackedBlock] = []
        if let bounds {
            var joined = bounds; joined.add(own)
            if count >= Self.maximumWays || records.count + body.count + 10 > Self.maximumBytes || joined.exceeds(group.blockLimit) {
                closed = close().map { [$0] } ?? []
            }
        }
        append(entry, body: body, bounds: own)
        return closed
    }

    private mutating func append(_ entry: BucketEntry, body: UnsafeRawBufferPointer, bounds own: OfflineRoadBounds) {
        OfflineRoadBytes.zigzag(entry.id &- previousID, &records)
        records.append(contentsOf: body)
        previousID = entry.id; count += 1
        if let bounds { var joined = bounds; joined.add(own); self.bounds = joined } else { bounds = own }
    }

    /// The block being gathered, if it has any way.
    mutating func close() -> PackedBlock? {
        guard count > 0, let bounds else { return nil }
        var raw: [UInt8] = []
        raw.reserveCapacity(records.count + 3)
        OfflineRoadBytes.varint(UInt64(count), &raw); raw += records
        let block = PackedBlock(group: group, ways: count, raw: raw, boxes: [bounds])
        records.removeAll(keepingCapacity: true); count = 0; previousID = 0; self.bounds = nil
        return block
    }
}

/// Writes blocks and their R*Tree rows into a new store file.
final class OfflineRoadStoreWriter {
    private var db: OpaquePointer?
    private var insertBlock: OpaquePointer?
    private var insertBox: [OfflineRoadGroup: OpaquePointer] = [:]
    private(set) var blocks = 0
    let url: URL

    init(_ url: URL, temporaryFolder: URL) throws {
        self.url = url
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            throw OfflineRoadStoreBuilder.BuildError.io(url.path)
        }
        let folder = temporaryFolder.path.replacingOccurrences(of: "'", with: "''")
        try exec("PRAGMA page_size=16384")
        try exec("PRAGMA journal_mode=OFF")
        try exec("PRAGMA synchronous=OFF")
        try exec("PRAGMA locking_mode=EXCLUSIVE")
        try exec("PRAGMA cache_size=-1048576")
        try? exec("PRAGMA temp_store_directory='\(folder)'")
        try exec("""
            CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID;
            CREATE TABLE block(id INTEGER PRIMARY KEY, grp INTEGER NOT NULL, ways INTEGER NOT NULL, raw_size INTEGER NOT NULL, data BLOB NOT NULL);
            CREATE VIRTUAL TABLE street_box USING rtree_i32(id, min_lon, max_lon, min_lat, max_lat);
            CREATE VIRTUAL TABLE main_box USING rtree_i32(id, min_lon, max_lon, min_lat, max_lat);
            CREATE VIRTUAL TABLE ferry_box USING rtree_i32(id, min_lon, max_lon, min_lat, max_lat);
            """)
        insertBlock = try prepare("INSERT INTO block(id, grp, ways, raw_size, data) VALUES(?,?,?,?,?)")
        for group in OfflineRoadGroup.allCases {
            insertBox[group] = try prepare("INSERT INTO \(group.tree)(id, min_lon, max_lon, min_lat, max_lat) VALUES(?,?,?,?,?)")
        }
    }
    deinit {
        sqlite3_finalize(insertBlock)
        for statement in insertBox.values { sqlite3_finalize(statement) }
        sqlite3_close(db)
    }

    func begin() throws { try exec("BEGIN") }
    func commit() throws { try exec("COMMIT") }

    /// Writes a block already compressed, as the next block id.
    func write(_ block: CompressedBlock) throws {
        blocks += 1
        let id = Int64(blocks)
        sqlite3_reset(insertBlock)
        sqlite3_bind_int64(insertBlock, 1, id)
        sqlite3_bind_int(insertBlock, 2, Int32(block.group.rawValue))
        sqlite3_bind_int(insertBlock, 3, Int32(block.ways))
        sqlite3_bind_int(insertBlock, 4, Int32(block.rawSize))
        block.data.withUnsafeBytes { _ = sqlite3_bind_blob(insertBlock, 5, $0.baseAddress, Int32($0.count), SQLITE_TRANSIENT) }
        guard sqlite3_step(insertBlock) == SQLITE_DONE else { throw OfflineRoadStoreBuilder.BuildError.io(message) }
        // A block across the antimeridian has a second row; its negative id names the same block.
        for (index, box) in block.boxes.enumerated() {
            let statement = insertBox[block.group]
            sqlite3_reset(statement)
            sqlite3_bind_int64(statement, 1, index == 0 ? id : -id)
            sqlite3_bind_int(statement, 2, box.minLon); sqlite3_bind_int(statement, 3, box.maxLon)
            sqlite3_bind_int(statement, 4, box.minLat); sqlite3_bind_int(statement, 5, box.maxLat)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw OfflineRoadStoreBuilder.BuildError.io(message) }
        }
    }

    /// Writes the meta rows, `complete=1` last, and closes the file.
    func finish(meta: [String: String]) throws {
        try exec("ANALYZE")
        try exec("BEGIN")
        let insert = try prepare("INSERT OR REPLACE INTO meta(key, value) VALUES(?,?)")
        for (key, value) in meta.sorted(by: { $0.key < $1.key }) + [("complete", "1")] {
            sqlite3_reset(insert)
            sqlite3_bind_text(insert, 1, key, -1, SQLITE_TRANSIENT); sqlite3_bind_text(insert, 2, value, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(insert) == SQLITE_DONE else { sqlite3_finalize(insert); throw OfflineRoadStoreBuilder.BuildError.io(message) }
        }
        sqlite3_finalize(insert)
        try exec("COMMIT")
        sqlite3_finalize(insertBlock); insertBlock = nil
        for statement in insertBox.values { sqlite3_finalize(statement) }
        insertBox = [:]
        guard sqlite3_close(db) == SQLITE_OK else { throw OfflineRoadStoreBuilder.BuildError.io(url.path) }
        db = nil
    }

    private var message: String { db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? url.path }
    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw OfflineRoadStoreBuilder.BuildError.io(message) }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw OfflineRoadStoreBuilder.BuildError.io(message) }
        return statement
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
