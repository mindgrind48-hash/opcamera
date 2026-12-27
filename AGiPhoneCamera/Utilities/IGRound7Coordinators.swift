import Foundation
import AVFoundation
import CoreMedia
import CoreVideo

// MARK: - 1. Authoritative Capture Operation State Model

/// Single authoritative model of what capture operation currently owns the camera hardware.
public enum IGCaptureOperation: String, Equatable, Sendable {
    case idle
    case stillCapture
    case focusStack
    case longExposure
    case astro
    case panorama
    case videoRecording
    case videoFinishing

    /// True whenever switching modes, lenses, formats, or resetting hardware would corrupt the active operation.
    public var blocksCameraChanges: Bool {
        self != .idle
    }

    public var isCancellable: Bool {
        switch self {
        case .focusStack, .longExposure, .astro, .panorama, .videoRecording:
            return true
        case .idle, .stillCapture, .videoFinishing:
            return false
        }
    }
}

// MARK: - 2. Per-Session Panorama Tracker (Zero Cross-Session Counter Corruption)

/// Lock-protected per-session accounting for Panorama renders.
/// Every session gets a unique `UUID` entry so late renders completing from a stopped session
/// can NEVER decrement a newer session's counters or append frames to it.
private final class IGContinuationWakeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let cont: CheckedContinuation<Void, Never>
    init(_ cont: CheckedContinuation<Void, Never>) { self.cont = cont }
    func wake() {
        lock.lock()
        guard !done else { lock.unlock(); return }
        done = true
        lock.unlock()
        cont.resume()
    }
}

public final class IGPanoramaSessionTracker: @unchecked Sendable {
    public struct SessionSnapshot: Equatable, Sendable {
        public let sessionID: UUID
        public let maxFrames: Int
        public let pending: Int
        public let inFlight: Int
        public let accepted: Int
        public let isOpen: Bool
        public let isFinalized: Bool
    }

    private struct SessionState {
        let maxFrames: Int
        var pending: Int = 0
        var inFlight: Int = 0
        var accepted: Int = 0
        var isOpen: Bool = true
        var isDraining: Bool = false
        var isFinalized: Bool = false
        var frames: [Any] = []
        var drainWaiters: [() -> Void] = []
    }

    private let lock = NSLock()
    private var sessions: [UUID: SessionState] = [:]
    private var activeSessionID: UUID? = nil

    public init() {}

    /// Starts a brand-new Panorama session and closes any previously active session without resetting its in-flight counts.
    @discardableResult
    public func beginSession(maxFrames: Int) -> UUID {
        var waitersToWake: [() -> Void] = []
        let id = UUID()
        lock.lock()
        if let oldID = activeSessionID, var old = sessions[oldID] {
            old.isOpen = false
            old.isDraining = false
            old.pending = 0
            old.frames.removeAll(keepingCapacity: false)
            waitersToWake = old.drainWaiters
            old.drainWaiters.removeAll()
            sessions[oldID] = old
            pruneIfDoneLocked(id: oldID)
        }
        sessions[id] = SessionState(maxFrames: max(1, maxFrames))
        activeSessionID = id
        lock.unlock()
        for w in waitersToWake { w() }
        return id
    }

    /// Requests one new Panorama frame slot if total (`accepted + pending + inFlight`) is still under `maxFrames`.
    @discardableResult
    public func requestFrame(sessionID: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeSessionID == sessionID,
              var st = sessions[sessionID],
              st.isOpen,
              !st.isFinalized,
              (st.accepted + st.pending + st.inFlight) < st.maxFrames else {
            return false
        }
        st.pending += 1
        sessions[sessionID] = st
        return true
    }

    /// Claims one pending frame for rendering from the currently active session, moving it atomically to `inFlight`.
    public func claimPendingFrame() -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard let id = activeSessionID,
              var st = sessions[id],
              st.isOpen,
              !st.isFinalized,
              st.pending > 0 else {
            return nil
        }
        st.pending -= 1
        st.inFlight += 1
        sessions[id] = st
        return id
    }

    /// Marks one claimed render complete strictly inside its owning `sessionID`.
    /// Returns `true` ONLY when the frame should be accepted into the active session.
    @discardableResult
    public func completeRender(sessionID: UUID, succeeded: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var st = sessions[sessionID] else { return false }
        st.inFlight = max(0, st.inFlight - 1)
        let shouldAccept = succeeded && st.isOpen && !st.isFinalized && activeSessionID == sessionID && st.accepted < st.maxFrames
        if shouldAccept {
            st.accepted += 1
        }
        sessions[sessionID] = st
        pruneIfDoneLocked(id: sessionID)
        return shouldAccept
    }

    /// Atomically accounts for completion AND appends `frame` under the same lock as `finalizeAndTakeFrames`.
    /// Also accepts already-claimed `inFlight` renders while the session is in `isDraining` stop state,
    /// waking stop waiters immediately when `inFlight` reaches zero!
    /// Returns the updated accepted count when stored, or `nil` when rejected.
    @discardableResult
    public func completeRenderAndStore<Frame>(sessionID: UUID, frame: Frame?) -> Int? {
        var waitersToWake: [() -> Void] = []
        var acceptedCount: Int? = nil
        lock.lock()
        guard var st = sessions[sessionID] else {
            lock.unlock()
            return nil
        }
        st.inFlight = max(0, st.inFlight - 1)
        let accepting = (st.isOpen || st.isDraining) && !st.isFinalized && activeSessionID == sessionID && st.accepted < st.maxFrames
        if frame != nil && accepting, let frame {
            st.accepted += 1
            st.frames.append(frame)
            acceptedCount = st.accepted
        }
        if st.isDraining && st.inFlight == 0 {
            waitersToWake = st.drainWaiters
            st.drainWaiters.removeAll()
        }
        sessions[sessionID] = st
        pruneIfDoneLocked(id: sessionID)
        lock.unlock()
        for w in waitersToWake { w() }
        return acceptedCount
    }

    /// Closes the session to NEW requests while allowing already-claimed `inFlight` renders to finish
    /// up to `timeoutSeconds` before finalizing atomically with `finalizeAndTakeFrames`.
    public func waitForInFlightAndFinalize<Frame>(
        sessionID: UUID,
        as type: Frame.Type,
        timeoutSeconds: Double = 2.0
    ) async -> [Frame]? {
        let shouldWait: Bool = {
            lock.lock()
            defer { lock.unlock() }
            guard var st = sessions[sessionID], !st.isFinalized else { return false }
            st.isOpen = false
            st.pending = 0
            st.isDraining = true
            sessions[sessionID] = st
            return st.inFlight > 0
        }()

        if shouldWait {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let gate = IGContinuationWakeOnce(cont)
                let wakeImmediately: Bool
                lock.lock()
                if var st = sessions[sessionID], !st.isFinalized, st.inFlight > 0 {
                    st.drainWaiters.append { gate.wake() }
                    sessions[sessionID] = st
                    wakeImmediately = false
                } else {
                    wakeImmediately = true
                }
                lock.unlock()
                if wakeImmediately {
                    gate.wake()
                } else {
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0.05, timeoutSeconds)) {
                        gate.wake()
                    }
                }
            }
        }
        return finalizeAndTakeFrames(sessionID: sessionID, as: type)
    }

    /// Closes and finalizes a session idempotently, atomically returning every accepted frame.
    /// Returns `nil` if already finalized or unknown.
    public func finalizeAndTakeFrames<Frame>(sessionID: UUID, as _: Frame.Type) -> [Frame]? {
        var waitersToWake: [() -> Void] = []
        lock.lock()
        guard var st = sessions[sessionID], !st.isFinalized else {
            lock.unlock()
            return nil
        }
        st.isOpen = false
        st.isDraining = false
        st.pending = 0
        st.isFinalized = true
        let collected = st.frames.compactMap { $0 as? Frame }
        st.frames.removeAll(keepingCapacity: false)
        waitersToWake = st.drainWaiters
        st.drainWaiters.removeAll()
        sessions[sessionID] = st
        if activeSessionID == sessionID {
            activeSessionID = nil
        }
        pruneIfDoneLocked(id: sessionID)
        lock.unlock()
        for w in waitersToWake { w() }
        return collected
    }

    /// Closes and finalizes a session idempotently. Returns `true` AT MOST ONCE per session.
    @discardableResult
    public func finalizeSession(sessionID: UUID) -> Bool {
        finalizeAndTakeFrames(sessionID: sessionID, as: Any.self) != nil
    }

    public func snapshot(sessionID: UUID) -> SessionSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let st = sessions[sessionID] else { return nil }
        return SessionSnapshot(
            sessionID: sessionID,
            maxFrames: st.maxFrames,
            pending: st.pending,
            inFlight: st.inFlight,
            accepted: st.accepted,
            isOpen: st.isOpen,
            isFinalized: st.isFinalized
        )
    }

    public var trackedSessionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return sessions.count
    }

    private func pruneIfDoneLocked(id: UUID) {
        // NEVER prune a session while `waitForInFlightAndFinalize` is still draining/retrieving its frames!
        guard let st = sessions[id], !st.isOpen, !st.isDraining, st.pending == 0, st.inFlight == 0 else { return }
        sessions.removeValue(forKey: id)
    }
}

// MARK: - 3. Thread-Safe Camera Callback Registry (No `nonisolated(unsafe)` & Lock-Free Invocation)

public enum IGSessionLifecycleEvent: Equatable, Sendable {
    case interrupted(String)
    case interruptionEnded
    case runtimeError(String)
}

/// Synchronizes callback registration, replacement, clearing, and real-time invocation across queues.
/// Always copies closure references under `NSLock` and invokes them OUTSIDE the lock to prevent deadlocks.
public final class IGCameraCallbackRegistry: @unchecked Sendable {
    public typealias VideoHandler = (CVPixelBuffer, CMTime) -> Void
    public typealias AudioHandler = (CMSampleBuffer) -> Void
    public typealias DepthHandler = (AVDepthData, CMTime) -> Void
    public typealias LifecycleHandler = (IGSessionLifecycleEvent) -> Void

    private let lock = NSLock()
    private var videoFrameHandler: VideoHandler?
    private var rawVideoSampleHandler: VideoHandler?
    private var audioSampleHandler: AudioHandler?
    private var depthFrameHandler: DepthHandler?
    private var lifecycleHandler: LifecycleHandler?

    public init() {}

    public func setVideoFrameHandler(_ handler: VideoHandler?) {
        lock.lock(); videoFrameHandler = handler; lock.unlock()
    }

    public func setRawVideoSampleHandler(_ handler: VideoHandler?) {
        lock.lock(); rawVideoSampleHandler = handler; lock.unlock()
    }

    public func setAudioSampleHandler(_ handler: AudioHandler?) {
        lock.lock(); audioSampleHandler = handler; lock.unlock()
    }

    public func setDepthFrameHandler(_ handler: DepthHandler?) {
        lock.lock(); depthFrameHandler = handler; lock.unlock()
    }

    public func setLifecycleHandler(_ handler: LifecycleHandler?) {
        lock.lock(); lifecycleHandler = handler; lock.unlock()
    }

    public func clearAll() {
        lock.lock()
        videoFrameHandler = nil
        rawVideoSampleHandler = nil
        audioSampleHandler = nil
        depthFrameHandler = nil
        lifecycleHandler = nil
        lock.unlock()
    }

    public func invokeVideoFrame(_ buffer: CVPixelBuffer, pts: CMTime) {
        lock.lock()
        let cb = videoFrameHandler
        lock.unlock()
        cb?(buffer, pts)
    }

    public func invokeRawVideoSample(_ buffer: CVPixelBuffer, pts: CMTime) {
        lock.lock()
        let cb = rawVideoSampleHandler
        lock.unlock()
        cb?(buffer, pts)
    }

    public func invokeAudioSample(_ sample: CMSampleBuffer) {
        lock.lock()
        let cb = audioSampleHandler
        lock.unlock()
        cb?(sample)
    }

    public func invokeDepthFrame(_ depth: AVDepthData, pts: CMTime) {
        lock.lock()
        let cb = depthFrameHandler
        lock.unlock()
        cb?(depth, pts)
    }

    public func invokeLifecycleEvent(_ event: IGSessionLifecycleEvent) {
        lock.lock()
        let cb = lifecycleHandler
        lock.unlock()
        cb?(event)
    }
}

// MARK: - 4. Security-Scoped External Storage Access Manager (Strict Failure & Balanced Ownership)

public struct IGExternalStorageResolution: Equatable, Sendable {
    public let url: URL?
    public let refreshedBookmark: Data?
    public let warning: String?
    public let usedExternal: Bool
}

/// Manages balanced `startAccessingSecurityScopedResource` / `stopAccessingSecurityScopedResource`
/// ownership with injectable hooks so stale bookmarks, revoked access, deleted folders, and
/// repeated resolutions can all be unit-tested deterministically.
public final class IGExternalStorageAccess {
    public typealias ResolveBookmark = (Data) -> (url: URL, isStale: Bool)?
    public typealias CreateBookmark = (URL) throws -> Data
    public typealias StartAccess = (URL) -> Bool
    public typealias StopAccess = (URL) -> Void
    public typealias CheckWritable = (URL) -> Bool
    public typealias CheckInsideSandbox = (URL) -> Bool

    private let resolveBookmark: ResolveBookmark
    private let createBookmark: CreateBookmark
    private let startAccess: StartAccess
    private let stopAccess: StopAccess
    private let isWritable: CheckWritable
    private let isInsideSandbox: CheckInsideSandbox
    private var activeURL: URL? = nil
    private var activeRequiresStop: Bool = false

    public init(
        resolveBookmark: @escaping ResolveBookmark = { data in
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
                return nil
            }
            return (url, stale)
        },
        createBookmark: @escaping CreateBookmark = { url in
            try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        },
        startAccess: @escaping StartAccess = { url in
            url.startAccessingSecurityScopedResource()
        },
        stopAccess: @escaping StopAccess = { url in
            url.stopAccessingSecurityScopedResource()
        },
        isWritable: @escaping CheckWritable = { url in
            FileManager.default.isWritableFile(atPath: url.path)
        },
        isInsideSandbox: @escaping CheckInsideSandbox = { url in
            var home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
            while home.count > 1 && home.hasSuffix("/") { home.removeLast() }
            let target = url.standardizedFileURL.path
            return target == home || target.hasPrefix(home + "/")
        }
    ) {
        self.resolveBookmark = resolveBookmark
        self.createBookmark = createBookmark
        self.startAccess = startAccess
        self.stopAccess = stopAccess
        self.isWritable = isWritable
        self.isInsideSandbox = isInsideSandbox
    }

    deinit {
        releaseAccess()
    }

    public func releaseAccess() {
        if let prev = activeURL, activeRequiresStop {
            stopAccess(prev)
        }
        activeURL = nil
        activeRequiresStop = false
    }

    public func selectFolder(_ url: URL) throws -> Data {
        let same = (activeURL?.standardizedFileURL == url.standardizedFileURL)
        if !same {
            let started = startAccess(url)
            guard started else {
                throw NSError(
                    domain: "com.mindgrind.igcam.storage",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Permission denied for selected folder."]
                )
            }
            releaseAccess()
            activeURL = url
            activeRequiresStop = true
        }
        guard isWritable(url) else {
            releaseAccess()
            throw NSError(
                domain: "com.mindgrind.igcam.storage",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Selected folder is not writable."]
            )
        }
        do {
            return try createBookmark(url)
        } catch {
            releaseAccess()
            throw error
        }
    }

    public func resolve(enabled: Bool, bookmarkData: Data?, fallbackPath: String?) -> IGExternalStorageResolution {
        guard enabled else {
            releaseAccess()
            return IGExternalStorageResolution(url: nil, refreshedBookmark: nil, warning: nil, usedExternal: false)
        }

        if let bookmarkData {
            guard let resolved = resolveBookmark(bookmarkData) else {
                releaseAccess()
                return IGExternalStorageResolution(
                    url: nil,
                    refreshedBookmark: nil,
                    warning: "External folder bookmark expired or moved; falling back to internal storage.",
                    usedExternal: false
                )
            }

            let target = resolved.url
            let alreadyActive = (activeURL?.standardizedFileURL == target.standardizedFileURL)
            if !alreadyActive {
                guard startAccess(target) else {
                    releaseAccess()
                    return IGExternalStorageResolution(
                        url: nil,
                        refreshedBookmark: nil,
                        warning: "External folder permission revoked; re-select folder. Saving internally.",
                        usedExternal: false
                    )
                }
                releaseAccess()
                activeURL = target
                activeRequiresStop = true
            }

            guard isWritable(target) else {
                releaseAccess()
                return IGExternalStorageResolution(
                    url: nil,
                    refreshedBookmark: nil,
                    warning: "External folder was deleted or is read-only; saving internally.",
                    usedExternal: false
                )
            }

            let refreshed = resolved.isStale ? (try? createBookmark(target)) : nil
            return IGExternalStorageResolution(url: target, refreshedBookmark: refreshed, warning: nil, usedExternal: true)
        }

        if let path = fallbackPath {
            let url = URL(fileURLWithPath: path)
            // Never accept an unbookmarked path outside the app sandbox without acquiring security-scoped access!
            if isInsideSandbox(url), isWritable(url) {
                return IGExternalStorageResolution(url: url, refreshedBookmark: nil, warning: nil, usedExternal: true)
            }
            releaseAccess()
            return IGExternalStorageResolution(
                url: nil,
                refreshedBookmark: nil,
                warning: "Saved external folder lacks a security-scoped bookmark; please re-select it. Saving internally.",
                usedExternal: false
            )
        }

        return IGExternalStorageResolution(
            url: nil,
            refreshedBookmark: nil,
            warning: "No external folder selected; saving internally.",
            usedExternal: false
        )
    }
}

// MARK: - 5. Video Backpressure, PTS Continuity & Drop Telemetry Tracker

public struct IGVideoBackpressureSnapshot: Equatable, Sendable {
    public var requestedFPS: Int = 30
    public var effectiveVideoFPS: Double = 0.0
    public var videoFramesAppended: Int = 0
    public var videoFramesDroppedWriterBusy: Int = 0
    public var videoFramesDroppedOutOfOrder: Int = 0
    public var videoFramesDroppedBakeQueueFull: Int = 0
    public var audioSamplesAppended: Int = 0
    public var audioSamplesDroppedWriterBusy: Int = 0
    public var audioSamplesDroppedOutOfOrder: Int = 0
    public var totalVideoDrops: Int {
        videoFramesDroppedWriterBusy + videoFramesDroppedOutOfOrder + videoFramesDroppedBakeQueueFull
    }
    public var totalAudioDrops: Int {
        audioSamplesDroppedWriterBusy + audioSamplesDroppedOutOfOrder
    }

    public init() {}
}

public final class IGVideoBackpressureTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var stats = IGVideoBackpressureSnapshot()
    private var firstVideoPTS: CMTime?
    private var lastVideoPTS: CMTime?
    private var lastAudioPTS: CMTime?

    public init() {}

    public func reset(requestedFPS: Int) {
        lock.lock()
        var fresh = IGVideoBackpressureSnapshot()
        fresh.requestedFPS = requestedFPS
        stats = fresh
        firstVideoPTS = nil
        lastVideoPTS = nil
        lastAudioPTS = nil
        lock.unlock()
    }

    /// Validates strictly monotonic video presentation timestamps (rejects non-numeric or backwards frames).
    public func acceptVideoTimestamp(_ pts: CMTime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard pts.isNumeric && pts.isValid else {
            stats.videoFramesDroppedOutOfOrder += 1
            return false
        }
        if let prev = lastVideoPTS, CMTimeCompare(pts, prev) <= 0 {
            stats.videoFramesDroppedOutOfOrder += 1
            return false
        }
        return true
    }

    public func recordVideoAppended(pts: CMTime) {
        lock.lock()
        stats.videoFramesAppended += 1
        if firstVideoPTS == nil { firstVideoPTS = pts }
        lastVideoPTS = pts
        if let start = firstVideoPTS {
            let span = CMTimeGetSeconds(CMTimeSubtract(pts, start))
            if span > 0.05 {
                stats.effectiveVideoFPS = Double(max(1, stats.videoFramesAppended - 1)) / span
            }
        }
        lock.unlock()
    }

    public func recordVideoWriterBusyDrop() {
        recordVideoWriterBusyDrops(1)
    }

    public func recordVideoWriterBusyDrops(_ count: Int) {
        guard count > 0 else { return }
        lock.lock(); stats.videoFramesDroppedWriterBusy += count; lock.unlock()
    }

    public func recordVideoOutOfOrderDrop() {
        lock.lock(); stats.videoFramesDroppedOutOfOrder += 1; lock.unlock()
    }

    public func recordBakeQueueFullDrop() {
        lock.lock(); stats.videoFramesDroppedBakeQueueFull += 1; lock.unlock()
    }

    public func acceptAudioTimestamp(_ pts: CMTime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard pts.isNumeric && pts.isValid else {
            stats.audioSamplesDroppedOutOfOrder += 1
            return false
        }
        if let prev = lastAudioPTS, CMTimeCompare(pts, prev) <= 0 {
            stats.audioSamplesDroppedOutOfOrder += 1
            return false
        }
        return true
    }

    public func recordAudioAppended(pts: CMTime) {
        lock.lock(); stats.audioSamplesAppended += 1; lastAudioPTS = pts; lock.unlock()
    }

    public func recordAudioWriterBusyDrop() {
        recordAudioWriterBusyDrops(1)
    }

    public func recordAudioWriterBusyDrops(_ count: Int) {
        guard count > 0 else { return }
        lock.lock(); stats.audioSamplesDroppedWriterBusy += count; lock.unlock()
    }

    public func recordAudioOutOfOrderDrop() {
        lock.lock(); stats.audioSamplesDroppedOutOfOrder += 1; lock.unlock()
    }

    public func snapshot() -> IGVideoBackpressureSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return stats
    }
}

// MARK: - 6. Bounded FIFO Retry Queue (Transient Writer Backpressure)

/// Strictly memory-bounded FIFO ring used for brief `AVAssetWriterInput` stalls
/// (audio & video). Every overflow eviction or stop-time discard returns an exact
/// count so no sample is ever silently wiped without telemetry.
public struct IGBoundedRetryQueue<Item> {
    public let maxItems: Int
    private var storage: [Item] = []

    public init(maxItems: Int) {
        self.maxItems = max(1, maxItems)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
    public var lastItem: Item? { storage.last }

    /// Enqueues an item at the back. Returns `true` if the oldest item had to be evicted to honor `maxItems`.
    @discardableResult
    public mutating func enqueue(_ item: Item) -> Bool {
        var droppedOldest = false
        if storage.count >= maxItems {
            storage.removeFirst()
            droppedOldest = true
        }
        storage.append(item)
        return droppedOldest
    }

    /// Drains items in strict FIFO order while `isReady()` is true.
    /// Stops immediately on backpressure (`!isReady()`) without dropping un-appended items.
    /// On append failure (`append(item) == false`), leaves the failed item in the queue so
    /// subsequent `discardAll()` / `count` accounts for it with zero off-by-one loss.
    public mutating func drain(isReady: () -> Bool, append: (Item) -> Bool) -> (appended: Int, failed: Bool) {
        var appended = 0
        while let next = storage.first, isReady() {
            if append(next) {
                storage.removeFirst()
                appended += 1
            } else {
                return (appended, true)
            }
        }
        return (appended, false)
    }

    /// Empties all remaining items and returns the exact number discarded.
    @discardableResult
    public mutating func discardAll() -> Int {
        let count = storage.count
        storage.removeAll(keepingCapacity: false)
        return count
    }
}

// MARK: - 7. Pending Video Start Cancellation Tracker

/// Tracks an asynchronous video recording start awaiting hardware format confirmation.
/// Interruption or backgrounding calls `cancel()` so the late continuation cannot start `AVAssetWriter`.
public struct IGPendingVideoStartTracker: Sendable {
    private var pendingID: UUID?

    public init() {}

    public var hasPending: Bool { pendingID != nil }

    @discardableResult
    public mutating func begin() -> UUID {
        let id = UUID()
        pendingID = id
        return id
    }

    public mutating func cancel() {
        pendingID = nil
    }

    /// Returns `true` and clears state strictly if `id` matches the active uncancelled pending start.
    public mutating func consumeIfValid(_ id: UUID) -> Bool {
        guard pendingID == id else { return false }
        pendingID = nil
        return true
    }
}

// MARK: - 8. Camera Runtime Error Classification & Bounded Recovery Budget

public struct IGRuntimeErrorDecision: Equatable, Sendable {
    public let recoverable: Bool
    public let needsReconfigure: Bool
    public let userGuidance: String?

    public init(recoverable: Bool, needsReconfigure: Bool, userGuidance: String? = nil) {
        self.recoverable = recoverable
        self.needsReconfigure = needsReconfigure
        self.userGuidance = userGuidance
    }

    public static func classify(errorCode: Int?) -> IGRuntimeErrorDecision {
        guard let raw = errorCode, let code = AVError.Code(rawValue: raw) else {
            return IGRuntimeErrorDecision(recoverable: true, needsReconfigure: false)
        }
        switch code {
        case .mediaServicesWereReset:
            return IGRuntimeErrorDecision(recoverable: true, needsReconfigure: true)
        case .applicationIsNotAuthorizedToUseDevice:
            return IGRuntimeErrorDecision(
                recoverable: false,
                needsReconfigure: false,
                userGuidance: "Camera permission denied. Enable access in Settings > Privacy > Camera."
            )
        case .deviceNotConnected:
            return IGRuntimeErrorDecision(
                recoverable: false,
                needsReconfigure: true,
                userGuidance: "Camera device disconnected. Reopen the camera to reconnect."
            )
        case .deviceIsNotAvailableInBackground, .sessionWasInterrupted:
            return IGRuntimeErrorDecision(recoverable: false, needsReconfigure: false)
        default:
            return IGRuntimeErrorDecision(recoverable: true, needsReconfigure: false)
        }
    }
}

/// Prevents infinite auto-restart loops on broken hardware (max `maxAttempts` inside `windowSeconds`).
public struct IGRuntimeRecoveryBudget: Sendable {
    public let maxAttempts: Int
    public let windowSeconds: Double
    private var timestamps: [Double] = []

    public init(maxAttempts: Int = 2, windowSeconds: Double = 10.0) {
        self.maxAttempts = max(1, maxAttempts)
        self.windowSeconds = max(1.0, windowSeconds)
    }

    public mutating func consumeIfAllowed(now: Double) -> Bool {
        timestamps.removeAll { now - $0 > windowSeconds }
        guard timestamps.count < maxAttempts else { return false }
        timestamps.append(now)
        return true
    }

    public mutating func reset() {
        timestamps.removeAll()
    }
}
