import AppKit
import Combine

// MARK: - MediaRemote Function Types
private typealias MRMediaRemoteRegisterForNowPlayingNotificationsFunction = @convention(c) (DispatchQueue) -> Void
private typealias MRMediaRemoteSendCommandFunction = @convention(c) (UInt32, UnsafeMutableRawPointer?) -> Bool
private typealias MRMediaRemoteSetElapsedTimeFunction = @convention(c) (Double) -> Void

// MediaRemote command constants
private let kMRPlay: UInt32 = 0
private let kMRPause: UInt32 = 1
private let kMRNextTrack: UInt32 = 4
private let kMRPreviousTrack: UInt32 = 5

@MainActor
final class NowPlayingManager: ObservableObject {
    static let shared = NowPlayingManager()
    var onPlaybackAvailable: (() -> Void)?

    @Published var title: String = ""
    @Published var artist: String = ""
    @Published var album: String = ""
    @Published var albumArt: NSImage?
    @Published var albumArtColor: NSColor?
    @Published var isPlaying: Bool = false {
        didSet { updateCompactPlaybackGrace(wasPlaying: oldValue) }
    }
    @Published private var compactPlaybackGrace = CompactPlaybackGrace()
    @Published private var pausedPlaybackRetention = PausedPlaybackRetention()
    @Published var pauseRetentionSeconds = SettingsDefaults.NowPlaying.pauseRetention.read() {
        didSet {
            UserDefaults.standard.set(pauseRetentionSeconds, forKey: SettingsDefaults.NowPlaying.pauseRetention.key)
            scheduleCompactPlaybackExpiry()
        }
    }

    private var compactPlaybackGraceTask: Task<Void, Never>?
    @Published var duration: TimeInterval = 0
    @Published var elapsedTime: TimeInterval = 0
    @Published private(set) var hasKnownPosition = false
    @Published private(set) var shuffleMode: PlaybackShuffleMode?
    @Published private(set) var repeatMode: PlaybackRepeatMode?
    @Published var playbackRate: Double = 0
    @Published var sourceName: String = "" // "Spotify", "Apple Music", "Chrome", etc.
    @Published private var commandError = ""
    @Published private var playerOpenFailed = false
    private var playerOpenRequestID: UUID?

    var controlError: String {
        guard playerOpenFailed else { return commandError }
        let failure = L10n.text("Unable to open the current player.")
        return commandError.isEmpty ? failure : commandError + " " + failure
    }
    @Published private var isSendingControl = false
    @Published private(set) var pendingModeCommand: PlaybackModeCommand?
    @Published private var isPresentationPending = false
    @Published private(set) var pendingSeek: PendingPlaybackSeek?
    @Published var providerStatus: NowPlayingProviderStatus = .idle

    var isEligibleForCompactPresentation: Bool {
        (isPlaying && providerStatus.isLivePlayback) ||
            (providerStatus.canControlPlayback && (compactPlaybackGrace.isActive(at: Date()) ||
                (!isPlaying && pausedPlaybackRetention.isActive(seconds: pauseRetentionSeconds, at: Date()))))
    }

    /// Coalesce the fields of a single player update after their setters have finished.
    var presentationChanges: some Publisher<Void, Never> {
        let metadata = $title.combineLatest($artist, $album, $sourceName)
        let playback = $isPlaying.combineLatest($providerStatus, $compactPlaybackGrace, $pauseRetentionSeconds)
        return metadata.combineLatest(playback, $albumArt.map { $0 != nil }.removeDuplicates())
            .dropFirst()
            .debounce(for: .milliseconds(1), scheduler: RunLoop.main)
            .map { _ in () }
    }

    var hasControllableTrack: Bool { !title.isEmpty && providerStatus.canControlPlayback }
    var isTransportPending: Bool { isSendingControl && pendingModeCommand == nil }
    var canControlPlayback: Bool { isEnabled && hasControllableTrack && !isSendingControl && pendingModeCommand == nil }
    // NetEase may still be publishing a new song when the player can already accept another skip.
    var canControlTrack: Bool { canControlPlayback && !isPresentationPending }
    var supportsSeeking: Bool {
        isEnabled && hasControllableTrack && duration.isFinite && duration > 0 && duration < Double(Int.max) &&
            (shouldUseMediaRemoteControls || sourceName == "Spotify" || sourceName == "Apple Music")
    }
    var canSeek: Bool { supportsSeeking && canControlTrack }
    var presentationTrackID: String {
        currentTrackIdentifier.isEmpty ? currentTrackSignature : currentBundleIdentifier + "||" + currentTrackIdentifier + "||" + title
    }
    var displayedElapsedTime: TimeInterval { pendingSeek?.position(at: Date()) ?? elapsedTime }
    var isSeeking: Bool { pendingSeek != nil }
    var canChangePlaybackMode: Bool { canControlTrack && shouldUseMediaRemoteControls }
    var canOpenCurrentPlayer: Bool { isEnabled && !currentBundleIdentifier.isEmpty && !title.isEmpty }
    var favoriteContext: String? {
        guard isEnabled, currentBundleIdentifier == NetEaseFavoriteAccess.bundleID,
              hasControllableTrack else { return nil }
        return lifecycleGeneration.uuidString + currentTrackSignature
    }

    var playbackStatusDescription: String? {
        switch providerStatus {
        case .stale, .unavailable: return providerStatus.title
        default: return nil
        }
    }
    @Published var browserDetectionTestMessage: String = ""
    @Published var browserDetectionEnabled: Bool = SettingsDefaults.NowPlaying.browserDetection.read() {
        didSet {
            UserDefaults.standard.set(browserDetectionEnabled, forKey: SettingsDefaults.NowPlaying.browserDetection.key)
            browserDetectionTask?.cancel()
            providerRefreshTask?.cancel()
            browserDetectionTestMessage = ""
            if browserDetectionEnabled {
                refreshPreferredSource()
            } else if isBrowserPlaybackSource {
                clearCurrentTrack()
                providerStatus = .browserDisabled
            }
        }
    }
    @Published var allowedBrowserBundleIDs = Set(SettingsDefaults.NowPlaying.allowedBrowsers.read()) {
        didSet {
            browserDetectionTask?.cancel()
            browserDetectionTestMessage = ""
            if isBrowserPlaybackSource { controlRefreshTask?.cancel() }
            let ordered = browserTargets.map(\.id).filter { allowedBrowserBundleIDs.contains($0) }
            UserDefaults.standard.set(ordered, forKey: SettingsDefaults.NowPlaying.allowedBrowsers.key)
            if browserDetectionEnabled {
                refreshPreferredSource()
            }
        }
    }
    private var currentAlbumArtist: String = ""
    private var currentArtworkURL: String?
    private var currentTrackIdentifier: String = ""
    private var currentTrackIsLocalFile = false

    private var handle: UnsafeMutableRawPointer?
    private var registerFunc: MRMediaRemoteRegisterForNowPlayingNotificationsFunction?
    private var sendCommandFunc: MRMediaRemoteSendCommandFunction?
    private var setElapsedTimeFunc: MRMediaRemoteSetElapsedTimeFunction?

    private let scheduler: ModuleRefreshScheduler
    private let sourceIsRunning: (String) -> Bool
    private let runAdapter: (@MainActor ([String]) async throws -> Data)?
    private var sourceRefreshToken: ModuleRefreshToken?
    private var isEnabled = false
    private var lifecycleGeneration = UUID()
    private var playbackRefreshToken: ModuleRefreshToken?
    private var lastPlaybackTickDate: Date?
    private var cancellables = Set<AnyCancellable>()

    // Track whether MediaRemote is providing data
    private var mediaRemoteActive = false
    // Track last detected title to avoid re-activating the module on every poll
    private var lastDetectedTitle: String = ""
    // Track the most recent Chrome media tab and the last one paused by our controls.
    private var currentChromeTabURL: String = ""
    private var lastPausedChromeTabURL: String = ""
    private var currentBundleIdentifier: String = ""
    private var lastKnownSnapshot: NowPlayingSnapshot?
    private var providerRefreshTask: Task<Void, Never>?
    private var browserDetectionTask: Task<Void, Never>?
    private var controlRefreshTask: Task<Void, Never>?
    private let artwork = PlaybackArtworkLoader()
    private var albumArtColorRequestID = UUID()
    private var pendingAppleScriptJobs: [UUID: () -> Void] = [:]
    private let stream = MediaRemoteStream()
    private var adapterReadTask: Task<Void, Never>?
    private var adapterControlTask: Task<Void, Never>?
    private var modeConfirmationTask: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    private var endpointCalibrationKey: String?
    private var adapterDidDeliverUpdate = false
    private var publication = NetEasePlaybackPublication()
    private var publicationTask: Task<Void, Never>?
    private var publicationRevision = UUID()
    private var adapterSnapshot: NowPlayingPayload?
    private var adapterPositionAnchor: NowPlayingPayload?
    private let appleScriptQueue = DispatchQueue(label: "app.notchx.applescript", qos: .userInitiated)

    private init() {
        scheduler = .shared
        sourceIsRunning = { bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains { !$0.isTerminated }
        }
        runAdapter = MediaRemoteAdapter.bundled()?.run
        loadMediaRemote()
    }

#if DEBUG
    /// Drive the normal playback and scheduling path without connecting to system players.
    init(testing updates: NowPlayingUpdate..., scheduler: ModuleRefreshScheduler,
         runAdapter: (@MainActor ([String]) async throws -> Data)? = nil) {
        self.scheduler = scheduler
        self.sourceIsRunning = { _ in true }
        self.runAdapter = runAdapter
        isEnabled = true
        for update in updates { handleAdapterUpdate(update) }
    }
#endif

    private func updateCompactPlaybackGrace(wasPlaying: Bool) {
        guard wasPlaying != isPlaying else { return }
        let now = Date()
        compactPlaybackGrace.update(wasPlaying: wasPlaying, isPlaying: isPlaying, enabled: isEnabled, at: now)
        pausedPlaybackRetention.update(isPlaying: isPlaying, enabled: isEnabled, at: now)
        scheduleCompactPlaybackExpiry()
    }

    private func scheduleCompactPlaybackExpiry() {
        compactPlaybackGraceTask?.cancel()
        compactPlaybackGraceTask = nil
        let now = Date()
        let deadlines = [compactPlaybackGrace.deadline, pausedPlaybackRetention.deadline(seconds: pauseRetentionSeconds)]
            .compactMap { $0 }.filter { $0 > now }
        guard let deadline = deadlines.max() else { return }
        let generation = lifecycleGeneration
        compactPlaybackGraceTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            guard let self, !Task.isCancelled, self.lifecycleGeneration == generation else { return }
            // Keep the original pause instant: changing the setting must not restart its timer.
            self.compactPlaybackGrace.clear()
            self.compactPlaybackGraceTask = nil
        }
    }

    /// Synchronize a confirmed preference restore without changing activation or permissions.
    func reloadRestoredPreferences() {
        pauseRetentionSeconds = SettingsDefaults.NowPlaying.pauseRetention.read()
        // Detection is off by default; apply it before the browser allowlist.
        browserDetectionEnabled = SettingsDefaults.NowPlaying.browserDetection.read()
        allowedBrowserBundleIDs = Set(SettingsDefaults.NowPlaying.allowedBrowsers.read())
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        lifecycleGeneration = UUID()
        if enabled {
            observeAlbumArtColor()
            registerForNotifications()
            observeSpotify()
            observeSourceTermination()
            startPolling()
            refreshPreferredSource()
            startMediaRemoteStream()
        } else {
            onPlaybackAvailable = nil
            NotificationCenter.default.removeObserver(self)
            DistributedNotificationCenter.default().removeObserver(self)
            scheduler.unregister(sourceRefreshToken)
            sourceRefreshToken = nil
            providerRefreshTask?.cancel()
            providerRefreshTask = nil
            browserDetectionTask?.cancel()
            browserDetectionTask = nil
            cancellables.removeAll()
            albumArtColorRequestID = UUID()
            for cancel in pendingAppleScriptJobs.values { cancel() }
            pendingAppleScriptJobs.removeAll()
            stream.stop()
            adapterDidDeliverUpdate = false
            adapterSnapshot = nil
            clearCurrentTrack()
        }
    }

    // MARK: - Polling

    private func observeSourceTermination() {
        let generation = lifecycleGeneration
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self, self.isEnabled, self.lifecycleGeneration == generation,
                      let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let bundleID = application.bundleIdentifier, bundleID == self.currentBundleIdentifier else { return }
                self.invalidateCurrentSource()
                self.refreshPreferredSource()
            }
            .store(in: &cancellables)
    }

    private var currentSourceIsRunning: Bool {
        currentBundleIdentifier.isEmpty || sourceIsRunning(currentBundleIdentifier)
    }

    private func invalidateCurrentSource() {
        cancelPendingPublication()
        cancelControls()
        artwork.invalidateSource()
        adapterDidDeliverUpdate = false
        mediaRemoteActive = false
        if !showLastKnownSnapshotIfUseful() { clearCurrentTrack() }
    }

    private func startPolling() {
        guard isEnabled else { return }
        let generation = lifecycleGeneration
        sourceRefreshToken = scheduler.register(
            id: "nowPlaying.source",
            name: "Now Playing fallback refresh",
            module: .builtIn(.nowPlaying),
            policy: .interval(5, tolerance: 2),
            enabled: { [weak self] in self?.isEnabled == true }
        ) { [weak self] in
            guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
            self.refreshPreferredSource()
        }
    }

    // MARK: - MediaRemote Loading

    private func loadMediaRemote() {
        handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW)
        guard handle != nil else {
            print("[NowPlaying] Failed to load MediaRemote framework")
            return
        }

        if let sym = dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications") {
            registerFunc = unsafeBitCast(sym, to: MRMediaRemoteRegisterForNowPlayingNotificationsFunction.self)
        }

        if let sym = dlsym(handle, "MRMediaRemoteSendCommand") {
            sendCommandFunc = unsafeBitCast(sym, to: MRMediaRemoteSendCommandFunction.self)
        }

        if let sym = dlsym(handle, "MRMediaRemoteSetElapsedTime") {
            setElapsedTimeFunc = unsafeBitCast(sym, to: MRMediaRemoteSetElapsedTimeFunction.self)
        }
    }

    // MARK: - Registration

    private func registerForNotifications() {
        registerFunc?(DispatchQueue.main)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(nowPlayingInfoDidChange),
            name: NSNotification.Name("kMRMediaRemoteNowPlayingInfoDidChangeNotification"),
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(nowPlayingApplicationIsPlayingDidChange),
            name: NSNotification.Name("kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification"),
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(nowPlayingApplicationDidChange),
            name: NSNotification.Name("kMRMediaRemoteNowPlayingApplicationDidChangeNotification"),
            object: nil
        )
    }

    // MARK: - Spotify Distributed Notifications

    private func observeAlbumArtColor() {
        let generation = lifecycleGeneration
        $albumArt
            .removeDuplicates { $0?.tiffRepresentation == $1?.tiffRepresentation }
            .sink { [weak self] image in
                guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
                let requestID = UUID()
                self.albumArtColorRequestID = requestID
                guard let image else {
                    self.albumArtColor = nil
                    return
                }
                image.averageColor { [weak self] color in
                    guard let self, self.isEnabled, self.lifecycleGeneration == generation,
                          self.albumArtColorRequestID == requestID, let color else { return }
                    let rgb = color.usingColorSpace(.sRGB) ?? color
                    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                    rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
                    self.albumArtColor = NSColor(
                        hue: h,
                        saturation: min(max(s * 1.15, 0.55), 1.0),
                        brightness: min(max(b * 1.18, 0.72), 1.0),
                        alpha: a
                    )
                }
            }
            .store(in: &cancellables)
    }

    private func observeSpotify() {
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(spotifyStateChanged),
            name: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil
        )
    }

    @objc private func spotifyStateChanged(_ notification: Notification) {
        refreshPreferredSource()
    }

    // MARK: - Notification Handlers

    @objc private func nowPlayingInfoDidChange() {
        refreshPreferredSource()
    }

    @objc private func nowPlayingApplicationIsPlayingDidChange() {
        refreshPreferredSource()
    }

    @objc private func nowPlayingApplicationDidChange() {
        refreshPreferredSource()
    }

    // MARK: - MediaRemote Adapter

    private func startMediaRemoteStream() {
        guard let adapter = MediaRemoteAdapter.bundled() else {
            print("[NowPlaying] MediaRemote adapter resources not found")
            return
        }
        stream.start(adapter) { [weak self] update in
            self?.handleAdapterUpdate(update)
        } disconnected: { [weak self] in
            guard let self else { return }
            self.adapterSnapshot = nil
            self.adapterPositionAnchor = nil
            self.invalidateCurrentSource()
            self.refreshPreferredSource()
        }
    }

    private func handleAdapterUpdate(_ update: NowPlayingUpdate, settled: Bool = false) {
        guard isEnabled else { return }
        adapterReadTask?.cancel()
        adapterReadTask = nil
        providerRefreshTask?.cancel()
        providerRefreshTask = nil
        controlRefreshTask?.cancel()
        controlRefreshTask = nil
        adapterDidDeliverUpdate = true

        if !settled {
            if update.diff == true {
                cancelPendingPublication()
            } else {
                let ready = publication.receive(update.payload, at: Date())
                publicationTask?.cancel()
                publicationRevision = UUID()
                isPresentationPending = publication.pending != nil
                if isPresentationPending { cancelSeek() }
                if ready == nil {
                    schedulePublication(generation: lifecycleGeneration)
                    return
                }
            }
        }

        let diff = update.diff ?? false
        // Diffs distinguish omitted fields (retain) from explicit null (remove).
        let previousPayload = adapterSnapshot
        let payload = update.payload.applying(to: previousPayload, diff: diff)
        adapterSnapshot = payload
        let previousElapsedTime = hasKnownPosition ? projectedElapsedTime(at: Date()) : nil
        let bundleIdentifier = payload.sourceBundleIdentifier
        let resolvedTitle = payload.title ?? ""
        let resolvedArtist = payload.artist ?? ""
        let resolvedAlbum = payload.album ?? ""
        let resolvedAlbumArtist = payload.albumArtist ?? ""
        let resolvedDuration = payload.duration ?? 0
        let resolvedPlaybackRate = payload.playbackRate ?? 1.0
        let resolvedIsPlaying = payload.playing ?? false
        let resolvedSourceName = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Unknown"
            : sourceName(forBundleIdentifier: bundleIdentifier)
        let resolvedTrackIdentifier = payload.stableIdentifier
        let resolvedIsLocalFile = payload.isLocalFile ?? false
        let trackChanged = previousPayload.map { !payload.isSameTrack(as: $0) } ?? true
        let receivedAt = Date()
        let resolvedElapsedTime = payload.calibratedElapsedTime(
            incoming: update.payload, previous: adapterPositionAnchor, diff: diff, previousElapsed: previousElapsedTime,
            trackChanged: trackChanged, now: receivedAt
        )
        if trackChanged || update.payload.contains(.elapsedTime) {
            adapterPositionAnchor = update.payload.elapsedTime == nil ? nil : update.payload
        }

        if resolvedTitle.isEmpty, bundleIdentifier.isEmpty {
            clearCurrentTrack()
            return
        }

        let sourceChanged = currentBundleIdentifier != bundleIdentifier
        if trackChanged || sourceChanged || resolvedTrackIdentifier != currentTrackIdentifier {
            artwork.cancel()
            cancelControls()
        }
        if trackChanged || sourceChanged { albumArt = nil }
        mediaRemoteActive = !resolvedTitle.isEmpty || !bundleIdentifier.isEmpty
        currentBundleIdentifier = bundleIdentifier
        currentAlbumArtist = resolvedAlbumArtist
        currentTrackIdentifier = resolvedTrackIdentifier
        currentTrackIsLocalFile = resolvedIsLocalFile
        title = resolvedTitle
        artist = resolvedArtist
        album = resolvedAlbum
        duration = resolvedDuration
        playbackRate = resolvedPlaybackRate
        isPlaying = resolvedIsPlaying
        sourceName = resolvedSourceName
        providerStatus = resolvedIsPlaying ? .playing(resolvedSourceName) : .paused(resolvedSourceName)

        hasKnownPosition = resolvedElapsedTime != nil
        elapsedTime = resolvedElapsedTime ?? 0
        shuffleMode = payload.shuffleMode
        repeatMode = payload.repeatMode
        confirmPlaybackModeIfNeeded()
        if update.payload.contains(.elapsedTime) {
            confirmSeek(position: resolvedElapsedTime, sampledAt: update.payload.timestampDate)
        }

        if isChromeBundleIdentifier(bundleIdentifier) {
            if !resolvedIsPlaying && !currentChromeTabURL.isEmpty {
                lastPausedChromeTabURL = currentChromeTabURL
            }
        } else {
            currentChromeTabURL = ""
            lastPausedChromeTabURL = ""
        }

        if trackChanged || update.payload.contains(.artworkData) || !diff {
            let clearMissing = albumArt != nil && (trackChanged || payload.artworkData != previousPayload?.artworkData)
            artwork.receive(payload.artworkData, clearMissing: clearMissing) { [weak self] image in
                if self?.albumArt !== image { self?.albumArt = image }
            }
            currentArtworkURL = nil
        } else if resolvedTitle.isEmpty {
            artwork.cancel()
            albumArt = nil
            currentArtworkURL = nil
        }

        rememberCurrentSnapshot(providerID: "mediaRemoteAdapter")

        guard currentSourceIsRunning else {
            invalidateCurrentSource()
            return
        }

        if resolvedIsPlaying, !resolvedTitle.isEmpty, resolvedTitle != lastDetectedTitle {
            lastDetectedTitle = resolvedTitle
            onPlaybackAvailable?()
        } else if resolvedTitle.isEmpty {
            lastDetectedTitle = ""
        }

        updatePlaybackTimer()
    }

    private func cancelPendingPublication() {
        publicationRevision = UUID()
        publicationTask?.cancel()
        publicationTask = nil
        publication.reset()
        isPresentationPending = false
    }

    private func schedulePublication(generation: UUID) {
        publicationTask?.cancel()
        publicationRevision = UUID()
        guard let deadline = publication.deadline else { return }
        let revision = publicationRevision
        publicationTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard let self, !Task.isCancelled, self.isEnabled,
                  self.lifecycleGeneration == generation, self.publicationRevision == revision,
                  let payload = self.publication.flush(at: Date()) else { return }
            self.publicationTask = nil
            self.isPresentationPending = false
            self.handleAdapterUpdate(NowPlayingUpdate(payload: payload, diff: false), settled: true)
        }
    }

    private func calibrateAtTrackEnd() {
        let key = currentTrackSignature
        guard endpointCalibrationKey != key else { return }
        endpointCalibrationKey = key
        if shouldUseMediaRemoteControls { requestAdapterCalibration() }
        else { refreshPreferredSource() }
    }

    private func requestAdapterCalibration() {
        guard isEnabled, adapterReadTask == nil, let runAdapter else { return }
        adapterReadTask = Task { [weak self] in
            do {
                let data = try await runAdapter(["get"])
                guard let self, !Task.isCancelled else { return }
                let payload = try JSONDecoder().decode(NowPlayingPayload?.self, from: data)
                self.adapterReadTask = nil
                if let payload {
                    self.handleAdapterUpdate(NowPlayingUpdate(payload: payload, diff: false))
                } else {
                    self.adapterSnapshot = nil
                    self.clearCurrentTrack()
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.adapterReadTask = nil
                self.commandError = L10n.text("Unable to refresh playback. Waiting for the player.")
            }
        }
    }

    /// Both the command and its readbacks belong to the outgoing player.
    private func cancelControls() {
        controlRefreshTask?.cancel()
        controlRefreshTask = nil
        adapterReadTask?.cancel()
        adapterReadTask = nil
        adapterControlTask?.cancel()
        adapterControlTask = nil
        cancelModeConfirmation()
        cancelSeek()
        isSendingControl = false
        commandError = ""
        playerOpenRequestID = nil
        playerOpenFailed = false
        endpointCalibrationKey = nil
    }

    private func sendAdapterControl(_ arguments: [String], confirming mode: PlaybackModeCommand? = nil) {
        guard let runAdapter else {
            publication.cancelPlaybackIntent()
            commandError = L10n.text("Playback command failed. Please try again.")
            return
        }
        adapterControlTask?.cancel()
        cancelModeConfirmation()
        let source = currentBundleIdentifier
        isSendingControl = true
        pendingModeCommand = mode
        commandError = ""
        adapterControlTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                _ = try await runAdapter(arguments)
                guard let self, !Task.isCancelled, self.currentBundleIdentifier == source else { return }
                self.adapterControlTask = nil
                self.isSendingControl = false
                self.endpointCalibrationKey = nil
                if let pending = self.pendingModeCommand {
                    self.waitForPlaybackMode(pending, source: source, generation: self.lifecycleGeneration)
                }
                self.requestAdapterCalibration()
            } catch {
                guard let self, !Task.isCancelled, self.currentBundleIdentifier == source else { return }
                self.adapterControlTask = nil
                self.publication.cancelPlaybackIntent()
                self.pendingModeCommand = nil
                self.isSendingControl = false
                self.commandError = L10n.text("Playback command failed. Please try again.")
                self.requestAdapterCalibration()
            }
        }
    }

    private func waitForPlaybackMode(_ command: PlaybackModeCommand, source: String, generation: UUID) {
        // The stream may already have confirmed the mode while the command was running.
        confirmPlaybackModeIfNeeded()
        guard pendingModeCommand != nil else { return }
        modeConfirmationTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.isEnabled, self.lifecycleGeneration == generation,
                  self.currentBundleIdentifier == source, self.pendingModeCommand == command else { return }
            self.cancelModeConfirmation()
            self.commandError = L10n.text("The player did not confirm this playback mode.")
        }
    }

    private func confirmPlaybackModeIfNeeded() {
        guard !isSendingControl, let command = pendingModeCommand,
              command.isConfirmed(shuffle: shuffleMode, repeatMode: repeatMode) else { return }
        cancelModeConfirmation()
        commandError = ""
    }

    private func cancelModeConfirmation() {
        modeConfirmationTask?.cancel()
        modeConfirmationTask = nil
        if pendingModeCommand != nil { pendingModeCommand = nil }
    }

    // MARK: - AppleScript Fallback

    private func refreshPreferredSource() {
        guard isEnabled else { return }
        if adapterDidDeliverUpdate, !title.isEmpty {
            if stream.isRunning, currentSourceIsRunning {
                if providerStatus.isHistory, !showLastKnownSnapshotIfUseful() { clearCurrentTrack() }
                return
            }
            invalidateCurrentSource()
        }

        let currentSource = sourceName
        let generation = lifecycleGeneration
        providerRefreshTask?.cancel()
        providerRefreshTask = Task { [weak self] in
            await self?.refreshProviderSnapshots(preferredSourceName: currentSource, generation: generation)
        }
    }

    private func refreshProviderSnapshots(preferredSourceName: String, generation: UUID) async {
        guard isEnabled, lifecycleGeneration == generation, !Task.isCancelled else { return }
        var fallbackSnapshot: NowPlayingSnapshot?

        let providers = NowPlayingScriptSource.ordered(preferred: preferredSourceName, includeBrowser: browserDetectionEnabled)
        for provider in providers {
            guard isEnabled, lifecycleGeneration == generation, !Task.isCancelled else { return }
            if title.isEmpty { providerStatus = .checking(provider.displayName) }
            guard let snapshot = await runOnAppleScriptQueue(provider.snapshot) else { continue }
            guard isEnabled, lifecycleGeneration == generation, !Task.isCancelled else { return }

            if snapshot.isPlaying {
                applySnapshot(snapshot)
                fetchArtworkIfNeeded(for: snapshot)
                mediaRemoteActive = false
                return
            }

            if fallbackSnapshot == nil {
                fallbackSnapshot = snapshot
            }
        }

        guard isEnabled, lifecycleGeneration == generation, !Task.isCancelled else { return }
        if let fallbackSnapshot {
            applySnapshot(fallbackSnapshot)
            fetchArtworkIfNeeded(for: fallbackSnapshot)
            mediaRemoteActive = false
            return
        }

        if showLastKnownSnapshotIfUseful() {
            return
        }

        clearCurrentTrack()
    }

    private func runOnAppleScriptQueue<T>(_ work: @escaping () -> T?) async -> T? {
        guard isEnabled, !Task.isCancelled else { return nil }
        let generation = lifecycleGeneration
        let jobID = UUID()
        let job = NowPlayingScriptJob<T>()
        pendingAppleScriptJobs[jobID] = { job.cancel() }
        defer { pendingAppleScriptJobs[jobID] = nil }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                job.enqueue(on: appleScriptQueue, continuation: continuation, work: work)
            }
        } onCancel: {
            job.cancel()
        }
        guard isEnabled, lifecycleGeneration == generation, !Task.isCancelled else { return nil }
        return result
    }

    private var shouldUseMediaRemoteControls: Bool {
        mediaRemoteActive || (adapterDidDeliverUpdate && !currentBundleIdentifier.isEmpty)
    }

    private func refreshBrowserAfterControl() async {
        let signature = currentTrackSignature
        guard let snapshot = await runOnAppleScriptQueue(NowPlayingScriptSource.browser.snapshot),
              !Task.isCancelled, currentTrackSignature == signature, browserDetectionEnabled,
              isBrowserAllowed(snapshot.bundleIdentifier) else { return }
        applySnapshot(snapshot)
        fetchArtworkIfNeeded(for: snapshot)
    }

    private func applySnapshot(_ snapshot: NowPlayingSnapshot, stale: Bool = false) {
        guard isEnabled else { return }
        cancelPendingPublication()
        shuffleMode = nil
        repeatMode = nil
        let incomingSignature = trackSignature(
            title: snapshot.title, artist: snapshot.artist, album: snapshot.album, bundleIdentifier: snapshot.bundleIdentifier
        ) + "||" + snapshot.trackIdentifier
        let trackChanged = currentTrackSignature != incomingSignature
        let retainedElapsed = stale && !trackChanged ? projectedElapsedTime(at: Date()) : nil
        if stale || trackChanged { cancelControls() }
        else { cancelModeConfirmation() }
        if trackChanged {
            artwork.cancel()
            albumArt = nil
        }
        currentChromeTabURL = snapshot.browserTabURL
        currentBundleIdentifier = snapshot.bundleIdentifier
        currentAlbumArtist = snapshot.albumArtist
        currentTrackIdentifier = snapshot.trackIdentifier
        currentTrackIsLocalFile = snapshot.isLocalFile
        currentArtworkURL = snapshot.artworkURL
        title = snapshot.title
        artist = snapshot.artist
        album = snapshot.album
        duration = snapshot.duration
        hasKnownPosition = snapshot.hasKnownPosition
        if duration > 0 {
            elapsedTime = retainedElapsed ?? PlaybackPosition(
                elapsed: snapshot.elapsedTime, capturedAt: snapshot.capturedAt,
                duration: duration, rate: snapshot.playbackRate,
                isPlaying: snapshot.isPlaying && !stale
            ).elapsed(at: Date())
        } else {
            elapsedTime = snapshot.elapsedTime
        }
        playbackRate = snapshot.playbackRate
        isPlaying = stale ? false : snapshot.isPlaying
        sourceName = snapshot.sourceName
        providerStatus = stale ? .stale(snapshot.sourceName) : (snapshot.isPlaying ? .playing(snapshot.sourceName) : .paused(snapshot.sourceName))

        if snapshot.browserTabURL.isEmpty {
            lastPausedChromeTabURL = ""
        } else if !snapshot.isPlaying {
            lastPausedChromeTabURL = snapshot.browserTabURL
        }

        if snapshot.title != lastDetectedTitle {
            lastDetectedTitle = snapshot.title
            if snapshot.providerID == "browser" {
                albumArt = nil
            }
            if snapshot.isPlaying, !stale {
                self.onPlaybackAvailable?()
            }
        }

        if !stale {
            lastKnownSnapshot = snapshot
            confirmSeek(position: snapshot.hasKnownPosition ? elapsedTime : nil, sampledAt: snapshot.capturedAt)
        }

        updatePlaybackTimer()
    }

    private func fetchArtworkIfNeeded(for snapshot: NowPlayingSnapshot) {
        guard isEnabled, snapshot.providerID == "spotify" || snapshot.providerID == "browser" else { return }
        let signature = currentTrackSignature
        artwork.load { [weak self] in
            if snapshot.providerID == "spotify" {
                return await self?.runOnAppleScriptQueue(NowPlayingScriptSource.spotifyArtworkURL)
            }
            return PlaybackArtworkLoader.browserArtworkURL(for: snapshot)
        } resolved: { [weak self] address in
            guard self?.currentTrackSignature == signature else { return }
            self?.currentArtworkURL = address
        } display: { [weak self] image in
            guard self?.currentTrackSignature == signature else { return }
            self?.albumArt = image
        }
    }

    private func rememberCurrentSnapshot(providerID: String) {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        lastKnownSnapshot = NowPlayingSnapshot(
            providerID: providerID,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            elapsedTime: elapsedTime,
            playbackRate: playbackRate,
            isPlaying: isPlaying,
            sourceName: sourceName,
            bundleIdentifier: currentBundleIdentifier,
            albumArtist: currentAlbumArtist,
            artworkURL: currentArtworkURL,
            trackIdentifier: currentTrackIdentifier,
            isLocalFile: currentTrackIsLocalFile,
            browserTabURL: currentChromeTabURL,
            capturedAt: Date(),
            hasKnownPosition: hasKnownPosition
        )
    }

    @discardableResult
    private func showLastKnownSnapshotIfUseful() -> Bool {
        guard let snapshot = lastKnownSnapshot else { return false }
        guard snapshot.canRetainAsHistory(at: Date()) else { return false }
        if snapshot.providerID == "browser", !browserDetectionEnabled || !isBrowserAllowed(snapshot.bundleIdentifier) {
            return false
        }

        applySnapshot(snapshot, stale: true)
        return true
    }

    private var currentTrackSignature: String {
        trackSignature(title: title, artist: artist, album: album, bundleIdentifier: currentBundleIdentifier)
            + "||" + currentTrackIdentifier
    }

    // MARK: - Playback Timer

    private func updatePlaybackTimer() {
        guard isEnabled else { return }
        scheduler.unregister(playbackRefreshToken)
        playbackRefreshToken = nil
        lastPlaybackTickDate = nil

        if isPlaying, duration > 0, elapsedTime >= duration {
            calibrateAtTrackEnd()
        } else {
            endpointCalibrationKey = nil
        }
        guard hasKnownPosition, isPlaying, duration > 0, elapsedTime < duration else { return }

        lastPlaybackTickDate = Date()
        let generation = lifecycleGeneration
        playbackRefreshToken = scheduler.register(
            id: "nowPlaying.progress",
            name: "Now Playing progress",
            module: .builtIn(.nowPlaying),
            policy: .presentationOnly(1, tolerance: 0.2),
            enabled: { [weak self] in
                self?.isEnabled == true && self?.isPlaying == true
            }
        ) { [weak self] in
            guard let self, self.isEnabled, self.lifecycleGeneration == generation else { return }
            self.advancePlaybackProgress()
        }
    }

    private func projectedElapsedTime(at date: Date) -> TimeInterval {
        guard hasKnownPosition else { return 0 }
        guard duration > 0 else { return elapsedTime }
        return PlaybackPosition(
            elapsed: elapsedTime, capturedAt: lastPlaybackTickDate ?? date,
            duration: duration, rate: playbackRate, isPlaying: isPlaying
        ).elapsed(at: date)
    }

    private func advancePlaybackProgress() {
        guard isEnabled else { return }
        guard hasKnownPosition, isPlaying, duration > 0 else {
            updatePlaybackTimer()
            return
        }

        let now = Date()
        elapsedTime = projectedElapsedTime(at: now)
        lastPlaybackTickDate = now
        if elapsedTime >= duration {
            elapsedTime = duration
            updatePlaybackTimer()
        }
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        guard canControlPlayback else { return }
        cancelSeek()
        if sourceName == "Spotify", !isApplicationRunning("Spotify") {
            refreshPreferredSource()
            return
        }

        if sourceName == "Apple Music", !isApplicationRunning("Music") {
            refreshPreferredSource()
            return
        }

        advancePlaybackProgress()
        let shouldPlay = !isPlaying
        publication.expectPlayback(shouldPlay, at: Date())

        // Browser playback is checked first because the MediaRemote command
        // path doesn't reliably control browser-tab <video>/<audio> elements
        // even when Chrome's MediaSession registers with MediaRemote. JS
        // injection talks to the element directly.
        if isBrowserPlaybackSource {
            if controlChromePlayback(shouldPlay: shouldPlay) {
                commandError = ""
                refreshPlaybackStateAfterControlAction(preferChromeRefresh: true)
                return
            }
            // Fall through to MR/AppleScript if JS injection failed (e.g.
            // Chrome "Allow JavaScript from Apple Events" disabled).
        }

        sendTransport(shouldPlay ? kMRPlay : kMRPause, script: shouldPlay ? "play" : "pause")
    }

    func nextTrack() { skipTrack(forward: true) }
    func previousTrack() { skipTrack(forward: false) }

    func skipTrack(forward: Bool) {
        guard canControlPlayback else { return }
        publication.expectTrackChange(at: Date())
        schedulePublication(generation: lifecycleGeneration)
        cancelSeek()
        sendTransport(forward ? kMRNextTrack : kMRPreviousTrack, script: forward ? "next track" : "previous track")
    }

    private func sendTransport(_ command: UInt32, script: String) {
        if shouldUseMediaRemoteControls {
            sendAdapterControl(["send", String(command)])
            return
        }

        let sent: Bool
        if sourceName == "Spotify" || sourceName == "Apple Music" {
            let player = sourceName == "Spotify" ? "Spotify" : "Music"
            let commandScript = "tell application \"\(player)\" to \(script)\nreturn \"OK\""
            sent = NowPlayingScriptSource.runAppleScript(commandScript) == "OK"
        } else {
            sent = sendCommandFunc?(command, nil) == true
        }
        if !sent { publication.cancelPlaybackIntent() }
        commandError = sent ? "" : L10n.text("Playback command failed. Please try again.")
        refreshPlaybackStateAfterControlAction()
    }

    func seek(to time: TimeInterval, for trackID: String) {
        guard canSeek, trackID == presentationTrackID else { return }
        guard time.isFinite else { return }
        cancelSeek()
        let request = PendingPlaybackSeek(trackID: presentationTrackID, target: max(0, min(time, duration)),
                                          requestedAt: Date(), duration: duration, rate: playbackRate, isPlaying: isPlaying)
        pendingSeek = request
        commandError = ""
        let generation = lifecycleGeneration
        let useMediaRemote = shouldUseMediaRemoteControls
        let player = sourceName
        seekTask = Task { [weak self] in
            guard let self, self.isCurrentSeek(request, generation: generation) else { return }
            do {
                if useMediaRemote {
                    // This symbol was already loaded for transport controls. Its
                    // contract is void(seconds); old adapter builds incorrectly
                    // interpreted its return value as command success/failure.
                    if let setElapsedTime = self.setElapsedTimeFunc {
                        setElapsedTime(request.target)
                    } else if let runAdapter = self.runAdapter {
                        let micros = Int64(min(request.target * 1_000_000, Double(Int64.max - 1024)))
                        _ = try await runAdapter(["seek", String(micros)])
                    } else {
                        throw NowPlayingProviderError.unsupported
                    }
                } else {
                    let application = player == "Spotify" ? "Spotify" : "Music"
                    let result = await self.runOnAppleScriptQueue {
                        NowPlayingScriptSource.runAppleScript("tell application \"\(application)\" to set player position to \(request.target)\nreturn \"OK\"")
                    }
                    guard result == "OK" else { throw NowPlayingProviderError.unsupported }
                }
                // Bounded readback, never a permanent polling loop. Stream
                // updates may confirm the request before any read completes.
                for delay in [150, 350, 700, 1000, 800] {
                    guard self.isCurrentSeek(request, generation: generation) else { return }
                    if useMediaRemote { self.requestAdapterCalibration() }
                    else { self.refreshPreferredSource() }
                    try await Task.sleep(for: .milliseconds(delay))
                }
                guard self.isCurrentSeek(request, generation: generation) else { return }
                self.pendingSeek = nil
                self.seekTask = nil
                self.commandError = L10n.text("The player did not confirm the new position.")
            } catch {
                guard self.isCurrentSeek(request, generation: generation) else { return }
                self.pendingSeek = nil
                self.seekTask = nil
                self.commandError = L10n.text("Unable to change playback position. Please try again.")
            }
        }
    }

    private func isCurrentSeek(_ request: PendingPlaybackSeek, generation: UUID) -> Bool {
        isEnabled && lifecycleGeneration == generation && !Task.isCancelled &&
            pendingSeek?.id == request.id && presentationTrackID == request.trackID
    }

    private func confirmSeek(position: TimeInterval?, sampledAt: Date?) {
        guard let pendingSeek,
              pendingSeek.accepts(position: position, trackID: presentationTrackID, sampledAt: sampledAt, now: Date()) else { return }
        cancelSeek()
        commandError = ""
    }

    private func cancelSeek() {
        seekTask?.cancel()
        seekTask = nil
        pendingSeek = nil
    }

    func toggleShuffle() {
        guard canChangePlaybackMode, let shuffleMode else { return }
        let command = PlaybackModeCommand.shuffle(shuffleMode.toggled)
        sendAdapterControl(command.arguments, confirming: command)
    }

    func cycleRepeatMode() {
        guard canChangePlaybackMode, let repeatMode else { return }
        let command = PlaybackModeCommand.repeatMode(repeatMode.next)
        sendAdapterControl(command.arguments, confirming: command)
    }

    func openCurrentPlayer(fromIsland appState: AppState) {
        guard canOpenCurrentPlayer else { return }
        let requestID = UUID()
        playerOpenRequestID = requestID
        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: currentBundleIdentifier) else {
            playerOpenFailed = true
            return
        }
        appState.openExternalApplication(at: applicationURL, for: .nowPlaying, isCurrent: { [weak self] in
            self?.playerOpenRequestID == requestID
        }, completion: { [weak self] succeeded in
            self?.playerOpenFailed = !succeeded
        })
    }

    // MARK: - Helpers

    var formattedElapsedTime: String {
        hasKnownPosition || isSeeking ? formatTime(displayedElapsedTime) : "—:—"
    }

    var formattedDuration: String {
        duration.isFinite && duration > 0 ? formatTime(duration) : ""
    }

    var progress: Double? {
        guard duration.isFinite, duration > 0, hasKnownPosition || isSeeking else { return nil }
        return min(1, max(0, displayedElapsedTime / duration))
    }

    var browserTargets: [NowPlayingBrowserTarget] {
        NowPlayingScriptSource.browserTargets
    }

    var emptyTitle: String {
        providerStatus.title
    }

    var emptySubtitle: String {
        providerStatus.subtitle
    }

    func isBrowserAllowed(_ browserID: String) -> Bool {
        allowedBrowserBundleIDs.contains(browserID)
    }

    func setBrowser(_ browserID: String, allowed: Bool) {
        var nextAllowed = allowedBrowserBundleIDs
        if allowed {
            nextAllowed.insert(browserID)
        } else {
            nextAllowed.remove(browserID)
        }
        allowedBrowserBundleIDs = nextAllowed
    }

    func testBrowserDetection() {
        guard isEnabled else { return }
        browserDetectionTask?.cancel()
        browserDetectionTestMessage = L10n.text("Checking browser media...")
        guard browserDetectionEnabled else {
            browserDetectionTestMessage = L10n.text("Enable browser media detection first.")
            return
        }

        browserDetectionTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let snapshot = await self.runOnAppleScriptQueue(NowPlayingScriptSource.browser.snapshot)
            guard self.isEnabled, !Task.isCancelled else { return }
            guard let snapshot else {
                self.browserDetectionTestMessage = L10n.text("No browser media found. Check Automation permission and browser JavaScript from Apple Events.")
                return
            }

            self.browserDetectionTestMessage = snapshot.isPlaying
                ? L10n.format("Detected media in %@.", snapshot.sourceName)
                : L10n.format("Detected paused media in %@.", snapshot.sourceName)
        }
    }

    func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
        NSWorkspace.shared.open(url)
    }

    private func formatTime(_ time: TimeInterval) -> String {
        guard time.isFinite, time >= 0, time < Double(Int.max) else { return "—:—" }
        let minutes = Int(time) / 60
        let seconds = Int(time) % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    private var isBrowserPlaybackSource: Bool {
        switch sourceName {
        case "YouTube", "YouTube Music", "SoundCloud", "Spotify Web", "Google Chrome", "Google Chrome Canary":
            return true
        default:
            return !currentChromeTabURL.isEmpty && !lastPausedChromeTabURL.isEmpty
        }
    }

    private func refreshPlaybackStateAfterControlAction(preferChromeRefresh: Bool = false) {
        guard isEnabled else { return }
        controlRefreshTask?.cancel()
        let generation = lifecycleGeneration
        controlRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch { return }
            guard let self, self.isEnabled, self.lifecycleGeneration == generation, !Task.isCancelled else { return }
            if preferChromeRefresh {
                await self.refreshBrowserAfterControl()
                return
            }
            if self.shouldUseMediaRemoteControls, self.stream.isRunning { self.requestAdapterCalibration() }
            else { self.refreshPreferredSource() }
        }
    }

    private func controlChromePlayback(shouldPlay: Bool) -> Bool {
        let target = browserTarget(for: currentBundleIdentifier) ?? browserTargets.first
        guard let target else { return false }
        let preferredURL = shouldPlay ? lastPausedChromeTabURL : currentChromeTabURL
        let js = chromeControlJavaScript(shouldPlay: shouldPlay)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let escapedPreferredURL = NowPlayingScriptSource.escapeAppleScriptString(preferredURL)
        let processName = NowPlayingScriptSource.escapeAppleScriptString(target.processName)
        let applicationName = NowPlayingScriptSource.escapeAppleScriptString(target.applicationName)

        let script = """
        tell application "System Events"
            if not (exists process "\(processName)") then return "NOT_RUNNING"
        end tell
        tell application "\(applicationName)"
            set preferredURL to "\(escapedPreferredURL)"
            if preferredURL is not "" then
                repeat with w in windows
                    repeat with t in tabs of w
                        if (URL of t) is preferredURL then
                            try
                                set actionResult to execute t javascript "\(js)"
                                if actionResult is "OK" then return "OK||" & (URL of t)
                            end try
                        end if
                    end repeat
                end repeat
            end if
            repeat with w in windows
                repeat with t in tabs of w
                    try
                        set actionResult to execute t javascript "\(js)"
                        if actionResult is "OK" then return "OK||" & (URL of t)
                    end try
                end repeat
            end repeat
            return "NO_MEDIA"
        end tell
        """

        guard let result = NowPlayingScriptSource.runAppleScript(script), result.hasPrefix("OK||") else {
            return false
        }

        let actedURL = String(result.dropFirst(4))
        currentChromeTabURL = actedURL
        if shouldPlay {
            if lastPausedChromeTabURL == actedURL {
                lastPausedChromeTabURL = ""
            }
        } else {
            lastPausedChromeTabURL = actedURL
        }
        return true
    }

    private func browserTarget(for bundleIdentifier: String) -> NowPlayingBrowserTarget? {
        browserTargets.first { $0.id == bundleIdentifier }
    }

    private func chromeControlJavaScript(shouldPlay: Bool) -> String {
        if shouldPlay {
            return """
            (function() {
                var media = Array.from(document.querySelectorAll('video,audio'));
                if (!media.length) return 'NO_MEDIA';
                var target = media.find(function(item) { return item.paused && !item.ended; }) || media.find(function(item) { return !item.ended; }) || media[0];
                if (!target) return 'NO_MEDIA';
                try {
                    target.play();
                    return 'OK';
                } catch (error) {
                    return 'ERROR';
                }
            })();
            """
        }

        return """
        (function() {
            var media = Array.from(document.querySelectorAll('video,audio'));
            if (!media.length) return 'NO_MEDIA';
            var handled = false;
            media.forEach(function(item) {
                if (!item.paused && !item.ended) {
                    item.pause();
                    handled = true;
                }
            });
            return handled ? 'OK' : 'NO_MATCH';
        })();
        """
    }

    private func sourceName(forBundleIdentifier bundleIdentifier: String) -> String {
        switch bundleIdentifier {
        case "com.netease.163music":
            return L10n.text("NetEase Cloud Music")
        case "com.apple.Music":
            return "Apple Music"
        case "com.spotify.client":
            return "Spotify"
        case "com.google.Chrome":
            return "Google Chrome"
        case "com.google.Chrome.canary":
            return "Google Chrome Canary"
        case "com.apple.Safari":
            return "Safari"
        case "com.microsoft.edgemac":
            return "Microsoft Edge"
        default:
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
               let bundle = Bundle(url: appURL),
               let appName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
               !appName.isEmpty {
                return appName
            }
            return bundleIdentifier
        }
    }

    func normalizedSnapshot() -> [String: Any]? {
        let normalizedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSource = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBundleIdentifier = currentBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedArtworkURL = normalizedArtworkSnapshotURL()

        guard !normalizedTitle.isEmpty else { return nil }
        guard !normalizedArtist.isEmpty else { return nil }

        return [
            "sourceApp": normalizedSource.isEmpty ? (normalizedBundleIdentifier.isEmpty ? "Unknown" : sourceName(forBundleIdentifier: normalizedBundleIdentifier)) : normalizedSource,
            "bundleIdentifier": normalizedBundleIdentifier.isEmpty ? NSNull() : normalizedBundleIdentifier,
            "title": normalizedTitle,
            "artist": normalizedArtist,
            "album": album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NSNull() : album,
            "albumArtist": currentAlbumArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NSNull() : currentAlbumArtist,
            "durationSeconds": duration > 0 ? duration : NSNull(),
            "elapsedSeconds": hasKnownPosition ? projectedElapsedTime(at: Date()) : NSNull(),
            "artworkURL": resolvedArtworkURL ?? NSNull(),
            "playbackState": isPlaying ? "playing" : "paused",
            "trackIdentifier": currentTrackIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? NSNull() : currentTrackIdentifier,
            "isLocalFile": currentTrackIsLocalFile,
            "capturedAtEpochMs": Int(Date().timeIntervalSince1970 * 1000)
        ]
    }

    var sourceAppIcon: NSImage? {
        guard !currentBundleIdentifier.isEmpty,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: currentBundleIdentifier) else {
            return nil
        }

        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 24, height: 24)
        return icon
    }

    private func trackSignature(title: String, artist: String, album: String, bundleIdentifier: String) -> String {
        [bundleIdentifier, title, artist, album]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "||")
    }

    private func clampElapsedTime(_ elapsedTime: TimeInterval, duration: TimeInterval) -> TimeInterval {
        let normalizedElapsedTime = max(0, elapsedTime)
        guard duration > 0 else {
            return normalizedElapsedTime
        }
        return min(normalizedElapsedTime, duration)
    }

    private func normalizedArtworkSnapshotURL() -> String? {
        if let currentArtworkURL, currentArtworkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return currentArtworkURL
        }

        guard let albumArt,
              let tiffData = albumArt.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiffData),
              let pngData = bitmap.representation(using: .png, properties: [:]) else {
            return nil
        }

        return "data:image/png;base64," + pngData.base64EncodedString()
    }

    private func isChromeBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        bundleIdentifier == "com.google.Chrome" || bundleIdentifier == "com.google.Chrome.canary"
    }

    private func isApplicationRunning(_ name: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            app.localizedName == name && !app.isTerminated
        }
    }

    private func clearCurrentTrack() {
        cancelPendingPublication()
        artwork.reset()
        defer {
            compactPlaybackGraceTask?.cancel()
            compactPlaybackGraceTask = nil
            compactPlaybackGrace.clear()
            pausedPlaybackRetention = PausedPlaybackRetention()
        }
        cancelControls()
        adapterPositionAnchor = nil
        lastKnownSnapshot = nil
        mediaRemoteActive = false
        title = ""
        artist = ""
        album = ""
        albumArt = nil
        albumArtColor = nil
        isPlaying = false
        duration = 0
        elapsedTime = 0
        hasKnownPosition = false
        shuffleMode = nil
        repeatMode = nil
        playbackRate = 0
        sourceName = ""
        currentAlbumArtist = ""
        currentArtworkURL = nil
        currentTrackIdentifier = ""
        currentTrackIsLocalFile = false
        currentChromeTabURL = ""
        lastPausedChromeTabURL = ""
        currentBundleIdentifier = ""
        lastDetectedTitle = ""
        providerStatus = browserDetectionEnabled ? .idle : .browserDisabled
        scheduler.unregister(playbackRefreshToken)
        playbackRefreshToken = nil
        lastPlaybackTickDate = nil
    }

    deinit {
        providerRefreshTask?.cancel()
        browserDetectionTask?.cancel()
        controlRefreshTask?.cancel()
        publicationTask?.cancel()
        compactPlaybackGraceTask?.cancel()
        adapterReadTask?.cancel()
        adapterControlTask?.cancel()
        modeConfirmationTask?.cancel()
        seekTask?.cancel()
        for cancel in pendingAppleScriptJobs.values { cancel() }
        let sourceToken = sourceRefreshToken
        let playbackToken = playbackRefreshToken
        Task { @MainActor [scheduler] in
            scheduler.unregister(sourceToken)
            scheduler.unregister(playbackToken)
        }
        if let handle {
            dlclose(handle)
        }
    }
}
