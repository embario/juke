import Foundation
import Testing
@testable import JukeApp

@MainActor @Suite struct LiveRadioPlayerTests {
    @MainActor private final class FakeEngine: LiveStreamEngine {
        var onEvent: (@MainActor (LiveStreamEvent) -> Void)?
        var played: [URL] = []
        var stops = 0
        func play(_ url: URL) { played.append(url) }
        func stop() { stops += 1 }
        func send(_ event: LiveStreamEvent) { onEvent?(event) }
    }

    @MainActor private final class FakeControls: LiveSystemControls {
        var shown: [(String, Bool)] = []
        var cleared = 0
        var toggle: (@MainActor () -> Void)?
        func connect(toggle: @escaping @MainActor @Sendable () -> Void, play: @escaping @MainActor @Sendable () -> Void,
                     stop: @escaping @MainActor @Sendable () -> Void) { self.toggle = toggle }
        func show(station: LiveStation, song: LiveSong?, match: Radio.Track?, playing: Bool) { shown.append((station.name, playing)) }
        func clear() { cleared += 1 }
    }

    private actor Searches {
        var queries: [String] = []
        /// How many of the next searches fail, as when the phone is offline.
        var failuresLeft = 0
        func record(_ query: String) throws {
            queries.append(query)
            if failuresLeft > 0 { failuresLeft -= 1; throw URLError(.notConnectedToInternet) }
        }
        func fail(_ count: Int) { failuresLeft = count }
    }

    /// Holds a reaction request open until `release()`.
    private actor Gate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var open = false
        func wait() async {
            if open { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func release() { open = true; waiter?.resume(); waiter = nil }
    }

    /// A station whose stream names the song on air (no playlist feed).
    private static let wbur = LiveStation(id: "wbur", name: "WBUR", frequency: 90.9, streamURL: URL(string: "https://wbur.example/live")!,
                                          city: "Boston", isBuiltIn: false)

    /// Hands out playlist entries in turn, then keeps repeating the last.
    private actor Feed {
        var entries: [LivePlaylistEntry?]
        var reads = 0
        init(_ entries: [LivePlaylistEntry?]) { self.entries = entries }
        func next() -> LivePlaylistEntry? {
            reads += 1
            return entries.count > 1 ? entries.removeFirst() : entries.first ?? nil
        }
        func push(_ entry: LivePlaylistEntry?) { entries = [entry] }
    }

    private static let maria = Radio.Track(spotifyId: "sp-maria", uri: "spotify:track:sp-maria", title: "Maria También", artist: "Khruangbin",
                                           artistId: "a1", album: "Con Todo El Mundo", albumId: "al1", artworkUrl: "https://i.scdn.co/x", durationMs: 1000)

    private func make(results: [Radio.CrateItem] = [], failReactions: Bool = false, searches: Searches = Searches(), gate: Gate? = nil,
                      feed: Feed? = nil, answers: (@Sendable (String) -> [Radio.CrateItem])? = nil)
        -> (LiveRadioPlayer, FakeEngine, FakeControls) {
        let engine = FakeEngine(), controls = FakeControls()
        let player = LiveRadioPlayer(
            engine: engine, controls: controls,
            search: { query in try await searches.record(query); return answers?(query) ?? results },
            sendReactions: { _, reactions in
                await gate?.wait()
                if failReactions { throw URLError(.notConnectedToInternet) }
                return reactions
            },
            playlist: { _ in await feed?.next() }
        )
        player.playlistInterval = .milliseconds(5)
        return (player, engine, controls)
    }

    private func item(_ track: Radio.Track) -> Radio.CrateItem {
        Radio.CrateItem(id: Radio.ID(track.spotifyId), kind: .track, spotifyId: track.spotifyId, title: track.title, subtitle: track.artist,
                        artworkUrl: track.artworkUrl, track: track)
    }

    /// Lets the match lookup's task finish.
    private func settle() async { for _ in 0..<20 { await Task.yield() } }

    /// Waits (a bounded number of turns) for the lookup in flight to finish.
    private func lookupFinishes(_ player: LiveRadioPlayer) async {
        for _ in 0..<1000 where player.isMatching { await Task.yield() }
    }

    /// Waits (a bounded time) for `condition` to hold.
    private func eventually(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func playStartsTheStreamAndReportsConnectingThenPlaying() {
        let (player, engine, controls) = make()
        player.play(Self.wbur)
        #expect(player.isActive)
        #expect(player.state == .connecting)
        #expect(player.isPlaying)
        #expect(engine.played == [Self.wbur.streamURL])
        engine.send(.playing)
        #expect(player.state == .playing)
        #expect(controls.shown.last?.0 == "WBUR")
        #expect(controls.shown.last?.1 == true)
    }

    @Test func stopKeepsTheStationTunedAndPlayRestartsAtTheLiveEdge() {
        let (player, engine, _) = make()
        player.play(.wers)
        engine.send(.playing)
        player.togglePlayPause()
        #expect(player.state == .stopped)
        #expect(player.station == .wers)
        #expect(engine.stops == 1)
        player.togglePlayPause()
        #expect(player.state == .connecting)
        #expect(engine.played.count == 2)
    }

    @Test func lockScreenToggleDrivesThePlayer() {
        let (player, engine, controls) = make()
        player.play(.wers)
        engine.send(.playing)
        controls.toggle?()
        #expect(player.state == .stopped)
    }

    @Test func leaveEndsTheStreamAndClearsTheLockScreen() {
        let (player, engine, controls) = make()
        player.play(.wers)
        player.leave()
        #expect(!player.isActive)
        #expect(player.state == .idle)
        #expect(engine.stops == 1)
        #expect(controls.cleared == 1)
    }

    @Test func aFailedStreamSaysSoAndStops() {
        let (player, engine, _) = make()
        player.play(.wers)
        engine.send(.failed(""))
        #expect(!player.isPlaying)
        if case .failed(let message) = player.state { #expect(!message.isEmpty) } else { Issue.record("expected a failure") }
        #expect(player.statusCaption != nil)
    }

    @Test func anInterruptionStopsAndResumesOnlyIfTheListenerDidNotStop() {
        let (player, engine, _) = make()
        player.play(Self.wbur)
        engine.send(.playing)
        engine.send(.interrupted)
        #expect(player.state == .stopped)
        engine.send(.mayResume)
        #expect(player.state == .connecting)

        engine.send(.playing)
        player.stop()
        engine.send(.mayResume)
        #expect(player.state == .stopped)
    }

    @Test func eventsAfterLeavingAreIgnored() {
        let (player, engine, _) = make()
        player.play(Self.wbur)
        player.leave()
        engine.send(.playing)
        engine.send(.title("Khruangbin - Maria También"))
        #expect(player.state == .idle)
        #expect(player.song == nil)
    }

    @Test func theSongOnAirIsMatchedOnSpotifyOnce() async {
        let searches = Searches()
        let (player, engine, _) = make(results: [item(Self.maria)], searches: searches)
        player.play(Self.wbur)
        engine.send(.title("Khruangbin - Maria También"))
        #expect(player.song == LiveSong(artist: "Khruangbin", title: "Maria También", raw: "Khruangbin - Maria También"))
        await lookupFinishes(player)
        #expect(player.match == Self.maria)
        #expect(!player.isMatching)
        // The same title again (streams repeat it) does not search again.
        engine.send(.title("Khruangbin - Maria También"))
        await lookupFinishes(player)
        #expect(await searches.queries == ["Maria También Khruangbin"])
    }

    @Test func aSongNotOnSpotifyHasNoMatch() async {
        let (player, engine, _) = make(results: [item(Self.maria)])
        player.play(.wers)
        engine.send(.title("Local Band - Basement Demo"))
        await lookupFinishes(player)
        #expect(player.song?.title == "Basement Demo")
        #expect(player.match == nil)
        #expect(!player.isMatching)
    }

    @Test func changingStationsForgetsTheSong() async {
        let (player, engine, _) = make(results: [item(Self.maria)])
        player.play(Self.wbur)
        engine.send(.title("Khruangbin - Maria También"))
        await lookupFinishes(player)
        player.play(.wers)
        #expect(player.song == nil)
        #expect(player.match == nil)
    }

    @Test func reactionsNeedASpotifyMatch() async {
        let (player, engine, _) = make()
        player.play(.wers)
        engine.send(.title("Station ID"))
        await player.toggleReaction("🔥")
        #expect(player.currentReactions.isEmpty)
        #expect(player.notice != nil)
    }

    @Test func aFailedLookupIsTriedAgainNextTime() async {
        let searches = Searches()
        await searches.fail(1)
        let (player, engine, _) = make(results: [item(Self.maria)], searches: searches)
        player.play(Self.wbur)
        engine.send(.title("Khruangbin - Maria También"))
        await lookupFinishes(player)
        #expect(player.match == nil)
        #expect(!player.isMatching)
        // Back online: tuning away and back looks the song up again instead of remembering "not on Spotify".
        player.play(.wers)
        player.play(Self.wbur)
        engine.send(.title("Khruangbin - Maria También"))
        await lookupFinishes(player)
        #expect(player.match == Self.maria)
        #expect(await searches.queries.count == 2)
    }

    @Test func signingOutForgetsReactionsIncludingOnesStillBeingSent() async {
        let gate = Gate()
        let (player, engine, _) = make(results: [item(Self.maria)], gate: gate)
        player.play(Self.wbur)
        engine.send(.title("Khruangbin - Maria También"))
        await lookupFinishes(player)
        let pending = Task { await player.toggleReaction("🔥") }
        await settle()
        #expect(player.currentReactions == ["🔥"])
        player.resetAccount()
        await gate.release()
        await pending.value
        #expect(!player.isActive)
        // The next account hears the same song with no reactions carried over.
        player.play(Self.wbur)
        engine.send(.title("Khruangbin - Maria También"))
        await lookupFinishes(player)
        #expect(player.match == Self.maria)
        #expect(player.currentReactions.isEmpty)
        #expect(player.notice == nil)
    }

    @Test func reactionsToggleOnTheMatchedSong() async {
        let (player, engine, _) = make(results: [item(Self.maria)])
        player.play(Self.wbur)
        engine.send(.title("Khruangbin - Maria También"))
        await lookupFinishes(player)
        await player.toggleReaction("🔥")
        #expect(player.currentReactions == ["🔥"])
        await player.toggleReaction("🔥")
        #expect(player.currentReactions.isEmpty)
    }

    @Test func kexpReadsTheSongFromItsPlaylistNotTheStreamTitle() async {
        let searches = Searches()
        let feed = Feed([.song(LiveSong(artist: "Khruangbin", title: "Maria También", raw: "Khruangbin - Maria También"))])
        let (player, engine, _) = make(results: [item(Self.maria)], searches: searches, feed: feed)
        player.play(.kexp)
        engine.send(.playing)
        // KEXP's stream text names the show, not the song.
        engine.send(.title("\"The Morning Show with Troy Nelson\""))
        #expect(player.program == "The Morning Show with Troy Nelson")
        await eventually { player.match != nil }
        #expect(player.song?.title == "Maria También")
        #expect(player.match == Self.maria)
        #expect(await !searches.queries.contains { $0.contains("Troy Nelson") })
        player.stop()
    }

    @Test func anAirBreakClearsTheSongUntilTheNextOne() async {
        let feed = Feed([.song(LiveSong(artist: "Khruangbin", title: "Maria También", raw: "Khruangbin - Maria También"))])
        let (player, engine, _) = make(results: [item(Self.maria)], feed: feed)
        player.play(.kexp)
        engine.send(.playing)
        await eventually { player.match != nil }
        await feed.push(.airBreak)
        await eventually { player.onAirBreak }
        #expect(player.song == nil)
        #expect(player.match == nil)
        await feed.push(.song(LiveSong(artist: "Khruangbin", title: "Maria También", raw: "Khruangbin - Maria También")))
        await eventually { player.match != nil }
        #expect(!player.onAirBreak)
        player.stop()
    }

    @Test func stoppingStopsReadingThePlaylist() async {
        let feed = Feed([.airBreak])
        let (player, engine, _) = make(feed: feed)
        player.play(.kexp)
        engine.send(.playing)
        await eventually { player.onAirBreak }
        player.stop()
        try? await Task.sleep(for: .milliseconds(30))
        let reads = await feed.reads
        try? await Task.sleep(for: .milliseconds(60))
        #expect(await feed.reads == reads)
    }

    @Test func aMissIsSearchedAgainWithArtistAndTitleFields() async {
        let searches = Searches()
        let (player, engine, _) = make(searches: searches, answers: { query in
            query.hasPrefix("track:") ? [Radio.CrateItem(id: "p", kind: .track, spotifyId: "p", title: "People", subtitle: "Tunde Adebimpe",
                                                          artworkUrl: nil, track: Radio.Track(spotifyId: "p", uri: "spotify:track:p", title: "People",
                                                          artist: "Tunde Adebimpe", artistId: "t", album: "Thee Black Boltz", albumId: "b",
                                                          artworkUrl: nil, durationMs: 1000))] : []
        })
        player.play(Self.wbur)
        engine.send(.title("Tunde Adebimpe - People"))
        await lookupFinishes(player)
        #expect(player.match?.title == "People")
        #expect(await searches.queries == ["People Tunde Adebimpe", "track:\"People\" artist:\"Tunde Adebimpe\""])
    }

    @Test func aSongNotFoundIsLookedUpAgainLater() async {
        let searches = Searches()
        let (player, engine, _) = make(searches: searches)
        player.play(Self.wbur)
        engine.send(.title("Local Band - Basement Demo"))
        await lookupFinishes(player)
        #expect(player.match == nil)
        player.play(.wers)
        player.play(Self.wbur)
        engine.send(.title("Local Band - Basement Demo"))
        await lookupFinishes(player)
        #expect(await searches.queries.count == 4)
    }
}

@Suite struct LivePlaylistFeedTests {
    private func entry(_ json: String) -> LivePlaylistEntry? { LivePlaylistFeed.kexp(Data(json.utf8)) }

    @Test func aTrackPlayIsTheSongOnAir() {
        let parsed = entry(#"{"results":[{"play_type":"trackplay","artist":"Tunde Adebimpe","song":"People","album":"Thee Black Boltz"}]}"#)
        #expect(parsed == .song(LiveSong(artist: "Tunde Adebimpe", title: "People", raw: "Tunde Adebimpe - People")))
    }

    @Test func anAirBreakIsNotASong() {
        #expect(entry(#"{"results":[{"play_type":"airbreak","artist":null,"song":null}]}"#) == .airBreak)
    }

    @Test func anEmptyOrBrokenFeedSaysNothing() {
        #expect(entry(#"{"results":[]}"#) == nil)
        #expect(entry("not json") == nil)
    }
}

@Suite struct JukeLockSettingTests {
    @Test func lockingIsOnUntilTheListenerTurnsItOff() {
        let defaults = UserDefaults(suiteName: "lock.tests.\(UUID().uuidString)")!
        #expect(JukeLockSetting.isOn(defaults))
        defaults.set(false, forKey: JukeLockSetting.key)
        #expect(!JukeLockSetting.isOn(defaults))
        defaults.set(true, forKey: JukeLockSetting.key)
        #expect(JukeLockSetting.isOn(defaults))
    }
}

@MainActor @Suite struct LiveStationStoreTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "live.tests.\(UUID().uuidString)")! }

    @Test func builtInStationsAreWERSAndKEXPInFrequencyOrder() {
        let store = LiveStationStore(defaults: defaults())
        #expect(store.stations.map(\.name) == ["WERS", "KEXP"])
        #expect(store.stations.map(\.frequency) == [88.9, 90.3])
        #expect(store.stations.allSatisfy { $0.streamURL.scheme == "https" })
    }

    @Test func addedStationsAreSavedAndSorted() throws {
        let suite = defaults()
        let store = LiveStationStore(defaults: suite)
        let added = try store.add(name: " WFUV ", frequency: "90,7", streamURL: "https://onair.wfuv.org/onair-hi")
        #expect(added.name == "WFUV")
        #expect(added.frequency == 90.7)
        #expect(!added.isBuiltIn)
        #expect(store.stations.map(\.name) == ["WERS", "KEXP", "WFUV"])
        let reloaded = LiveStationStore(defaults: suite)
        #expect(reloaded.stations.map(\.name) == ["WERS", "KEXP", "WFUV"])
        reloaded.remove(added.id)
        #expect(LiveStationStore(defaults: suite).custom.isEmpty)
    }

    @Test func builtInStationsCannotBeRemoved() {
        let store = LiveStationStore(defaults: defaults())
        store.remove(LiveStation.wers.id)
        #expect(store.station(LiveStation.wers.id) != nil)
    }

    @Test func badInputIsExplained() {
        #expect(throws: LiveStationStore.ValidationError.missingName) { try LiveStationStore.validate(name: "  ", frequency: "90.3", streamURL: "https://a.b/c") }
        #expect(throws: LiveStationStore.ValidationError.badFrequency) { try LiveStationStore.validate(name: "X", frequency: "120", streamURL: "https://a.b/c") }
        #expect(throws: LiveStationStore.ValidationError.badFrequency) { try LiveStationStore.validate(name: "X", frequency: "FM", streamURL: "https://a.b/c") }
        #expect(throws: LiveStationStore.ValidationError.badURL) { try LiveStationStore.validate(name: "X", frequency: "90.3", streamURL: "wers.org") }
        #expect(throws: LiveStationStore.ValidationError.badURL) { try LiveStationStore.validate(name: "X", frequency: "90.3", streamURL: "ftp://a.b/c") }
    }
}

@Suite struct LiveStreamTitleTests {
    @Test func splitsArtistAndTitle() {
        #expect(LiveStreamTitle.parse("Phoebe Bridgers - Bobby") == LiveSong(artist: "Phoebe Bridgers", title: "Bobby", raw: "Phoebe Bridgers - Bobby"))
        #expect(LiveStreamTitle.parse("'Eva Walker - Early'")?.title == "Early")
        // Only the first " - " separates the artist; the rest belongs to the title.
        #expect(LiveStreamTitle.parse("Wilco - Jesus, Etc. - Live")?.title == "Jesus, Etc. - Live")
    }

    @Test func keepsTextThatIsNotASong() {
        let song = LiveStreamTitle.parse("KEXP 90.3 FM")
        #expect(song?.artist == "")
        #expect(song?.title == "KEXP 90.3 FM")
        #expect(song?.hasArtistAndTitle == false)
        #expect(LiveStreamTitle.parse("  ") == nil)
        #expect(LiveStreamTitle.parse(nil) == nil)
    }
}

@Suite struct LiveSongMatchTests {
    private func track(_ title: String, _ artist: String, id: String = "id") -> Radio.CrateItem {
        let track = Radio.Track(spotifyId: id, uri: "spotify:track:\(id)", title: title, artist: artist, artistId: nil, album: nil,
                                albumId: nil, artworkUrl: nil, durationMs: 1)
        return Radio.CrateItem(id: Radio.ID(id), kind: .track, spotifyId: id, title: title, subtitle: artist, artworkUrl: nil, track: track)
    }

    private func song(_ artist: String, _ title: String) -> LiveSong { LiveSong(artist: artist, title: title, raw: "\(artist) - \(title)") }

    @Test func picksTheSameSongBySameArtist() {
        let items = [track("Bobby (Cover)", "Someone Else", id: "x"), track("Bobby", "Phoebe Bridgers", id: "pb")]
        #expect(LiveSongMatch.best(items, for: song("Phoebe Bridgers", "Bobby"))?.spotifyId == "pb")
    }

    @Test func toleratesRemastersFeaturesAccentsAndAmpersands() {
        #expect(LiveSongMatch.best([track("Heroes - 2017 Remaster", "David Bowie")], for: song("David Bowie", "Heroes")) != nil)
        #expect(LiveSongMatch.best([track("Maria También", "Khruangbin")], for: song("Khruangbin", "Maria Tambien")) != nil)
        #expect(LiveSongMatch.best([track("Sunflower (feat. Guest)", "Post Malone, Swae Lee")], for: song("Post Malone & Swae Lee", "Sunflower")) != nil)
        #expect(LiveSongMatch.best([track("The Boxer", "Simon & Garfunkel")], for: song("Simon and Garfunkel", "The Boxer")) != nil)
    }

    @Test func anArtistWhoseNameContainsAnotherIsADifferentArtist() {
        #expect(LiveSongMatch.best([track("Sexy Boy", "Air Supply")], for: song("Air", "Sexy Boy")) == nil)
        #expect(LiveSongMatch.best([track("Sexy Boy", "Air")], for: song("Air", "Sexy Boy")) != nil)
        #expect(LiveSongMatch.best([track("Go With the Flow", "Queens of the Stone Age")], for: song("Queen", "Go With the Flow")) == nil)
    }

    @Test func titleTextThatNamesTheSongIsKept() {
        let parts = [track("Shine On You Crazy Diamond (Parts I-V)", "Pink Floyd", id: "a"),
                     track("Shine On You Crazy Diamond (Parts VI-IX)", "Pink Floyd", id: "b")]
        #expect(LiveSongMatch.best(parts, for: song("Pink Floyd", "Shine On You Crazy Diamond (Parts VI-IX)"))?.spotifyId == "b")
        #expect(LiveSongMatch.stripped("Song (Parts I-V)") == "Song (Parts I-V)")
        #expect(LiveSongMatch.stripped("Song (feat. Guest) [2011 Remaster]") == "Song")
        #expect(LiveSongMatch.stripped("Song - Live at the BBC") == "Song")
        #expect(LiveSongMatch.stripped("Song - Radio Edit") == "Song")
        #expect(LiveSongMatch.stripped("Song - Part Two") == "Song - Part Two")
    }

    @Test func rejectsADifferentSongOrArtist() {
        #expect(LiveSongMatch.best([track("Early Days", "Eva Walker")], for: song("Eva Walker", "Early")) == nil)
        #expect(LiveSongMatch.best([track("Early", "Someone Else")], for: song("Eva Walker", "Early")) == nil)
        #expect(LiveSongMatch.best([track("Bobby", "Phoebe Bridgers")], for: LiveSong(artist: "", title: "Bobby", raw: "Bobby")) == nil)
    }
}

@Suite struct LiveDialTests {
    private func slot(_ id: String, _ frequency: Double) -> FMDial.Slot { FMDial.Slot(mark: .station(Radio.ID(id)), frequency: frequency) }
    private func juke(_ id: String) -> LiveDial.Target { .juke(.station(Radio.ID(id))) }
    private func close(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.0001 } ?? false }

    /// Card positions left to right, by target.
    private func order(_ layout: [LiveDial.Target: Double]) -> [LiveDial.Target] { layout.sorted { $0.value < $1.value }.map(\.key) }

    private func apart(_ layout: [LiveDial.Target: Double]) -> Bool {
        let sorted = layout.values.sorted()
        return zip(sorted, sorted.dropFirst()).allSatisfy { $1 - $0 >= LiveDial.spacing - 0.0001 }
    }

    @Test func cardsWithRoomSitOnTheirOwnFrequencies() {
        let layout = LiveDial.layout(juke: [slot("mine", 95.1)], live: [LiveStation.wers])
        #expect(close(layout[.live("builtin.wers")], 88.9))
        #expect(close(layout[juke("mine")], 95.1))
        #expect(close(layout[.juke(.newStation)], FMDial.newSlot))
    }

    @Test func crowdedCardsKeepFrequencyOrderAndSpreadOutJustEnough() {
        // The fixture dial: My Station 88.7, WERS 88.9, KEXP 90.3, Sunday Slow 92.3, Night Drive 97.1.
        let layout = LiveDial.layout(juke: [slot("mine", 88.7), slot("sunday", 92.3), slot("night", 97.1)],
                                     live: [LiveStation.kexp, LiveStation.wers])
        #expect(order(layout) == [juke("mine"), .live("builtin.wers"), .live("builtin.kexp"), juke("sunday"), juke("night"), .juke(.newStation)])
        #expect(apart(layout))
        #expect(layout.values.allSatisfy { $0 >= FMDial.lowest - 0.0001 })
        // Night Drive has room, so it stays put; the crowd at the bottom of the band starts at 88.1.
        #expect(close(layout[juke("night")], 97.1))
        #expect(close(layout[juke("mine")], FMDial.lowest))
        #expect(close(layout[.live("builtin.wers")], FMDial.lowest + LiveDial.spacing))
    }

    @Test func aCrowdInTheMiddleCentresOnTheFrequenciesItWants() {
        let layout = LiveDial.layout(juke: [slot("a", 98.0)], live: [LiveStation(id: "b", name: "B", frequency: 98.2,
                                     streamURL: URL(string: "https://x.y")!, city: nil, isBuiltIn: false)])
        #expect(close(layout[juke("a")], 98.1 - LiveDial.spacing / 2))
        #expect(close(layout[.live("b")], 98.1 + LiveDial.spacing / 2))
    }

    @Test func tooManyCardsStillFitTheBandInOrder() {
        let slots = (0..<10).map { slot("s\($0)", 88.1 + Double($0) * 2.2) }
        let live = (0..<4).map { LiveStation(id: "l\($0)", name: "L\($0)", frequency: 89.1 + Double($0) * 4, streamURL: URL(string: "https://x.y")!,
                                             city: nil, isBuiltIn: false) }
        let layout = LiveDial.layout(juke: slots, live: live)
        #expect(layout.count == 15)
        #expect(layout.values.allSatisfy { $0 >= FMDial.lowest - 0.0001 && $0 <= FMDial.newSlot + 0.0001 })
        #expect(close(layout[.juke(.newStation)], FMDial.newSlot))
        let values = order(layout).map { layout[$0]! }
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 < $1 })
    }

    @Test func aDragSettlesOnTheNearestCardOfEitherKind() {
        let slots = [slot("mine", 95.1), FMDial.Slot(mark: .newStation, frequency: FMDial.newSlot)]
        let live = [LiveStation.wers, LiveStation.kexp]
        let layout = LiveDial.layout(juke: slots, live: live)
        let kexp = layout[.live("builtin.kexp")]!
        #expect(LiveDial.nearest(to: kexp + 0.3, juke: slots, live: live)?.target == .live("builtin.kexp"))
        #expect(LiveDial.nearest(to: 94.0, juke: slots, live: live)?.target == juke("mine"))
        #expect(LiveDial.nearest(to: 88.2, juke: slots, live: live)?.target == .live("builtin.wers"))
        #expect(LiveDial.nearest(to: 110, juke: slots, live: live)?.target == .juke(.newStation))
    }
}

@MainActor @Suite struct PlayerTransportLiveTests {
    @MainActor private final class FakeRadio: TransportRadio {
        var isOnAir = true
        var isPlaying = false
        var calls: [String] = []
        func previous() async { calls.append("previous") }
        func togglePlayPause() async { calls.append("toggle") }
        func skip() async { calls.append("skip") }
    }

    @MainActor private final class FakeLive: TransportLive {
        var isActive = true
        var isPlaying = true
        var toggles = 0
        func togglePlayPause() { toggles += 1; isPlaying.toggle() }
    }

    private func make() -> (PlayerTransport, FakeRadio, FakeLive) {
        let radio = FakeRadio(), live = FakeLive()
        return (PlayerTransport(radio: radio, live: live, token: { "t" }, externalIsPlaying: { false }, externalSource: { .uncontrollable }), radio, live)
    }

    @Test func aLiveStationOwnsPlayStopAndHasNoSkipping() async {
        let (transport, radio, live) = make()
        #expect(transport.drivesLive)
        #expect(transport.isControllable)
        #expect(!transport.canStep)
        #expect(transport.isPlaying)
        await transport.press(.playPause)
        #expect(live.toggles == 1)
        #expect(!transport.isPlaying)
        await transport.press(.next)
        await transport.press(.previous)
        #expect(live.toggles == 1)
        #expect(radio.calls.isEmpty)
    }

    @Test func withoutALiveStationJukeRadioIsInCharge() async {
        let (transport, radio, live) = make()
        live.isActive = false
        #expect(transport.canStep)
        await transport.press(.next)
        #expect(radio.calls == ["skip"])
        #expect(live.toggles == 0)
    }
}
