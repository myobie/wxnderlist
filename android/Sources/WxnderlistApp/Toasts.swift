import Foundation
import SwiftUI
import WxCore

/// The small message at the bottom (WxCore Toast), over the field there: what was completed or deleted,
/// with Undo, where a to-do moved, or what didn't work. Each screen draws it in its own bottom bar, so the keyboard and the
/// screens' own fields never cover it.
struct ToastBar: View {
    let session: Session

    var body: some View {
        let colors = session.colors
        // A stack that's always here, so the field under it isn't made again (Skip knows views by their place).
        VStack(spacing: 0) {
            if let toast = session.toast {
                Button { session.tapToast() } label: {
                    HStack(spacing: 6) {
                        if let symbol = toast.symbol {
                            WxImage(symbol, size: 18)
                                .foregroundStyle(Color(css: toast.kind == .problem ? colors.fgDanger : toast.isButton ? colors.fgPrimary : colors.fgSecondary))
                        }
                        Text(toast.words)
                            .font(.subheadline).fontWeight(toast.isButton ? .semibold : .medium)
                            .foregroundStyle(Color(css: colors.fgPrimary))
                            .lineLimit(2)
                    }
                    .padding(.leading, 12).padding(.trailing, 15).padding(.vertical, 8)
                    .frame(minHeight: 40)
                    .background(RoundedRectangle(cornerRadius: 20).fill(Color(css: colors.bgRaised)))
                    .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color(css: colors.borderSubtle), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(colors.dark ? 0.4 : 0.12), radius: 8, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(toast.undoes ? toast.words + ". " + toast.message : toast.message))
                .padding(.horizontal, 16).padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// What a row's menu asks for in a sheet: its date, who it's for, or another list.
enum RowAsk: Identifiable {
    case when(String), assign(String), move(String)

    var id: String {
        switch self {
        case .when(let id): "when:" + id
        case .assign(let id): "assign:" + id
        case .move(let id): "move:" + id
        }
    }
}

struct RowAskSheet: View {
    let session: Session
    let ask: RowAsk

    var body: some View {
        switch ask {
        case .when(let id): if let task = session.task(id) { WhenSheet(session: session, task: task) }
        case .assign(let id): if let task = session.task(id) { AssignSheet(session: session, task: task) }
        case .move(let id): if let task = session.task(id) { MoveSheet(session: session, task: task) }
        }
    }
}

/// Assign To: you, the list's people and agents, and no one.
struct AssignSheet: View {
    let session: Session
    let task: TaskRecord
    /// An agent offered, in a list with none: asked about before it's added.
    @State var asking: AgentOfferAsk?
    @Environment(\.dismiss) var dismiss

    var body: some View {
        let _ = session.version
        NavigationStack {
            List {
                Section {
                    ForEach([session.me] + session.people(inList: task.listID).filter { $0 != session.me }, id: \.self) { id in
                        Button {
                            session.assign(task.id, to: id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                if let agent = session.store.agentFace(for: id) {
                                    AgentDot(session: session, color: agent.color, size: 32)
                                } else {
                                    PersonDot(session: session, userID: id, idle: nil, size: 32)
                                }
                                Text(id == session.me ? "Me" : session.name(id)).foregroundStyle(Color(css: session.colors.fgPrimary))
                                Spacer()
                                if task.assigneeID == id { WxImage("checkmark", size: 20).foregroundStyle(Color(css: session.colors.buttons)) }
                            }
                            .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .themedRow(session)
                if let offered = session.agentOffers(inList: task.listID) {
                    Section {
                        ForEach(offered.offers) { offer in
                            switch offer {
                            case .add(let id, let name):
                                Button(offer.title) { asking = AgentOfferAsk(agentID: id, name: name, place: offered.place, then: .assign([task.id])) }
                                    .settingsButton(session)
                            case .new:
                                NavigationLink(offer.title) { AddAgentScreen(session: session, addingTo: offered.place) }
                            }
                        }
                    }
                    .themedRow(session)
                }
                if task.assigneeID != nil {
                    Section {
                        Button("No One") {
                            session.assign(task.id, to: nil)
                            dismiss()
                        }
                        .settingsButton(session)
                    }
                    .themedRow(session)
                }
            }
            .settingsPage(session)
            .navigationTitle("Assign To")
            .task { await session.loadOwnAgents() }
            .asksToAddAgent($asking) { ask in
                session.perform { try await $0.addAgent(ask) }
                dismiss()
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.settingsButton(session) } }
        }
    }
}

extension View {
    /// "Add Robin?", before an agent offered in a list with none is added to it.
    func asksToAddAgent(_ asking: Binding<AgentOfferAsk?>, add: @escaping (AgentOfferAsk) -> Void) -> some View {
        // Taken before the tap: Skip closes the question (which clears it) before it runs the button.
        let ask = asking.wrappedValue
        return alert(ask?.title ?? "", isPresented: Binding(get: { asking.wrappedValue != nil }, set: { if !$0 { asking.wrappedValue = nil } })) {
            Button("Add") { if let ask { add(ask) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ask?.question ?? "")
        }
    }
}

/// Move to List: the lists as Home has them, each folder's under its name.
struct MoveSheet: View {
    let session: Session
    let task: TaskRecord
    @Environment(\.dismiss) var dismiss

    /// One flat array: Skip doesn't draw a ForEach inside another in a List.
    var rows: [(id: String, title: String, list: ListRecord?, inFolder: Bool)] {
        session.listGroups(without: task.listID).flatMap { group in
            (group.folder.map { [("folder:" + $0.id, $0.title, nil, false)] } ?? []) + group.lists.map { ($0.id, $0.sidebarName, $0, group.folder != nil) }
        }
    }

    var body: some View {
        let _ = session.version
        let colors = session.colors
        NavigationStack {
            List {
                Section {
                    ForEach(rows, id: \.id) { row in
                        if let list = row.list {
                            Button {
                                session.move(task.id, to: list.id)
                                dismiss()
                            } label: {
                                Text(row.title).foregroundStyle(Color(css: colors.fgPrimary))
                                    .padding(.leading, row.inFolder ? 16 : 0)
                                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text(row.title).font(.subheadline).fontWeight(.semibold).foregroundStyle(Color(css: colors.fgSecondary))
                        }
                    }
                }
                .themedRow(session)
            }
            .settingsPage(session)
            .navigationTitle("Move to List")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.settingsButton(session) } }
        }
    }
}
