import AVFoundation
import Foundation
import MediaPlayer
import Observation
import UIKit

/// What the audio engine reports about a live stream.
enum LiveStreamEvent: Equatable, Sendable {
    case buffering
    case playing
    case failed(String)
    /// The stream's "now playing" text (`StreamTitle`).
    case title(String)
    /// Another app (a call, Spotify on this phone) took the audio.
    case interrupted
    /// The interruption ended and the system says playback may resume.
    case mayResume
}

/// Plays one stream URL. `AVLiveStreamEngine` in the app; a fake in tests.
@MainActor
protocol LiveStreamEngine: AnyObject {
    var onEvent: (@MainActor (LiveStreamEvent) -> Void)? { get set }
    func play(_ url: URL)
    func stop()
}

/// Lock screen, Control Center and headphone controls. `SystemLiveControls` in the app.
@MainActor
protocol LiveSystemControls: AnyObject {
    func connect(toggle: @escaping @MainActor @Sendable () -> Void, play: @escaping @MainActor @Sendable () -> Void,
                 stop: @escaping @MainActor @Sendable () -> Void)
    func show(station: LiveStation, song: LiveSong?, match: Radio.Track?, playing: Bool)
    func clear()
}

/// Plays live radio stations (WERS, KEXP, the listener's own) inside Juke, alongside Juke's Spotify radio.
///
/// A live stream has no next or previous song and no position: Play starts the stream at the live edge, Stop ends it.
/// The song on air comes from the stream and is looked up on Spotify, so it can show artwork and take reactions,
/// saves and "start radio from this song". Songs a DJ plays are not logged as the listener's own listening.
@MainActor
@Observable
final class LiveRadioPlayer {
    enum State: Equatable, Sendable {
        case idle, connecting, playing, stopped
        case failed(String)
    }

    /// The live station on the dial; `nil` when Juke radio is in charge.
    private(set) var station: LiveStation?
    private(set) var state: State = .idle
    private(set) var song: LiveSong?
    /// The Spotify track for `song`, when one was found.
    private(set) var match: Radio.Track?
    private(set) var isMatching = false
    /// For a station read from its playlist feed: the stream's own text, which names the DJ and show.
    private(set) var program: String?
    /// The playlist feed says the DJ is talking (or an ID or ad is on) rather than a song.
    private(set) var onAirBreak = false
    /// Reactions per Spotify track id.
    private(set) var reactions: [String: [String]] = [:]
    var notice: String?

    /// Called when the matched song (and so the artwork colour) changes.
    @ObservationIgnored var onMatchChange: (@MainActor (LiveStation?, Radio.Track?) -> Void)?

    @ObservationIgnored private let engine: any LiveStreamEngine
    @ObservationIgnored private let controls: (any LiveSystemControls)?
    @ObservationIgnored private let search: @Sendable (String) async throws -> [Radio.CrateItem]
    @ObservationIgnored private let sendReactions: @Sendable (String, [String]) async throws -> [String]
    @ObservationIgnored private let readPlaylist: @Sendable (LivePlaylist) async throws -> LivePlaylistEntry?
    /// How often a station's playlist feed is read while it plays.
    @ObservationIgnored var playlistInterval: Duration = .seconds(20)
    /// Songs found on Spotify, by the stream's text. Misses aren't kept, so a song is looked up again next time.
    @ObservationIgnored private var matches: [String: Radio.Track] = [:]
    @ObservationIgnored private var matchTask: Task<Void, Never>?
    @ObservationIgnored private var playlistTask: Task<Void, Never>?
    /// Stop pressed by the listener: an interruption ending does not restart the stream.
    @ObservationIgnored private var listenerStopped = false
    /// Bumped on sign-out, so a reaction request still in flight cannot land on the next account.
    @ObservationIgnored private var account = 0

    init(
        engine: any LiveStreamEngine,
        controls: (any LiveSystemControls)? = nil,
        search: @escaping @Sendable (String) async throws -> [Radio.CrateItem],
        sendReactions: @escaping @Sendable (String, [String]) async throws -> [String],
        playlist: @escaping @Sendable (LivePlaylist) async throws -> LivePlaylistEntry? = { _ in nil }
    ) {
        self.engine = engine
        self.controls = controls
        self.search = search
        self.sendReactions = sendReactions
        self.readPlaylist = playlist
        engine.onEvent = { [weak self] event in self?.handle(event) }
        controls?.connect(
            toggle: { [weak self] in self?.togglePlayPause() },
            play: { [weak self] in self?.resume() },
            stop: { [weak self] in self?.stop() }
        )
    }

    var isActive: Bool { station != nil }
    /// Playing or about to: what the play/stop button shows.
    var isPlaying: Bool { state == .playing || state == .connecting }

    var currentReactions: [String] {
        guard let id = match?.spotifyId else { return [] }
        return reactions[id] ?? []
    }

    /// The text for the status line under the song.
    var statusCaption: String? {
        switch state {
        case .connecting: "Tuning in…"
        case .stopped: "Stopped"
        case .failed(let message): message
        case .idle, .playing: nil
        }
    }

    // MARK: Transport

    /// Tunes a live station and starts its stream at the live edge.
    func play(_ next: LiveStation) {
        if station?.id != next.id {
            song = nil
            program = nil
            onAirBreak = false
            setMatch(nil)
            matchTask?.cancel()
            notice = nil
        }
        station = next
        start()
    }

    func togglePlayPause() {
        if isPlaying { stop() } else { resume() }
    }

    func resume() {
        guard station != nil, !isPlaying else { return }
        start()
    }

    /// Ends the stream but keeps the station tuned.
    func stop() {
        guard station != nil else { return }
        listenerStopped = true
        engine.stop()
        stopPlaylist()
        state = .stopped
        publish()
    }

    /// Hands the radio back to Juke: the stream ends and the live station is no longer tuned.
    func leave() {
        guard station != nil else { return }
        engine.stop()
        stopPlaylist()
        matchTask?.cancel()
        station = nil
        state = .idle
        song = nil
        program = nil
        onAirBreak = false
        setMatch(nil)
        notice = nil
        controls?.clear()
    }

    /// Sign-out or a server change: leaves the station and forgets this account's reactions, including any still being sent.
    func resetAccount() {
        leave()
        account += 1
        reactions = [:]
        notice = nil
    }

    private func start() {
        guard let station else { return }
        listenerStopped = false
        state = .connecting
        engine.play(station.streamURL)
        startPlaylist()
        publish()
    }

    func handle(_ event: LiveStreamEvent) {
        guard station != nil else { return }
        switch event {
        case .buffering:
            if state != .stopped { state = .connecting }
        case .playing:
            if state != .stopped { state = .playing }
        case .failed(let message):
            engine.stop()
            stopPlaylist()
            state = .failed(message.isEmpty ? "This station isn’t streaming right now. Try again in a moment." : message)
        case .title(let text):
            if station?.playlist != nil {
                let text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\"")))
                program = text.isEmpty ? nil : text
            } else if let parsed = LiveStreamTitle.parse(text) {
                songChanged(parsed)
            }
        case .interrupted:
            if isPlaying { engine.stop(); stopPlaylist(); state = .stopped }
        case .mayResume:
            if state == .stopped, !listenerStopped { start() }
        }
        publish()
    }

    // MARK: The song on air

    private func songChanged(_ parsed: LiveSong) {
        onAirBreak = false
        guard parsed.raw != song?.raw else { return }
        song = parsed
        matchTask?.cancel()
        isMatching = false
        if let cached = matches[parsed.raw] {
            setMatch(cached)
            return
        }
        setMatch(nil)
        guard parsed.hasArtistAndTitle else { return }
        isMatching = true
        let search = search
        matchTask = Task { [weak self] in
            var found: Radio.Track?
            for query in LiveSongMatch.queries(for: parsed) {
                // A failed search ends the lookup without an answer; the song is looked up again next time it's on.
                guard let items = try? await search(query), !Task.isCancelled else { break }
                found = LiveSongMatch.best(items, for: parsed)
                if found != nil { break }
            }
            guard !Task.isCancelled, let self, self.song?.raw == parsed.raw else { return }
            self.isMatching = false
            if let found { self.matches[parsed.raw] = found }
            self.setMatch(found)
        }
    }

    // MARK: Playlist feed

    private func startPlaylist() {
        playlistTask?.cancel()
        guard let station, let source = station.playlist else { playlistTask = nil; return }
        let read = readPlaylist, interval = playlistInterval, id = station.id
        playlistTask = Task { [weak self] in
            while !Task.isCancelled {
                let entry = try? await read(source)
                guard !Task.isCancelled else { return }
                guard let self, self.station?.id == id else { return }
                if let entry { self.playlistChanged(entry) }
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func stopPlaylist() {
        playlistTask?.cancel()
        playlistTask = nil
    }

    private func playlistChanged(_ entry: LivePlaylistEntry) {
        switch entry {
        case .song(let next):
            songChanged(next)
        case .airBreak:
            guard !onAirBreak else { return }
            onAirBreak = true
            song = nil
            matchTask?.cancel()
            setMatch(nil)
        }
        publish()
    }

    private func setMatch(_ track: Radio.Track?) {
        if track == nil { isMatching = false }
        guard track != match else { return }
        match = track
        onMatchChange?(station, track)
        publish()
    }

    // MARK: Reactions

    func toggleReaction(_ reaction: String) async {
        guard let id = match?.spotifyId else {
            notice = "Juke couldn’t find this song on Spotify, so it can’t take reactions."
            return
        }
        var next = reactions[id] ?? []
        if let index = next.firstIndex(of: reaction) { next.remove(at: index) } else { next.append(reaction) }
        reactions[id] = next
        notice = nil
        let account = account
        do {
            let saved = try await sendReactions(id, next)
            guard account == self.account else { return }
            reactions[id] = saved
            if !next.isEmpty, let name = station?.name { notice = "Noted \(next.suffix(3).joined(separator: " ")) for this song from \(name)." }
        } catch {
            guard account == self.account else { return }
            notice = "Juke couldn’t save that feeling. Try again in a moment."
        }
    }

    private func publish() {
        guard let station else { return }
        controls?.show(station: station, song: song, match: match, playing: isPlaying)
    }
}

// MARK: - AVFoundation

/// Streams with `AVPlayer` under a `.playback` audio session, so it keeps going in the background and when locked.
@MainActor
final class AVLiveStreamEngine: LiveStreamEngine {
    var onEvent: (@MainActor (LiveStreamEvent) -> Void)?

    private let player = AVPlayer()
    /// The current item's metadata delegate (the output holds it weakly).
    private var receiver: LiveMetadataReceiver?
    /// Bumped on every play and stop, so metadata from a replaced stream is dropped.
    private var generation = 0
    private var timeControlObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            Task { @MainActor in self?.timeControlChanged(status) }
        }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            Task { @MainActor in
                switch type {
                case .began: self?.onEvent?(.interrupted)
                case .ended where options.contains(.shouldResume): self?.onEvent?(.mayResume)
                default: break
                }
            }
        })
        // Every AVPlayerItem in the app posts these (a Memories video too), so each is checked against this player's item.
        observers.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            Task { @MainActor in self?.endedOrFailed("The station stopped streaming. Press play to tune in again.", item: item) }
        })
        observers.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            Task { @MainActor in self?.endedOrFailed("The stream dropped. Press play to tune in again.", item: item) }
        })
    }

    func play(_ url: URL) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
        generation += 1
        let current = generation
        let item = AVPlayerItem(url: url)
        let receiver = LiveMetadataReceiver()
        receiver.onTitle = { [weak self] title in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.onEvent?(.title(title))
            }
        }
        self.receiver = receiver
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(receiver, queue: .main)
        item.add(output)
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let message = item.error?.localizedDescription ?? ""
            let id = ObjectIdentifier(item)
            Task { @MainActor in self?.endedOrFailed("Juke couldn’t tune in. \(message)".trimmingCharacters(in: .whitespaces), item: id) }
        }
        player.replaceCurrentItem(with: item)
        player.play()
    }

    func stop() {
        generation += 1
        player.pause()
        itemObservation = nil
        receiver = nil
        player.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func endedOrFailed(_ message: String, item: ObjectIdentifier?) {
        guard let current = player.currentItem, item == ObjectIdentifier(current) else { return }
        onEvent?(.failed(message))
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        guard player.currentItem != nil else { return }
        switch status {
        case .playing: onEvent?(.playing)
        case .waitingToPlayAtSpecifiedRate: onEvent?(.buffering)
        case .paused: break
        @unknown default: break
        }
    }
}

/// Receives the stream's timed metadata (ICY `StreamTitle`, or ID3 title and artist on HLS streams).
final class LiveMetadataReceiver: NSObject, AVPlayerItemMetadataOutputPushDelegate, @unchecked Sendable {
    var onTitle: (@Sendable (String) -> Void)?

    private struct Items: @unchecked Sendable { let values: [AVMetadataItem] }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        let items = Items(values: groups.flatMap(\.items))
        let callback = onTitle
        Task {
            if let title = await Self.title(in: items.values) { callback?(title) }
        }
    }

    private static func title(in items: [AVMetadataItem]) async -> String? {
        var values: [AVMetadataIdentifier: String] = [:]
        for item in items {
            guard let identifier = item.identifier, let text = try? await item.load(.stringValue) else { continue }
            values[identifier] = text
        }
        if let streamTitle = values[.icyMetadataStreamTitle], !streamTitle.isEmpty { return streamTitle }
        let title = values[.id3MetadataTitleDescription] ?? values[.commonIdentifierTitle]
        let artist = values[.id3MetadataLeadPerformer] ?? values[.commonIdentifierArtist]
        guard let title, !title.isEmpty else { return nil }
        if let artist, !artist.isEmpty { return "\(artist) - \(title)" }
        return title
    }
}

// MARK: - Lock screen

/// Lock screen and Control Center: the station, the song and its artwork, with play and stop only.
@MainActor
final class SystemLiveControls: LiveSystemControls {
    private var connected = false
    private var artworkURL: URL?
    private var artwork: MPMediaItemArtwork?
    private var lastShown: (station: LiveStation, song: LiveSong?, match: Radio.Track?, playing: Bool)?

    func connect(toggle: @escaping @MainActor @Sendable () -> Void, play: @escaping @MainActor @Sendable () -> Void,
                 stop: @escaping @MainActor @Sendable () -> Void) {
        guard !connected else { return }
        connected = true
        let center = MPRemoteCommandCenter.shared()
        // The system does not promise to call these on the main thread, so each one hops there.
        center.togglePlayPauseCommand.addTarget { _ in Task { @MainActor in toggle() }; return .success }
        center.playCommand.addTarget { _ in Task { @MainActor in play() }; return .success }
        center.pauseCommand.addTarget { _ in Task { @MainActor in stop() }; return .success }
        center.stopCommand.addTarget { _ in Task { @MainActor in stop() }; return .success }
        setEnabled(false)
    }

    func show(station: LiveStation, song: LiveSong?, match: Radio.Track?, playing: Bool) {
        lastShown = (station, song, match, playing)
        setEnabled(true)
        var info: [String: Any] = [
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPMediaItemPropertyAlbumTitle: "\(station.name) \(station.frequencyLabel) · Live on Juke",
        ]
        info[MPMediaItemPropertyTitle] = match?.title ?? song?.title ?? station.name
        info[MPMediaItemPropertyArtist] = match?.artist ?? (song?.artist.isEmpty == false ? song?.artist : nil) ?? "Live radio"
        let wanted = match?.artworkURL
        if wanted == artworkURL, let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .stopped
        if wanted != artworkURL { loadArtwork(wanted) }
    }

    func clear() {
        lastShown = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        setEnabled(false)
    }

    private func loadArtwork(_ url: URL?) {
        artworkURL = url
        artwork = nil
        guard let url else { return }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url), let image = UIImage(data: data) else { return }
            guard let self, self.artworkURL == url else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            if let shown = self.lastShown { self.show(station: shown.station, song: shown.song, match: shown.match, playing: shown.playing) }
        }
    }

    private func setEnabled(_ enabled: Bool) {
        let center = MPRemoteCommandCenter.shared()
        for command in [center.togglePlayPauseCommand, center.playCommand, center.pauseCommand, center.stopCommand] {
            command.isEnabled = enabled
        }
        // A live stream cannot skip or seek.
        for command in [center.nextTrackCommand, center.previousTrackCommand, center.skipForwardCommand, center.skipBackwardCommand,
                        center.changePlaybackPositionCommand] {
            command.isEnabled = false
        }
    }
}
