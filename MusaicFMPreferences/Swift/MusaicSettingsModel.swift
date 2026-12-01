import AppKit
import AuthenticationServices
import MusaicCore
import Observation

struct MusaicPlaylist: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

@MainActor
protocol MusaicAuthenticationSession: AnyObject {
    var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)? { get set }
    func start() -> Bool
    func cancel()
}

typealias MusaicAuthenticationFactory = @MainActor (
    URL, String?, @escaping @MainActor @Sendable (URL?, (any Error)?) -> Void
) -> any MusaicAuthenticationSession

@MainActor
private final class SystemMusaicAuthenticationSession: MusaicAuthenticationSession {
    private let session: ASWebAuthenticationSession

    init(url: URL, scheme: String?, completion: @escaping @MainActor @Sendable (URL?, (any Error)?) -> Void) {
        session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { url, error in
            Task { @MainActor in completion(url, error) }
        }
    }

    var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)? {
        get { session.presentationContextProvider }
        set { session.presentationContextProvider = newValue }
    }

    func start() -> Bool { session.start() }
    func cancel() { session.cancel() }
}

/// Swift owns the companion workflow. Existing adapters retain the installed
/// archive/Keychain contract and perform Music scripting on its dedicated queue.
@MainActor
@Observable
final class MusaicSettingsModel: NSObject, ASWebAuthenticationPresentationContextProviding {
    private enum Activity: Equatable {
        case idle, readingPlaylists, refreshing, saving, authenticating
    }

    var mode: Int
    var lastfmUser: String
    var lastfmTag: String
    var lastfmPeriod: Int
    var playlistID: String
    var playlists: [MusaicPlaylist] = []
    var albumLimit: Int
    var rows: Int
    var delay: Int
    var changesMinimum: Int
    var changesMaximum: Int
    var transitionMask: Int
    var status = String(localized: "Choose a source to load your album artwork.")
    private(set) var progressCompleted = 0
    private(set) var progressTotal = 0
    private(set) var hasPlaylistCatalog = false
    private(set) var spotifyConnected: Bool
    private var activity: Activity = .idle

    let preview: MusaicFMView
    let preferences: Preferences
    @ObservationIgnored private let manager: Manager
    @ObservationIgnored private let musicProviderFactory: (Preferences) -> AppleMusicLibrary
    @ObservationIgnored private let authenticationFactory: MusaicAuthenticationFactory
    @ObservationIgnored private var playlistProvider: AppleMusicLibrary?
    @ObservationIgnored private var sourceTask: Task<Void, Never>?
    @ObservationIgnored private var authenticationSession: (any MusaicAuthenticationSession)?
    @ObservationIgnored private var authenticationState: String?
    @ObservationIgnored private var codeVerifier: String?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var authenticationGeneration = 0
    @ObservationIgnored private var progressGeneration = 0
    @ObservationIgnored private var activeSource: String?
    @ObservationIgnored private var pendingArtworks: [Any]?
    @ObservationIgnored private var rememberedModes = [0: 0, 2: 2, 6: 6]
    @ObservationIgnored private var playlistLoadedAt: Date?
    @ObservationIgnored private var playlistLibraryID: String?
    @ObservationIgnored private var playlistRetryAfter: Date?
    @ObservationIgnored private var observing = false
    @ObservationIgnored private(set) var isClosed = false
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var onSaved: (() -> Void)?
    @ObservationIgnored var onError: (((any Error)) -> Void)?

    var service: Int {
        switch ArtworkSource(rawValue: mode)?.service {
        case .spotify: 2
        case .appleMusic: 6
        default: 0
        }
    }
    var busy: Bool { activity == .readingPlaylists || activity == .refreshing || activity == .saving }
    var locked: Bool { saving || authenticationInProgress }
    var saving: Bool { activity == .saving }
    var authenticationInProgress: Bool { activity == .authenticating }

    convenience override init() {
        let preferences = MusaicSharedPreferences()
        self.init(preferences: preferences,
                  preview: MusaicFMView(frame: NSRect(x: 0, y: 0, width: 640, height: 500), isPreview: true)!,
                  manager: Manager())
    }

    /// Injection does not start a renderer, access Music, authenticate, or save.
    /// Tests supply isolated Preferences and a renderer whose callbacks they own.
    init(preferences: Preferences, preview: MusaicFMView, manager: Manager,
         musicProviderFactory: @escaping (Preferences) -> AppleMusicLibrary = { AppleMusicLibrary(preferences: $0) },
         authenticationFactory: @escaping MusaicAuthenticationFactory = { url, scheme, completion in
             SystemMusaicAuthenticationSession(url: url, scheme: scheme, completion: completion)
         }) {
        preferences.validate()
        self.preferences = preferences
        self.preview = preview
        self.manager = manager
        self.musicProviderFactory = musicProviderFactory
        self.authenticationFactory = authenticationFactory
        mode = Int(preferences.mode.rawValue)
        lastfmUser = preferences.lastfmUser ?? ""
        lastfmTag = preferences.lastfmTag ?? ""
        lastfmPeriod = preferences.lastfmWeekly
        playlistID = preferences.appleMusicPlaylistID ?? ""
        albumLimit = preferences.appleMusicLimit
        rows = preferences.rows
        delay = preferences.delays
        changesMinimum = preferences.artworkChangesMinimum
        changesMaximum = preferences.artworkChangesMaximum
        transitionMask = Int(preferences.artworkTransitionStyles)
        spotifyConnected = !(preferences.spotifyToken ?? "").isEmpty
        super.init()
        rememberedModes[service] = mode
        retainSavedPlaylist()
    }

    func open(in window: NSWindow) {
        self.window = window
        isClosed = false
        observe()
        preview.startAnimation()
        if preview.artworkRefreshInProgress {
            activity = .refreshing
            activeSource = preview.artworkRefreshSourceIdentifier
            status = String(localized: "Refreshing album artwork…")
        } else {
            _ = displayAvailableArtwork(respectingCooldown: true)
        }
    }

    func close() {
        isClosed = true
        cancelAuthentication()
        cancelWork()
        activity = .idle
        preview.stopAnimation()
        NotificationCenter.default.removeObserver(self)
        observing = false
    }

    func reloadSettings() {
        // Importing settings supersedes browser and token-exchange work too.
        // Invalidate before cancel: a session can deliver its callback inline.
        cancelAuthentication()
        cancelWork()
        preferences.reload()
        copyFromPreferences()
        hasPlaylistCatalog = false
        playlistLoadedAt = nil
        playlistRetryAfter = nil
        retainSavedPlaylist()
        preview.fetchData()
    }

    func selectService(_ requested: Int) {
        guard !locked else { return }
        rememberedModes[service] = mode
        selectMode(rememberedModes[requested] ?? requested)
    }

    func selectMode(_ requested: Int) {
        guard !locked, let source = ArtworkSource(rawValue: requested), source.isSupported else { return }
        let currentSource = preferences.selectedSourceIdentifier()
        if requested == mode, activeSource == currentSource, busy || sourceTask != nil { return }
        cancelWork()
        mode = requested
        rememberedModes[service] = mode
        applyDraft()
        scheduleSelection()
    }

    func selectPlaylist(_ requested: String) {
        guard !locked else { return }
        cancelWork()
        mode = ArtworkSource.appleMusicPlaylist.rawValue
        playlistID = requested
        applyDraft()
        scheduleSelection()
    }

    func selectAlbumLimit(_ requested: Int) {
        guard !locked else { return }
        cancelWork()
        albumLimit = requested
        applyDraft()
        scheduleSelection()
    }

    func lastfmChanged() {
        guard !locked else { return }
        applyDraft()
        if service == 0 {
            cancelWork()
            scheduleSelection()
        }
    }

    func renderSettingsChanged() {
        guard !locked else { return }
        applyDraft()
        preview.prepareLayout()
        NotificationCenter.default.post(name: .MusaicFMPreferencesDidChange,
                                        object: preferences, userInfo: ["reload": false])
    }

    func updateTransitionMask(_ mask: Int) {
        transitionMask = mask
        renderSettingsChanged()
    }

    func refresh() {
        guard !locked, !busy else { return }
        if service == 2, !spotifyConnected { connectSpotify(); return }
        cancelWork()
        applyDraft()
        if service == 6 {
            hasPlaylistCatalog = false
            playlistLoadedAt = nil
            playlistRetryAfter = nil
        }
        startRefresh(force: true, debounce: false)
    }

    func cancel() {
        cancelWork()
        status = String(localized: "Refresh cancelled. Saved artwork is unchanged.")
    }

    func save() {
        guard !locked, !busy, !(service == 2 && !spotifyConnected), !isClosed else { return }
        cancelWork()
        applyDraft()
        activity = .saving
        let operation = generation
        sourceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let source = self.preferences.selectedSourceIdentifier() ?? ""
                let fresh = self.preferences.freshArtwork(forSourceIdentifier: source, now: Date())
                if let fresh {
                    self.pendingArtworks = fresh
                } else if let artwork = self.preferences.artworks, !artwork.isEmpty,
                          self.preferences.artworkSourceIdentifier == source {
                    self.pendingArtworks = artwork
                } else {
                    try await self.loadArtwork(force: false, operation: operation)
                }
                try self.requireCurrent(operation)
                self.preferences.artworks = self.pendingArtworks ?? []
                self.preferences.artworkSourceIdentifier = self.preferences.selectedSourceIdentifier()
                try self.preferences.save()
                self.activity = .idle
                self.sourceTask = nil
                DistributedNotificationCenter.default().postNotificationName(
                    .MusaicFMPreferencesDidChange, object: nil)
                self.status = String(localized: "Settings saved.")
                self.onSaved?()
            } catch {
                self.finish(error: error, operation: operation)
            }
        }
    }

    func editLastfmKey() {
        guard !locked, let window else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Last.fm API Key")
        alert.informativeText = String(localized: "Some Last.fm methods require the API key owner to have Pro. Enter your own eligible key, or leave this blank to use the bundled key. Your key stays in Keychain.")
        alert.addButton(withTitle: String(localized: "Save API Key"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = preferences.lastfmAPIKey ?? ""
        field.placeholderString = String(localized: "Paste your Last.fm API key")
        alert.accessoryView = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed, response == .alertFirstButtonReturn else { return }
                do {
                    try self.preferences.saveLastfmAPIKey(field.stringValue)
                    if self.service == 0 { self.cancelWork(); self.startRefresh(force: true, debounce: false) }
                } catch { self.present(error) }
            }
        }
    }

    func connectSpotify() {
        guard !locked, !spotifyConnected, !isClosed else { return }
        cancelWork()
        do {
            let state = try SpotifyPKCE.randomVerifier()
            let verifier = try SpotifyPKCE.randomVerifier()
            let challenge = SpotifyPKCE.challenge(for: verifier)
            guard let redirect = URL(string: spotifyRedirectUrl),
                  let authorization = Factory.spotifyAuthentication(withChallenge: challenge, state: state)?.url else {
                throw NSError(domain: "com.obrhoff.MusaicFM.Auth", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: String(localized: "Could not open Spotify sign-in. Please try again.")])
            }
            activity = .authenticating
            authenticationState = state
            codeVerifier = verifier
            authenticationGeneration += 1
            let attempt = authenticationGeneration
            let session = authenticationFactory(authorization, redirect.scheme) { [weak self] url, error in
                self?.completeAuthentication(url: url, error: error, redirect: redirect, attempt: attempt)
            }
            authenticationSession = session
            session.presentationContextProvider = self
            if !session.start() {
                endAuthentication()
                throw NSError(domain: "com.obrhoff.MusaicFM.Auth", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: String(localized: "Could not open Spotify sign-in. Please try again.")])
            }
        } catch { present(error) }
    }

    func disconnectSpotify() {
        guard !locked, !isClosed else { return }
        cancelWork()
        manager.cancelAllRequests()
        preferences.clear()
        do { try preferences.save() } catch { present(error) }
        copyFromPreferences()
        preview.fetchData()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? NSWindow()
    }

    /// A typed copy is validated before it touches legacy persistence or providers.
    var draft: ArtworkSettings {
        var settings = ArtworkSettings()
        settings.mode = ArtworkSource(rawValue: mode) ?? .lastfmUser
        settings.lastfmUser = lastfmUser
        settings.lastfmTag = lastfmTag
        settings.lastfmWeekly = lastfmPeriod
        settings.appleMusicPlaylistID = playlistID
        settings.appleMusicPlaylistName = playlists.first { $0.id == playlistID }?.name ?? preferences.appleMusicPlaylistName ?? ""
        settings.appleMusicLibraryID = preferences.appleMusicLibraryID ?? ""
        settings.appleMusicLimit = albumLimit
        settings.rows = rows
        settings.delays = delay
        settings.artworkChangesMinimum = changesMinimum
        settings.artworkChangesMaximum = changesMaximum
        settings.artworkTransitionStyles = ArtworkTransitions(rawValue: transitionMask)
        settings.validate()
        return settings
    }

    private func applyDraft() {
        let settings = draft
        preferences.mode = PreferencesMode(rawValue: UInt(settings.mode.rawValue)) ?? .lastFmUser
        preferences.lastfmUser = settings.lastfmUser
        preferences.lastfmTag = settings.lastfmTag
        preferences.lastfmWeekly = settings.lastfmWeekly
        preferences.appleMusicPlaylistID = settings.appleMusicPlaylistID
        preferences.appleMusicPlaylistName = settings.appleMusicPlaylistName
        preferences.appleMusicLimit = settings.appleMusicLimit
        preferences.rows = settings.rows
        preferences.delays = settings.delays
        preferences.artworkChangesMinimum = settings.artworkChangesMinimum
        preferences.artworkChangesMaximum = settings.artworkChangesMaximum
        preferences.artworkTransitionStyles = UInt(settings.artworkTransitionStyles.rawValue)
        copyFromPreferences()
    }

    private func copyFromPreferences() {
        mode = Int(preferences.mode.rawValue)
        lastfmUser = preferences.lastfmUser ?? ""
        lastfmTag = preferences.lastfmTag ?? ""
        lastfmPeriod = preferences.lastfmWeekly
        playlistID = preferences.appleMusicPlaylistID ?? ""
        albumLimit = preferences.appleMusicLimit
        rows = preferences.rows
        delay = preferences.delays
        changesMinimum = preferences.artworkChangesMinimum
        changesMaximum = preferences.artworkChangesMaximum
        transitionMask = Int(preferences.artworkTransitionStyles)
        spotifyConnected = !(preferences.spotifyToken ?? "").isEmpty
        rememberedModes[service] = mode
    }

    private func scheduleSelection() {
        guard !isClosed else { return }
        if displayAvailableArtwork(respectingCooldown: true) { return }
        startRefresh(force: false, debounce: true)
    }

    private func displayAvailableArtwork(respectingCooldown: Bool) -> Bool {
        let source = preferences.selectedSourceIdentifier() ?? ""
        if let fresh = preferences.freshArtwork(forSourceIdentifier: source, now: Date()) {
            preferences.artworks = fresh
            preferences.artworkSourceIdentifier = source
            preview.displayCachedArtwork(fresh)
            activity = .idle
            activeSource = nil
            let minutes = max(0, Int(-(preferences.artworkLastSuccess(forSourceIdentifier: source)?.timeIntervalSinceNow ?? 0) / 60))
            status = minutes < 1 ? String(localized: "Saved artwork · updated just now") :
                String(localized: "Saved artwork · updated \(minutes) min ago")
            return true
        }
        if let cached = preferences.cachedArtwork(forSourceIdentifier: source) {
            preferences.artworks = cached
            preferences.artworkSourceIdentifier = source
            preview.displayCachedArtwork(cached)
        }
        if respectingCooldown, preferences.retryAfter(forSourceIdentifier: source, now: Date()) != nil {
            status = String(localized: "The last refresh failed. Try Refresh Artwork again, or wait a minute.")
            return true
        }
        return false
    }

    private func startRefresh(force: Bool, debounce: Bool) {
        guard !isClosed else { return }
        if service == 2, !spotifyConnected {
            status = String(localized: "Connect Spotify to load your album artwork.")
            return
        }
        let operation = generation
        activeSource = preferences.selectedSourceIdentifier()
        activity = .refreshing
        status = String(localized: "Preparing artwork…")
        sourceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                if debounce { try await Task.sleep(for: .milliseconds(300)) }
                try self.requireCurrent(operation)
                if !force, self.displayAvailableArtwork(respectingCooldown: true) {
                    self.sourceTask = nil
                    return
                }
                if self.service == 6, force || self.mode == ArtworkSource.appleMusicPlaylist.rawValue {
                    try await self.loadPlaylists(force: force, operation: operation)
                }
                try self.requireCurrent(operation)
                if self.mode == ArtworkSource.appleMusicPlaylist.rawValue, self.playlistID.isEmpty {
                    self.activity = .idle
                    self.sourceTask = nil
                    self.status = String(localized: "Choose a playlist to load its album artwork.")
                    return
                }
                self.activity = .refreshing
                try await self.loadArtwork(force: force, operation: operation)
                try self.requireCurrent(operation)
                self.activity = .idle
                self.activeSource = nil
                self.sourceTask = nil
                let count = self.pendingArtworks?.count ?? 0
                self.status = count > 0 ? String(localized: "\(count) albums ready.") :
                    String(localized: "No album artwork was found for this source.")
            } catch { self.finish(error: error, operation: operation) }
        }
    }

    private func loadArtwork(force: Bool, operation: Int) async throws {
        try requireCurrent(operation)
        pendingArtworks = nil
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                preview.refreshArtwork(completion: { [weak self] artwork, error in
                    // The adapter explicitly delivers every terminal callback on the main queue.
                    MainActor.assumeIsolated {
                        guard let self, !self.isClosed, self.generation == operation else {
                            continuation.resume(throwing: CancellationError()); return
                        }
                        if let error { continuation.resume(throwing: error); return }
                        self.pendingArtworks = artwork ?? []
                        continuation.resume()
                    }
                }, forceReload: force)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.generation == operation else { return }
                self.preview.cancelArtworkRefresh()
            }
        }
    }

    private var catalogIsFresh: Bool {
        hasPlaylistCatalog && playlistLoadedAt.map { Date().timeIntervalSince($0) < 15 * 60 } == true &&
        (playlistLibraryID ?? "") == (preferences.appleMusicLibraryID ?? "")
    }

    private func loadPlaylists(force: Bool, operation: Int) async throws {
        if !force, catalogIsFresh { return }
        if !force, let retry = playlistRetryAfter, retry > Date() {
            throw NSError(domain: "com.obrhoff.MusaicFM.AppleMusicLibrary", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "Music playlists could not be read. Try Refresh Artwork again, or wait a minute.")])
        }
        activity = .readingPlaylists
        status = String(localized: "Reading playlists from Music…")
        let provider = musicProviderFactory(preferences)
        playlistProvider = provider
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                provider.loadPlaylists { [weak self] records, error in
                    // Copy the scripting adapter's dictionaries into Sendable
                    // values before entering the actor-isolated UI state.
                    var seen = Set<String>()
                    let playlists: [MusaicPlaylist] = (records ?? []).compactMap { record in
                        guard let id = record["id"] as? String, !id.isEmpty,
                              let name = record["name"] as? String, seen.insert(id).inserted else { return nil }
                        return MusaicPlaylist(id: id, name: name)
                    }
                    MainActor.assumeIsolated {
                        guard let self, !self.isClosed, self.generation == operation else {
                            continuation.resume(throwing: CancellationError()); return
                        }
                        let libraryIdentifier = self.playlistProvider?.libraryIdentifier
                        self.playlistProvider = nil
                        if let error {
                            if !self.isCancellation(error) { self.playlistRetryAfter = Date().addingTimeInterval(60) }
                            continuation.resume(throwing: error); return
                        }
                        self.playlists = playlists
                        self.hasPlaylistCatalog = true
                        self.playlistLoadedAt = Date()
                        self.playlistRetryAfter = nil
                        self.playlistLibraryID = libraryIdentifier ?? self.preferences.appleMusicLibraryID
                        self.retainSavedPlaylist()
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.generation == operation else { return }
                self.playlistProvider?.cancel()
            }
        }
    }

    private func retainSavedPlaylist() {
        guard !playlistID.isEmpty, !playlists.contains(where: { $0.id == playlistID }) else { return }
        let name = preferences.appleMusicPlaylistName ?? ""
        playlists.append(MusaicPlaylist(id: playlistID, name: name.isEmpty ? String(localized: "Saved playlist") : name))
    }

    private func cancelWork() {
        // Invalidate first: the legacy adapter may invoke cancellation synchronously.
        generation += 1
        let previous = sourceTask
        sourceTask = nil
        previous?.cancel()
        playlistProvider?.cancel()
        playlistProvider = nil
        preview.cancelArtworkRefresh()
        pendingArtworks = nil
        activeSource = nil
        progressCompleted = 0
        progressTotal = 0
        if !authenticationInProgress { activity = .idle }
    }

    private func requireCurrent(_ operation: Int) throws {
        try Task.checkCancellation()
        guard !isClosed, generation == operation else { throw CancellationError() }
    }

    private func finish(error: any Error, operation: Int) {
        guard !isClosed, generation == operation else { return }
        activity = .idle
        activeSource = nil
        sourceTask = nil
        if isCancellation(error) { status = String(localized: "Refresh cancelled. Saved artwork is unchanged.") }
        else { present(error) }
    }

    private func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) ||
            (nsError.domain == "com.obrhoff.MusaicFM.AppleMusicLibrary" && nsError.code == 5)
    }

    private func present(_ error: any Error) {
        status = error.localizedDescription
        onError?(error)
    }

    private func completeAuthentication(url: URL?, error: (any Error)?, redirect: URL, attempt: Int) {
        guard !isClosed, authenticationInProgress, authenticationGeneration == attempt else { return }
        authenticationSession = nil
        if let error {
            endAuthentication()
            let nsError = error as NSError
            if nsError.domain != ASWebAuthenticationSessionError.errorDomain || nsError.code != ASWebAuthenticationSessionError.canceledLogin.rawValue {
                present(error)
            }
            return
        }
        do {
            let code = try SpotifyCallbackValidator.validate(callbackURL: url, redirectURL: redirect,
                                                             expectedState: authenticationState ?? "")
            guard let verifier = codeVerifier else { throw CancellationError() }
            authenticationState = nil
            codeVerifier = nil
            manager.performSpotifyToken(code, codeVerifier: verifier, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isClosed, self.authenticationGeneration == attempt, self.authenticationInProgress else { return }
                    self.endAuthentication()
                    self.copyFromPreferences()
                    self.selectService(2)
                }
            }, andFailure: { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self, !self.isClosed, self.authenticationGeneration == attempt else { return }
                    self.endAuthentication()
                    self.present(error ?? NSError(domain: "com.obrhoff.MusaicFM.Auth", code: 2))
                }
            })
        } catch {
            endAuthentication()
            present(error)
        }
    }

    private func endAuthentication() {
        activity = .idle
        authenticationSession = nil
        authenticationState = nil
        codeVerifier = nil
    }

    private func cancelAuthentication() {
        authenticationGeneration += 1
        let previous = authenticationSession
        authenticationSession = nil
        authenticationState = nil
        codeVerifier = nil
        if authenticationInProgress { activity = .idle }
        previous?.cancel()
        manager.cancelAllRequests()
    }

    private func observe() {
        guard !observing else { return }
        observing = true
        NotificationCenter.default.addObserver(self, selector: #selector(progressChanged(_:)),
            name: .MusaicFMArtworkRefreshProgress, object: preview)
        NotificationCenter.default.addObserver(self, selector: #selector(credentialsChanged(_:)),
            name: .MusaicFMSpotifyCredentialsDidChange, object: preferences)
    }

    @objc private func credentialsChanged(_ notification: Notification) {
        spotifyConnected = !(preferences.spotifyToken ?? "").isEmpty
    }

    @objc private func progressChanged(_ notification: Notification) {
        guard !isClosed, !authenticationInProgress, let info = notification.userInfo,
              let eventGeneration = info["generation"] as? NSNumber,
              eventGeneration.intValue >= progressGeneration else { return }
        progressGeneration = eventGeneration.intValue
        let finished = (info["finished"] as? NSNumber)?.boolValue ?? false
        progressCompleted = (info["completed"] as? NSNumber)?.intValue ?? 0
        progressTotal = (info["total"] as? NSNumber)?.intValue ?? 0
        if !finished {
            if !saving { activity = .refreshing }
            status = service == 6 ? (progressTotal > 0 ?
                String(localized: "Reading artwork: \(progressCompleted) of \(progressTotal) albums…") :
                String(localized: "Reading your Music library…")) : String(localized: "Refreshing album artwork…")
        } else if sourceTask == nil {
            activity = .idle
            activeSource = nil
            if let error = info["error"] as? NSError { status = error.localizedDescription }
            else if (info["cancelled"] as? NSNumber)?.boolValue == true {
                status = String(localized: "Refresh cancelled. Saved artwork is unchanged.")
            } else {
                let count = preferences.artworks?.count ?? 0
                status = count > 0 ? String(localized: "\(count) albums ready.") : String(localized: "No artwork was found for this source.")
            }
        }
    }
}
