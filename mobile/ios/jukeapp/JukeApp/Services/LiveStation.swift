import Foundation
import Observation

/// A real radio station heard through its internet stream ("live" on the dial), as opposed to a Juke station that
/// Juke programs on Spotify.
struct LiveStation: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    /// MHz, shown on the dial's LIVE lane. Any tenth from 88.0 to 108.0.
    var frequency: Double
    var streamURL: URL
    var city: String?
    var isBuiltIn: Bool

    var frequencyLabel: String { String(format: "%.1f", frequency) }

    static let wers = LiveStation(
        id: "builtin.wers", name: "WERS", frequency: 88.9,
        streamURL: URL(string: "https://playerservices.streamtheworld.com/api/livestream-redirect/WERSFMAAC.aac")!,
        city: "Boston", isBuiltIn: true
    )
    static let kexp = LiveStation(
        id: "builtin.kexp", name: "KEXP", frequency: 90.3,
        streamURL: URL(string: "https://kexp.streamguys1.com/kexp160.aac")!,
        city: "Seattle", isBuiltIn: true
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
