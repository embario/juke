import Foundation

#if DEBUG
/// UI-test stand-in for the stream: "connects", starts playing and announces one song, with no network.
@MainActor
final class FixtureLiveStreamEngine: LiveStreamEngine {
    var onEvent: (@MainActor (LiveStreamEvent) -> Void)?
    static let title = "Khruangbin - Maria También"
    private var task: Task<Void, Never>?

    func play(_ url: URL) {
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.onEvent?(.playing)
            self?.onEvent?(.title(Self.title))
        }
    }

    func stop() { task?.cancel() }
}

enum LiveRadioFixtures {
    static let track = Radio.Track(spotifyId: "fixture-maria", uri: "spotify:track:fixture-maria", title: "Maria También",
                                   artist: "Khruangbin", artistId: "fixture-khruangbin", album: "Con Todo El Mundo",
                                   albumId: "fixture-ctem", artworkUrl: nil, durationMs: 208_000)

    static let search: @Sendable (String) async throws -> [Radio.CrateItem] = { _ in
        [Radio.CrateItem(id: "fixture-maria", kind: .track, spotifyId: track.spotifyId, title: track.title, subtitle: track.artist,
                         artworkUrl: nil, track: track)]
    }

    static let sendReactions: @Sendable (String, [String]) async throws -> [String] = { _, reactions in reactions }

    /// KEXP's playlist feed: the same song the fixture stream announces (KEXP's stream itself names the show).
    static let playlist: @Sendable (LivePlaylist) async throws -> LivePlaylistEntry? = { _ in
        .song(LiveSong(artist: "Khruangbin", title: "Maria También", raw: "Khruangbin - Maria También"))
    }
}
#endif
