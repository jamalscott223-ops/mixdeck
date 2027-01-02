import SwiftUI

/// The equalizer and the crossfade.
struct SoundPage: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @AppStorage("advancedEqualizer") private var isAdvanced = false
    @State private var names = false
    @State private var name = ""

    private func bind<T>(_ key: WritableKeyPath<SoundSettings, T>) -> Binding<T> {
        Binding(get: { player.sound[keyPath: key] }, set: { new in change { $0[keyPath: key] = new } })
    }
    private func change(_ edit: (inout SoundSettings) -> Void) {
        var new = player.sound
        edit(&new)
        player.sound = new
        new.store()
    }

    var body: some View {
        let sound = player.sound
        Form {
            Section {
                Toggle("Equalizer", isOn: bind(\.isEqualizerOn)).accessibilityIdentifier("equalizerSwitch")
                if sound.isEqualizerOn { equalizer(sound) }
            } footer: {
                if sound.isEqualizerOn { Text("Used for every YouTube song. SoundCloud songs play without it.") }
            }
            Section {
                Toggle("Crossfade", isOn: Binding(get: { sound.crossfade > 0 }, set: { on in change { $0.crossfade = on ? 6 : 0 } }))
                    .accessibilityIdentifier("crossfadeSwitch")
                if sound.crossfade > 0 {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("\(sound.crossfade) seconds").font(.subheadline).foregroundStyle(.secondary).monospacedDigit().accessibilityHidden(true)
                        Slider(value: Binding(get: { Double(sound.crossfade) }, set: { new in change { $0.crossfade = Int(new.rounded()) } }),
                               in: 1...Double(SoundSettings.longest), step: 1) { Text("Crossfade length") }
                            .accessibilityValue("\(sound.crossfade) seconds")
                    }
                }
            } footer: {
                Text("The end of one song plays over the start of the next. For when Auto DJ is off. Auto DJ makes its own mixes.")
            }
            if sound.isOn {
                Section {
                    LabeledContent("This song", value: status)
                } footer: {
                    Text("While either one is on, songs play in YouTube’s standard quality. A song that can’t be changed plays as usual. Turning them on or off loads the song again.")
                }
            }
        }
        .navigationTitle("Equalizer and Crossfade")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Save Preset", isPresented: $names) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { save() }
        }
    }

    private var status: String {
        if app.currentSong?.isOnSoundCloud == true { return "Off for SoundCloud" }
        switch player.soundState {
        case .on: return "Working"
        case .unavailable: return "Plays as usual"
        case .off, .waiting: return player.isPlaying ? "Getting ready" : "Ready when it plays"
        }
    }

    private func save() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if SoundSettings.presets.contains(where: { $0.name.lowercased() == name.lowercased() }) { return app.say("That name is taken") }
        change { $0.save(as: name) }
    }

    @ViewBuilder private func equalizer(_ sound: SoundSettings) -> some View {
        Picker("Equalizer type", selection: $isAdvanced) { Text("Easy").tag(false); Text("Advanced").tag(true) }.pickerStyle(.segmented).labelsHidden()
        if isAdvanced { advanced(sound) } else { easy(sound) }
    }

    @ViewBuilder private func easy(_ sound: SoundSettings) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.s), GridItem(.flexible())], spacing: Space.s) {
            ForEach(SoundSettings.easy, id: \.label) { choice in
                if let preset = SoundSettings.presets.first(where: { $0.name == choice.preset }) { chip(choice.label, preset, sound, height: 56) }
            }
        }
        .buttonStyle(PressStyle())
        .padding(.vertical, Space.xs)
        // Something from the advanced side is on, which none of the four shows.
        if !SoundSettings.easy.contains(where: { $0.preset == sound.presetName }) {
            Text("Now: \(sound.presetName)").font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func chip(_ label: String, _ preset: SoundSettings.Preset, _ sound: SoundSettings, height: CGFloat) -> some View {
        let isChosen = sound.bands == preset.bands
        return Button { change { $0.bands = preset.bands } } label: {
            Text(label).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(isChosen ? AnyShapeStyle(Color(uiColor: .systemBackground)) : AnyShapeStyle(.primary))
                .padding(.horizontal, Space.s).frame(maxWidth: .infinity, minHeight: height)
                .background(isChosen ? Color.primary : Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 14))
                .contentShape(.rect)
        }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    @ViewBuilder private func advanced(_ sound: SoundSettings) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: Space.s)], spacing: Space.s) {
            ForEach(SoundSettings.presets + sound.saved) { preset in
                chip(preset.name, preset, sound, height: 40)
                    .contextMenu {
                        if sound.saved.contains(preset) { Button("Delete Preset", systemImage: "trash", role: .destructive) { change { $0.saved.removeAll { $0.name == preset.name } } } }
                    }
            }
        }
        .buttonStyle(PressStyle())
        .padding(.vertical, Space.xs)
        HStack(spacing: 0) {
            ForEach(SoundSettings.frequencies.indices, id: \.self) { i in
                BandSlider(hertz: SoundSettings.frequencies[i], gain: Binding(get: { player.sound.bands[i] }, set: { new in change { $0.set(i, to: new) } }))
            }
        }
        .frame(height: 210)
        .dynamicTypeSize(...DynamicTypeSize.large)
        HStack {
            Button("Save Preset") { name = ""; names = true }.disabled(sound.presetName != "Custom")
            Spacer()
            Button("Reset") { change { $0.bands = SoundSettings.flat } }.disabled(sound.bands == SoundSettings.flat)
        }
        .buttonStyle(.borderless)
    }
}

/// One upright slider of the equalizer.
private struct BandSlider: View {
    let hertz: Int
    @Binding var gain: Double
    private static let knob = 22.0

    private var label: String { hertz < 1000 ? "\(hertz)" : "\(hertz / 1000)K" }

    var body: some View {
        VStack(spacing: Space.s) {
            Text(gain == 0 ? "0" : gain.formatted(.number.sign(strategy: .always()).precision(.fractionLength(0))))
                .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            GeometryReader { box in
                let travel = max(1, box.size.height - Self.knob)
                let top = (1 - (gain + 12) / 24) * travel
                ZStack(alignment: .top) {
                    Capsule().fill(Color(uiColor: .tertiarySystemFill)).frame(width: 4)
                    Capsule().fill(.accent).frame(width: 4, height: abs(top - travel / 2)).offset(y: min(top, travel / 2) + Self.knob / 2)
                    // Only the knob takes the drag, so scrolling the page with a finger on the sliders never changes the sound.
                    Circle().fill(.white).shadow(color: .black.opacity(0.3), radius: 2, y: 1).frame(width: Self.knob, height: Self.knob)
                        .contentShape(Rectangle().inset(by: -8))
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("band")).onChanged { drag in
                            let new = ((1 - (drag.location.y - Self.knob / 2) / travel) * 24 - 12).rounded()
                            let kept = min(12, max(-12, new))
                            if kept != gain { gain = kept }
                        })
                        .offset(y: top)
                }
                .frame(maxWidth: .infinity)
                .coordinateSpace(.named("band"))
            }
            Text(label).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(hertz < 1000 ? "\(hertz) hertz" : "\(hertz / 1000) kilohertz")
        .accessibilityValue("\(Int(gain)) decibels")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: gain = min(12, gain + 1)
            case .decrement: gain = max(-12, gain - 1)
            @unknown default: break
            }
        }
    }
}
