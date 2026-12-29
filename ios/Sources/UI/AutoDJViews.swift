import SwiftUI

/// Off: the user's sections. Reviewing: the planned set, open to edits. Running: what is on and what is next.
struct AutoDJView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var editing = EditMode.inactive

    var body: some View {
        List {
            Section { DJSwitch().padding(.vertical, 4) }
            if library.data.library.isEmpty { empty }
            else {
                switch app.dj {
                case .off: DJSetup()
                case .reviewing: DJPlan()
                case .running: DJRunning()
                }
            }
        }
        .navigationTitle("Auto DJ")
        .environment(\.editMode, $editing)
        .toolbar {
            if app.dj != .running, !library.data.library.isEmpty {
                Button(editing.isEditing ? "Done" : "Edit") { withAnimation { editing = editing.isEditing ? .inactive : .active } }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if app.dj == .reviewing, !library.data.library.isEmpty { startBar }
        }
        .onChange(of: app.dj) { editing = .inactive }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Auto DJ needs songs", systemImage: "music.note.list")
        } description: {
            Text("It builds sets from your library. Import a playlist to get going.")
        } actions: {
            Button("Import Playlist") { app.openImport() }.buttonStyle(.borderedProminent)
        }
    }

    private var startBar: some View {
        VStack(spacing: 6) {
            Button { app.startSet() } label: { Label("Start Set", systemImage: "play.fill") }
                .buttonStyle(BigButtonStyle(color: .dj))
                .disabled(app.plannedCount == 0)
                .accessibilityIdentifier("startSetButton")
            Text(summary).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.bar)
    }
    private var summary: String {
        let seconds = app.plan.flatMap(\.items).reduce(0) { $0 + (library.song($1.songID)?.plannedDuration ?? 0) }
        return "\(countOfSongs(app.plannedCount)), about \(spokenLength(seconds))"
    }
}

/// The sections themselves, used on the Auto DJ tab and on their own screen while a set is planned or running.
private struct DJSetup: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        Section {
            ForEach(library.data.sections) { SectionRow(section: $0) }
                .onMove { library.data.sections.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { library.data.sections.remove(atOffsets: $0) }
            Button("Add Section", systemImage: "plus") {
                let new = DJSection(name: "New Section")
                library.data.sections.append(new)
                app.open(.section(new.id))
            }
        } header: {
            Text("Sections")
        } footer: {
            let on = library.data.sections.filter(\.isOn)
            Text(on.isEmpty ? "Turn on at least one section to plan a set." : "Plays top to bottom, about \(on.reduce(0) { $0 + $1.minutes }) minutes. Turn on Auto DJ to see the songs before anything plays.")
        }
    }
}

private struct SectionRow: View {
    let section: DJSection
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: 12) {
            Button { app.open(.section(section.id)) } label: {
                HStack(spacing: 14) {
                    EnergyMeter(level: section.energy).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(section.name).font(.headline)
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edits this section")
            Toggle("\(section.name) on", isOn: Binding(get: { section.isOn }, set: { on in
                if let i = library.data.sections.firstIndex(where: { $0.id == section.id }) { library.data.sections[i].isOn = on }
            }))
            .labelsHidden().tint(.dj)
        }
        .opacity(section.isOn ? 1 : 0.6)
    }

    private var detail: String {
        let mix = section.familiarity >= 0.8 ? "Familiar" : section.familiarity <= 0.2 ? "New songs" : "Mixed"
        return ["\(section.minutes) min", section.genre.isEmpty ? nil : section.genre, mix].compactMap { $0 }.joined(separator: " · ")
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
            case .reviewing: Section { Button("Plan Again With These Sections") { app.replan(); dismiss() } } footer: { Text("Replaces the planned set, including your edits to it.") }
            case .running: Section { Button("Rebuild the Rest of the Set") { app.refreshSet(); dismiss() } } footer: { Text("Songs you queued yourself stay.") }
            case .off: EmptyView()
            }
        }
        .navigationTitle("Sections")
        .environment(\.editMode, $editing)
        .toolbar { Button(editing.isEditing ? "Done" : "Edit") { withAnimation { editing = editing.isEditing ? .inactive : .active } } }
    }
}

struct SectionEditor: View {
    let id: UUID
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = false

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
                TextField("Name", text: bind(\.name, "")).font(.headline)
                Toggle("Use in sets", isOn: bind(\.isOn, true)).tint(.dj)
            }
            Section("Length") {
                Stepper("\(section.minutes) minutes", value: bind(\.minutes, 20), in: 5...180, step: 5)
            }
            Section {
                Picker("Energy", selection: bind(\.energy, 3)) { ForEach(1...5, id: \.self) { Text("\($0)").tag($0) } }.pickerStyle(.segmented)
            } header: { Text("Energy") } footer: { Text("1 is calm, 5 is intense. Mixdeck estimates each song from its genre; you can correct it in Song Details.") }
            Section {
                TextField("Any genre", text: bind(\.genre, "")).autocorrectionDisabled()
                if !genres.isEmpty {
                    Menu("Choose From Your Library") {
                        Button("Any genre") { bind(\.genre, "").wrappedValue = "" }
                        ForEach(genres, id: \.self) { g in Button(g.capitalized) { bind(\.genre, "").wrappedValue = g } }
                    }
                }
            } header: { Text("Genre") }
            Section {
                Slider(value: bind(\.familiarity, 0.5), in: 0...1, step: 0.1) { Text("Familiar songs") } minimumValueLabel: { Text("New").font(.footnote) } maximumValueLabel: { Text("Familiar").font(.footnote) }
                    .tint(.dj)
                    .accessibilityValue("\(Int((section.familiarity * 100).rounded())) percent familiar")
            } header: { Text("Familiar or new") } footer: { Text("Familiar means liked or played at least twice. New means songs in your library you haven’t got to know yet.") }
            Section {
                LabeledContent("Songs that fit", value: "\(library.librarySongs.filter { !$0.unplayable && DJPlanner.matches($0, genre: section.genre) }.count)")
                Button("Delete Section", role: .destructive) { confirming = true }
                    .alert("Delete “\(section.name)”?", isPresented: $confirming) {
                        Button("Cancel", role: .cancel) {}
                        Button("Delete", role: .destructive) { dismiss(); library.data.sections.removeAll { $0.id == id } }
                    }
            }
        }
        .navigationTitle(section.name.isEmpty ? "Section" : section.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var genres: [String] {
        Dictionary(grouping: library.librarySongs.compactMap { $0.genre?.lowercased() }, by: { $0 }).sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.prefix(20).map(\.key)
    }
}

/// The planned set. Nothing here has touched the queue yet.
private struct DJPlan: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        Section {
            Button("Plan a Different Set", systemImage: "arrow.triangle.2.circlepath") { app.replan() }
            Button("Edit Sections", systemImage: "slider.horizontal.3") { app.open(.sections) }
        } footer: { Text("Nothing plays until you tap Start Set. Swipe a song for options, or tap Edit to reorder.") }
        if app.plan.isEmpty {
            Section { ContentUnavailableView("No sections are on", systemImage: "dial.medium", description: Text("Turn on at least one section.")) }
        }
        ForEach(app.plan) { block in
            Section {
                ForEach(block.items) { item in row(item, in: block.id) }
                    .onMove { from, to in edit(block.id) { $0.move(fromOffsets: from, toOffset: to) } }
                    .onDelete { offsets in edit(block.id) { $0.remove(atOffsets: offsets) } }
                Button("Add Songs", systemImage: "plus") { app.open(.addToPlan(block.id)) }
            } header: {
                HStack { Text(block.section.name); Spacer(); Text("\(block.section.minutes) min") }
            } footer: {
                if block.isShort { Text("There aren’t enough matching songs to fill this section.") }
            }
        }
    }

    @ViewBuilder private func row(_ item: QueueItem, in block: UUID) -> some View {
        if let song = library.song(item.songID) {
            HStack(spacing: 12) {
                Artwork(url: song.thumbnail, width: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).lineLimit(2)
                    Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let e = song.energy { EnergyMeter(level: e) }
            }
            .accessibilityElement(children: .combine)
            .swipeActions(edge: .leading) { Button("Swap", systemImage: "arrow.left.arrow.right") { app.swapPlanned(item, in: block) }.tint(.dj) }
            .contextMenu {
                Button("Swap for Another Song", systemImage: "arrow.left.arrow.right") { app.swapPlanned(item, in: block) }
                Button("Remove", systemImage: "minus.circle", role: .destructive) { edit(block) { $0.removeAll { $0.id == item.id } } }
            }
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
        Section {
            LabeledContent("Playing now", value: app.currentSection?.name ?? "Your queue")
            Button("Skip to Next Section", systemImage: "forward.end") { app.skipSection() }.disabled(!app.canSkipSection)
            Button("Edit Sections", systemImage: "slider.horizontal.3") { app.open(.sections) }
        } footer: { Text("Turning Auto DJ off keeps the queue as it is and stops adding songs.") }
        Section("Up Next") {
            ForEach(app.queue.upNext) { item in
                SongRow(song: library.songOrUnknown(item.songID), note: sectionName(item)) { app.jump(to: item) }
            }
            .onMove { app.queue.moveUpNext(from: $0, to: $1) }
            .onDelete { offsets in let next = app.queue.upNext; app.queue.remove(Set(offsets.map { next[$0].id })) }
            if app.queue.upNext.isEmpty { Text("More songs are added as this one ends.").foregroundStyle(.secondary) }
        }
    }
    private func sectionName(_ item: QueueItem) -> String { library.data.sections.first { $0.id == item.djSection }?.name ?? "Added by you" }
}
