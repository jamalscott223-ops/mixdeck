import SwiftUI

/// Auto DJ on the player: one tap turns it on for whatever is playing, another turns it off. Below it is what it will do next.
struct MixBar: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player

    var body: some View {
        VStack(spacing: Space.s) {
            HStack(spacing: Space.s) {
                Button { app.isMixing.toggle() } label: {
                    HStack(spacing: Space.m) {
                        Image(systemName: "dial.medium").font(.title3.weight(.semibold))
                        Text("Auto DJ").font(.headline)
                        Spacer(minLength: 0)
                        Text(app.isMixing ? "On" : "Off").font(.subheadline.weight(.bold))
                    }
                    .foregroundStyle(app.isMixing ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
                    .padding(.horizontal, Space.m).frame(maxWidth: .infinity, minHeight: 48)
                    .background(app.isMixing ? AnyShapeStyle(Color.dj) : AnyShapeStyle(Color(uiColor: .tertiarySystemFill)), in: .rect(cornerRadius: 14))
                    .contentShape(.rect)
                }
                .accessibilityLabel("Auto DJ")
                .accessibilityValue(app.isMixing ? "On" : "Off")
                .accessibilityHint("Mixes each song into the next")
                .accessibilityIdentifier("mixButton")
                Button { app.open(.mixes) } label: {
                    Image(systemName: "slider.horizontal.3").font(.body.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 14))
                }
                .accessibilityLabel("Auto DJ settings")
            }
            if app.isMixing { MixNow() }
        }
        .buttonStyle(PressStyle())
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .sensoryFeedback(.impact(weight: .medium), trigger: app.isMixing)
    }
}

/// What Auto DJ is about to do, and the button that makes it do so now.
struct MixNow: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player

    var body: some View {
        HStack(spacing: Space.m) {
            Text(status).font(.footnote).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("mixStatus")
            Button { app.mixNow() } label: {
                Label(player.isMixing ? "Mixing…" : "Mix Now", systemImage: "arrow.triangle.merge").font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize()
                    .foregroundStyle(.dj)
                    .padding(.horizontal, Space.m).frame(minHeight: 44)
                    .background(Color.dj.opacity(0.16), in: .capsule)
            }
            .buttonStyle(PressStyle())
            .disabled(!app.canMixNow)
            .accessibilityIdentifier("mixNowButton")
        }
    }

    private var status: String {
        if app.queue.repeatMode == .one { return "Repeating this song" }
        guard let next = app.queue.upNext.first.flatMap({ app.library.song($0.songID) }) else { return "Finding the next song…" }
        if player.isMixing { return "Mixing into this song" }
        if let at = app.mixesAt { return "Mixes into \(next.title) at \(clock(at))" }
        // Said plainly, so a song that only follows on isn't taken for a mix that went wrong.
        if player.status == .playing, player.soundState == .unavailable { return "Next: \(next.title). It starts right after this one." }
        return "Next: \(next.title)"
    }
}

/// The user's own mixes, and what each one does.
struct MixSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(WebPlayer.self) private var player
    /// What the songs were picked by when the page opened.
    @State private var before: [String]?

    private var index: Int? { library.data.mixes.firstIndex { $0.id == app.mix.id } }
    private func bind<T>(_ key: WritableKeyPath<DJMix, T>) -> Binding<T> {
        Binding(get: { app.mix[keyPath: key] }, set: { new in if let i = index { library.data.mixes[i][keyPath: key] = new } })
    }

    var body: some View {
        @Bindable var app = app
        let mix = app.mix
        Form {
            Section {
                Toggle("Auto DJ", isOn: $app.isMixing).tint(.dj)
            } footer: {
                Text("Works on any song. It picks what comes next and mixes into it. It learns from what you finish, skip and like.")
            }
            if index != nil {
                Section("Mixing") {
                    Picker("Mix length", selection: bind(\.blend)) { ForEach(DJMix.blends, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) } }
                    if mix.blend > 0 { Toggle("Mix before the outro", isOn: bind(\.leavesEarly)).tint(.dj) }
                    Picker("Skip intros", selection: bind(\.intro)) { ForEach(DJMix.intros, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) } }
                }
            }
            Section("Your Mixes") {
                ForEach(library.data.mixes) { one in
                    Button { library.data.chosenMix = one.id.uuidString } label: {
                        HStack {
                            Text(one.name.isEmpty ? "Mix" : one.name).foregroundStyle(Color.primary)
                            Spacer()
                            if one.id == mix.id { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.dj) }
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityAddTraits(one.id == mix.id ? .isSelected : [])
                    .deleteDisabled(library.data.mixes.count < 2)
                }
                .onDelete { library.data.mixes.remove(atOffsets: $0) }
                Button("New Mix", systemImage: "plus") {
                    let new = DJMix(name: "My Mix")
                    library.data.mixes.append(new)
                    library.data.chosenMix = new.id.uuidString
                }
            }
            if index != nil {
                Section("Songs") {
                    TextField("Name", text: bind(\.name)).submitLabel(.done)
                    Picker("Play", selection: bind(\.source)) { ForEach(DJMix.Source.allCases) { Text($0.label).tag($0) } }
                    Toggle("Stay close to the first song", isOn: bind(\.staysClose)).tint(.dj)
                }
                if mix.source != .new {
                    Section {
                        Picker("Energy", selection: bind(\.energy)) {
                            Text("Any").tag(0)
                            ForEach(1...5, id: \.self) { Text(SectionEditor.word($0)).tag($0) }
                        }
                        TextField("Genre (any)", text: bind(\.genre)).autocorrectionDisabled().submitLabel(.done)
                    } header: {
                        Text("From Your Library")
                    } footer: {
                        Text("These choose which of your own songs join in.")
                    }
                }
                Section {
                    DisclosureGroup("DJ Report") {
                        Text(player.report.isEmpty ? "Nothing yet. Play two songs with Auto DJ on." : player.report.suffix(20).joined(separator: "\n"))
                            .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        ShareLink("Share Report", item: player.report.joined(separator: "\n")).disabled(player.report.isEmpty)
                    }
                } footer: {
                    Text("What the last mixes did, for when one goes wrong. It names no songs.")
                }
            }
        }
        .navigationTitle("Auto DJ Settings")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { if before == nil { before = mix.choices } }
        .onDisappear { if let before, before != app.mix.choices { app.remix() }; before = nil }
    }
}
