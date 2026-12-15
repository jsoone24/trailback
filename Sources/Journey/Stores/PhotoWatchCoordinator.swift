import SwiftUI
import AppKit
import JourneyCore

@MainActor @Observable
final class PhotoWatchCoordinator {
    private(set) var statuses: [UUID: PhotoWatchStatus] = [:]
    @ObservationIgnored private weak var store: ArchiveStore?
    @ObservationIgnored private var library: LibrarySession?
    @ObservationIgnored private var epoch = UUID()
    @ObservationIgnored private var runtimes: [UUID: PhotoWatchRuntime] = [:]
    @ObservationIgnored private var setup: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var attempts: [UUID: UUID] = [:]
    @ObservationIgnored private var nextRetry: [UUID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var jobID: UUID?
    @ObservationIgnored private var jobSource: UUID?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var reports: [UUID: ImportReport] = [:]
    /// Arrived photos not yet offered to the open trip; they join it on the next refresh.
    @ObservationIgnored private var arrivedPhotoIDs: Set<UUID> = []

    init(store: ArchiveStore) {
        self.store = store
        let center = NSWorkspace.shared.notificationCenter
        notifications.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.sleeping = true; self?.stopRuntimes() }
        })
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.sleeping = false; self?.recover() }
            })
        }
    }

    func status(_ id: UUID) -> PhotoWatchStatus { statuses[id] ?? PhotoWatchStatus() }

    func bind(_ library: LibrarySession?) {
        stopRuntimes(); ticker?.cancel(); ticker = nil
        epoch = UUID(); self.library = library; statuses = [:]; reports = [:]; nextRetry = [:]; dirty = false; arrivedPhotoIDs = []
        guard library != nil else { return }
        restoreApprovals()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func enable(_ source: SourceStatus) {
        guard let store, let library, !store.isBusy else { return }
        pauseCurrentWork()
        let panel = NSOpenPanel()
        panel.title = String(localized: "새 사진 자동 추가")
        panel.message = String(localized: "이 Mac에서 자동으로 확인할 사진 폴더를 선택하세요. 앱이 열려 있는 동안 새 사진을 기다렸다가 추가하며, 원본은 기존 폴더에 유지됩니다.")
        panel.prompt = String(localized: "자동 추가 허용")
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: source.resolvedPath)
        Task {
            guard let root = await FilePanel.url(from: panel), self.library === library else { return }
            do {
                let approval = try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: library.url, sourceID: source.id, root: root)
                start(approval, persist: true)
            } catch { publish(source.id, phase: .needsFolder, message: String(localized: "자동 추가를 켜지 못했습니다. \(String(describing: error.localizedDescription))")) }
        }
    }

    func disable(_ id: UUID) {
        if let library { PhotoWatchPreferences.remove(libraryKey: PhotoSourceWatchApproval.namespace(libraryID: library.manifest.id, libraryURL: library.url), sourceID: id) }
        stop(id); statuses[id] = PhotoWatchStatus(); reports[id] = nil
    }

    func showReport(_ id: UUID) {
        guard let report = reports[id], let store else { return }
        store.importReport = report; store.showsReport = true
    }

    func pauseCurrentWork() { job?.cancel() }
    func pauseAndWait() async { let current = job; current?.cancel(); await current?.value }

    func shutdown() {
        bind(nil)
        for token in notifications { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        notifications = []
    }

    private func restoreApprovals() {
        guard let library, let store else { return }
        let key = PhotoSourceWatchApproval.namespace(libraryID: library.manifest.id, libraryURL: library.url)
        let sources = Set(store.snapshot?.sources.map(\.id) ?? [])
        for approval in PhotoWatchPreferences.read() where approval.libraryKey == key && sources.contains(approval.sourceID) {
            guard runtimes[approval.sourceID] == nil, setup[approval.sourceID] == nil,
                  nextRetry[approval.sourceID].map({ $0 <= .now }) != false else { continue }
            start(approval, persist: false)
        }
    }

    private func recover() { stopRuntimes(); nextRetry = [:]; restoreApprovals(); dirty = true }

    private func start(_ approval: PhotoSourceWatchApproval, persist: Bool) {
        guard let library, !sleeping else { return }
        stop(approval.sourceID)
        let selectedEpoch = epoch, token = UUID(), id = approval.sourceID
        attempts[id] = token
        publish(id, phase: .starting, message: String(localized: "자동 추가할 폴더를 확인하는 중입니다."))
        setup[id] = Task { @MainActor [weak self] in
            guard let self else { return }
            let inbox = PhotoSourceEventInbox(sourceID: id)
            var stream: PhotoSourceEventStream?
            do {
                let access = try approval.access(libraryID: library.manifest.id, libraryURL: library.url, sourceID: id)
                let opened = try await library.watchPhotoSource(sourceID: id, approvedRoot: access.url) { inbox.offer($0) }
                stream = opened
                try Task.checkCancellation()
                _ = try await library.preparePhotoArrivalRecovery(sourceID: id)
                guard self.epoch == selectedEpoch, self.attempts[id] == token else { opened.stop(); inbox.finish(); return }
                if persist { try PhotoWatchPreferences.save(approval) }
                let runtime = PhotoWatchRuntime(sourceID: id, access: access, stream: opened, inbox: inbox)
                self.runtimes[id] = runtime; self.setup[id] = nil; self.attempts[id] = nil; self.nextRetry[id] = nil
                self.publish(id, phase: .waiting, message: String(localized: "파일 쓰기가 안정되면 폴더를 확인합니다."))
                runtime.input = Task { @MainActor [weak self] in
                    for await _ in inbox.notifications {
                        guard let self, !Task.isCancelled, self.epoch == selectedEpoch, self.runtimes[id]?.token == runtime.token else { return }
                        guard let batch = inbox.take() else { continue }
                        while !Task.isCancelled {
                            do {
                                _ = try await library.enqueuePhotoArrivals(sourceID: id, relativePaths: batch.relativePaths,
                                    requiresRescan: batch.requiresRescan, rootChanged: batch.rootChanged)
                                runtime.inputBlocked = false
                                break
                            } catch is CancellationError { return }
                            catch {
                                runtime.inputBlocked = true
                                self.publish(id, phase: .paused, message: String(localized: "대기 중인 파일 정보를 저장하지 못했습니다. 잠시 후 다시 시도합니다."))
                                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                            }
                        }
                        guard !Task.isCancelled, self.epoch == selectedEpoch, self.runtimes[id]?.token == runtime.token else { return }
                        if batch.rootChanged {
                            self.stop(id); self.nextRetry[id] = .now.advanced(by: .seconds(5))
                            self.publish(id, phase: .needsFolder, message: String(localized: "사진 폴더 연결이 바뀌었습니다. 허용한 폴더를 다시 확인합니다."))
                            self.dirty = true
                            return
                        }
                    }
                }
            } catch {
                stream?.stop(); inbox.finish()
                guard self.epoch == selectedEpoch, self.attempts[id] == token else { return }
                self.setup[id] = nil; self.attempts[id] = nil; self.nextRetry[id] = .now.advanced(by: .seconds(30))
                if !(error is CancellationError) { self.publish(id, phase: .needsFolder, message: String(localized: "자동 추가할 폴더를 확인하지 못했습니다. \(String(describing: error.localizedDescription))")) }
            }
        }
    }

    private func tick() async {
        guard let library, let store, !sleeping else { return }
        let selectedEpoch = epoch
        restoreApprovals()
        if store.hasPhotoWatchForegroundPriority { job?.cancel() }
        guard job == nil else { return }
        if dirty, !store.hasPhotoWatchForegroundPriority { await refreshSnapshot(library: library, selectedEpoch: selectedEpoch) }
        guard epoch == selectedEpoch else { return }
        for runtime in Array(runtimes.values) {
            if runtime.inputBlocked {
                publish(runtime.sourceID, phase: .paused, message: String(localized: "대기 중인 파일 정보를 저장하지 못했습니다. 잠시 후 다시 시도합니다."))
                continue
            }
            do {
                let queue = try await library.photoArrivalQueue(sourceID: runtime.sourceID)
                guard epoch == selectedEpoch else { return }
                guard let queue, runtimes[runtime.sourceID]?.token == runtime.token else { continue }
                let work = runtime.quiet.ready(in: queue)
                var state = status(runtime.sourceID)
                state.pending = queue.pending.count
                state.phase = store.hasPhotoWatchForegroundPriority ? .paused : .waiting
                state.message = store.hasPhotoWatchForegroundPriority ? String(localized: "작성 중인 창이나 작업이 끝나면 계속 추가합니다.") :
                    (queue.catchUp != nil ? String(localized: "사진 폴더를 다시 확인할 준비를 하고 있습니다.") : queue.pending.isEmpty ? String(localized: "새 파일을 기다리고 있습니다.") : String(localized: "파일 \(String(describing: queue.pending.count))개의 쓰기가 안정되길 기다립니다."))
                update(runtime.sourceID, state)
                guard !store.hasPhotoWatchForegroundPriority, let work else { continue }
                run(work, runtime: runtime, library: library)
                return
            } catch {
                guard epoch == selectedEpoch else { return }
                stop(runtime.sourceID); nextRetry[runtime.sourceID] = .now.advanced(by: .seconds(30))
                publish(runtime.sourceID, phase: .needsFolder, message: String(localized: "보관함과 사진 폴더의 연결을 확인하세요. \(String(describing: error.localizedDescription))"))
            }
        }
    }

    private func run(_ work: PhotoArrivalWork, runtime: PhotoWatchRuntime, library: LibrarySession) {
        let selectedEpoch = epoch, token = UUID(), id = runtime.sourceID
        jobID = token; jobSource = id; dirty = true
        publish(id, phase: .reading, message: String(localized: "새 사진을 확인하고 있습니다."))
        job = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.jobID == token { self.job = nil; self.jobID = nil; self.jobSource = nil } }
            do {
                let report = try await library.processPhotoArrivalWork(work, approvedRoot: runtime.access.url, accessValidation: runtime.access.validation) { [weak self] progress in
                    await self?.reading(progress, runtime: runtime, selectedEpoch: selectedEpoch)
                }
                guard self.epoch == selectedEpoch, self.runtimes[id]?.token == runtime.token else { return }
                if let report {
                    self.reports[id] = report
                    var state = self.status(id); state.added += report.imported; state.hasReport = true
                    state.result = ArchiveText.importSummary(report); self.update(id, state)
                    self.arrivedPhotoIDs.formUnion(report.addedPhotoIDs); self.dirty = true
                }
            } catch is CancellationError { }
            catch {
                guard self.epoch == selectedEpoch else { return }
                self.stop(id); self.nextRetry[id] = .now.advanced(by: .seconds(30))
                self.publish(id, phase: .needsFolder, message: String(localized: "사진 추가를 마치지 못했습니다. 대기 기록을 유지합니다. 보관함과 사진 폴더 연결을 확인하세요. \(String(describing: error.localizedDescription))"))
            }
            if self.epoch == selectedEpoch, !Task.isCancelled { await self.refreshSnapshot(library: library, selectedEpoch: selectedEpoch) }
        }
    }

    private func reading(_ progress: PhotoImportProgress, runtime: PhotoWatchRuntime, selectedEpoch: UUID) {
        guard epoch == selectedEpoch, runtimes[runtime.sourceID]?.token == runtime.token else { return }
        let now = ContinuousClock.now
        if let last = runtime.progressAt, last.duration(to: now) < .milliseconds(250) { return }
        runtime.progressAt = now
        let message: String
        switch progress {
        case .discovering(_, let photos): message = String(localized: "폴더 확인 중 · 사진 후보 \(String(describing: photos))개")
        case .reading(let completed, let total): message = String(localized: "파일 확인 중 · \(String(describing: total))개 중 \(String(describing: completed))개")
        }
        publish(runtime.sourceID, phase: .reading, message: message)
    }

    private func refreshSnapshot(library: LibrarySession, selectedEpoch: UUID) async {
        guard let store, !store.hasPhotoWatchForegroundPriority else { return }
        do {
            if !arrivedPhotoIDs.isEmpty {
                let arrived = arrivedPhotoIDs; arrivedPhotoIDs = []
                try await store.joinArrivedPhotosToOpenTrip(arrived, library: library)
            }
            let prepared = try await store.prepareSnapshot(library)
            guard epoch == selectedEpoch, !store.hasPhotoWatchForegroundPriority, store.session === library else { return }
            store.install(prepared); store.previewRevision += 1; dirty = false
        } catch { }
    }

    private func publish(_ id: UUID, phase: PhotoWatchStatus.Phase, message: String) {
        var state = status(id); state.phase = phase; state.message = message; update(id, state)
    }
    private func update(_ id: UUID, _ state: PhotoWatchStatus) { if statuses[id] != state { statuses[id] = state } }
    private func stop(_ id: UUID) {
        setup[id]?.cancel(); setup[id] = nil; attempts[id] = nil
        if jobSource == id { job?.cancel() }
        runtimes[id]?.stop(); runtimes[id] = nil
    }
    private func stopRuntimes() {
        job?.cancel()
        for task in setup.values { task.cancel() }
        setup = [:]; attempts = [:]
        for runtime in runtimes.values { runtime.stop() }
        runtimes = [:]
    }
}
