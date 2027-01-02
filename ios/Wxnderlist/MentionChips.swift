import SwiftUI
import WxCore

/// What an "@…" before the caret could be, to tap: the list's people, one of your agents to add, and
/// (in a message or a comment) the list's to-dos. Over the field it's typed in.
struct MentionChips: View {
    /// What there is to tap for what's typed.
    struct Offers: Equatable {
        var typing: Mention.Typing
        var names: [String] = []
        var agents: [AgentOffer] = []
        var place: AgentPlace?
        var tasks: [TaskOffer] = []

        struct TaskOffer: Equatable, Identifiable { let id: String, title: String }

        var isEmpty: Bool { names.isEmpty && agents.isEmpty && tasks.isEmpty }
        /// What it changes with, for its animation.
        var ids: [String] { names + agents.map(\.id) + tasks.map(\.id) }
    }

    /// nil: nothing to offer. `except`: the to-do it's written on.
    @MainActor static func offers(_ text: String, caret: Int, listID: String, agents: Bool = true, tasks: Bool = true, except: String? = nil, _ session: Session) -> Offers? {
        guard let typing = Mention.typing(text, caret: caret) else { return nil }
        let names = (try? session.store.mentionNames(inList: listID, me: session.me)) ?? []
        // In a list with no agents: one of yours, or making one.
        let offered = agents ? session.agentOffers(inList: listID) : nil
        var offers = Offers(typing: typing, names: Mention.offers(typing.query, names: names).map { names[$0] },
                            agents: offered?.typed(typing.query) ?? [], place: offered?.place)
        if tasks {
            offers.tasks = ((try? session.store.taskOffers(typing.query, inList: listID, names: names, except: except)) ?? []).map { .init(id: $0.id, title: $0.title) }
        }
        return offers.isEmpty ? nil : offers
    }

    @CurrentSession var session
    let offers: Offers
    let listID: String
    let swatch: Swatch
    let pickName: (String) -> Void
    var pickTask: (Offers.TaskOffer) -> Void = { _ in }

    var body: some View {
        let members = (try? session.store.mentionMembers(inList: listID, me: session.me)) ?? [:]
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(offers.names, id: \.self) { name in
                    Button { pickName(name) } label: {
                        // An agent: whose it is after its name, dimmer.
                        Text("\(Text("@" + name))\(members[name]?.owner.map { Text(" " + $0).fontWeight(.regular).foregroundStyle(swatch.onButtons.opacity(0.75)) } ?? Text(""))")
                            .foregroundStyle(swatch.onButtons)
                            .modifier(Chip(fill: swatch.buttons))
                    }
                    .buttonStyle(PressScale())
                    .accessibilityLabel("Mention \(members[name]?.spoken ?? name)")
                    .accessibilityIdentifier("mention:" + name)
                }
                if let place = offers.place {
                    ForEach(offers.agents) { offer in
                        Button { session.pick(offer, at: place, then: .mention(offers.typing)) } label: {
                            Text(offer.title)
                                .foregroundStyle(swatch.pills)
                                .modifier(Chip(fill: swatch.fillArea))
                        }
                        .buttonStyle(PressScale())
                        .accessibilityIdentifier("mention:" + offer.title)
                    }
                }
                ForEach(offers.tasks) { task in
                    Button { pickTask(task) } label: {
                        HStack(spacing: 4) {
                            WxImage("link", size: .iconMeta)
                            Text(task.title.count > 32 ? task.title.prefix(31) + "…" : task.title)
                        }
                        .foregroundStyle(swatch.pills)
                        .modifier(Chip(fill: swatch.fillArea))
                    }
                    .buttonStyle(PressScale())
                    .accessibilityLabel("Link to \(task.title)")
                    .accessibilityIdentifier("mention-task:" + task.title)
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
        .transition(.opacity)
    }

    private struct Chip: ViewModifier {
        let fill: Color
        func body(content: Content) -> some View {
            content
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 16)
                .frame(height: 32)
                .background(fill, in: Capsule())
        }
    }
}
