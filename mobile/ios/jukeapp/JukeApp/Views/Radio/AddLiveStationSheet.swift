import SwiftUI

/// "Add a live station": a name, a frequency for the dial, and the station's stream link. Saved on this phone, then
/// tuned straight away so the listener hears whether the link works.
struct AddLiveStationSheet: View {
    @Environment(VibeAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var frequency = ""
    @State private var link = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (e.g. WFUV)", text: $name)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .accessibilityIdentifier("addLive.name")
                    TextField("Frequency (e.g. 90.7)", text: $frequency)
                        .keyboardType(.decimalPad)
                        .accessibilityIdentifier("addLive.frequency")
                    TextField("Stream link (https://…)", text: $link)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .accessibilityIdentifier("addLive.link")
                } footer: {
                    Text("Use the station’s direct stream link, usually from its “Listen live” page or player. Links ending in .mp3, .aac or .m3u8 work; a station’s web page doesn’t. The frequency places it on the dial’s LIVE lane.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red).font(.callout) }
                }
            }
            .navigationTitle("Add a live station")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add & play") { add() }
                        .disabled(name.isEmpty || frequency.isEmpty || link.isEmpty)
                        .accessibilityIdentifier("addLive.save")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func add() {
        do {
            let station = try model.liveStations.add(name: name, frequency: frequency, streamURL: link)
            dismiss()
            model.tab = .radio
            Task { await model.tuneLive(station) }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
