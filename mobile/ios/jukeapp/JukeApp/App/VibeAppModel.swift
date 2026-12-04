import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class VibeAppModel {
    var session: JukeSession? {
        didSet { accessToken.set(session?.accessToken) }
    }
    var tab: JukeTab = .radio
    var banner: String?
    var messages: [ChatLine] = []
    var draft = ""
    var question = "What are you hearing differently right now?"
    var isSending = false
    var errorMessage: String?
    let nowPlaying = NowPlayingObserver()
    let atmosphere = VibeAtmosphere()

    /// Cross-section requests (New Station route, Library focus, station starts).
    let coordinator = JukeCoordinator()
    /// Typed client for the Juke REST API, authenticated as the signed-in user.
    let api: JukeAPI
    /// Radio stations, the tuned station and the continuous-play loop.
    let radio: RadioController
    /// Real radio stations (WERS, KEXP, the listener's own) on the dial's LIVE lane.
    let liveStations: LiveStationStore
    /// Plays a live station's stream; takes over from Juke radio while a live station is tuned.
    let live: LiveRadioPlayer
    /// The "Add a live station" form is up (Radio's menus and Settings open it).
    var addingLiveStation = false
    let memories: MemoryStore
    /// Recently searched, opened or played resources, shown first in the Library.
    let recents: RecentResources
    /// Face ID / passcode lock over the whole app; shared with macOS.
    let lock = AppLockController()
    /// Quietly turns songs played elsewhere into `recognized` taste events.
    let recognition: BackgroundRecognizer
    /// `BackgroundRecognizer` holds its feed weakly, so the model owns it.
    @ObservationIgnored private let recognitionFeed: NowPlayingRecognitionFeed
    /// The song last started from Memories; recognition ignores it for a while.
    var memoryPlayback: MemoryPlaybackMark?
    /// Plays a memory's saved song and moment.
    let memoryPlayer: MemoryPlayer
    /// Previous / play-pause / next for the player shown on every tab.
    let transport: PlayerTransport
    /// Album-art colour feeding `JukeTheme`.
    let artwork = ArtworkPalette()
    /// DEBUG screenshots: pins the artwork colour (`--uitesting-artwork-hex=RRGGBB`).
    @ObservationIgnored private var artworkOverride: RGB?
    @ObservationIgnored private let accessToken = AccessTokenStore()
    private let context: ModelContext
    private let auth = JukeAuthService()
    private var vibe: VibeAPI
    private var sessionGeneration = UUID()
    private let local = LocalVibeIntelligence()

    init(container: ModelContainer) {
        context = ModelContext(container)
        AppConfiguration.installLaunchFallback()
        vibe = VibeAPI()
        let accessToken = accessToken
        api = JukeAPI(token: { accessToken.get() })
        #if DEBUG
        let fixtures = ProcessInfo.processInfo.arguments.contains("--uitesting")
        #else
        let fixtures = false
        #endif
        let store: MemoryStore
        if fixtures {
            // Fixture runs start with no history, and leave nothing behind.
            let suite = "juke.uitests.recents"
            UserDefaults.standard.removePersistentDomain(forName: suite)
            recents = RecentResources(defaults: UserDefaults(suiteName: suite) ?? .standard)
        } else {
            recents = RecentResources()
        }
        if fixtures {
            #if DEBUG
            var samples: (@Sendable () async -> (memories: [MusicMemory], media: [(MemoryMedia, Data)]))?
            if ProcessInfo.processInfo.arguments.contains("--uitesting-memories-sample") {
                samples = { @Sendable in await MemorySampleData.make() }
            }
            let client = MemoryClient(fixtures: true, fixtureSamples: samples)
            #else
            let client = MemoryClient(fixtures: true)
            #endif
            store = MemoryStore(client: client)
        } else {
            store = MemoryStore()
        }
        memories = store
        recognitionFeed = NowPlayingRecognitionFeed(nowPlaying)
        recognition = .live(
            api: api,
            enabled: { UserDefaults.standard.object(forKey: JukeRecognitionSetting.key) as? Bool ?? true },
            token: { accessToken.get() },
            allowed: { !fixtures }
        )
        let saveMemory: @MainActor (MemoryDraft) async throws -> Void = { draft in _ = try await store.save(draft) }
        if fixtures {
            // Fresh in-memory radio and memories for UI checks; no network.
            let defaults = UserDefaults(suiteName: "juke.radio.uitests.\(UUID().uuidString)") ?? .standard
            let preferences = RadioPreferences(defaults: defaults)
            let scoped = preferences.scoped(to: JukeAccount.localPreview.id)
            scoped.hasTunedIn = !ProcessInfo.processInfo.arguments.contains("--uitesting-radio-first-run")
            scoped.wasPlaying = scoped.hasTunedIn
            scoped.recentRadioTrackIDs = [RadioFixturePlayback.initialTrackID]
            let playback = RadioFixturePlayback()
            let failing = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--uitesting-next-fails=") }.map { String($0.dropFirst(23)) }
            radio = RadioController(backend: RadioFixtureBackend(playback: playback, pickError: failing.flatMap(RadioFixtureBackend.pickError)), playback: playback,
                                    preferences: preferences, coordinator: coordinator, saveMemory: saveMemory)
        } else {
            radio = RadioController(
                backend: api,
                playback: SpotifyRadioPlayback(token: { accessToken.get() }),
                coordinator: coordinator,
                saveMemory: saveMemory
            )
        }
        let api = api
        if fixtures {
            #if DEBUG
            liveStations = LiveStationStore(defaults: UserDefaults(suiteName: "juke.live.uitests.\(UUID().uuidString)") ?? .standard)
            live = LiveRadioPlayer(engine: FixtureLiveStreamEngine(), search: LiveRadioFixtures.search, sendReactions: LiveRadioFixtures.sendReactions,
                                   playlist: LiveRadioFixtures.playlist)
            #else
            liveStations = LiveStationStore()
            live = LiveRadioPlayer(engine: AVLiveStreamEngine(), search: { _ in [] }, sendReactions: { _, reactions in reactions })
            #endif
        } else {
            liveStations = LiveStationStore()
            live = LiveRadioPlayer(
                engine: AVLiveStreamEngine(),
                controls: SystemLiveControls(),
                search: { query in try await api.crate(kind: .track, query: query) },
                sendReactions: { id, reactions in try await api.setReactions(spotifyTrackID: id, stationID: nil, reactions: reactions).reactions },
                playlist: { try await LivePlaylistFeed.fetch($0) }
            )
        }
        memoryPlayer = MemoryPlayer(token: { accessToken.get() })
        let nowPlaying = nowPlaying
        let memoryStore = memories
        let stepper = MemoryStepper(player: memoryPlayer, memories: { memoryStore.memories }, track: { nowPlaying.track })
        transport = PlayerTransport(radio: radio, live: live, memory: stepper, token: { accessToken.get() }, externalIsPlaying: { nowPlaying.isPlaying },
                                    externalSource: { TransportSource(trackSource: nowPlaying.track?.source) })
        live.onMatchChange = { [weak self] station, track in self?.liveSongChanged(station: station, track: track) }
        watchRadioWhileLive()
        // A song started from Memories takes over from a live station.
        memoryPlayer.marked = { [weak self] in self?.live.leave(); self?.memoryPlayback = $0 }
        radio.onTrackChange = { [weak self] track in
            self?.radioTrackChanged(track)
            self?.recognition.noteRadioTrack(track?.spotifyId)
        }
        // Radio posts its own events, and a memory replay is not listening elsewhere.
        recognition.isRadioPlaying = { [weak radio] in (radio?.isOnAir ?? false) && (radio?.isPlaying ?? false) }
        recognition.isRadioTrack = { [weak radio] id in radio?.track?.spotifyId == id || radio?.queuedTrack?.spotifyId == id }
        recognition.memoryPlayback = { [weak self] in self?.memoryPlayback }
        recognition.follow(recognitionFeed)
        #if DEBUG
        if fixtures, ProcessInfo.processInfo.arguments.contains("--uitesting-authenticated") {
            let preview = JukeSession(account: .localPreview, accessToken: "ui-test-token", authenticatedAt: .now)
            session = preview
            if let name = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--uitesting-tab=") })?.dropFirst(16), let value = JukeTab(rawValue: String(name)) { tab = value }
            if ProcessInfo.processInfo.arguments.contains("--uitesting-locked") { lock.lockNow() }
            beginSession(preview, polling: false)
            // `--uitesting-recents` seeds a short history (oldest first) for the Library's recent-resource view.
            if ProcessInfo.processInfo.arguments.contains("--uitesting-recents") {
                recents.record(kind: .artist, spotifyID: "fixtureMingus", title: "Charles Mingus")
                recents.record(kind: .artist, spotifyID: "0kbYTNQb4Pb1rPbbaF0pT4", title: "Miles Davis")
                recents.record(kind: .artist, spotifyID: "fixtureColtrane", title: "John Coltrane")
            }
            if let value = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--uitesting-new-station=") })?.dropFirst(24) {
                var draft = JukeCoordinator.NewStationDraft()
                draft.start = value == "feelings" ? .feelings : .records
                coordinator.openNewStation(draft)
            }
            // `--uitesting-live=KEXP` tunes that live station (fixture stream) once radio has started.
            if let name = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--uitesting-live=") })?.dropFirst(17),
               let station = liveStations.stations.first(where: { $0.name == String(name) }) {
                Task { try? await Task.sleep(for: .seconds(2)); await tuneLive(station) }
            }
            if ProcessInfo.processInfo.arguments.contains("--uitesting-radio-putaway") {
                Task { try? await Task.sleep(for: .seconds(2)); await radio.putAway() }
            }
            // `--uitesting-radio-pause` pauses the song; `--uitesting-radio-resume` then presses play again
            // (with `--uitesting-radio-device-asleep` Spotify ignores it, as a suspended Spotify app does).
            let resumes = ProcessInfo.processInfo.arguments.contains("--uitesting-radio-resume")
            if resumes || ProcessInfo.processInfo.arguments.contains("--uitesting-radio-pause") {
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    await radio.pause()
                    if resumes { try? await Task.sleep(for: .seconds(1)); await radio.resume() }
                }
            }
            // Screenshots of the player with radio off air: `--uitesting-now-playing=spotify|apple|aroundme`.
            if let value = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--uitesting-now-playing=") })?.dropFirst(24) {
                let source = ["apple": "Apple Music", "aroundme": "Shazam · Around Me"][String(value)] ?? "Spotify"
                nowPlaying.track = NowPlayingTrack(id: "ui-\(value)", title: "Blue in Green", artist: "Miles Davis", album: "Kind of Blue",
                                                   artworkURL: nil, localArtwork: nil, source: source)
            }
            if let hex = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--uitesting-artwork-hex=") })?.dropFirst(24) {
                artworkOverride = RGB(hex: "#" + hex)
                artwork.apply(RGB(hex: "#" + hex))
            }
            return
        }
        #endif
        if let restored = try? auth.restore() {
            session = restored
            // A cold start is a fresh look at private chats and memories: ask first (unless the lock is switched off).
            if JukeLockSetting.isOn() { lock.lockNow() }
            beginSession(restored)
            Task { await synchronize(); load() }
        }
    }

    private func beginSession(_ value: JukeSession, polling: Bool = true) {
        accessToken.set(value.accessToken)
        recents.use(accountID: value.account.id)
        if polling, let token = value.accessToken { nowPlaying.start(token: token) }
        recognition.reevaluate()
        let server = JukeServer.baseURL()
        Task {
            guard session?.accessToken == value.accessToken, server == JukeServer.baseURL() else { return }
            await memories.configure(session: value)
            guard session?.accessToken == value.accessToken, server == JukeServer.baseURL() else { return }
            await radio.start(accountID: value.account.id)
        }
    }

    private func radioTrackChanged(_ track: Radio.Track?) {
        if artworkOverride == nil { artwork.update(artworkURL: track?.artworkURL, enabled: atmosphere.enabled) }
        guard let track else { return }
        recents.record(track: track)
        atmosphere.update(for: NowPlayingTrack(id: track.spotifyId, title: track.title, artist: track.artist, album: track.album, artworkURL: track.artworkURL, localArtwork: nil, source: "Juke Radio"))
    }

    // MARK: Live radio

    /// Tunes a live station: Juke radio pauses (its song stays ready) and the stream starts straight away.
    func tuneLive(_ station: LiveStation) async {
        // If Spotify would not pause, the stream does not start on top of it; the radio card shows why.
        if radio.isOnAir, radio.isPlaying, !(await radio.pause()) { return }
        live.play(station)
    }

    /// Tunes a Juke station from the dial. With a live station on, the stream ends and the Juke station plays now
    /// (nothing else is playing to wait for); otherwise it takes over after the current song, as before.
    func tuneJuke(_ id: Radio.ID) async {
        if live.isActive {
            live.leave()
            await radio.startNow(id)
        } else {
            await radio.tune(to: id)
        }
    }

    /// A Juke station starting by any route (Library, New Station, the mini player) ends the live stream.
    private func watchRadioWhileLive() {
        withObservationTracking {
            _ = radio.isPlaying
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.radio.isPlaying, self.live.isActive { self.live.leave() }
                self.watchRadioWhileLive()
            }
        }
    }

    private func liveSongChanged(station: LiveStation?, track: Radio.Track?) {
        guard let station else {
            if artworkOverride == nil { artwork.update(artworkURL: radio.track?.artworkURL, enabled: atmosphere.enabled) }
            return
        }
        if artworkOverride == nil { artwork.update(artworkURL: track?.artworkURL, enabled: atmosphere.enabled) }
        guard let track else { return }
        recents.record(track: track)
        atmosphere.update(for: NowPlayingTrack(id: track.spotifyId, title: track.title, artist: track.artist, album: track.album,
                                               artworkURL: track.artworkURL, localArtwork: nil, source: "\(station.name) \(station.frequencyLabel)"))
    }

    /// Saves the live song (matched on Spotify) to Memories with its reactions.
    func saveLiveMoment() async {
        guard let station = live.station else { return }
        guard let track = live.match else {
            live.notice = "Juke couldn’t find this song on Spotify, so it can’t be saved yet."
            return
        }
        var draft = MemoryDraft()
        draft.songs = [RadioController.memorySong(track)]
        draft.place = "\(station.name) \(station.frequencyLabel)"
        draft.tags = MemoryDraft.normalizedTags(live.currentReactions)
        do {
            _ = try await memories.save(draft)
            live.notice = "Saved \(track.title) to Memories."
        } catch {
            live.notice = (error as? LocalizedError)?.errorDescription ?? "Juke couldn’t save that moment."
        }
    }

    /// Makes a Juke station from the live song and switches to it.
    func startRadioFromLiveSong() async {
        guard let track = live.match else {
            live.notice = "Juke couldn’t find this song on Spotify, so it can’t start a station from it."
            return
        }
        let seed = Radio.Seed(kind: .track, spotifyId: track.spotifyId, title: track.title, subtitle: track.artist, artworkUrl: track.artworkUrl)
        do {
            let created = try await api.createStation(name: nil, seeds: [seed], feelings: [])
            live.leave()
            coordinator.requestStation(created.id, timing: .now)
        } catch {
            live.notice = "Juke couldn’t start that station. Try again in a moment."
        }
    }

    /// The server changed in Settings: a token belongs to the server that issued it.
    func backendChanged() {
        logout()
        banner = "The Juke server changed. Sign in again to continue."
    }

    var trackLabel: String? {
        if live.isActive, let song = live.song { return song.artist.isEmpty ? song.title : "\(song.title) — \(song.artist)" }
        return radio.isOnAir ? radio.track.map { "\($0.title) — \($0.artist)" } : nowPlaying.track?.label
    }

    func signIn(create: Bool = false) async {
        let generation = sessionGeneration
        do {
            let value = try await auth.signIn(path: create ? "accounts/signup" : "accounts/login")
            guard generation == sessionGeneration else { return }
            session = value; beginSession(value); await synchronize(); load(); await refreshQuestion()
        } catch { errorMessage = error.localizedDescription }
    }

    func logout() { sessionGeneration = UUID(); vibe.invalidate(); vibe = VibeAPI(); isSending = false; memoryPlayer.reset(); nowPlaying.stopPolling(); recognition.reset(); live.resetAccount(); radio.stop(); memories.reset(); coordinator.reset(); auth.logout(); session = nil; recents.use(accountID: nil); messages = [] }

    func send() async {
        guard let session, let token = session.accessToken else { return }
        guard ChatComposer.canSend(draft: draft, isSending: isSending) else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let client = vibe
        let generation = sessionGeneration
        draft = ""; isSending = true
        defer { if generation == sessionGeneration { isSending = false } }
        do {
            try await store(text, role: "user")
            let reply = session.account.cloudAIEnabled
                ? try await client.chat(text, currentTrack: trackLabel, token: token)
                : try await local.respond(text, track: trackLabel, history: messages.map { "\($0.role): \($0.content)" })
            guard generation == sessionGeneration else { return }
            try await store(reply, role: "assistant")
        } catch { if generation == sessionGeneration { errorMessage = error.localizedDescription } }
    }

    func trackChanged() {
        // A live station sets the colours from its own song.
        if !live.isActive {
            atmosphere.update(for: nowPlaying.track)
            if !radio.isOnAir, artworkOverride == nil { artwork.update(artworkURL: nowPlaying.track?.artworkURL, enabled: atmosphere.enabled) }
        }
        Task { await refreshQuestion() }
    }

    func refreshQuestion() async {
        if let value = try? await local.question(track: trackLabel, history: messages.map { "\($0.role): \($0.content)" }) { question = value }
    }

    private func store(_ text: String, role: String) async throws {
        guard let session else { return }
        let accountID = session.account.id
        let client = vibe
        let generation = sessionGeneration
        let id = UUID(); let createdAt = Date()
        let payload = PrivateChatPayload(role: role, content: text, trackIdentity: trackLabel, createdAt: createdAt)
        let sealed = try await ChatVault(accountID: accountID).seal(payload, id: id)
        guard generation == sessionGeneration else { throw CancellationError() }
        context.insert(EncryptedChatMessage(id: id, accountID: accountID, role: role, encryptedContent: sealed, trackIdentity: trackLabel, createdAt: createdAt)); try context.save()
        messages.append(ChatLine(id: id, role: role, content: text, createdAt: createdAt))
        if let token = session.accessToken {
            do { try await client.upload(.init(recordID: id, accountID: accountID, kind: "chatMessage", ciphertext: sealed, modifiedAt: createdAt, encryptionVersion: 1), token: token) }
            catch {
                guard generation == sessionGeneration else { throw CancellationError() }
                presentMessageSafetyNotice(accountID: accountID, token: token, client: client)
            }
        }
    }

    private func load() {
        guard let accountID = session?.account.id else { return }
        let descriptor = FetchDescriptor<EncryptedChatMessage>(predicate: #Predicate { $0.accountID == accountID }, sortBy: [SortDescriptor(\.createdAt)])
        guard let records = try? context.fetch(descriptor) else { return }
        let generation = sessionGeneration
        Task { var output: [ChatLine] = []; let vault = ChatVault(accountID: accountID)
            for record in records { if let value = try? await vault.open(record.encryptedContent, id: record.id) { output.append(ChatLine(id: record.id, role: record.role, content: value.content, createdAt: record.createdAt)) } }
            guard generation == sessionGeneration else { return }
            messages = output
        }
    }

    private func synchronize() async {
        guard let session, let token = session.accessToken else { return }
        let client = vibe
        let generation = sessionGeneration
        do {
            let incoming = try await client.encryptedChanges(token: token)
            guard generation == sessionGeneration else { return }
            let acknowledged = incoming.contains { $0.accountID == session.account.id && $0.kind == MessageSafetyNotice.recordKind }
            if acknowledged { MessageSafetyNotice.markShown(for: session.account.id) }
            else if MessageSafetyNotice.hasBeenShown(for: session.account.id) {
                await uploadMessageSafetyAcknowledgement(accountID: session.account.id, token: token, client: client)
                guard generation == sessionGeneration else { return }
            }
            let existing = try context.fetch(FetchDescriptor<EncryptedChatMessage>())
            let ids = Set(existing.map(\.id)); let vault = ChatVault(accountID: session.account.id)
            for envelope in incoming where !ids.contains(envelope.recordID) && envelope.accountID == session.account.id {
                guard envelope.kind == "chatMessage" else { continue }
                guard let payload = try? await vault.open(envelope.ciphertext, id: envelope.recordID) else { continue }
                guard generation == sessionGeneration else { return }
                context.insert(EncryptedChatMessage(id: envelope.recordID, accountID: envelope.accountID, role: payload.role, encryptedContent: envelope.ciphertext, trackIdentity: payload.trackIdentity, createdAt: payload.createdAt))
            }
            try context.save()
        } catch { }
    }

    private func presentMessageSafetyNotice(accountID: String, token: String, client: VibeAPI) {
        guard MessageSafetyNotice.markShown(for: accountID) else { return }
        errorMessage = MessageSafetyNotice.message
        if !ProcessInfo.processInfo.arguments.contains("--uitesting") {
            Task { [client] in await uploadMessageSafetyAcknowledgement(accountID: accountID, token: token, client: client) }
        }
    }

    private func uploadMessageSafetyAcknowledgement(accountID: String, token: String, client: VibeAPI) async {
        let id = MessageSafetyNotice.recordID(for: accountID)
        let createdAt = Date()
        let payload = PrivateChatPayload(role: "messageSafetyNotice", content: "shown", trackIdentity: nil, createdAt: createdAt)
        do {
            let ciphertext = try await ChatVault(accountID: accountID).seal(payload, id: id)
            try await client.upload(
                .init(recordID: id, accountID: accountID, kind: MessageSafetyNotice.recordKind, ciphertext: ciphertext, modifiedAt: createdAt, encryptionVersion: 1),
                token: token
            )
        } catch { /* The local per-account flag prevents repeats; the next session retries sync. */ }
    }
}
