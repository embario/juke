import SwiftUI

/// The FM dial: drag the band under the needle; it settles on the nearest
/// station (or "+ New" past the top of the band). Tap a station to tune it.
/// Juke stations and live stations (WERS, KEXP, the listener's own) share one row of cards in frequency order; a
/// live card has a red LIVE dot, and settling on one, or tapping it, starts its stream straight away.
struct FMDialView: View {
    @Environment(VibeAppModel.self) private var model
    @State private var center = 88.1
    @State private var dragDelta: CGFloat = 0
    @State private var dragging = false
    @State private var lastTick = 0
    /// When the finger last moved, so a drag that rests before letting go doesn't fling.
    @State private var lastMove = Date.distantPast
    /// A station picked up by press-and-hold, and where it would land.
    @State private var holding: (id: Radio.ID, frequency: Double)?
    /// The dial settled on "+ New": which kind of station to make.
    @State private var choosingNew = false

    var body: some View {
        let radio = model.radio
        let layout = LiveDial.layout(juke: FMDial.slots(radio.stations), live: model.liveStations.stations)
        VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ticks
                    ForEach(model.liveStations.stations) { station in
                        liveMark(station)
                            .position(x: FMDial.x(for: layout[.live(station.id)] ?? station.frequency), y: 38)
                    }
                    ForEach(radio.stations) { station in
                        stationMark(station)
                            .position(x: FMDial.x(for: (layout[.juke(.station(station.id))] ?? station.frequency)
                                                    + (holding?.id == station.id ? holding!.frequency - station.frequency : 0)),
                                      y: holding?.id == station.id ? 30 : 38)
                    }
                    newMark.position(x: FMDial.x(for: FMDial.newSlot), y: 38)
                }
                .frame(width: FMDial.bandWidth, height: LiveDial.dialHeight, alignment: .topLeading)
                .offset(x: geo.size.width / 2 + FMDial.bandOffset(center: center, dragDelta: dragDelta))
                .frame(width: geo.size.width, height: LiveDial.dialHeight, alignment: .leading)
                .overlay(alignment: .center) { Capsule().fill(Color.red.opacity(0.85)).frame(width: 2, height: LiveDial.dialHeight) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: FMDial.dragThreshold)
                    .onChanged { value in dragging = true; dragDelta = value.translation.width; lastMove = .now; tick() }
                    .onEnded { value in settle(value) })
            }
            .frame(height: LiveDial.dialHeight).clipped()
            .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            .sensoryFeedback(.selection, trigger: lastTick)
            Text(readout).font(.footnote.monospaced()).foregroundStyle(.secondary)
        }
        .onAppear { syncToTuned() }
        .onChange(of: radio.tunedStation?.id) { _, _ in if !dragging { withAnimation(.easeOut(duration: 0.4)) { syncToTuned() } } }
        .onChange(of: model.live.station?.id) { _, _ in if !dragging { withAnimation(.easeOut(duration: 0.4)) { syncToTuned() } } }
        .onChange(of: radio.stations.count) { _, _ in if !dragging { syncToTuned() } }
        .confirmationDialog("New station", isPresented: $choosingNew, titleVisibility: .visible) { newStationChoices }
        .accessibilityElement(children: .contain)
    }

    private var readout: String {
        if let live = model.live.station { return "\(live.name) · FM \(live.frequencyLabel) · LIVE" }
        guard let tuned = model.radio.tunedStation else { return "—" }
        return "\(tuned.name) · FM \(tuned.frequencyLabel)"
    }

    private var liveCenter: Double { center - Double(dragDelta) / Double(FMDial.pointsPerMHz) }

    private func tick() {
        let value = Int((liveCenter * 5).rounded())
        if value != lastTick { lastTick = value }
    }

    private func syncToTuned() {
        let layout = LiveDial.layout(juke: FMDial.slots(model.radio.stations), live: model.liveStations.stations)
        if let live = model.live.station {
            center = layout[.live(live.id)] ?? live.frequency
        } else if let tuned = model.radio.tunedStation {
            center = layout[.juke(.station(tuned.id))] ?? tuned.frequency
        }
    }

    private func settle(_ value: DragGesture.Value) {
        let velocity = Double(value.velocity.width) / 1000
        let target = FMDial.releaseCenter(tuned: center, dragDelta: value.translation.width, velocity: velocity,
                                             sinceLastMove: Date.now.timeIntervalSince(lastMove))
        let stop = LiveDial.nearest(to: target, juke: FMDial.slots(model.radio.stations), live: model.liveStations.stations)
        let from = center
        center = from - Double(value.translation.width) / Double(FMDial.pointsPerMHz)
        dragDelta = 0
        guard let stop else { dragging = false; return }
        let distance = abs(stop.frequency - center)
        withAnimation(.easeOut(duration: FMDial.tuneDuration(distance: distance))) { center = stop.frequency }
        dragging = false
        switch stop.target {
        case .live(let id):
            guard let station = model.liveStations.station(id) else { return }
            if model.live.station?.id != id || !model.live.isPlaying { Task { await model.tuneLive(station) } }
        case .juke(.station(let id)): Task { await model.tuneJuke(id) }
        case .juke(.newStation):
            choosingNew = true
            withAnimation { syncToTuned() }
        }
    }

    /// Tick marks only: cards may sit a little off their frequency when crowded, so the cards carry the numbers.
    private var ticks: some View {
        Canvas { context, size in
            let top: CGFloat = 0
            var frequency = 88.0
            while frequency <= 108.0 {
                let x = FMDial.x(for: frequency)
                let major = Int(frequency.rounded()) % 2 == 0 && abs(frequency - frequency.rounded()) < 0.01
                let path = Path { $0.move(to: CGPoint(x: x, y: top + 76)); $0.addLine(to: CGPoint(x: x, y: top + (major ? 64 : 69))) }
                context.stroke(path, with: .color(.secondary.opacity(major ? 0.7 : 0.35)), lineWidth: 1)
                frequency += 0.5
            }
        }
        .frame(width: FMDial.bandWidth, height: LiveDial.dialHeight)
        .allowsHitTesting(false)
    }

    /// A live station's card: the same size as a Juke station's, with a red LIVE dot and tag.
    private func liveMark(_ station: LiveStation) -> some View {
        let tuned = model.live.station?.id == station.id
        return VStack(spacing: 2) {
            HStack(spacing: 4) {
                Circle().fill(Color.red.opacity(tuned && model.live.isPlaying ? 1 : 0.7)).frame(width: 6, height: 6)
                Text(station.name).font(.caption.weight(.semibold)).lineLimit(1)
            }
            HStack(spacing: 4) {
                Text(station.frequencyLabel).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                Text("LIVE").font(.system(size: 8, weight: .heavy)).tracking(0.6).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5).frame(width: FMDial.itemWidth - 12)
        .background(tuned ? Color.red.opacity(0.2) : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.red.opacity(tuned ? 0.45 : 0.2), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { Task { await model.tuneLive(station) } }
        .accessibilityElement(children: .ignore)
        .accessibilityAction { Task { await model.tuneLive(station) } }
        .accessibilityLabel("\(station.name), \(station.frequencyLabel) FM, live")
        .accessibilityHint("Plays the station’s live stream")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("dial.live.\(station.name)")
    }

    private func stationMark(_ station: Radio.Station) -> some View {
        let tuned = !model.live.isActive && station.id == model.radio.tunedStation?.id
        let lifted = holding?.id == station.id
        return VStack(spacing: 2) {
            Text(station.name).font(.caption.weight(.semibold)).lineLimit(1)
            Text(String(format: "%.1f", lifted ? holding!.frequency : station.frequency)).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8).padding(.vertical, 5).frame(width: FMDial.itemWidth - 12)
        .background(tuned || lifted ? model.atmosphere.primary.opacity(0.3) : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
        .scaleEffect(lifted ? 1.08 : 1)
        .contentShape(Rectangle())
        .onTapGesture { Task { await model.tuneJuke(station.id) } }
        .gesture(
            LongPressGesture(minimumDuration: RadioGesture.holdDelay.seconds)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .onChanged { phase in
                    guard case .second(true, let drag) = phase else { return }
                    let dx = drag?.translation.width ?? 0
                    let target = FMDial.snap(station.frequency + Double(dx) / Double(FMDial.pointsPerMHz))
                    if holding?.id != station.id { lastTick += 1 }
                    holding = (station.id, target)
                }
                .onEnded { phase in
                    guard let held = holding, held.id == station.id else { holding = nil; return }
                    let direction = held.frequency >= station.frequency ? 1 : -1
                    holding = nil
                    Task { await model.radio.moveStation(station.id, to: held.frequency, preferring: direction) }
                }
        )
        .accessibilityAction(named: "Move up the dial") { Task { await model.radio.moveStation(station.id, to: station.frequency + 2.2, preferring: 1) } }
        .accessibilityAction(named: "Move down the dial") { Task { await model.radio.moveStation(station.id, to: station.frequency - 2.2, preferring: -1) } }
        .accessibilityLabel("\(station.name), \(station.frequencyLabel) FM")
        .accessibilityAddTraits(.isButton)
    }

    private var newMark: some View {
        Menu { newStationChoices } label: {
            Label("New", systemImage: "plus").font(.caption.weight(.semibold)).padding(8)
                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dial.new")
    }

    @ViewBuilder private var newStationChoices: some View {
        Button("Juke station", systemImage: "sparkles") { model.coordinator.openNewStation() }
        Button("Live station", systemImage: "antenna.radiowaves.left.and.right") { model.addingLiveStation = true }
    }
}

/// Where cards sit on the dial's one row, and which stop (live or Juke) a drag settles on. Every card, Juke or live,
/// keeps its place in frequency order and its real frequency label. Where cards are crowded (WERS 88.9 next to a
/// station on 88.7), the crowd spreads out evenly around the frequencies it wants, just far enough apart for cards
/// not to overlap; elsewhere a card sits on its own frequency.
enum LiveDial {
    static let dialHeight: CGFloat = 80
    /// Closest two cards' centres may sit, in MHz: a card's width.
    static let spacing: Double = FMDial.minimumSpacing

    /// Where each card is drawn, in MHz along the band. "+ New" stays put past the top, and nothing goes below 88.1.
    static func layout(juke: [FMDial.Slot], live: [LiveStation]) -> [Target: Double] {
        let cards = juke.compactMap { slot -> (Target, Double, Int)? in
            if case .station = slot.mark { return (.juke(slot.mark), slot.frequency, 0) } else { return nil }
        } + live.map { (Target.live($0.id), $0.frequency, 1) }
        let sorted = cards.sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            if a.2 != b.2 { return a.2 < b.2 }
            return "\(a.0)" < "\(b.0)"
        }
        // Pinned ends: a stop one card below 88.1 and "+ New". Too many cards to fit squeeze closer together.
        let low = FMDial.lowest, high = FMDial.newSlot
        let gap = sorted.isEmpty ? spacing : min(spacing, (high - low) / Double(sorted.count))
        let wanted = [low - gap] + sorted.map(\.1) + [high]
        let weights = [1e6] + sorted.map { _ in 1.0 } + [1e6]
        let placed = ordered(wanted, weights: weights, gap: gap)
        var result: [Target: Double] = [.juke(.newStation): high]
        for (index, card) in sorted.enumerated() { result[card.0] = placed[index + 1] }
        return result
    }

    /// The positions closest (least squares, by weight) to `wanted` that keep its order and are at least `gap` apart:
    /// subtract i·gap, fit a non-decreasing sequence by pooling neighbours that are out of order, add i·gap back.
    static func ordered(_ wanted: [Double], weights: [Double], gap: Double) -> [Double] {
        var blocks: [(sum: Double, weight: Double, count: Int)] = []
        for (index, value) in wanted.enumerated() {
            blocks.append((sum: (value - Double(index) * gap) * weights[index], weight: weights[index], count: 1))
            while blocks.count > 1, blocks[blocks.count - 2].sum / blocks[blocks.count - 2].weight > blocks[blocks.count - 1].sum / blocks[blocks.count - 1].weight {
                let last = blocks.removeLast()
                blocks[blocks.count - 1].sum += last.sum
                blocks[blocks.count - 1].weight += last.weight
                blocks[blocks.count - 1].count += last.count
            }
        }
        var result: [Double] = []
        for block in blocks {
            for _ in 0..<block.count { result.append(block.sum / block.weight + Double(result.count) * gap) }
        }
        return result
    }

    enum Target: Hashable, Sendable {
        case juke(FMDial.Mark)
        case live(String)
    }

    struct Stop: Hashable, Sendable {
        let target: Target
        let frequency: Double
    }

    /// The stop nearest `center` among Juke stations, "+ New" and live stations, by where their cards sit (a tie keeps
    /// the lower one).
    static func nearest(to center: Double, juke: [FMDial.Slot], live: [LiveStation]) -> Stop? {
        layout(juke: juke, live: live)
            .map { Stop(target: $0.key, frequency: $0.value) }
            .min { lhs, rhs in
                let a = abs(lhs.frequency - center), b = abs(rhs.frequency - center)
                return abs(a - b) > 0.0001 ? a < b : lhs.frequency < rhs.frequency
            }
    }
}

private extension Duration {
    var seconds: TimeInterval { TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18 }
}
