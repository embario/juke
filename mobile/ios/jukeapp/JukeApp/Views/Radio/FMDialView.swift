import SwiftUI

/// The FM dial: drag the band under the needle; it settles on the nearest
/// station (or "+ New" past the top of the band). Tap a station to tune it.
/// Live stations (WERS, KEXP, the listener's own) ride a LIVE lane above the Juke stations; settling on one, or
/// tapping it, starts its stream straight away.
struct FMDialView: View {
    @Environment(VibeAppModel.self) private var model
    @State private var center = 88.1
    @State private var dragDelta: CGFloat = 0
    @State private var dragging = false
    @State private var lastTick = 0
    /// A station picked up by press-and-hold, and where it would land.
    @State private var holding: (id: Radio.ID, frequency: Double)?

    var body: some View {
        let radio = model.radio
        let livePositions = LiveDial.displayFrequencies(model.liveStations.stations)
        VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ticks
                    ForEach(model.liveStations.stations) { station in
                        liveMark(station)
                            .position(x: FMDial.x(for: livePositions[station.id] ?? station.frequency), y: LiveDial.laneY)
                    }
                    ForEach(radio.stations) { station in
                        stationMark(station)
                            .position(x: FMDial.x(for: holding?.id == station.id ? holding!.frequency : station.frequency),
                                      y: (holding?.id == station.id ? 30 : 38) + LiveDial.laneHeight)
                    }
                    newMark.position(x: FMDial.x(for: FMDial.newSlot), y: 38 + LiveDial.laneHeight)
                }
                .frame(width: FMDial.bandWidth, height: LiveDial.dialHeight, alignment: .topLeading)
                .offset(x: geo.size.width / 2 + FMDial.bandOffset(center: center, dragDelta: dragDelta))
                .frame(width: geo.size.width, height: LiveDial.dialHeight, alignment: .leading)
                .overlay(alignment: .center) { Capsule().fill(Color.red.opacity(0.85)).frame(width: 2, height: LiveDial.dialHeight) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: FMDial.dragThreshold)
                    .onChanged { value in dragging = true; dragDelta = value.translation.width; tick() }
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
        if let live = model.live.station {
            center = LiveDial.displayFrequencies(model.liveStations.stations)[live.id] ?? live.frequency
        } else if let frequency = model.radio.tunedStation?.frequency {
            center = frequency
        }
    }

    private func settle(_ value: DragGesture.Value) {
        let velocity = Double(value.velocity.width) / 1000
        let target = FMDial.releaseCenter(tuned: center, dragDelta: value.translation.width, velocity: velocity, sinceLastMove: 0)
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
            model.coordinator.openNewStation()
            withAnimation { syncToTuned() }
        }
    }

    private var ticks: some View {
        Canvas { context, size in
            let top = LiveDial.laneHeight
            var frequency = 88.0
            while frequency <= 108.0 {
                let x = FMDial.x(for: frequency)
                let major = Int(frequency.rounded()) % 2 == 0 && abs(frequency - frequency.rounded()) < 0.01
                let path = Path { $0.move(to: CGPoint(x: x, y: top + 64)); $0.addLine(to: CGPoint(x: x, y: top + (major ? 48 : 56))) }
                context.stroke(path, with: .color(.secondary.opacity(major ? 0.7 : 0.35)), lineWidth: 1)
                if major { context.draw(Text("\(Int(frequency))").font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary), at: CGPoint(x: x, y: top + 72)) }
                frequency += 0.5
            }
        }
        .frame(width: FMDial.bandWidth, height: LiveDial.dialHeight)
        .allowsHitTesting(false)
    }

    private func liveMark(_ station: LiveStation) -> some View {
        let tuned = model.live.station?.id == station.id
        return HStack(spacing: 3) {
            Circle().fill(Color.red.opacity(tuned && model.live.isPlaying ? 1 : 0.55)).frame(width: 6, height: 6)
            Text(station.name).font(.caption2.weight(.bold)).lineLimit(1).minimumScaleFactor(0.6)
            Text(station.frequencyLabel).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary).fixedSize()
        }
        .padding(.horizontal, 5).frame(width: LiveDial.chipWidth, height: 24)
        .background(tuned ? Color.red.opacity(0.22) : Color.secondary.opacity(0.15), in: Capsule())
        .contentShape(Capsule())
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
        Button { model.coordinator.openNewStation() } label: {
            Label("New", systemImage: "plus").font(.caption.weight(.semibold)).padding(8)
                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
    }
}

/// The dial's LIVE lane: where live stations sit, and which stop (live or Juke) a drag settles on.
enum LiveDial {
    /// Room above the Juke stations for the LIVE lane.
    static let laneHeight: CGFloat = 30
    static let laneY: CGFloat = 16
    static let dialHeight: CGFloat = 80 + laneHeight
    /// Narrow enough that WERS 88.9 and KEXP 90.3 sit on their own frequencies.
    static let chipWidth: CGFloat = 72
    /// Closest two live chips may be drawn, in MHz (a chip's width plus a small gap).
    static let spacing: Double = Double(chipWidth + 2) / Double(FMDial.pointsPerMHz)

    /// Where each live chip is drawn, by station id: its own frequency, nudged up the band where chips would overlap.
    static func displayFrequencies(_ stations: [LiveStation]) -> [String: Double] {
        var result: [String: Double] = [:]
        var previous: Double?
        for station in stations.sorted(by: { ($0.frequency, $0.id) < ($1.frequency, $1.id) }) {
            var value = station.frequency
            if let previous, value - previous < spacing { value = previous + spacing }
            result[station.id] = value
            previous = value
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

    /// The stop nearest `center` among Juke stations, "+ New" and live stations (a tie keeps the lower frequency,
    /// and a Juke station over a live one at the same spot).
    static func nearest(to center: Double, juke: [FMDial.Slot], live: [LiveStation]) -> Stop? {
        let positions = displayFrequencies(live)
        let stops = juke.map { Stop(target: .juke($0.mark), frequency: $0.frequency) }
            + live.map { Stop(target: .live($0.id), frequency: positions[$0.id] ?? $0.frequency) }
        return stops.enumerated().min { lhs, rhs in
            let a = abs(lhs.element.frequency - center), b = abs(rhs.element.frequency - center)
            if abs(a - b) > 0.0001 { return a < b }
            if lhs.element.frequency != rhs.element.frequency { return lhs.element.frequency < rhs.element.frequency }
            return lhs.offset < rhs.offset
        }?.element
    }
}

private extension Duration {
    var seconds: TimeInterval { TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18 }
}
