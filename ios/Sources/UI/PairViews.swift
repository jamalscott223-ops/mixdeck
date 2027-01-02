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

// MARK: - Comments

/// Under the song's position: the comment for this moment, or the way to the comments.
struct CommentLine: View {
    let song: Song
    let open: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player

    var body: some View {
        let all = app.comments(on: song.id)
        let now = all.isEmpty ? nil : SongComment.current(all, at: player.position)
        Button(action: open) {
            HStack(spacing: Space.s) {
                Image(systemName: now == nil ? "text.bubble" : "text.bubble.fill").accessibilityHidden(true)
                Text(now?.text ?? (all.isEmpty ? "Add a comment" : all.count == 1 ? "1 comment" : "\(all.count) comments")).lineLimit(1)
                Spacer(minLength: 0)
            }
            .font(.subheadline.weight(now == nil ? .regular : .semibold))
            .foregroundStyle(now == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .frame(minHeight: 32).contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .animation(.easeOut(duration: 0.2), value: now)
        .accessibilityIdentifier("commentLine")
    }
}

struct CommentsPage: View {
    let song: Song
    @Environment(AppModel.self) private var app
    @State private var text = ""
    /// The moment the user began to write about.
    @State private var moment: Double?
    @State private var changing: SongComment?
    @State private var changed = ""
    @FocusState private var writes: Bool

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let all = app.comments(on: song.id)
        VStack(spacing: 0) {
            if all.isEmpty {
                ContentUnavailableView("No comments yet", systemImage: "text.bubble", description: Text("Write one below. It’s pinned to the moment that’s playing."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(all) { row($0) }.listRowBackground(Color.clear)
                }
                .listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
            }
            composer
        }
        .onChange(of: writes) { _, writing in
            if writing { if moment == nil { moment = app.player.position } } else if isEmpty { moment = nil }
        }
        .alert("Edit Comment", isPresented: Binding(get: { changing != nil }, set: { if !$0 { changing = nil } })) {
            TextField("Comment", text: $changed)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let changing { app.changeComment(changing.id, on: song.id, to: changed) } }
        }
    }

    private func row(_ comment: SongComment) -> some View {
        Button { app.player.seek(to: comment.at) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                Text(clock(comment.at)).font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(comment.text).multilineTextAlignment(.leading)
                    Text(comment.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Goes to that moment")
        .swipeActions(edge: .trailing) {
            Button("Delete", systemImage: "trash", role: .destructive) { app.deleteComment(comment.id, on: song.id) }
            Button("Edit", systemImage: "pencil") { changed = comment.text; changing = comment }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: Space.s) {
            TextField(moment.map { "Comment at \(clock($0))" } ?? "Add a comment", text: $text, axis: .vertical)
                .lineLimit(1...4).focused($writes)
                .padding(.horizontal, Space.m).padding(.vertical, 10)
                .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 20))
                .accessibilityIdentifier("commentField")
            Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title).controlTarget() }
                .buttonStyle(.plain).foregroundStyle(isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.accent))
                .disabled(isEmpty)
                .accessibilityLabel("Post Comment")
        }
        .padding(.leading, Space.margin).padding(.trailing, Space.s).padding(.vertical, Space.s)
    }

    private func send() {
        app.addComment(text, to: song.id, at: moment ?? app.player.position)
        text = ""
        moment = nil
        writes = false
    }
}
