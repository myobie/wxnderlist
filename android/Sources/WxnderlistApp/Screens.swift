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

struct ListsScreen: View {
    let session: Session
    let signOut: () -> Void

    var body: some View {
        NavigationStack {
            List(session.lists(), id: \.id) { list in
                NavigationLink(list.isInbox ? "Inbox" : list.title, value: list.id)
            }
            .navigationTitle("Lists")
            .navigationDestination(for: String.self) { listID in
                ListScreen(session: session, listID: listID)
            }
            .toolbar {
                Button("Sign Out") { signOut() }
            }
        }
    }
}

/// A list's to-dos: open ones, then completed ones. Tap the circle to complete.
struct ListScreen: View {
    let session: Session
    let listID: String
    @State var newTitle = ""

    var body: some View {
        let tasks = session.tasks(inList: listID)
        let title = session.lists().first { $0.id == listID }.map { $0.isInbox ? "Inbox" : $0.title } ?? ""
        List {
            Section {
                TextField("Add a to-do", text: $newTitle)
                    .onSubmit {
                        session.add(newTitle, to: listID)
                        newTitle = ""
                    }
            }
            Section {
                ForEach(tasks.filter { !$0.completed }, id: \.id) { task in
                    TaskLine(session: session, task: task)
                }
            }
            let done = tasks.filter { $0.completed }
            if !done.isEmpty {
                Section("Completed") {
                    ForEach(done, id: \.id) { task in
                        TaskLine(session: session, task: task)
                    }
                }
            }
        }
        .navigationTitle(title)
    }
}

struct TaskLine: View {
    let session: Session
    let task: TaskRecord

    var body: some View {
        HStack {
            Button {
                session.setCompleted(task.id, !task.completed)
            } label: {
                // Drawn, not a symbol: Android has no "circle" symbol.
                ZStack {
                    Circle().stroke(Color.secondary, lineWidth: 2)
                    if task.completed { Circle().fill(Color.secondary).padding(5) }
                }
                .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            Text(task.title)
                .strikethrough(task.completed)
                .foregroundStyle(task.completed ? .secondary : .primary)
            Spacer()
            if task.starred { Image(systemName: "star.fill").foregroundStyle(.red) }
        }
    }
}
