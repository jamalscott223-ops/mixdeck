import SwiftUI

/// Auto DJ on the player: one tap turns it on for whatever is playing, another turns it off.
struct MixBar: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: Space.s) {
            Button { app.isMixing.toggle() } label: {
                HStack(spacing: Space.m) {
                    Image(systemName: "dial.medium").font(.title3.weight(.semibold))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Auto DJ").font(.subheadline.weight(.semibold))
                        if !typeSize.isAccessibilitySize {
                            Text(status).font(.caption).foregroundStyle(app.isMixing ? AnyShapeStyle(Color.black.opacity(0.7)) : AnyShapeStyle(.secondary)).lineLimit(1)
                        }
                    }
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
            .accessibilityHint("Picks what plays after this song")
            .accessibilityIdentifier("mixButton")
            Button { app.open(.mixes) } label: {
                Image(systemName: "slider.horizontal.3").font(.body.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 14))
            }
            .accessibilityLabel("Auto DJ settings")
        }
        .buttonStyle(PressStyle())
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .sensoryFeedback(.impact(weight: .medium), trigger: app.isMixing)
    }

    private var status: String {
        guard app.isMixing else { return "Tap to keep the music going" }
        if app.queue.repeatMode != .off { return "Waiting while repeat is on" }
        guard let next = app.queue.upNext.first else { return "Picks what plays next" }
        return app.library.song(next.songID).map { "Next: \($0.title)" } ?? app.mix.name
    }
}

/// Tells Auto DJ straight out what it otherwise learns from listening.
struct MixTeacher: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Button("Less", systemImage: "hand.thumbsdown") { app.teach(more: false) }.accessibilityLabel("Less like this")
                Button("More", systemImage: "hand.thumbsup") { app.teach(more: true) }.accessibilityLabel("More like this")
            }
            .buttonStyle(.bordered).tint(.dj).font(.subheadline.weight(.medium))
            Text("Auto DJ also learns from what you finish, skip and like.").font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The user's own mixes, and what each one does.
struct MixSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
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
                Text("Works on any song. It picks what plays next until you turn it off, which also takes its picks out of the queue. Songs you queued stay. It gets to know you from what you finish, skip and like, and all of that stays on this iPhone.")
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
                    Picker("Leave songs early", selection: bind(\.blend)) { ForEach(DJMix.blends, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) } }
                    Picker("Skip intros", selection: bind(\.intro)) { ForEach(DJMix.intros, id: \.self) { Text($0 == 0 ? "Off" : "\($0) seconds").tag($0) } }
                } header: {
                    Text("Mixing")
                } footer: {
                    Text("Each song makes way a little early and the next starts right away. YouTube plays one song at a time, so two can’t play over each other, and iPhones usually don’t let apps fade it.")
                }
            }
        }
        .navigationTitle("Auto DJ Mix")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .onAppear { if before == nil { before = mix.choices } }
        .onDisappear { if let before, before != app.mix.choices { app.remix() }; before = nil }
    }
}
