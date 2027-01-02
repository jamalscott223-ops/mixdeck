import SwiftUI

// MARK: - The mix between two songs

/// Opens the mix for two songs: the coming one, or the one just heard.
struct PairMixCard: View {
    let from: Song
    let to: Song
    var isDone = false
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(Panels.self) private var panels

    private var status: String {
        if isDone { return player.lastMix ?? "Change how it went" }
        if let own = app.savedMix(from.id, to.id) { return "Yours: \(own.style.label), \(Int(own.seconds)) seconds" }
        return app.plannedMix(from.id, to.id) == nil ? "Make your own for these two songs" : "Automatic. Tap to make your own."
    }

    var body: some View {
        Button { panels.show(.mix(from: from, to: to)) } label: {
            HStack(spacing: Space.m) {
                Image(systemName: "arrow.triangle.merge").font(.body.weight(.semibold)).foregroundStyle(.dj).frame(width: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(isDone ? "Last Mix" : "Mix Into Next Song").font(.subheadline.weight(.semibold))
                    Text(status).font(.footnote).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "slider.horizontal.3").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(Space.m)
            .background(Color.dj.opacity(0.12), in: .rect(cornerRadius: 16))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(isDone ? "lastMix" : "nextMix")
    }
}

/// The user's own transition between two songs. Every change is saved.
struct MixPanel: View {
    let from: Song
    let to: Song
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(Panels.self) private var panels
    /// What a slider shows until the finger lifts.
    @State private var draft: SongMix?

    private var saved: SongMix? { app.savedMix(from.id, to.id) }
    private var mix: SongMix { draft ?? saved ?? app.plannedMix(from.id, to.id) ?? SongMix() }
    private var isPlaying: Bool { app.currentSong?.id == from.id }
    private var fromLength: Double { max(60, (isPlaying && player.duration > 0 ? player.duration : from.duration) ?? 240) }
    private var toLength: Double { max(60, to.duration ?? 240) }

    private func change(_ edit: (inout SongMix) -> Void) {
        var new = mix
        edit(&new)
        draft = nil
        app.saveMix(new, from.id, to.id)
    }
    private func slide(_ edit: (inout SongMix) -> Void) {
        var new = mix
        edit(&new)
        draft = new
    }
    private func finish(_ isMoving: Bool) { if !isMoving, let draft { change { $0 = draft } } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Your Mix").font(.headline)
                    Text("\(from.title) → \(to.title)").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        .accessibilityLabel("\(from.title) into \(to.title)")
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                IconButton(title: "Close Options", symbol: "xmark") { panels.close() }.foregroundStyle(.secondary)
            }
            .padding(.leading, Space.margin).padding(.trailing, Space.s).padding(.vertical, Space.m)
            Divider()
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            // Plain buttons, because a pop-up menu in this panel froze the app while it opened.
            VStack(alignment: .leading, spacing: Space.s) {
                Text("Style").accessibilityAddTraits(.isHeader)
                styles([.auto, .blend, .bass])
                styles([.roll, .filter, .echo])
                styles([.cut, .smooth])
                Text(mix.style.about).font(.footnote).foregroundStyle(.secondary)
            }
            row("Length", "\(Int(mix.seconds)) seconds") {
                Slider(value: Binding(get: { mix.seconds }, set: { new in slide { $0.seconds = new } }), in: SongMix.lengths, step: 1) { Text("Length") } onEditingChanged: { finish($0) }
                    .accessibilityValue("\(Int(mix.seconds)) seconds")
            }
            row("Leave this song at", mix.leaveAt.map { clock($0) } ?? "Near its end") {
                Slider(value: Binding(get: { min(mix.leaveAt ?? fromLength, fromLength) }, set: { new in slide { $0.leaveAt = new } }), in: 20...fromLength, step: 1) { Text("Leave this song at") } onEditingChanged: { finish($0) }
                    .accessibilityValue(mix.leaveAt.map { spokenLength($0) } ?? "Near its end")
            }
            if isPlaying || mix.leaveAt != nil {
                HStack {
                    if isPlaying {
                        Button("Use This Moment") {
                            let now = min(max(20, player.position), fromLength)
                            change { $0.leaveAt = now }
                        }
                    }
                    if mix.leaveAt != nil { Button("Near Its End") { change { $0.leaveAt = nil } } }
                }
                .buttonStyle(.bordered).font(.footnote.weight(.medium))
            }
            row("Start the next song at", mix.startAt.map { clock($0) } ?? "Automatic") {
                Slider(value: Binding(get: { min(mix.startAt ?? 0, toLength * 0.8) }, set: { new in slide { $0.startAt = new } }), in: 0...(toLength * 0.8), step: 1) { Text("Start the next song at") } onEditingChanged: { finish($0) }
                    .accessibilityValue(mix.startAt.map { spokenLength($0) } ?? "Automatic")
            }
            Toggle(isOn: Binding(get: { mix.matchesBeat }, set: { on in change { $0.matchesBeat = on } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Match the Beat")
                    Text("Changes the next song’s speed a little, when the two are close.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: Space.s) {
                Button { panels.close(); app.tryMix(from.id, to.id) } label: { Label("Hear It", systemImage: "play.fill").foregroundStyle(.black).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                Button { draft = nil; app.saveMix(nil, from.id, to.id) } label: { Text("Reset").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).disabled(saved == nil)
            }
            .controlSize(.large)
            Text("Saved for these two songs. It plays whenever one follows the other, even with Auto DJ off.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .tint(.dj)
        .padding(.horizontal, Space.margin).padding(.vertical, Space.l)
    }

    private func styles(_ some: [SongMix.Style]) -> some View {
        HStack(spacing: Space.s) {
            ForEach(some) { style in
                let isChosen = mix.style == style
                Button { change { $0.style = style } } label: {
                    Text(style.label).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(isChosen ? AnyShapeStyle(.black) : AnyShapeStyle(.primary))
                        .padding(.horizontal, Space.xs)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(isChosen ? Color.dj : Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 12))
                        .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            }
        }
    }

    private func row<Control: View>(_ title: String, _ value: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer(minLength: 0)
                Text(value).foregroundStyle(.secondary).monospacedDigit()
            }
            .accessibilityHidden(true)
            control()
        }
    }
}
