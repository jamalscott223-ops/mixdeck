import SwiftUI

/// Off: one switch for any song, and the way to a planned set. Reviewing: that set, open to edits. Running: what is on and what is next.
struct AutoDJView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var editing = EditMode.inactive

    var body: some View {
        @Bindable var app = app
        List {
            if app.dj == .off {
                Section {
                    Toggle(isOn: $app.isMixing) { Text("Auto DJ").font(.title3.bold()) }.tint(.dj).padding(.vertical, Space.s)
                        .accessibilityIdentifier("anySongSwitch")
                    if app.isMixing, app.currentSong != nil { MixNow() }
                } footer: {
                    Text("Play any song. Auto DJ picks what comes next and mixes into it.")
                }
                Section { VibeBox().listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                Section {
                    Button("Settings", systemImage: "slider.horizontal.3") { app.open(.mixes) }.accessibilityIdentifier("djSettings")
                    Button("Plan a Set", systemImage: "list.bullet.rectangle") { app.open(.sections) }.disabled(library.data.library.isEmpty)
                } footer: {
                    Text(library.data.library.isEmpty ? "Add songs to your library to plan a set." : "A set is a whole session from your own songs, from warm-up to cooldown.")
                }
            } else {
                Section { DJSwitch().padding(.vertical, Space.s) }.listRowBackground(Color.dj.opacity(0.14))
                if library.data.library.isEmpty { empty } else if app.dj == .reviewing { DJPlan() } else { DJRunning() }
            }
        }
        .navigationTitle("Auto DJ")
        .environment(\.editMode, $editing)
        .toolbar {
            if app.dj != .off, !library.data.library.isEmpty { EditToggle(editing: $editing) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if app.dj == .reviewing, !library.data.library.isEmpty { startBar }
        }
        .onChange(of: app.dj) { editing = .inactive }
        .sensoryFeedback(trigger: app.dj) { _, now in now == .running ? SensoryFeedback.success : nil }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Auto DJ needs songs", systemImage: "music.note.list")
        } description: {
            Text("It builds sets from your library. Import a playlist to get going.")
        } actions: {
            Button("Import Playlist") { app.openImport() }.buttonStyle(.bordered)
        }
    }

    private var startBar: some View {
        VStack(spacing: Space.s) {
            Button { app.startSet() } label: { Label("Start Set", systemImage: "play.fill") }
                .buttonStyle(BigButtonStyle(color: .dj))
                .disabled(app.plannedCount == 0)
                .accessibilityIdentifier("startSetButton")
            Text(summary).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(.horizontal, Space.margin).padding(.vertical, Space.m)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
    private var summary: String {
        let seconds = length(of: app.plan.flatMap(\.items), in: library)
        return "\(countOfSongs(app.plannedCount)), about \(spokenLength(seconds))"
    }
}

@MainActor
private func length(of items: [QueueItem], in library: Library) -> Double {
    items.reduce(0) { $0 + (library.song($1.songID)?.plannedDuration ?? 0) }
}

private struct EditToggle: View {
    @Binding var editing: EditMode
    var body: some View {
        Button(editing.isEditing ? "Done" : "Edit") { withAnimation { editing = editing.isEditing ? .inactive : .active } }
    }
}

/// A section header with a name people can scan for and a quieter detail beside it.
private struct SetHeader: View {
    let title: String
    var detail: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.headline).foregroundStyle(.primary)
            Spacer(minLength: Space.s)
            if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The set at a glance: each section is as wide as its time and as tall as its energy.
private struct SetShape: View {
    let sections: [DJSection]
    /// The section that is on. The others fade back.
    var current: UUID?

    var body: some View {
        let total = CGFloat(max(1, sections.reduce(0) { $0 + $1.minutes }))
        let gaps = CGFloat(max(0, sections.count - 1)) * 3
        GeometryReader { geo in
            let room = max(0, geo.size.width - gaps)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(sections) { s in
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.dj.opacity(current == nil || current == s.id ? 0.9 : 0.3))
                        .frame(width: room * CGFloat(s.minutes) / total, height: geo.size.height * CGFloat(s.energy) / 5)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: 48)
        .padding(.vertical, Space.xs)
        .accessibilityElement()
        .accessibilityLabel("Shape of the set")
        .accessibilityValue(sections.map { "\($0.name), \($0.minutes) minutes, level \($0.energy) of 5" }.joined(separator: ". "))
    }
}

/// The sections themselves, used on the Auto DJ tab and on their own screen while a set is planned or running.
private struct DJSetup: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        let on = library.data.sections.filter(\.isOn)
        let minutes = on.reduce(0) { $0 + $1.minutes }
        Section {
            if !on.isEmpty { SetShape(sections: on) }
            ForEach(library.data.sections) { SectionRow(section: $0) }
                .onMove { library.data.sections.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { library.data.sections.remove(atOffsets: $0) }
            Button("Add Section", systemImage: "plus") {
                let new = DJSection(name: "New Section")
                library.data.sections.append(new)
                app.open(.section(new.id))
            }
        } header: {
            SetHeader(title: "Sections", detail: on.isEmpty ? nil : spokenLength(Double(minutes) * 60))
        } footer: {
            Text(on.isEmpty ? "Turn on at least one section to plan a set." : "Plays from top to bottom. You see the songs before anything plays.")
        }
    }
}

private struct SectionRow: View {
    let section: DJSection
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: Space.m) {
            Button { app.open(.section(section.id)) } label: {
                HStack(spacing: Space.l) {
                    EnergyMeter(level: section.energy).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(section.name).font(.body.weight(.semibold))
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
                .opacity(section.isOn ? 1 : 0.55)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edits this section")
            Toggle("\(section.name) on", isOn: Binding(get: { section.isOn }, set: { on in
                if let i = library.data.sections.firstIndex(where: { $0.id == section.id }) { library.data.sections[i].isOn = on }
            }))
            .labelsHidden().tint(.dj)
        }
    }

    private var detail: String {
        let mix = section.familiarity >= 0.8 ? "Familiar" : section.familiarity <= 0.2 ? "New songs" : "Mixed"
        return ["\(section.minutes) min", section.genre.isEmpty ? nil : section.genre.capitalized, mix].compactMap { $0 }.joined(separator: " · ")
    }
}

struct SectionsList: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var editing = EditMode.inactive
    var body: some View {
        List {
            DJSetup()
            switch app.dj {
            case .reviewing:
                Section { Button("Plan Again With These Sections") { app.replan(); dismiss() } } footer: { Text("Replaces the planned set, including your edits to it.") }
            case .running:
                Section { Button("Rebuild the Rest of the Set") { app.refreshSet(); dismiss() } } footer: { Text("Songs you queued yourself stay.") }
            case .off:
                Section {
                    Button("See the Songs") { app.setDJ(true); dismiss() }.disabled(!app.library.data.sections.contains(where: \.isOn))
                        .accessibilityIdentifier("planSetButton")
                }
            }
        }
        .navigationTitle(app.dj == .off ? "Plan a Set" : "Sections")
        .environment(\.editMode, $editing)
        .toolbar { EditToggle(editing: $editing) }
    }
}

struct SectionEditor: View {
    let id: UUID
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false
    // Counted once per change of genre, because both look at the whole library.
    @State private var genres: [String] = []
    @State private var fits = 0

    private var index: Int? { library.data.sections.firstIndex { $0.id == id } }
    private func bind<T>(_ key: WritableKeyPath<DJSection, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { index.map { library.data.sections[$0][keyPath: key] } ?? fallback },
                set: { new in if let i = index { library.data.sections[i][keyPath: key] = new } })
    }

    var body: some View {
        if let index {
            form(library.data.sections[index])
        } else {
            ContentUnavailableView("Section removed", systemImage: "dial.medium")
        }
    }

    private func form(_ section: DJSection) -> some View {
        Form {
            Section {
                TextField("Name", text: bind(\.name, "")).font(.title3.bold()).submitLabel(.done)
                Toggle("Use in sets", isOn: bind(\.isOn, true)).tint(.dj)
                Stepper("\(section.minutes) minutes", value: bind(\.minutes, 20), in: 5...180, step: 5).monospacedDigit()
            }
            energy(section)
            genre
            familiarity(section)
            Section {
                LabeledContent("Songs that fit", value: fits, format: .number)
            } footer: {
                if fits == 0 { Text("No song in your library has this genre yet. Try another, or leave it empty for any genre.") }
            }
            Section {
                Button("Delete Section", role: .destructive) { confirming = true }
                    .alert("Delete “\(section.name)”?", isPresented: $confirming) {
                        Button("Cancel", role: .cancel) {}
                        Button("Delete", role: .destructive) { dismiss(); library.data.sections.removeAll { $0.id == id } }
                    }
            }
        }
        .navigationTitle(section.name.isEmpty ? "Section" : section.name)
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .task(id: section.genre) { count(section.genre) }
    }

    private func energy(_ section: DJSection) -> some View {
        Section {
            LabeledContent("Energy") {
                HStack(spacing: Space.s) {
                    Text(Self.word(section.energy))
                    EnergyMeter(level: section.energy).accessibilityHidden(true)
                }
            }
            Picker("Energy", selection: bind(\.energy, 3)) { ForEach(1...5, id: \.self) { Text("\($0)").tag($0) } }.pickerStyle(.segmented)
        } footer: {
            Text("Mixdeck estimates each song’s energy from its genre. You can correct it in Song Details.")
        }
    }
    static func word(_ energy: Int) -> String {
        switch energy {
        case ...1: "Calm"
        case 2: "Easy"
        case 3: "Steady"
        case 4: "Lively"
        default: "Intense"
        }
    }

    private var genre: some View {
        Section {
            TextField("Any genre", text: bind(\.genre, "")).autocorrectionDisabled().submitLabel(.done)
            if !genres.isEmpty {
                Menu("Choose From Your Library") {
                    Button("Any genre") { bind(\.genre, "").wrappedValue = "" }
                    ForEach(genres, id: \.self) { g in Button(g.capitalized) { bind(\.genre, "").wrappedValue = g } }
                }
            }
        } header: { Text("Genre") }
    }

    private func familiarity(_ section: DJSection) -> some View {
        Section {
            Slider(value: bind(\.familiarity, 0.5), in: 0...1, step: 0.1) { Text("Familiar songs") } minimumValueLabel: { Text("New").font(.footnote) } maximumValueLabel: { Text("Familiar").font(.footnote) }
                .tint(.dj)
                .accessibilityValue("\(Int((section.familiarity * 100).rounded())) percent familiar")
        } header: { Text("Familiar or new") } footer: { Text("Familiar means liked or played at least twice. New means songs in your library you haven’t got to know yet.") }
    }

    private func count(_ genre: String) {
        let songs = library.librarySongs
        fits = songs.filter { !$0.unplayable && DJPlanner.matches($0, genre: genre) }.count
        guard genres.isEmpty else { return }
        var found: [String: Int] = [:]
        for s in songs { if let g = s.genre?.lowercased(), !g.isEmpty { found[g, default: 0] += 1 } }
        genres = found.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(20).map(\.key)
    }
}

/// The planned set. Nothing here has touched the queue yet.
private struct DJPlan: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        Section {
            if !app.plan.isEmpty { SetShape(sections: app.plan.map(\.section)) }
            Button("Plan a Different Set", systemImage: "arrow.triangle.2.circlepath") { withAnimation { app.replan() } }
            Button("Edit Sections", systemImage: "slider.horizontal.3") { app.open(.sections) }
        } header: {
            SetHeader(title: "Your Set")
        } footer: {
            Text("Nothing plays until you tap Start Set. Swap a song with its arrows, swipe left to remove it, or tap Edit to reorder.")
        }
        if app.plan.isEmpty {
            Section { ContentUnavailableView("No sections are on", systemImage: "dial.medium", description: Text("Turn on at least one under Edit Sections.")) }
        }
        ForEach(app.plan) { block in
            Section {
                ForEach(block.items) { item in row(item, in: block.id) }
                    .onMove { from, to in edit(block.id) { $0.move(fromOffsets: from, toOffset: to) } }
                    .onDelete { offsets in edit(block.id) { $0.remove(atOffsets: offsets) } }
                Button("Add Songs", systemImage: "plus") { app.open(.addToPlan(block.id)) }
            } header: {
                SetHeader(title: block.section.name, detail: "\(minutes(block)) of \(block.section.minutes) min")
            } footer: {
                if block.isShort { Text("There aren’t enough matching songs to fill this section.") }
            }
        }
    }

    private func minutes(_ block: PlannedBlock) -> Int { Int((length(of: block.items, in: library) / 60).rounded()) }

    private func row(_ item: QueueItem, in block: UUID) -> some View {
        let song = library.songOrUnknown(item.songID)
        return HStack(spacing: Space.s) {
            HStack(spacing: Space.m) {
                SquareArt(song: song, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).font(.body).lineLimit(2)
                    Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let e = song.energy { EnergyMeter(level: e) }
            }
            .accessibilityElement(children: .combine)
            Button { app.swapPlanned(item, in: block) } label: { Image(systemName: "arrow.left.arrow.right").controlTarget() }
                .buttonStyle(.borderless).tint(.dj)
                .accessibilityLabel("Swap \(song.title) for another song")
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 8))
        .swipeActions(edge: .trailing) {
            Button("Delete", systemImage: "trash", role: .destructive) { edit(block) { $0.removeAll { $0.id == item.id } } }
        }
    }

    private func edit(_ block: UUID, _ change: (inout [QueueItem]) -> Void) {
        guard let i = app.plan.firstIndex(where: { $0.id == block }) else { return }
        change(&app.plan[i].items)
    }
}

private struct DJRunning: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        let next = app.queue.upNext
        let on = library.data.sections.filter(\.isOn)
        Section {
            VStack(alignment: .leading, spacing: Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Playing now").font(.subheadline).foregroundStyle(.secondary)
                    Text(app.currentSection?.name ?? "Your queue").font(.title2.bold())
                }
                .accessibilityElement(children: .combine)
                if !on.isEmpty { SetShape(sections: on, current: app.currentSection?.id) }
                HStack(spacing: Space.s) {
                    Button { app.skipSection() } label: {
                        Label { Text("Skip to Next Section") } icon: { Image(systemName: "forward.end").foregroundStyle(.dj) }
                    }
                        .buttonStyle(.bordered).disabled(!app.canSkipSection)
                    Spacer(minLength: 0)
                    IconButton(title: "Edit Sections", symbol: "slider.horizontal.3") { app.open(.sections) }.buttonStyle(.borderless)
                }
                .tint(.dj)
            }
            .padding(.vertical, Space.xs)
        } footer: { Text(app.isMixing ? "Turning the set off keeps the queue as it is. Auto DJ goes on after it." : "Turning the set off keeps the queue as it is and stops adding songs.") }
        Section {
            ForEach(next) { row($0) }
                .onMove { app.queue.moveUpNext(from: $0, to: $1) }
                .onDelete { offsets in app.queue.remove(Set(offsets.map { next[$0].id })) }
            if next.isEmpty { Text("More songs are added as this one ends.").foregroundStyle(.secondary) }
        } header: {
            SetHeader(title: "Up Next", detail: next.isEmpty ? nil : countOfSongs(next.count))
        }
    }

    private func row(_ item: QueueItem) -> some View {
        SongRow(song: library.songOrUnknown(item.songID), note: sectionName(item)) { app.jump(to: item) }
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash", role: .destructive) { app.queue.remove([item.id]) }
            }
    }
    private func sectionName(_ item: QueueItem) -> String { library.data.sections.first { $0.id == item.djSection }?.name ?? "Added by you" }
}
