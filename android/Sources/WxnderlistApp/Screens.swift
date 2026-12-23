import SwiftUI
import WxCore

/// Signed in: your lists. Signed out: the sign-in screen.
struct AppRoot: View {
    @State var model = AppModel()

    var body: some View {
        if let session = model.session {
            ListsScreen(session: session, signOut: { model.signOut() })
        } else {
            SignInScreen(model: model)
        }
    }
}

/// An email, then the code the server emails.
struct SignInScreen: View {
    let model: AppModel
    @State var server = ServerChoice.productionURL
    @State var email = ""
    @State var code = ""
    @State var codeSent = false
    @State var working = false
    @State var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Email", text: $email)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if codeSent {
                        TextField("Code from the email", text: $code)
                            .keyboardType(.numberPad)
                    }
                } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) }
                }
                Section {
                    Button(codeSent ? "Sign In" : "Email Me a Code") { go() }
                        .disabled(working || email.isEmpty || (codeSent && code.isEmpty))
                }
                Section("Server") {
                    TextField("Server", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Wxnderlist")
        }
    }

    func go() {
        working = true
        problem = nil
        Task {
            do {
                if codeSent {
                    try await model.signIn(server: server, email: email, code: code)
                } else {
                    if let devCode = try await model.sendCode(server: server, email: email) { code = devCode }
                    codeSent = true
                }
            } catch {
                problem = UserFacingError.words(for: error)
            }
            working = false
        }
    }
}

/// Home: the Inbox and the smart lists the settings show, then your lists and folders
/// in the sidebar's order, with open counts (as on the iPhone).
struct ListsScreen: View {
    let session: Session
    let signOut: () -> Void

    var body: some View {
        let counts = session.openCounts()
        NavigationStack {
            List {
                Section {
                    if let inbox = session.inbox {
                        NavigationLink(value: Place.list(inbox.id)) {
                            HomeRow(symbol: "envelope", title: "Inbox", count: counts[inbox.id] ?? 0)
                        }
                    }
                    ForEach(session.smartLists(), id: \.0.rawValue) { kind, count in
                        NavigationLink(value: Place.smart(kind.rawValue)) {
                            HomeRow(symbol: androidSymbol(kind.symbol), title: kind.title, count: kind == .completed ? 0 : count)
                        }
                    }
                }
                Section("Lists") {
                    ForEach(session.sidebar(), id: \.id) { item in
                        switch item {
                        case .list(let l, _):
                            ListLink(list: l, count: counts[l.id] ?? 0)
                        case .privateFolder(let f, let lists):
                            FolderRows(title: f.title, lists: lists, counts: counts)
                        case .sharedFolder(let f, _, let lists):
                            FolderRows(title: f.title, lists: lists, counts: counts)
                        }
                    }
                }
                if let words = session.syncWords {
                    Section { Text(words).font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Lists")
            .navigationDestination(for: Place.self) { place in
                ListScreen(session: session, place: place)
            }
            .navigationDestination(for: TaskRoute.self) { route in
                TaskScreen(session: session, taskID: route.id)
            }
            .toolbar {
                Button("Sign Out") { signOut() }
            }
        }
    }
}

/// A folder and, while it's open, its lists.
struct FolderRows: View {
    let title: String
    let lists: [ListRecord]
    let counts: [String: Int]
    @State var open = true

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            ForEach(lists, id: \.id) { l in ListLink(list: l, count: counts[l.id] ?? 0) }
        } label: {
            Text(title).fontWeight(.semibold)
        }
    }
}

struct ListLink: View {
    let list: ListRecord
    let count: Int

    var body: some View {
        NavigationLink(value: Place.list(list.id)) {
            HomeRow(symbol: "list.bullet", title: list.sidebarName, count: count, emoji: list.emoji)
        }
    }
}

struct HomeRow: View {
    let symbol: String
    let title: String
    let count: Int
    var emoji: String? = nil

    var body: some View {
        HStack {
            if let emoji { Text(emoji).frame(width: 28) } else { Image(systemName: symbol).frame(width: 28) }
            Text(title)
            Spacer()
            if count > 0 { Text("\(count)").foregroundStyle(.secondary) }
        }
    }
}

/// An SF Symbol Skip has an Android picture for: WxCore names Apple's, and the ones
/// Android lacks become the nearest it has.
func androidSymbol(_ name: String) -> String {
    switch name {
    case "tray", "tray.full": "list.bullet"
    case "calendar.day.timeline.right": "calendar"
    case "star": "star.fill"
    case "hexagon": "person.crop.circle"
    default: name
    }
}

/// A list's or smart list's to-dos: open ones, then completed ones. Tap the circle
/// to complete; hold a row for its menu.
struct ListScreen: View {
    let session: Session
    let place: Place
    @State var newTitle = ""

    var body: some View {
        let (open, done) = session.tasks(place)
        let isCompleted: Bool = { if case .smart("completed") = place { true } else { false } }()
        let isList: Bool = { if case .list = place { true } else { false } }()
        List {
            if !isCompleted {
                Section {
                    TextField("Add a to-do", text: $newTitle)
                        .onSubmit {
                            session.add(newTitle, to: place)
                            newTitle = ""
                        }
                }
            }
            Section {
                ForEach(open, id: \.id) { task in
                    TaskLine(session: session, task: task, showList: !isList)
                }
            }
            if !done.isEmpty {
                Section(isCompleted ? "" : "Completed") {
                    ForEach(done, id: \.id) { task in
                        TaskLine(session: session, task: task, showList: !isList)
                    }
                }
            }
        }
        .navigationTitle(session.title(place))
        .toolbar {
            if session.canUndo {
                Button("Undo Delete") { session.undoDelete() }
            }
        }
    }
}

/// Opens a to-do's detail.
struct TaskRoute: Hashable {
    let id: String
}

/// A to-do's row, from WxCore's TaskRowContent as on the iPhone: the circle, the title,
/// then the list's name (in smart lists), the due date, subtasks done, comments and the star.
/// Tap the circle to complete, the row to open it; hold it for its menu.
struct TaskLine: View {
    let session: Session
    let task: TaskRecord
    var showList = false

    var body: some View {
        let row = session.row(task, showList: showList)
        HStack(spacing: 12) {
            Button {
                session.setCompleted(task.id, !task.completed)
            } label: {
                CompleteCircle(done: task.completed)
            }
            .buttonStyle(.plain)
            NavigationLink(value: TaskRoute(id: task.id)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .strikethrough(row.completed)
                        .foregroundStyle(row.completed ? .secondary : .primary)
                    let meta = RowMeta(row: row)
                    if !meta.isEmpty {
                        HStack(spacing: 8) {
                            if let list = row.listName { Text(list) }
                            if let due = row.due { Text(due.label).foregroundStyle(dueColor(due.tone)) }
                            if row.repeats { Text("Repeats") }
                            if row.subtasksTotal > 0 { Text("\(row.subtasksDone)/\(row.subtasksTotal)") }
                            if row.comments > 0 { Text("\(row.comments) comment\(row.comments == 1 ? "" : "s")") }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if task.starred { Image(systemName: "star.fill").foregroundStyle(.red) }
        }
        .contextMenu {
            Button(task.starred ? "Unstar" : "Star") { session.setStarred(task.id, !task.starred) }
            Button(task.completed ? "Mark as Not Done" : "Complete") { session.setCompleted(task.id, !task.completed) }
            Button("Due Today") { session.setDue(task.id, Store.localDate()) }
            Button("Due Tomorrow") { session.setDue(task.id, When.shortcuts(today: Store.localDate()).tomorrow) }
            if task.dueDate != nil { Button("Remove Due Date") { session.setDue(task.id, nil) } }
            Button("Delete", role: .destructive) { session.delete(task.id) }
        }
    }
}

/// Whether a row has a second line.
struct RowMeta {
    let row: TaskRowContent
    var isEmpty: Bool { row.listName == nil && row.due == nil && !row.repeats && row.subtasksTotal == 0 && row.comments == 0 }
}

func dueColor(_ tone: DueTone) -> Color {
    switch tone {
    case .overdue: .red
    case .today: .blue
    case .later: .secondary
    }
}

/// Drawn, not a symbol: Android has no "circle" symbol.
struct CompleteCircle: View {
    let done: Bool
    var size: CGFloat = 24

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary, lineWidth: 2)
            if done { Circle().fill(Color.secondary).padding(size / 5) }
        }
        .frame(width: size, height: size)
    }
}

/// A to-do: its title, star, when it's due and repeats, its list, its page (writing,
/// subtasks, links and files where the page places them) and its comments.
struct TaskScreen: View {
    let session: Session
    let taskID: String
    @State var title = ""
    @State var newSubtask = ""
    @State var newWriting = ""
    @State var newComment = ""
    @State var pickingDate = false
    @State var day = Date()
    @Environment(\.dismiss) var dismiss

    var body: some View {
        if let task = session.task(taskID) {
            List {
                Section {
                    HStack(spacing: 12) {
                        Button { session.setCompleted(task.id, !task.completed) } label: { CompleteCircle(done: task.completed, size: 28) }
                            .buttonStyle(.plain)
                        TextField("Title", text: $title, axis: .vertical)
                            .font(.title3)
                            .onSubmit { session.rename(task.id, title) }
                        Button { session.setStarred(task.id, !task.starred) } label: {
                            Image(systemName: "star.fill").foregroundStyle(task.starred ? Color.red : Color.secondary.opacity(0.4))
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section {
                    Menu {
                        let s = When.shortcuts(today: Store.localDate())
                        Button("Today") { session.setDue(task.id, s.today) }
                        Button("Tomorrow") { session.setDue(task.id, s.tomorrow) }
                        Button("Next Week") { session.setDue(task.id, s.nextWeek) }
                        Button("Pick a Date…") { pickingDate = true }
                        if task.dueDate != nil { Button("Remove Due Date") { session.setDue(task.id, nil) } }
                    } label: {
                        LabeledContent("Due", value: task.dueDate.map { DueLabel.short($0, today: Store.localDate()) } ?? "None")
                    }
                    if pickingDate {
                        DatePicker("Date", selection: $day, displayedComponents: .date)
                        Button("Set Due Date") {
                            session.setDue(task.id, Store.localDate(day))
                            pickingDate = false
                        }
                    }
                    Menu {
                        ForEach(When.repeatChoices, id: \.label) { choice in
                            Button(choice.label) { session.setRepeat(task.id, choice) }
                        }
                    } label: {
                        LabeledContent("Repeat", value: When.repeatChoices.first { $0.type == task.recurrenceType && $0.interval == task.recurrenceInterval }?.label ?? "Custom")
                    }
                    .disabled(task.dueDate == nil)
                    Menu {
                        ForEach(session.lists(), id: \.id) { l in
                            Button(l.sidebarName) { session.move(task.id, to: l.id) }
                        }
                    } label: {
                        LabeledContent("List", value: session.list(task.listID)?.sidebarName ?? "")
                    }
                }
                Section("Page") {
                    ForEach(Array(session.page(task.id).enumerated()), id: \.offset) { _, drawn in
                        PagePart(session: session, taskID: task.id, drawn: drawn)
                    }
                    TextField("Add a subtask", text: $newSubtask)
                        .onSubmit { session.addSubtask(task.id, newSubtask); newSubtask = "" }
                    HStack {
                        TextField("Write on the page", text: $newWriting, axis: .vertical)
                        Button("Add") { session.write(task.id, newWriting); newWriting = "" }
                            .disabled(newWriting.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                Section("Comments") {
                    ForEach(session.comments(task.id), id: \.id) { c in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.name(c.authorID)).font(.caption).foregroundStyle(.secondary)
                            Text(c.text)
                        }
                    }
                    HStack {
                        TextField("Add a comment", text: $newComment, axis: .vertical)
                        Button("Send") { session.comment(task.id, newComment); newComment = "" }
                            .disabled(newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                Section {
                    Button("Delete To-Do", role: .destructive) {
                        session.delete(task.id)
                        dismiss()
                    }
                }
            }
            .navigationTitle(session.list(task.listID)?.sidebarName ?? "")
            .onAppear { title = task.title }
            .onDisappear { session.rename(task.id, title) }
        } else {
            Text("This to-do was deleted.").foregroundStyle(.secondary)
        }
    }
}

/// One part of a page: writing (edited in place), a divider, or a subtask, link or file.
struct PagePart: View {
    let session: Session
    let taskID: String
    let drawn: PageDrawn

    var body: some View {
        switch drawn {
        case .text(let block):
            PageTextField(session: session, taskID: taskID, block: block)
        case .divider:
            Divider()
        case .child(.subtask(let sub), _):
            HStack(spacing: 12) {
                Button { session.setSubtask(sub.id, !sub.completed) } label: { CompleteCircle(done: sub.completed, size: 20) }
                    .buttonStyle(.plain)
                Text(sub.title)
                    .strikethrough(sub.completed)
                    .foregroundStyle(sub.completed ? .secondary : .primary)
            }
            .contextMenu { Button("Delete Subtask", role: .destructive) { session.deleteSubtask(sub.id) } }
        case .child(.link(let link), _):
            if let url = URL(string: link.url) {
                Link(destination: url) {
                    VStack(alignment: .leading) {
                        Text(link.title ?? link.url)
                        Text(url.host ?? link.url).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        case .child(.file(let file), _):
            LabeledContent(file.name, value: ByteCountFormatter.string(fromByteCount: Int64(file.byteSize), countStyle: .file))
        case .end:
            EmptyView()
        }
    }
}

/// A text block, edited in place: it writes when you press Return or leave it, only
/// if it changed from where editing began.
struct PageTextField: View {
    let session: Session
    let taskID: String
    let block: PageBlock
    @State var text = ""
    @State var began: String?

    var body: some View {
        TextField("", text: $text, axis: .vertical)
            .font(font)
            .onAppear { if began == nil { text = block.text ?? ""; began = text } }
            .onSubmit { save() }
            .onDisappear { save() }
    }

    var font: Font {
        switch block.style {
        case .heading: .title2.bold()
        case .subheading: .headline
        default: .body
        }
    }

    func save() {
        guard let began, text != began else { return }
        session.setText(taskID, block: block.id, text)
        self.began = text
    }
}
