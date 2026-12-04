import SwiftUI

/// Now Playing for a live station: the station, the song on air (matched on Spotify when possible), play/stop,
/// reactions, and the tuner to get back to Juke stations.
struct LiveNowPlayingCard: View {
    @Environment(VibeAppModel.self) private var model
    @State private var detail: DetailRoute?
    @Binding var tunerOpen: Bool
    @ScaledMetric(relativeTo: .body) private var tunerReserve = TunerDrawerStyle.reserve

    var body: some View {
        let live = model.live
        ScrollView {
            VStack(spacing: 12) {
                LiveStationHeader()
                LiveArtwork()
                VStack(spacing: 4) {
                    Text(title).font(.title2.bold()).multilineTextAlignment(.center).lineLimit(2)
                        .accessibilityIdentifier("live.title")
                    if let track = live.match, let route = DetailRoute.artist(of: track) {
                        Button { detail = route } label: { Text(track.artist).foregroundStyle(.secondary).lineLimit(1) }
                            .buttonStyle(.plain).accessibilityHint("Opens the details")
                    } else {
                        Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let track = live.match, let album = track.album {
                        if let route = DetailRoute.album(of: track) {
                            Button { detail = route } label: { Text(album).font(.caption).foregroundStyle(.tertiary).lineLimit(1) }
                                .buttonStyle(.plain)
                        } else {
                            Text(album).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                        }
                    }
                    if let caption = matchCaption ?? live.statusCaption {
                        Text(caption).font(.caption.weight(.semibold)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .accessibilityIdentifier("live.status")
                    }
                }
                LiveTransport()
                LiveReactionStrip()
                if let notice = live.notice {
                    Text(notice).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .contentMargins(.bottom, tunerReserve, for: .scrollContent)
        .overlay(alignment: .bottom) { TunerDrawer(expanded: $tunerOpen).padding(.bottom, 8) }
        .detailSheet($detail)
        .accessibilityIdentifier("live.card")
    }

    private var title: String {
        let live = model.live
        return live.match?.title ?? live.song?.title ?? "Live on \(live.station?.name ?? "the radio")"
    }

    private var subtitle: String {
        let live = model.live
        if let artist = live.song?.artist, !artist.isEmpty { return artist }
        // KEXP's stream names the show and DJ ("Troy Nelson - The Morning Show").
        if live.song == nil, let program = live.program { return program }
        if let city = live.station?.city { return "Live from \(city)" }
        return "Live radio"
    }

    /// Only while playing, so a stopped or failed stream says that instead.
    private var matchCaption: String? {
        let live = model.live
        guard live.state == .playing else { return nil }
        if live.onAirBreak { return "Between songs" }
        guard let song = live.song else { return nil }
        if live.isMatching { return "Looking it up on Spotify…" }
        if live.match == nil, song.hasArtistAndTitle { return "Not on Spotify" }
        return nil
    }
}

private struct LiveStationHeader: View {
    @Environment(VibeAppModel.self) private var model

    var body: some View {
        let station = model.live.station
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(station?.name ?? "Live radio").font(.headline)
                Text("FM \(station?.frequencyLabel ?? "")\(station?.city.map { " · \($0)" } ?? "")")
                    .font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            LiveBadge(on: model.live.state == .playing)
        }
    }
}

/// The red LIVE badge; its dot glows while the stream plays.
struct LiveBadge: View {
    var on = true

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(on ? Color.red : Color.secondary).frame(width: 7, height: 7)
            Text("LIVE").font(.caption2.weight(.heavy)).tracking(0.8)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Color.red.opacity(on ? 0.16 : 0.06), in: Capsule())
        .foregroundStyle(on ? Color.red : Color.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(on ? "Live, on air" : "Live station, stopped")
    }
}

/// The song's Spotify artwork, or the station's call sign while there is none.
private struct LiveArtwork: View {
    @Environment(VibeAppModel.self) private var model

    var body: some View {
        let live = model.live
        GeometryReader { geo in
            let side = min(geo.size.width, 320)
            ZStack {
                stationFace(live.station)
                if let url = live.match?.artworkURL {
                    AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                }
            }
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
            .frame(maxWidth: .infinity)
            .contextMenu {
                if live.match != nil {
                    Button("Start radio from this song", systemImage: "dot.radiowaves.left.and.right") { Task { await model.startRadioFromLiveSong() } }
                    Button("Save this moment", systemImage: "bookmark") { Task { await model.saveLiveMoment() } }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 320)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(live.match.map { "\($0.title) by \($0.artist), on \(live.station?.name ?? "live radio")" } ?? "\(live.station?.name ?? "Live radio"), live")
    }

    private func stationFace(_ station: LiveStation?) -> some View {
        ZStack {
            LinearGradient(colors: [model.atmosphere.primary.opacity(0.85), model.atmosphere.primary.opacity(0.35)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 6) {
                Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 40, weight: .semibold))
                Text(station?.name ?? "LIVE").font(.system(size: 44, weight: .heavy, design: .rounded)).minimumScaleFactor(0.4).lineLimit(1)
                Text("FM \(station?.frequencyLabel ?? "")").font(.headline.monospaced())
            }
            .foregroundStyle(.white)
            .padding(24)
        }
    }
}

/// Play/stop in the middle, the menu at the leading edge (as on Juke radio). No previous or next on a live stream.
private struct LiveTransport: View {
    @Environment(VibeAppModel.self) private var model

    var body: some View {
        let live = model.live
        CenteredControlsRow {
            menu
        } center: {
            Button { live.togglePlayPause() } label: {
                Image(systemName: live.isPlaying ? "stop.circle.fill" : "play.circle.fill").font(.system(size: 64))
            }
            .accessibilityLabel(live.isPlaying ? "Stop" : "Play")
            .accessibilityIdentifier("live.playStop")
        }
        .foregroundStyle(model.atmosphere.primary)
    }

    private var menu: some View {
        Menu {
            Button("Save this moment", systemImage: "bookmark") { Task { await model.saveLiveMoment() } }
                .disabled(model.live.match == nil)
            Button("Start radio from this song", systemImage: "dot.radiowaves.left.and.right") { Task { await model.startRadioFromLiveSong() } }
                .disabled(model.live.match == nil)
            if let station = model.radio.currentStation {
                Button("Back to \(station.name)", systemImage: "arrow.uturn.backward") { Task { await model.tuneJuke(station.id) } }
            }
            Button("Add a live station", systemImage: "antenna.radiowaves.left.and.right") { model.addingLiveStation = true }
        } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(minWidth: 44, minHeight: 44) }
            .accessibilityIdentifier("live.more")
    }
}

/// Emoji reactions for the song on air (it must have been found on Spotify).
private struct LiveReactionStrip: View {
    @Environment(VibeAppModel.self) private var model

    var body: some View {
        let live = model.live
        let selected = live.currentReactions
        let choices = Array(NSOrderedSet(array: RadioController.defaultStripEmoji + model.radio.recentEmojiReactions + selected)
            .compactMap { $0 as? String }.prefix(7))
        HStack(spacing: 8) {
            ForEach(choices, id: \.self) { emoji in
                let on = selected.contains(emoji)
                Button { Task { await live.toggleReaction(emoji) } } label: {
                    Text(emoji).font(.title3).frame(width: 40, height: 40)
                        .background(on ? model.atmosphere.primary.opacity(0.3) : Color.secondary.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(emoji)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .disabled(live.match == nil)
        .opacity(live.match == nil ? 0.45 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live.reactions")
    }
}
