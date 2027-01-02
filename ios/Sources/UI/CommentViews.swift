import Accessibility
import SwiftUI

/// A coloured circle with the first letter of a username. A name always has the same colour.
struct Avatar: View {
    let name: String
    let size: CGFloat
    var body: some View {
        Circle().fill(Color(hue: Username.hue(name), saturation: 0.6, brightness: 0.5))
            .overlay { Text(Username.initial(name)).font(.system(size: size * 0.5, weight: .bold, design: .rounded)).foregroundStyle(Color.white) }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Who commented where, just above the progress bar. On its own, so it isn't redrawn as the song plays.
struct CommentMarks: View {
    let songID: String
    let length: Double
    let width: CGFloat
    @Environment(AppModel.self) private var app

    static let size: CGFloat = 14

    var body: some View {
        let marks = SongComment.marks(app.comments(on: songID), length: length, slots: max(1, Int(width / (Self.size + 4))))
        ZStack(alignment: .topLeading) {
            ForEach(marks) { comment in
                Avatar(name: app.commentBook.name(of: comment), size: Self.size)
                    .offset(x: min(max(0, width * CGFloat(comment.at / length) - Self.size / 2), max(0, width - Self.size)))
            }
        }
        .frame(width: width, height: Self.size, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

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
                if let now {
                    Avatar(name: app.commentBook.name(of: now), size: 22)
                    Text(now.text).lineLimit(1).accessibilityLabel("\(app.commentBook.name(of: now)): \(now.text)")
                } else {
                    Image(systemName: "text.bubble").accessibilityHidden(true)
                    Text(count(all.count)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .font(.subheadline.weight(now == nil ? .regular : .semibold))
            .foregroundStyle(now == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .frame(minHeight: 32).contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .animation(.easeOut(duration: 0.2), value: now)
        .accessibilityIdentifier("commentLine")
        .task(id: song.sharedID) { await app.commentBook.load(song, ifOlderThan: 60) }
    }

    private func count(_ n: Int) -> String {
        if n == 0 { return "Add a comment" }
        if app.commentBook.hasMore(on: song.id) { return "\(n)+ comments" }
        return n == 1 ? "1 comment" : "\(n) comments"
    }
}

// MARK: - The comments of a song

struct CommentsPage: View {
    let song: Song
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @State private var text = ""
    /// The moment the user began to write about.
    @State private var moment: Double?
    @State private var answering: SongComment?
    @State private var changing: SongComment?
    @State private var changed = ""
    @State private var question: CommentQuestion?
    /// Comments whose replies all show.
    @State private var opened: Set<UUID> = []
    /// The first comment waits for a username.
    @State private var asksName = false
    /// An older comment the user wants everybody to see once there is a username.
    @State private var sharing: SongComment?
    @FocusState private var writes: Bool

    private static let repliesShown = 2

    private var book: CommentBook { app.commentBook }
    /// Nothing but the name of the person who gets the reply doesn't count.
    private var isEmpty: Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty || answering.map { words + " " == mention($0) } ?? false
    }

    var body: some View {
        let all = app.comments(on: song.id)
        VStack(spacing: 0) {
            if all.isEmpty { nothing.frame(maxHeight: .infinity) } else { list(CommentThread.threads(all, book.order), count: all.count) }
            composer
        }
        .onChange(of: writes) { _, writing in
            if writing { if moment == nil { moment = app.player.position } } else if isEmpty { moment = nil }
        }
        .alert("Edit Comment", isPresented: isPresent($changing), presenting: changing) { comment in
            TextField("Comment", text: $changed)
            Button("Cancel", role: .cancel) {}
            Button("Save") { app.changeComment(comment.id, on: song.id, to: changed) }
        }
        // Looks for new comments only while this page is open and the app is in front.
        .task(id: "\(phase == .active) \(book.order.rawValue) \(song.sharedID ?? "")") {
            guard book.isShared, phase == .active else { return }
            while !Task.isCancelled {
                await book.load(song)
                book.sendSoon()
                try? await Task.sleep(for: .seconds(CommentBook.pause))
            }
        }
    }

    @ViewBuilder private var nothing: some View {
        if book.isWaiting(for: song.id), !book.isOffline, song.sharedID != nil {
            ProgressView().accessibilityLabel("Loading comments")
        } else {
            ContentUnavailableView("No comments yet", systemImage: "text.bubble", description: Text("Write one below. It’s pinned to the moment that’s playing."))
        }
    }

    // MARK: List

    private func list(_ threads: [CommentThread], count: Int) -> some View {
        List {
            Group {
                if threads.count > 1 { order }
                ForEach(threads) { thread in
                    row(thread.top, replies: thread.replies.count)
                    let isOpen = opened.contains(thread.id) || thread.replies.count <= Self.repliesShown
                    ForEach(isOpen ? thread.replies : Array(thread.replies.prefix(Self.repliesShown))) { row($0, replies: 0) }
                    if !isOpen {
                        Button("Show \(thread.replies.count - Self.repliesShown) More Replies") { _ = opened.insert(thread.id) }
                            .font(.footnote.weight(.semibold)).foregroundStyle(.accent).buttonStyle(.plain)
                            .padding(.leading, CommentRow.indent)
                    }
                }
                if book.hasMore(on: song.id) {
                    ProgressView().frame(maxWidth: .infinity)
                        .task(id: count) { await book.load(song, more: true) }
                        .accessibilityLabel("Loading more comments")
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.margin, bottom: Space.xs, trailing: Space.m))
        }
        .listStyle(.plain).scrollContentBackground(.hidden).scrollDismissesKeyboard(.interactively)
    }

    private var order: some View {
        @Bindable var book = app.commentBook
        return Picker("Order", selection: $book.order) { ForEach(CommentOrder.allCases) { Text($0.label).tag($0) } }
            .pickerStyle(.menu).labelsHidden().font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("Order")
    }

    private func row(_ comment: SongComment, replies: Int) -> some View {
        CommentRow(song: song, comment: comment, reply: { answer(comment) }, edit: { edit(comment) }, share: { share(comment) },
                   ask: { question = $0 }, delete: { delete(comment, replies: replies) })
            .swipeActions(edge: .trailing) {
                if comment.author == nil {
                    // Not marked destructive, which would take the row away before the question is answered.
                    Button("Delete", systemImage: "trash") { delete(comment, replies: replies) }.tint(.red)
                    Button("Edit", systemImage: "pencil") { edit(comment) }
                }
            }
    }

    private func edit(_ comment: SongComment) {
        changed = comment.text
        changing = comment
    }
    /// Asks first when replies would go with it.
    private func delete(_ comment: SongComment, replies: Int) {
        if replies > 0 { question = .delete(comment) } else { app.deleteComment(comment.id, on: song.id) }
    }
    private func share(_ comment: SongComment) {
        if book.username.isEmpty { sharing = comment; asksName = true } else { book.share(comment, on: song.id) }
    }

    // MARK: Writing

    private var composer: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if asksName || book.nameIsTaken {
                HStack(spacing: 0) {
                    Text(book.nameIsTaken && !book.username.isEmpty ? "@\(book.username) is taken. Choose another username." : "Choose a username for your comments")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    if !book.nameIsTaken {
                        IconButton(title: "Not Now", symbol: "xmark") { asksName = false; sharing = nil }.font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
                    }
                }
                UsernameField(button: "Continue", writesAtOnce: true) { named() }
            } else {
                if let answering {
                    HStack(spacing: 0) {
                        Text("Replying to \(book.name(of: answering))").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        IconButton(title: "Cancel Reply", symbol: "xmark") { stopAnswering() }.font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain)
                    }
                    .frame(height: 28)
                }
                field
            }
            if let footer { Text(footer).font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("commentFooter") }
        }
        .padding(.leading, Space.margin).padding(.trailing, Space.s).padding(.vertical, Space.s)
        .alert(question?.title ?? "", isPresented: isPresent($question), presenting: question) { question in
            Button("Cancel", role: .cancel) {}
            Button(question.button, role: .destructive) { confirm(question) }
        } message: { Text($0.message) }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: Space.s) {
            TextField(hint, text: $text, axis: .vertical)
                .lineLimit(1...4).focused($writes)
                .padding(.horizontal, Space.m).padding(.vertical, 10)
                .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 20))
                .accessibilityIdentifier("commentField")
            Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title).controlTarget() }
                .buttonStyle(.plain).foregroundStyle(isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.accent))
                .disabled(isEmpty)
                .accessibilityLabel("Post Comment")
        }
    }

    private var hint: String { answering != nil ? "Add a reply" : moment.map { "Comment at \(clock($0))" } ?? "Add a comment" }

    private var footer: String? {
        if !book.isShared { return "Comments stay on this iPhone." }
        if book.isOffline { return book.hasUnsentPosts ? "No connection. Your comments are sent later." : "No connection to the comments right now." }
        return asksName ? "Everybody with Mixdeck sees your comments." : nil
    }

    private func send() {
        guard !isEmpty else { return }
        if book.username.isEmpty { asksName = true; return }
        app.addComment(text, to: song.id, at: moment ?? app.player.position, answering: answering)
        if let answering { opened.insert(answering.parent ?? answering.id) }
        text = ""
        moment = nil
        answering = nil
        writes = false
    }

    /// The username is there, so what was waiting for it goes on.
    private func named() {
        let waits = asksName, older = sharing
        asksName = false
        sharing = nil
        if let older { book.share(older, on: song.id) } else if waits { send() }
    }

    private func mention(_ comment: SongComment) -> String {
        comment.author == nil && book.username.isEmpty ? "" : "@\(book.name(of: comment)) "
    }
    private func answer(_ comment: SongComment) {
        answering = comment
        text = mention(comment)
        writes = true
    }
    private func stopAnswering() {
        answering = nil
        text = ""
    }

    private func confirm(_ question: CommentQuestion) {
        switch question {
        case .delete(let comment): app.deleteComment(comment.id, on: song.id)
        case .report(let comment): book.report(comment, on: song.id); app.say("Reported. You won’t see it any more.")
        case .block(let person): book.block(person); app.say("Blocked @\(person.name)")
        }
    }
}

/// What is asked before something that can't be taken back.
enum CommentQuestion {
    case delete(SongComment), report(SongComment), block(SongComment.Person)

    var title: String {
        switch self {
        case .delete: "Delete this comment?"
        case .report: "Report this comment?"
        case .block(let person): "Block @\(person.name)?"
        }
    }
    var button: String {
        switch self {
        case .delete: "Delete"
        case .report: "Report"
        case .block: "Block"
        }
    }
    var message: String {
        switch self {
        case .delete: "Its replies are deleted too."
        case .report: "Use this for hate, threats, spam or private details. It’s hidden for everybody after three people report it."
        case .block: "You won’t see their comments any more. You can undo this in Settings."
        }
    }
}

private struct CommentRow: View {
    let song: Song
    let comment: SongComment
    let reply: () -> Void
    let edit: () -> Void
    let share: () -> Void
    let ask: (CommentQuestion) -> Void
    let delete: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var taps = 0

    static let indent: CGFloat = 44

    private var isReply: Bool { comment.parent != nil }
    private var name: String { app.commentBook.name(of: comment) }

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Avatar(name: name, size: isReply ? 24 : 32)
            VStack(alignment: .leading, spacing: 0) {
                Button { app.player.seek(to: comment.at) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        heading
                        Text(comment.text).multilineTextAlignment(.leading)
                        if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .accessibilityHint("Goes to that moment")
                actions
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, isReply ? Self.indent : 0)
    }

    private var heading: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: Space.s))
        return layout {
            Text(name).fontWeight(.semibold).lineLimit(1)
            if !isReply { Text(clock(comment.at)).fontWeight(.semibold).monospacedDigit().foregroundStyle(.accent) }
            Text(comment.date, format: .relative(presentation: .named)).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.footnote)
    }

    private var note: String? {
        guard app.commentBook.isShared, comment.author == nil else { return nil }
        if !comment.isShared { return "Only on this iPhone" }
        return app.commentBook.isOffline && app.commentBook.isUnsent(comment) ? "Not sent yet" : nil
    }

    private var actions: some View {
        HStack(spacing: Space.l) {
            Button { taps += 1; app.commentBook.toggleLike(comment, on: song.id) } label: {
                HStack(spacing: Space.xs) {
                    Image(systemName: comment.isLiked ? "heart.fill" : "heart")
                    if comment.likes > 0 { Text("\(comment.likes)").monospacedDigit() }
                }
                .foregroundStyle(comment.isLiked ? AnyShapeStyle(.accent) : AnyShapeStyle(.secondary))
                .frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .accessibilityLabel(comment.isLiked ? "Unlike Comment" : "Like Comment")
            .accessibilityValue(comment.likes == 1 ? "1 like" : "\(comment.likes) likes")
            .sensoryFeedback(.impact(weight: .light), trigger: taps)
            Button(action: reply) { Text("Reply").frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(.rect) }
                .accessibilityLabel("Reply to \(name)")
            Spacer(minLength: 0)
            Menu { options } label: { Image(systemName: "ellipsis").controlTarget() }
                .accessibilityLabel("Comment options")
        }
        .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    @ViewBuilder private var options: some View {
        if let author = comment.author {
            Button("Report", systemImage: "flag") { ask(.report(comment)) }
            Button("Block @\(author.name)", systemImage: "hand.raised", role: .destructive) { ask(.block(author)) }
        } else {
            if app.commentBook.canShare(comment, on: song.id) { Button("Share with Everybody", systemImage: "person.2", action: share) }
            Button("Edit", systemImage: "pencil", action: edit)
            Button("Delete", systemImage: "trash", role: .destructive, action: delete)
        }
    }
}

// MARK: - Username

/// Asks for the username and checks it. Used at the first comment and in Settings.
struct UsernameField: View {
    let button: String
    var writesAtOnce = false
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @State private var name = ""
    @State private var problem: String?
    @State private var isChecking = false
    @FocusState private var writes: Bool

    private var isSame: Bool { name == app.commentBook.username && !app.commentBook.nameIsTaken }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.m) {
                TextField("Username", text: $name)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done).onSubmit(save).focused($writes)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("usernameField")
                if isChecking { ProgressView() } else {
                    Button(button, action: save).fontWeight(.semibold).buttonStyle(.borderless).disabled(name.isEmpty || isSame)
                        .accessibilityIdentifier("usernameDone")
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        }
        .onAppear {
            name = app.commentBook.username
            if writesAtOnce { writes = true }
        }
        .onChange(of: name) { problem = nil }
    }

    private func save() {
        guard !isChecking, !name.isEmpty, !isSame else { return }
        isChecking = true
        Task {
            problem = await app.commentBook.setUsername(name)
            isChecking = false
            if let problem { AccessibilityNotification.Announcement(problem).post() } else {
                name = app.commentBook.username
                writes = false
                done()
            }
        }
    }
}

struct CommentSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        Section {
            UsernameField(button: "Save") { app.say("Username saved") }
            ForEach(library.data.blockedPeople, id: \.id) { person in
                HStack {
                    Text("@\(person.name) is blocked")
                    Spacer(minLength: Space.s)
                    Button("Unblock") { app.commentBook.unblock(person) }.buttonStyle(.borderless).accessibilityLabel("Unblock \(person.name)")
                }
            }
        } header: { Text("Comments") } footer: {
            Text(app.commentBook.isShared ? "Everybody with Mixdeck sees your username next to your comments." : "Shown next to your comments, which stay on this iPhone.")
        }
    }
}
