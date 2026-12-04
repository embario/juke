import Foundation
import Observation

/// A real radio station heard through its internet stream ("live" on the dial), as opposed to a Juke station that
/// Juke programs on Spotify.
struct LiveStation: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    /// MHz, shown on the dial. Any tenth from 88.0 to 108.0.
    var frequency: Double
    var streamURL: URL
    var city: String?
    var isBuiltIn: Bool
    /// Where the song on air comes from when the stream's own metadata doesn't name it (KEXP's names the DJ and show).
    var playlist: LivePlaylist? = nil

    var frequencyLabel: String { String(format: "%.1f", frequency) }

    static let wers = LiveStation(
        id: "builtin.wers", name: "WERS", frequency: 88.9,
        streamURL: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/WERSFMAAC.aac")!,
        city: "Boston", isBuiltIn: true
    )
    static let kexp = LiveStation(
        id: "builtin.kexp", name: "KEXP", frequency: 90.3,
        streamURL: URL(string: "https://kexp.streamguys1.com/kexp160.aac")!,
        city: "Seattle", isBuiltIn: true, playlist: .kexp
    )
    static let builtIn = [wers, kexp]

    static let frequencyRange: ClosedRange<Double> = 88.0...108.0
}

/// The live stations on this phone: the built-in ones plus any the listener added (kept in `UserDefaults`).
@MainActor
@Observable
final class LiveStationStore {
    static let defaultsKey = "juke.live.customStations"

    private(set) var custom: [LiveStation]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([LiveStation].self, from: data) {
            custom = saved.filter { !$0.isBuiltIn }
        } else {
            custom = []
        }
    }

    /// Every live station, lowest frequency first.
    var stations: [LiveStation] { (LiveStation.builtIn + custom).sorted { $0.frequency < $1.frequency } }

    func station(_ id: String?) -> LiveStation? {
        guard let id else { return nil }
        return stations.first { $0.id == id }
    }

    enum ValidationError: LocalizedError, Equatable {
        case missingName, badFrequency, badURL

        var errorDescription: String? {
            switch self {
            case .missingName: "Give the station a name."
            case .badFrequency: "Use a frequency between 88.0 and 108.0, like 90.3."
            case .badURL: "Paste the station’s stream link, starting with https:// or http://."
            }
        }
    }

    /// Checks the form's text and returns cleaned values.
    nonisolated static func validate(name: String, frequency: String, streamURL: String) throws -> (name: String, frequency: Double, url: URL) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { throw ValidationError.missingName }
        let number = frequency.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(number), LiveStation.frequencyRange.contains(value) else { throw ValidationError.badFrequency }
        let link = streamURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { throw ValidationError.badURL }
        return (String(cleanName.prefix(40)), (value * 10).rounded() / 10, url)
    }

    @discardableResult
    func add(name: String, frequency: String, streamURL: String) throws -> LiveStation {
        let value = try Self.validate(name: name, frequency: frequency, streamURL: streamURL)
        let station = LiveStation(id: "custom.\(UUID().uuidString)", name: value.name, frequency: value.frequency,
                                  streamURL: value.url, city: nil, isBuiltIn: false)
        custom.append(station)
        save()
        return station
    }

    /// Built-in stations stay.
    func remove(_ id: String) {
        custom.removeAll { $0.id == id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(custom) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// The song a live station says it is playing.
struct LiveSong: Equatable, Sendable {
    let artist: String
    let title: String
    /// The stream's text as sent, shown when it is not "Artist - Title".
    let raw: String

    var hasArtistAndTitle: Bool { !artist.isEmpty && !title.isEmpty }
}

/// Reads the stream's `StreamTitle` ("Artist - Title").
enum LiveStreamTitle {
    static func parse(_ text: String?) -> LiveSong? {
        guard let text else { return nil }
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\"")))
        guard !raw.isEmpty, raw != "-" else { return nil }
        if let range = raw.range(of: " - ") {
            let artist = raw[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let title = raw[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !artist.isEmpty, !title.isEmpty { return LiveSong(artist: artist, title: title, raw: raw) }
        }
        return LiveSong(artist: "", title: raw, raw: raw)
    }
}

/// Picks the Spotify track that is really the song on air, or none.
enum LiveSongMatch {
    static func query(for song: LiveSong) -> String { "\(song.title) \(song.artist)" }

    /// The searches to try in turn: a plain one first, then Spotify's field filters on the bare title and first artist,
    /// which finds songs with common titles ("People") that a plain search ranks below others.
    static func queries(for song: LiveSong) -> [String] {
        let quoted = { (text: String) in text.replacingOccurrences(of: "\"", with: " ").trimmingCharacters(in: .whitespaces) }
        let fielded = "track:\"\(quoted(stripped(song.title)))\" artist:\"\(quoted(primaryArtist(song.artist)))\""
        return [query(for: song), fielded]
    }

    static func best(_ items: [Radio.CrateItem], for song: LiveSong) -> Radio.Track? {
        guard song.hasArtistAndTitle else { return nil }
        let wantTitle = normalized(stripped(song.title))
        let wantArtist = normalized(primaryArtist(song.artist))
        guard !wantTitle.isEmpty, !wantArtist.isEmpty else { return nil }
        return items.compactMap(\.track).first { track in
            // The same first-credited artist, exactly: "Air" is not "Air Supply", nor "Queen" "Queens of the Stone Age".
            normalized(stripped(track.title)) == wantTitle && normalized(primaryArtist(track.artist)) == wantArtist
        }
    }

    /// Lowercase letters and digits only, single-spaced, no accents, "&" read as "and".
    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
        let words = folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return words.joined(separator: " ")
    }

    /// Drops credits and release notes such as "(feat. …)", "[Live]" and "- Remastered 2011", but keeps the rest of the
    /// title: "(Parts I-V)" and "(Parts VI-IX)" are different songs.
    static func stripped(_ title: String) -> String {
        var value = title.replacing(#/\s*[\(\[]([^\)\]]*)[\)\]]/#) { match in
            isAnnotation(String(match.output.1)) ? "" : String(match.output.0)
        }
        if let suffix = value.firstMatch(of: #/\s+-\s+(.*)$/#), isAnnotation(String(suffix.output.1)) {
            value.removeSubrange(suffix.range)
        }
        value = value.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? title : value
    }

    /// A featured artist, a remaster, a live or edited take: notes about a release, not part of the song's name.
    static func isAnnotation(_ text: String) -> Bool {
        let value = text.lowercased().trimmingCharacters(in: .whitespaces)
        return value.contains(#/^(feat\.?|ft\.?|featuring|with)\s/#)
            || value.contains(#/remaster/#)
            || value.contains(#/^(live|edit|radio edit|mono|stereo|explicit|clean|single|bonus track)\b/#)
            || value.contains(#/\b(radio edit|single version|album version|radio version|mono version|stereo version|bonus track)\b/#)
    }

    /// The first credited artist ("Artist feat. Guest", "A & B", "A, B" → "Artist" / "A").
    static func primaryArtist(_ artist: String) -> String {
        var value = artist
        for separator in [" feat. ", " feat ", " ft. ", " featuring ", " with ", ", ", " x ", " / ", " & ", " and "] {
            if let range = value.range(of: separator, options: .caseInsensitive) { value = String(value[..<range.lowerBound]) }
        }
        return value
    }
}

/// A station's own "now playing" feed, read in place of the stream's metadata.
enum LivePlaylist: String, Codable, Hashable, Sendable {
    /// api.kexp.org: the song, artist and album of every play, and air breaks between them.
    case kexp
}

/// What a station's playlist says is on air.
enum LivePlaylistEntry: Equatable, Sendable {
    case song(LiveSong)
    /// The DJ is talking, or a station ID or ad is running.
    case airBreak
}

enum LivePlaylistFeed {
    static let kexpURL = URL(string: "https://api.kexp.org/v2/plays/?format=json&limit=1")!

    static func fetch(_ playlist: LivePlaylist) async throws -> LivePlaylistEntry? {
        switch playlist {
        case .kexp:
            var request = URLRequest(url: kexpURL, timeoutInterval: 10)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, _) = try await URLSession.shared.data(for: request)
            return kexp(data)
        }
    }

    /// The latest play in KEXP's feed: `trackplay` (artist, song) or `airbreak`.
    static func kexp(_ data: Data) -> LivePlaylistEntry? {
        struct Page: Decodable { let results: [Play] }
        struct Play: Decodable {
            let play_type: String
            let artist: String?
            let song: String?
        }
        guard let play = (try? JSONDecoder().decode(Page.self, from: data))?.results.first else { return nil }
        switch play.play_type {
        case "trackplay":
            let artist = play.artist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = play.song?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { return .airBreak }
            return .song(LiveSong(artist: artist, title: title, raw: artist.isEmpty ? title : "\(artist) - \(title)"))
        case "airbreak":
            return .airBreak
        default:
            return nil
        }
    }
}
