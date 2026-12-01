import AppKit
import AuthenticationServices
import Foundation
import MusaicCore
import SwiftUI

private final class NetworkLedger: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.lock(); count += 1; lock.unlock() }
    var requests: Int { lock.lock(); defer { lock.unlock() }; return count }
}

private final class BlockedNetwork: URLProtocol, @unchecked Sendable {
    static let ledger = NetworkLedger()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.ledger.record()
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@MainActor
private final class HeldArtwork {
    let source: String
    let forced: Bool
    let completion: ([Any]?, (any Error)?) -> Void
    var cancelled = false
    var finished = false
    init(source: String, forced: Bool, completion: @escaping ([Any]?, (any Error)?) -> Void) {
        self.source = source; self.forced = forced; self.completion = completion
    }
}

/// Uses the real AppKit collection view and image loader for cached artwork;
/// metadata fetches are held here so no provider or Music scripting can run.
@MainActor
private final class FixturePreview: MusaicFMView {
    var operations: [HeldArtwork] = []
    var starts = 0
    var stops = 0
    var autonomousFetches = 0
    var synchronouslyCancel = true

    override func startAnimation() { starts += 1; super.startAnimation() }
    override func stopAnimation() { stops += 1; cancelArtworkRefresh(); super.stopAnimation() }
    override func fetchData() { autonomousFetches += 1 }
    override var artworkRefreshInProgress: Bool { operations.contains { !$0.finished && !$0.cancelled } }
    override var artworkRefreshSourceIdentifier: String! {
        operations.last { !$0.finished && !$0.cancelled }?.source
    }
    override func refreshArtwork(completion: (([Any]?, (any Error)?) -> Void)!, forceReload: Bool) {
        guard let completion else { return }
        operations.append(HeldArtwork(source: MusaicSharedPreferences().selectedSourceIdentifier() ?? "",
                                      forced: forceReload, completion: completion))
    }
    override func cancelArtworkRefresh() {
        super.cancelArtworkRefresh()
        for operation in operations where !operation.finished && !operation.cancelled {
            operation.cancelled = true
            if synchronouslyCancel {
                operation.finished = true
                operation.completion(nil, URLError(.cancelled))
            }
        }
    }
    func deliver(_ operation: HeldArtwork, artwork: [Artwork], error: (any Error)? = nil) {
        guard !operation.finished else { return }
        operation.finished = true
        if !operation.cancelled && error == nil {
            let preferences = MusaicSharedPreferences()
            preferences.artworks = artwork
            preferences.artworkSourceIdentifier = operation.source
            preferences.noteArtworkSuccess(artwork, forSourceIdentifier: operation.source, at: Date())
        }
        operation.completion(artwork, error)
    }
}

@MainActor
private final class FixtureAuthentication: MusaicAuthenticationSession {
    weak var presentationContextProvider: (any ASWebAuthenticationPresentationContextProviding)?
    let url: URL
    let completion: @MainActor @Sendable (URL?, (any Error)?) -> Void
    var started = false
    var cancelled = false
    var onCancel: (() -> Void)?
    init(url: URL, completion: @escaping @MainActor @Sendable (URL?, (any Error)?) -> Void) {
        self.url = url; self.completion = completion
    }
    func start() -> Bool { started = true; return true }
    func cancel() { cancelled = true; onCancel?() }
}

private final class FixtureManager: Manager {
    var tokenExchanges = 0
    var cancellations = 0
    var heldTokenSuccess: (() -> Void)?
    override func performSpotifyToken(_ code: String!, codeVerifier: String!,
        completionHandler: (() -> Void)!, andFailure failure: (((any Error)?) -> Void)!) {
        precondition(Thread.isMainThread, "The fixture manager is main-thread confined")
        tokenExchanges += 1
        heldTokenSuccess = completionHandler
    }
    override func cancelAllRequests() {
        precondition(Thread.isMainThread, "The fixture manager is main-thread confined")
        cancellations += 1
    }
}

/// The designated library initializer receives this inert source, so even
/// constructing the fixture never creates the production Music scripting source.
private final class FixtureMusicDataSource: NSObject, AppleMusicLibraryDataSource {
    func libraryIdentifier() throws -> String { "FIXTURE-LIBRARY" }
    func playlists() throws -> [[AnyHashable: Any]] { [] }
    func tracks(forPlaylistIdentifier identifier: String?) throws -> [[AnyHashable: Any]] { [] }
    func artworkData(forTrackIdentifier identifier: String) throws -> Data {
        throw NSError(domain: "MusaicFixture", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Artwork reads are injected by the fixture renderer."])
    }
}

private final class FixtureMusicLibrary: AppleMusicLibrary {
    var completion: (@Sendable ([[AnyHashable: Any]]?, (any Error)?) -> Void)?
    var cancelled = false
    var finished = false
    var synchronouslyCancel = true
    override var libraryIdentifier: String? { "FIXTURE-LIBRARY" }
    override func loadPlaylists(completion: @escaping @Sendable ([[AnyHashable: Any]]?, (any Error)?) -> Void) {
        precondition(Thread.isMainThread, "Playlist fixtures are main-thread confined")
        self.completion = completion
    }
    override func cancel() {
        precondition(Thread.isMainThread, "Playlist fixtures are main-thread confined")
        guard !finished else { return }
        cancelled = true
        if synchronouslyCancel { deliver(nil, error: URLError(.cancelled)) }
    }
    func deliver(_ records: [[AnyHashable: Any]]?, error: (any Error)? = nil) {
        precondition(Thread.isMainThread, "Playlist fixtures are main-thread confined")
        guard !finished else { return }
        finished = true
        completion?(records, error)
    }
}

@MainActor
private final class Checks {
    var assertions = 0
    var failures = 0
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        if condition() { print("PASS \(message)") }
        else { failures += 1; print("FAIL \(message)") }
    }
}

@main
private struct SwiftCompanionTests {
    @MainActor
    static func main() async throws {
        guard CommandLine.arguments.count == 3,
              let isolated = ProcessInfo.processInfo.environment["MUSAICFM_SETTINGS_ROOT"],
              isolated == CommandLine.arguments[1], isolated.hasPrefix("/") else {
            fatalError("Run through swift-companion-tests.sh with isolated DEBUG storage")
        }
        let root = URL(fileURLWithPath: isolated, isDirectory: true)
        let evidence = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let checks = Checks()
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let preferences = MusaicSharedPreferences()
        preferences.mode = .lastFmUser
        preferences.lastfmUser = "fixture-user"
        preferences.lastfmTag = "fixture-tag"
        preferences.spotifyToken = "fixture-access-token"
        preferences.spotifyRefresh = "fixture-refresh-token"
        preferences.spotifyUsesPKCE = true
        preferences.rows = 4; preferences.delays = 6
        preferences.appleMusicPlaylistID = "FIXTURE-PLAYLIST"
        preferences.appleMusicPlaylistName = "Fixture playlist"
        preferences.appleMusicLibraryID = "FIXTURE-LIBRARY"
        let artworks = try makeArtwork()
        let initialSource = preferences.selectedSourceIdentifier() ?? ""
        let originalSuccess = Date().addingTimeInterval(-120)
        preferences.noteArtworkSuccess(artworks, forSourceIdentifier: initialSource, at: originalSuccess)
        preferences.artworks = artworks
        preferences.artworkSourceIdentifier = initialSource
        try preferences.save()

        let preview = FixturePreview(frame: NSRect(x: 0, y: 0, width: 640, height: 500), isPreview: true)!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BlockedNetwork.self]
        let manager = FixtureManager(session: URLSession(configuration: configuration), preferences: preferences)!
        var musicFactoryCalls = 0
        var musicLibraries: [FixtureMusicLibrary] = []
        var authentication: FixtureAuthentication?
        let model = MusaicSettingsModel(preferences: preferences, preview: preview, manager: manager,
            musicProviderFactory: { settings in
                musicFactoryCalls += 1
                let library = FixtureMusicLibrary(preferences: settings, source: FixtureMusicDataSource(),
                                                 artworkStore: AppleMusicArtworkStore())
                musicLibraries.append(library)
                return library
            }, authenticationFactory: { url, _, completion in
                let session = FixtureAuthentication(url: url, completion: completion)
                authentication = session
                return session
            })
        checks.check(preview.starts == 0 && preview.operations.isEmpty, "Injected model initialization starts no renderer, provider or authentication")
        let controller = MusaicSwiftSettingsController(model: model)
        controller.showWindow(nil)
        guard let window = controller.window else { fatalError("Missing SwiftUI settings window") }
        window.title = "MusaicFM SwiftUI — labelled local fixture artwork"
        var errors: [String] = []
        model.onError = { errors.append($0.localizedDescription) }
        await settle()
        checks.check(window.contentView is NSHostingView<MusaicSettingsView>, "Production controller hosts the actual SwiftUI settings view")
        checks.check(preview.starts >= 1 && preview.operations.isEmpty && !model.busy, "Opening a fresh source reuses cached artwork without a provider read")
        checks.check(preferences.artworkLastSuccess(forSourceIdentifier: initialSource) == originalSuccess, "Opening cached artwork preserves the provider success timestamp")
        checks.check(preview.superview != nil && preview.bounds.width > 0 && preview.bounds.height > 0, "SwiftUI embeds the real AppKit artwork preview")
        checks.check((preview.value(forKey: "totalItems") as? [Any])?.count == artworks.count &&
                     (preview.value(forKey: "emptyLabel") as? NSTextField)?.isHidden == true,
                     "The hosted AppKit preview receives the cached artwork and hides its empty-state label")

        for size in [NSSize(width: 1000, height: 730), NSSize(width: 920, height: 700)] {
            window.setContentSize(size)
            window.contentView?.layoutSubtreeIfNeeded()
            await settle()
            let frame = preview.convert(preview.bounds, to: window.contentView)
            checks.check(preview.bounds.width > 200 && preview.bounds.height > 200 && window.contentView!.bounds.contains(frame),
                         "Artwork preview fits the hosted settings window at \(Int(size.width))×\(Int(size.height))")
        }
        try snapshot(window.contentView!, to: evidence.appendingPathComponent("swiftui-fixture-settings.png"))

        for raw in [0, 1, 2, 3, 4, 6, 7, 8, 9, 10, 11] {
            preferences.mode = PreferencesMode(rawValue: UInt(raw))!
            let source = preferences.selectedSourceIdentifier() ?? ""
            preferences.noteArtworkSuccess(artworks, forSourceIdentifier: source, at: Date())
            model.selectMode(raw)
            checks.check(model.mode == raw && preferences.mode.rawValue == UInt(raw), "Source mode \(raw) retains its installed numeric identity")
        }
        let beforeReservedMode = model.mode
        model.selectMode(5)
        checks.check(model.mode == beforeReservedMode, "Reserved legacy mode 5 is unavailable in the Swift UI")

        // Exercise the migrated Music orchestration separately from the retained
        // Objective-C adapter tests. Catalog callbacks and artwork reads remain
        // under fixture control while the real observable model owns the tasks.
        model.selectMode(9)
        let beforeMusicCatalog = try Data(contentsOf: Preferences.sharedSnapshotURL()!)
        model.refresh()
        await settle()
        guard let firstCatalog = musicLibraries.last else { fatalError("Missing forced playlist catalog") }
        checks.check(model.busy && musicFactoryCalls == 1 && preview.operations.isEmpty,
                     "Forced Music refresh waits for the injected playlist catalog before reading artwork")
        firstCatalog.deliver([
            ["id": "CATALOG-A", "name": "First fixture playlist"],
            ["id": "CATALOG-A", "name": "Duplicate fixture playlist"],
            ["id": "CATALOG-B", "name": "Second fixture playlist"],
            ["id": "", "name": "Invalid empty identity"],
            ["id": "MISSING-NAME"]
        ])
        await settle()
        checks.check(model.hasPlaylistCatalog && model.playlists.map(\.id) == ["CATALOG-A", "CATALOG-B", "FIXTURE-PLAYLIST"] &&
                     model.playlists.first?.name == "First fixture playlist",
                     "Music catalog becomes typed, deduplicated playlists and rejects malformed records")
        checks.check(model.playlistID == "FIXTURE-PLAYLIST" && model.playlists.last?.name == "Fixture playlist",
                     "A saved playlist missing from the new catalog retains its identifier and display name")
        guard let firstMusicArtwork = preview.operations.last else { fatalError("Catalog did not start artwork read") }
        checks.check(firstMusicArtwork.forced && firstMusicArtwork.source.contains(":9:FIXTURE-LIBRARY:FIXTURE-PLAYLIST:"),
                     "Catalog completion starts a forced artwork read for the exact selected Music source")
        preview.deliver(firstMusicArtwork, artwork: artworks)
        await settle()
        checks.check(!model.busy && (try? Data(contentsOf: Preferences.sharedSnapshotURL()!)) == beforeMusicCatalog,
                     "Refreshing Music prepares artwork without publishing unfinished settings")

        model.selectPlaylist("CATALOG-B")
        await settle(milliseconds: 400)
        guard let selectedPlaylistArtwork = preview.operations.last else { fatalError("Missing selected playlist artwork") }
        checks.check(musicFactoryCalls == 1 && preferences.appleMusicPlaylistID == "CATALOG-B" &&
                     preferences.appleMusicPlaylistName == "Second fixture playlist" && selectedPlaylistArtwork.source.contains(":CATALOG-B:"),
                     "Changing Music playlists reuses the fresh catalog and keeps persistent identity with its display name")
        preview.deliver(selectedPlaylistArtwork, artwork: artworks)
        await settle()
        model.selectAlbumLimit(250)
        await settle(milliseconds: 400)
        guard let limitedMusicArtwork = preview.operations.last else { fatalError("Missing limited Music artwork") }
        checks.check(musicFactoryCalls == 1 && preferences.appleMusicLimit == 250 &&
                     limitedMusicArtwork !== selectedPlaylistArtwork && limitedMusicArtwork.source.hasSuffix(":250"),
                     "Changing the Music album limit starts one source-specific read while reusing the fresh catalog")
        preview.deliver(limitedMusicArtwork, artwork: Array(artworks.prefix(2)))
        await settle()

        model.refresh()
        await settle()
        guard let failedCatalog = musicLibraries.last, failedCatalog !== firstCatalog else { fatalError("Missing catalog failure fixture") }
        let errorsBeforeCatalog = errors.count
        let artworkReadsBeforeCatalogFailure = preview.operations.count
        failedCatalog.deliver(nil, error: NSError(domain: "MusaicFixture", code: 42,
            userInfo: [NSLocalizedDescriptionKey: "Fixture playlist catalog unavailable."]))
        await settle()
        checks.check(!model.busy && !model.hasPlaylistCatalog && errors.count == errorsBeforeCatalog + 1 &&
                     preview.operations.count == artworkReadsBeforeCatalogFailure,
                     "Music catalog failure reports the error and stops before artwork fetching")
        let factoriesBeforeCooldown = musicFactoryCalls
        model.selectAlbumLimit(251)
        await settle(milliseconds: 400)
        checks.check(!model.busy && musicFactoryCalls == factoriesBeforeCooldown &&
                     preview.operations.count == artworkReadsBeforeCatalogFailure,
                     "Automatic Music selection respects the failed-catalog retry cooldown")
        model.refresh()
        await settle()
        guard let retriedCatalog = musicLibraries.last, retriedCatalog !== failedCatalog else { fatalError("Missing explicit catalog retry") }
        checks.check(model.busy && musicFactoryCalls == factoriesBeforeCooldown + 1,
                     "Explicit Music Refresh bypasses the failed-catalog cooldown")
        retriedCatalog.deliver([["id": "CATALOG-A", "name": "First fixture playlist"]])
        await settle()
        checks.check(model.hasPlaylistCatalog && model.playlistID == "CATALOG-B" &&
                     model.playlists.contains { $0.id == "CATALOG-B" && $0.name == "Second fixture playlist" },
                     "Successful catalog retry preserves a selected playlist absent from discovery")
        guard let retriedArtwork = preview.operations.last else { fatalError("Missing retry artwork") }
        preview.deliver(retriedArtwork, artwork: artworks)
        await settle()

        model.refresh()
        await settle()
        guard let obsoleteCatalog = musicLibraries.last, obsoleteCatalog !== retriedCatalog else { fatalError("Missing cancellable catalog") }
        obsoleteCatalog.synchronouslyCancel = false
        let beforeLateCatalog = try Data(contentsOf: Preferences.sharedSnapshotURL()!)
        model.selectMode(6)
        await settle(milliseconds: 400)
        checks.check(obsoleteCatalog.cancelled && model.mode == 6 && preferences.mode.rawValue == 6,
                     "Changing Music source cancels pending playlist discovery before applying the new selection")
        obsoleteCatalog.deliver([["id": "OBSOLETE-CATALOG", "name": "Obsolete fixture playlist"]])
        await settle()
        checks.check(model.mode == 6 && !model.playlists.contains { $0.id == "OBSOLETE-CATALOG" } &&
                     (try? Data(contentsOf: Preferences.sharedSnapshotURL()!)) == beforeLateCatalog,
                     "Late cancelled playlist discovery cannot replace the new source, catalog or saved snapshot")
        if let pending = preview.operations.last, !pending.finished && !pending.cancelled {
            preview.deliver(pending, artwork: artworks)
            await settle()
        }

        // A cancelled adapter may deliver its one terminal callback later. The
        // model must reject it after a source change and leave the snapshot alone.
        model.selectMode(0)
        model.lastfmUser = "fixture-cold-source-a"
        model.lastfmChanged()
        await settle(milliseconds: 400)
        guard let obsolete = preview.operations.last else { fatalError("Missing cold-source request") }
        let beforeLate = try Data(contentsOf: Preferences.sharedSnapshotURL()!)
        preview.synchronouslyCancel = false
        model.lastfmUser = "fixture-cold-source-b"
        model.lastfmChanged()
        await settle(milliseconds: 400)
        guard let current = preview.operations.last, current !== obsolete else { fatalError("Missing replacement request") }
        checks.check(obsolete.cancelled && model.busy, "Changing a cold source cancels its request and starts the replacement")
        preview.deliver(obsolete, artwork: Array(artworks.prefix(1)))
        await settle()
        checks.check(model.busy && preferences.lastfmUser == "fixture-cold-source-b" && (try? Data(contentsOf: Preferences.sharedSnapshotURL()!)) == beforeLate,
                     "Late cancelled artwork cannot publish a snapshot or finish the newer request")
        preview.deliver(current, artwork: artworks)
        await settle()
        checks.check(!model.busy && preferences.artworkSourceIdentifier == preferences.selectedSourceIdentifier(), "Only the selected source's successful artwork becomes ready")
        preview.synchronouslyCancel = true

        let ownedSource = preferences.selectedSourceIdentifier() ?? ""
        let staleSuccess = Date().addingTimeInterval(-20 * 60)
        preferences.noteArtworkSuccess(artworks, forSourceIdentifier: ownedSource, at: staleSuccess)
        let fetchesBeforeSave = preview.operations.count
        model.rows = 5; model.delay = 2; model.changesMinimum = 5; model.changesMaximum = 10
        model.updateTransitionMask(2)
        model.save()
        await settle()
        let saved = try readSnapshot()
        checks.check(preview.operations.count == fetchesBeforeSave && !window.isVisible, "Saving owned offline artwork closes the SwiftUI window without a new provider read")
        checks.check((saved["rows"] as? Int) == 5 && (saved["delays"] as? Int) == 2 && (saved["artworkTransitionStyles"] as? Int) == 2,
                     "Swift controls persist rows, timing and transition selection in the existing snapshot")
        checks.check(preferences.artworkLastSuccess(forSourceIdentifier: ownedSource) == staleSuccess, "A presentation-only save does not make old provider data fresh")
        checks.check(!containsCredentialKeys(saved), "The SwiftUI save keeps credentials out of the screensaver snapshot")
        let attributes = try FileManager.default.attributesOfItem(atPath: Preferences.sharedSnapshotURL()!.path)
        checks.check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "Saved snapshot retains private 0600 permissions")

        controller.showWindow(nil)
        model.onError = { errors.append($0.localizedDescription) }
        await settle()
        checks.check(window.isVisible && !model.isClosed && model.rows == 5 && model.transitionMask == 2, "Reopening the same production controller reloads saved settings")

        let snapshotURL = Preferences.sharedSnapshotURL()!
        let backup = root.appendingPathComponent("snapshot-before-write-failure.plist")
        try FileManager.default.moveItem(at: snapshotURL, to: backup)
        try FileManager.default.createDirectory(at: snapshotURL, withIntermediateDirectories: false)
        let errorsBeforeSave = errors.count
        model.save()
        await settle()
        checks.check(errors.count == errorsBeforeSave + 1 && window.isVisible && !model.saving, "Persistence failure leaves settings open and reports an actionable error")
        try FileManager.default.removeItem(at: snapshotURL)
        try FileManager.default.moveItem(at: backup, to: snapshotURL)

        // Saving another source cannot publish the previous source's covers.
        model.selectMode(1)
        model.lastfmTag = "fixture-uncached-save"
        model.lastfmChanged()
        model.cancel()
        let beforeOwnedSave = try Data(contentsOf: snapshotURL)
        let beforeOwnedFetches = preview.operations.count
        model.save()
        await settle()
        checks.check(model.saving && preview.operations.count == beforeOwnedFetches + 1 && (try? Data(contentsOf: snapshotURL)) == beforeOwnedSave,
                     "Saving an uncached source waits for its own artwork instead of publishing older covers")
        guard let saveRequest = preview.operations.last else { fatalError("Missing save refresh") }
        preview.deliver(saveRequest, artwork: Array(artworks.prefix(2)))
        await settle()
        let sourceSaved = try readSnapshot()
        checks.check(!window.isVisible && (sourceSaved["mode"] as? Int) == 1 && (sourceSaved["artworks"] as? [Any])?.count == 2,
                     "The awaited source-owned artwork is published through the existing persistence boundary")

        controller.showWindow(nil)
        model.onError = { errors.append($0.localizedDescription) }
        let readsBeforeClosingSource = preview.operations.count
        model.selectMode(0)
        model.lastfmUser = "fixture-close-during-read"
        model.lastfmChanged()
        let closingSource = preferences.selectedSourceIdentifier() ?? ""
        // A fixed delay can resume before a debounced task that started late on
        // a busy main actor. Require this source's new active read, rather than
        // accidentally exercising an older completed operation from the ledger.
        let closingReadStarted = await waitForCondition {
            guard preview.operations.count > readsBeforeClosingSource, let operation = preview.operations.last else { return false }
            return operation.source == closingSource && !operation.finished && !operation.cancelled
        }
        guard closingReadStarted, let closingRequest = preview.operations.last else {
            fatalError("The new closing-source artwork read did not start before the fixture deadline")
        }
        preview.synchronouslyCancel = false
        let beforeClose = try Data(contentsOf: snapshotURL)
        window.close()
        preview.deliver(closingRequest, artwork: artworks)
        await settle()
        checks.check(model.isClosed && closingRequest.cancelled && (try? Data(contentsOf: snapshotURL)) == beforeClose,
                     "Closing the SwiftUI settings window rejects later artwork completions")

        controller.showWindow(nil)
        model.onError = { errors.append($0.localizedDescription) }
        preferences.clearSpotifyCredentials()
        try preferences.save()
        NotificationCenter.default.post(name: .MusaicFMSpotifyCredentialsDidChange, object: preferences)
        model.selectService(2)
        model.connectSpotify()
        guard let auth = authentication else { fatalError("Missing injected Spotify session") }
        checks.check(auth.started && model.authenticationInProgress && auth.presentationContextProvider === model,
                     "Spotify sign-in uses the injected system-session boundary and its presentation anchor")
        NotificationCenter.default.post(name: .MusaicFMArtworkRefreshProgress, object: preview,
            userInfo: ["generation": 999, "finished": false, "completed": 1, "total": 3])
        checks.check(model.authenticationInProgress && model.locked,
                     "Renderer progress cannot unlock controls during Spotify authentication")
        var invalidCallback = URLComponents(string: spotifyRedirectUrl)!
        invalidCallback.queryItems = [.init(name: "state", value: "wrong-fixture-state"), .init(name: "code", value: "fixture-code")]
        let errorsBeforeAuth = errors.count
        auth.completion(invalidCallback.url, nil)
        checks.check(!model.authenticationInProgress && errors.count == errorsBeforeAuth + 1 && manager.tokenExchanges == 0,
                     "Swift Spotify orchestration rejects an unverified callback without token exchange")

        // A completed browser can leave an exchange pending. Import/reload must
        // invalidate the pending success as well as a still-open browser session.
        model.connectSpotify()
        guard let exchangingAuth = authentication else { fatalError("Missing exchange fixture") }
        var exchangingURL = URLComponents(string: spotifyRedirectUrl)!
        let exchangingState = URLComponents(url: exchangingAuth.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
        exchangingURL.queryItems = [.init(name: "state", value: exchangingState), .init(name: "code", value: "fixture-held-code")]
        exchangingAuth.completion(exchangingURL.url, nil)
        checks.check(manager.tokenExchanges == 1 && model.authenticationInProgress && manager.heldTokenSuccess != nil,
                     "Verified Spotify callback reaches an intercepted token exchange")
        let heldSuccess = manager.heldTokenSuccess
        preferences.mode = .tag; preferences.lastfmTag = "fixture-imported-selection"
        try preferences.save()
        let importedSnapshot = try Data(contentsOf: snapshotURL)
        let cancellationsBeforeImport = manager.cancellations
        model.reloadSettings()
        heldSuccess?()
        checks.check(manager.cancellations > cancellationsBeforeImport && !model.locked && model.mode == 1 &&
                     preferences.lastfmTag == "fixture-imported-selection" && (preferences.spotifyToken ?? "").isEmpty &&
                     (try? Data(contentsOf: snapshotURL)) == importedSnapshot,
                     "Import/reload cancels pending token work and rejects its later success without replacing imported settings")

        model.connectSpotify()
        guard let reloadingAuth = authentication else { fatalError("Missing reload browser fixture") }
        var reloadingURL = URLComponents(string: spotifyRedirectUrl)!
        let reloadingState = URLComponents(url: reloadingAuth.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
        reloadingURL.queryItems = [.init(name: "state", value: reloadingState), .init(name: "code", value: "fixture-cancel-race-code")]
        reloadingAuth.onCancel = { reloadingAuth.completion(reloadingURL.url, nil) }
        let exchangesBeforeReload = manager.tokenExchanges
        model.reloadSettings()
        reloadingAuth.completion(reloadingURL.url, nil)
        checks.check(reloadingAuth.cancelled && !model.authenticationInProgress && !model.locked &&
                     manager.tokenExchanges == exchangesBeforeReload && model.mode == 1 && (preferences.spotifyToken ?? "").isEmpty,
                     "Reload invalidates authentication before synchronous cancellation callbacks and ignores later browser callbacks")

        model.connectSpotify()
        guard let closingAuth = authentication else { fatalError("Missing second injected Spotify session") }
        let authState = URLComponents(url: closingAuth.url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
        var lateCallback = URLComponents(string: spotifyRedirectUrl)!
        lateCallback.queryItems = [.init(name: "state", value: authState), .init(name: "code", value: "fixture-late-code")]
        window.close()
        closingAuth.completion(lateCallback.url, nil)
        checks.check(closingAuth.cancelled && !model.authenticationInProgress && (preferences.spotifyToken ?? "").isEmpty,
                     "Closing settings cancels sign-in and ignores a late verified callback")
        checks.check(BlockedNetwork.ledger.requests == 0 && musicFactoryCalls > 0,
                     "All Music catalogs used injected providers; no HTTP request, live Music source, account or personal credential store was used")
        print("\nSwift companion assertions: \(checks.assertions); failures: \(checks.failures)")
        print("Exercises the actual Swift model and NSHostingView controller with a real AppKit collection-view preview, labelled private artwork and isolated DEBUG persistence. Metadata and authentication callbacks are injected. The PNG is a local cacheDisplay diagnostic, not system-host or live-account proof.")
        if checks.failures > 0 { exit(1) }
    }

    @MainActor
    private static func settle(milliseconds: Int = 100) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
        flushLayout()
        await Task.yield()
    }

    @MainActor
    private static func waitForCondition(_ predicate: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while !predicate(), clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            flushLayout()
        }
        return predicate()
    }

    @MainActor
    private static func flushLayout() {
        for window in NSApplication.shared.windows { window.contentView?.layoutSubtreeIfNeeded() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.015))
    }

    @MainActor
    private static func makeArtwork() throws -> [Artwork] {
        let store = AppleMusicArtworkStore()
        return try [NSColor.systemPurple, .systemOrange, .systemTeal].enumerated().map { index, color in
            let image = NSImage(size: NSSize(width: 128, height: 128))
            image.lockFocus(); color.setFill(); NSRect(x: 0, y: 0, width: 128, height: 128).fill()
            let label = "FIXTURE \(index + 1)" as NSString
            label.draw(at: NSPoint(x: 16, y: 56), withAttributes: [.foregroundColor: NSColor.white, .font: NSFont.boldSystemFont(ofSize: 15)])
            image.unlockFocus()
            let representation = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let data = representation.representation(using: .png, properties: [:])!
            let artwork = Artwork()
            artwork.album = "Labelled fixture album \(index + 1)"
            artwork.artist = "Fixture artist"
            artwork.artworkUrl = try store.storeArtworkData(data)
            return artwork
        }
    }

    private static func readSnapshot() throws -> [String: Any] {
        try PropertyListSerialization.propertyList(from: Data(contentsOf: Preferences.sharedSnapshotURL()!), options: [], format: nil) as! [String: Any]
    }

    private static func containsCredentialKeys(_ value: Any) -> Bool {
        if let dictionary = value as? [String: Any] {
            return dictionary.contains { key, value in
                ["accessToken", "refreshToken", "spotifyToken", "spotifyRefresh", "lastfmAPIKey", "spotifyCode"].contains(key) || containsCredentialKeys(value)
            }
        }
        if let array = value as? [Any] { return array.contains(where: containsCredentialKeys) }
        return false
    }

    @MainActor
    private static func snapshot(_ view: NSView, to url: URL) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) { try data.write(to: url) }
    }
}
