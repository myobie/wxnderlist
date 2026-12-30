import SwiftUI
import WxCore

/// The people in a shared list, for its header: everyone who's here first
/// (looking at it now), then the rest, each by name within those.
enum ListPeople {
    struct Person: Equatable {
        let userID: String
        /// Looking at this list now: nil, not here; false, here; true, here but idle.
        let idle: Bool?
    }

    /// The list's accepted members and its shared folder's, plus anyone here who
    /// isn't one of those (still joining); nil while the store can't say.
    @MainActor static func of(_ list: ListRecord, _ session: Session) -> [Person]? {
        guard let own = try? session.store.memberships(ofList: list.id) else { return nil }
        var ids = own.filter(\.isAccepted).map(\.userID)
        if let folder = list.sharedFolderID, let viaFolder = try? session.store.memberships(ofFolder: folder) {
            ids += viaFolder.filter(\.isAccepted).map(\.userID)
        }
        let here = Dictionary(session.present.map { ($0.userID, $0.idle) }, uniquingKeysWith: { a, _ in a })
        ids += here.keys.sorted()
        var seen = Set<String>()
        let people = ids.filter { seen.insert($0).inserted }.map { Person(userID: $0, idle: here[$0]) }
        return people.sorted { a, b in
            let rank = { (p: Person) in p.idle == nil ? 2 : (p.idle! ? 1 : 0) }
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            return session.userName(a.userID).localizedCaseInsensitiveCompare(session.userName(b.userID)) == .orderedAscending
        }
    }
}

/// A row of pictures under a shared list's title: a green ring around people
/// looking at the list now, yellow if they're idle (the app in the background
/// or untouched for a while), none for the rest. You're in it too.
struct ListPeopleRow: View {
    @CurrentSession var session
    let people: [ListPeople.Person]
    let swatch: Swatch
    /// How many pictures before "+N" (fewer beside the title).
    var most = 8

    /// The pictures overlap, each cut out of the one before it by a gap: a cut, not a
    /// ring of a colour, so it reads on a list's photo as on its colour. WxCore's
    /// AvatarStack.header (as on the Mac): little enough overlap that the initials of
    /// one partly under the next stay whole ("RH" under "MO" read as "RI").
    static let stack = AvatarStack.header
    static let size = CGFloat(stack.size), overlap = CGFloat(stack.overlap), gap = CGFloat(stack.gap)

    var body: some View {
        let shown = Array(people.prefix(most))
        HStack(spacing: -Self.overlap) {
            ForEach(Array(shown.enumerated()), id: \.element.userID) { i, p in
                AvatarView(userID: p.userID, size: Self.size, initialSize: CGFloat(Self.stack.initialsSize), initialWeight: .semibold)
                    .overlay { Circle().strokeBorder(ring(p) ?? .clear, lineWidth: 2).padding(-2 * Self.gap) }
                    .padding(2 * Self.gap)
                    .mask { AvatarCutout(size: Self.size, inset: 2 * Self.gap, overlap: Self.overlap, gap: Self.gap, cut: i < shown.count - 1,
                                         next: i + 1 < shown.count && isAgent(shown[i + 1].userID) ? .hexagon : .circle) }
                    .padding(-2 * Self.gap)
                    .accessibilityElement()
                    .accessibilityLabel(label(p))
            }
            if people.count > most {
                Text("+\(people.count - most)")
                    .font(.footnote.weight(.semibold)).foregroundStyle(swatch.fgSecondary)
                    .padding(.leading, Self.overlap + 6)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2 * Self.gap)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listPeople")
    }

    func isAgent(_ id: String) -> Bool { (try? session.store.fetch(UserRecord.self, id: id))??.isAgent == true }

    func ring(_ p: ListPeople.Person) -> Color? {
        switch p.idle {
        case false?: Color(red: 0.2, green: 0.78, blue: 0.35)
        case true?: Color(red: 0.96, green: 0.77, blue: 0.09)
        case nil: nil
        }
    }

    func label(_ p: ListPeople.Person) -> String {
        let name = p.userID == session.me ? String(localized: "You") : session.member(p.userID).plain
        switch p.idle {
        case false?: return String(localized: "\(name) is here")
        case true?: return String(localized: "\(name) is here (idle)")
        case nil: return name
        }
    }
}

/// As much room as what's in it takes once it's scaled (`scaleEffect` alone keeps its full room).
struct ScaledLayout: Layout {
    var scale: CGFloat
    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
    }
}

/// What of a stacked picture shows: all of it, less (when `cut`) the next picture's disc
/// and a gap around it.
struct AvatarCutout: View {
    let size: CGFloat, inset: CGFloat, overlap: CGFloat, gap: CGFloat, cut: Bool
    /// The next picture's shape, which the cut follows (a hexagon in front of an agent).
    var next: AvatarStack.Shape = .circle

    var body: some View {
        Canvas { context, area in
            let all = Path(CGRect(origin: .zero, size: area))
            guard cut else { return context.fill(all, with: .color(.black)) }
            let stack = AvatarStack(size: size, overlap: overlap, gap: gap, initialsScale: 0)
            let shape: Path
            switch next {
            case .circle:
                let c = stack.cut
                shape = Path(ellipseIn: CGRect(x: inset + c.x, y: inset + c.y, width: c.side, height: c.side))
            case .hexagon:
                // The hexagon grown by the gap all round: it, and its outline stroked twice as wide.
                var hexagon = Path()
                func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: inset + x, y: inset + y) }
                for segment in stack.nextOutline(.hexagon) {
                    switch segment {
                    case let .move(x, y): hexagon.move(to: p(x, y))
                    case let .line(x, y): hexagon.addLine(to: p(x, y))
                    case let .quad(cx, cy, x, y): hexagon.addQuadCurve(to: p(x, y), control: p(cx, cy))
                    case .close: hexagon.closeSubpath()
                    }
                }
                shape = hexagon.union(hexagon.strokedPath(StrokeStyle(lineWidth: 2 * gap, lineCap: .round, lineJoin: .round)))
            }
            context.fill(all.subtracting(shape), with: .color(.black))
        }
    }
}
