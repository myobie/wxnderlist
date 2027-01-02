import SwiftUI
import WxCore
#if SKIP
import androidx.compose.runtime.Composable
#endif

// The iPhone's row pieces, drawn the same way: our own icons (the iPhone's SVGs, copied into the
// app's asset catalog by `bin/android build`), the checkbox with its X, the star and the ribbon.

/// The drawing for an SF Symbol name, `size` square, in the text colour; Skip's symbol where we have none.
struct WxImage: View {
    let symbol: String
    var size: CGFloat = 24
    /// A smart list's own drawing (Home), where it has one.
    var smartList = false

    init(_ symbol: String, size: CGFloat = 24, smartList: Bool = false) {
        self.symbol = symbol
        self.size = size
        self.smartList = smartList
    }

    var body: some View {
        if let asset = smartList ? WxIcon.smartListAsset(symbol) : WxIcon.asset(symbol, side: Double(size)) {
            // Skip finds an image by its own folder's name, not the catalog's group ("Icons/").
            Image(asset.hasPrefix("Icons/") ? String(asset.dropFirst(6)) : asset, bundle: .module)
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: symbol).font(.system(size: size / 1.5)).frame(width: size, height: size)
        }
    }
}

/// The design's checkbox: a soft rounded square, the theme's solid colour with the icon's X when on.
struct ThemeCheckbox: View {
    let session: Session
    let checked: Bool
    var side: CGFloat = 20

    var body: some View {
        let colors = session.colors
        ZStack {
            RoundedRectangle(cornerRadius: side * 7 / 24)
                .fill(Color(css: checked ? colors.solidBase : colors.fillBase))
            if checked { XMark().fill(Color(css: colors.onSolid)) }
        }
        .frame(width: side, height: side)
    }

    /// The icon's X on a 24 grid (the iPhone's ThemeCheckbox.XMark).
    struct XMark: Shape {
        static let steps: [(control: (Double, Double)?, to: (Double, Double))] = [
            (nil, (15.15, 6.59)), ((15.47, 6.27), (15.79, 6.59)), (nil, (17.41, 8.21)), ((17.73, 8.53), (17.41, 8.85)), (nil, (14.26, 12)),
            (nil, (17.41, 15.15)), ((17.73, 15.47), (17.41, 15.79)), (nil, (15.79, 17.41)), ((15.47, 17.73), (15.15, 17.41)), (nil, (12, 14.26)),
            (nil, (8.85, 17.41)), ((8.53, 17.73), (8.21, 17.41)), (nil, (6.59, 15.79)), ((6.27, 15.47), (6.59, 15.15)), (nil, (9.74, 12)),
            (nil, (6.59, 8.85)), ((6.27, 8.53), (6.59, 8.21)), (nil, (8.21, 6.59)), ((8.53, 6.27), (8.85, 6.59)), (nil, (12, 9.74)),
        ]

        func path(in r: CGRect) -> Path {
            let s = r.width / 24
            func p(_ pt: (Double, Double)) -> CGPoint { CGPoint(x: r.minX + pt.0 * s, y: r.minY + pt.1 * s) }
            var path = Path()
            for (i, step) in Self.steps.enumerated() {
                if i == 0 { path.move(to: p(step.to)) }
                else if let c = step.control { path.addQuadCurve(to: p(step.to), control: p(c)) }
                else { path.addLine(to: p(step.to)) }
            }
            path.closeSubpath()
            return path
        }
    }
}

/// The design's star (WxCore RibbonPath.starGrid, a 24 grid).
struct StarShape: Shape {
    func path(in r: CGRect) -> Path {
        let s = r.width / 24
        var p = Path()
        for (i, point) in RibbonPath.starGrid.enumerated() {
            let pt = CGPoint(x: r.minX + point.0 * s, y: r.minY + point.1 * s)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}

/// WxCore's ribbon segments on a `box` grid, scaled to fill the frame.
struct SegmentShape: Shape {
    let segments: [RibbonPath.Segment]
    let box: CGSize

    func path(in r: CGRect) -> Path {
        let sx = r.width / box.width, sy = r.height / box.height
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * sx, y: r.minY + y * sy) }
        var path = Path()
        for segment in segments {
            switch segment {
            case .move(let x, let y): path.move(to: p(x, y))
            case .line(let x, let y): path.addLine(to: p(x, y))
            case .quad(let cx, let cy, let x, let y): path.addQuadCurve(to: p(x, y), control: p(cx, cy))
            case .cubic(let ax, let ay, let bx, let by, let x, let y): path.addCurve(to: p(x, y), control1: p(ax, ay), control2: p(bx, by))
            case .close: path.closeSubpath()
            }
        }
        return path
    }
}

/// A row's star, as on the iPhone: a plain 19 star centred in the row, or when starred the 24 × 39
/// ribbon hanging from the card's top edge with its star. One column 24 wide; the row puts its right
/// edge 8 from the card's.
struct RowStar: View {
    let session: Session
    let starred: Bool
    var height: CGFloat = 44

    var body: some View {
        let colors = session.colors
        let w = RibbonPath.rowWidth, h = RibbonPath.rowHeight
        if starred {
            let side = RibbonPath.rowStarSide, o = RibbonPath.rowStarOrigin
            ZStack(alignment: .topLeading) {
                SegmentShape(segments: RibbonPath.rowOutline, box: CGSize(width: w, height: h))
                    .fill(Color(css: colors.ribbon))
                    .frame(width: w, height: h)
                StarShape().fill(Color(css: colors.onRibbon))
                    .frame(width: side, height: side)
                    .offset(x: o.x, y: o.y)
            }
            .frame(width: w, height: height, alignment: .top)
        } else {
            let side = RibbonPath.rowPlainStar
            StarShape().fill(Color(css: colors.fillBase))
                .frame(width: side, height: side)
                .frame(width: w, height: height)
        }
    }
}

/// A to-do's row as the Kotlin that draws it reads it (`Skip/WxTaskRow.kt` says how).
@MainActor enum TaskRowSpec {
    static let part = "\u{1E}", field = "\u{1F}"

    static let shapes = [RibbonPath.svg(RibbonPath.rowOutline), svg(RibbonPath.starGrid), AgentAvatar.hexagonPath].joined(separator: "|")

    static func svg(_ points: [(Double, Double)]) -> String {
        points.enumerated().map { i, p in (i == 0 ? "M" : "L") + "\(p.0) \(p.1)" }.joined() + "Z"
    }

    static func palette(_ colors: ColorSet.Colors, done: Bool) -> String {
        [colors.solidBase, colors.fillBase, colors.onSolid, colors.fgPrimary, colors.fgTertiary, colors.fgSecondary,
         done ? colors.rowDone : colors.bgRaised, colors.ribbon, colors.onRibbon, colors.fillBase, colors.link].joined(separator: "|")
    }

    static func make(_ session: Session, _ task: TaskRecord, _ row: TaskRowContent) -> String {
        let colors = session.colors
        let lookers = session.lookers(task.id)
        var parts = [[row.state.checked ? "1" : "0", row.state.struck ? "1" : "0", task.starred ? "1" : "0", row.title,
                      [row.listName, row.detail].compactMap { $0 }.joined(separator: " · "),
                      row.state.struck ? "" : QuickAdd.hashtagRanges(in: row.title).map { "\($0.range.location)-\($0.range.location + $0.range.length)-\($0.tag)" }.joined(separator: ",")]]
        func icon(_ symbol: String) -> String { (WxIcon.asset(symbol, side: 16) ?? symbol).replacingOccurrences(of: "Icons/", with: "") }
        func count(_ symbol: String, _ text: String, _ color: String, _ label: String, textColor: String? = nil, bold: Bool = false) {
            parts.append(["c", icon(symbol), text, color, textColor ?? color, bold ? "1" : "0", label])
        }
        for indicator in RowIndicator.shown(row, here: !lookers.isEmpty) {
            switch indicator {
            case .assignee:
                if let agent = row.agent {
                    parts.append(["a", agent.color.hex(dark: colors.dark), AgentColor.eyesHex(dark: colors.dark), eyes(agent.status), agent.label])
                } else if let assignee = task.assigneeID {
                    parts.append(["p"] + person(session, assignee, idle: nil))
                }
            case .date:
                parts.append(["d", row.dueText ?? "", row.dateMarks.map { icon($0.symbol) }.joined(separator: ","),
                              row.due?.tone == .overdue ? colors.fgDanger : colors.due])
            case .here:
                parts.append(["p"] + lookers.prefix(3).flatMap { person(session, $0, idle: false) })
            case .subtasks:
                count("checklist", "\(row.subtasksDone)/\(row.subtasksTotal)", colors.fgSecondary, "\(row.subtasksDone) of \(row.subtasksTotal) subtasks done")
            case .links:
                count("link", "\(row.links)", colors.fgSecondary, "")
            case .comments:
                let unread = row.unreadComments > 0
                count(unread ? "bubble.left.fill" : "bubble.left", "\(row.comments)", unread ? colors.link : colors.fgSecondary,
                      "\(row.comments) comment" + (row.comments == 1 ? "" : "s") + (unread ? ", \(row.unreadComments) new" : ""),
                      textColor: unread ? colors.unreadCount : nil, bold: unread)
            }
        }
        return parts.map { $0.joined(separator: field) }.joined(separator: part)
    }

    /// An agent's eyes: "x,y,width,height,radius;…" on a 20 grid.
    static func eyes(_ status: AgentWorkStatus?) -> String {
        AgentAvatar.stillEyes(status).map { eye in
            let r = eye.rect
            return [r.x, r.y, r.width, r.height, eye.radius].map { "\($0)" }.joined(separator: ",")
        }.joined(separator: ";")
    }

    static func person(_ session: Session, _ id: String, idle: Bool?) -> [String] {
        let name = session.name(id)
        return [session.initials(id), css(hue: StableHash.hue(name)), session.picture(id) ?? "",
                idle.map { $0 ? "#FFCC00" : "#34C759" } ?? "", name + (idle == nil ? "" : (idle! ? ", idle" : ", here"))]
    }

    /// PersonDot's colour for a name (saturation 0.45, brightness 0.75), as CSS.
    private static func css(hue: Double) -> String {
        func channel(_ n: Double) -> Int {
            let k = (n + hue * 6).truncatingRemainder(dividingBy: 6)
            return Int(((0.75 - 0.75 * 0.45 * max(0, min(k, 4 - k, 1))) * 255).rounded())
        }
        return "rgba(\(channel(5)),\(channel(3)),\(channel(1)),1)"
    }
}

/// The Kotlin row (`Skip/WxTaskRow.kt`).
struct TaskRowView: View {
    let spec: String
    let palette: String
    let act: (String) -> Void

    var body: some View {
        #if os(Android)
        ComposeView { TaskRowComposer(spec: spec, palette: palette, shapes: TaskRowSpec.shapes, act: act) }
        #else
        Text(spec)
        #endif
    }
}

#if SKIP
struct TaskRowComposer: ContentComposer {
    let spec: String
    let palette: String
    let shapes: String
    let act: (String) -> Void

    // Escaping, spelled out: Skip's generated bridge needs it.
    init(spec: String, palette: String, shapes: String, act: @escaping (String) -> Void) {
        self.spec = spec
        self.palette = palette
        self.shapes = shapes
        self.act = act
    }

    @Composable func Compose(context: ComposeContext) {
        WxTaskRow(spec, palette, shapes, act, context.modifier)
    }
}
#endif

/// An icon and a count, as the iPhone's CountChipView: the icon 16, 4 from its number.
struct CountChip: View {
    let symbol: String
    let text: String
    let color: Color
    var textColor: Color? = nil
    var bold = false

    var body: some View {
        HStack(spacing: RowMeta.iconGap) {
            WxImage(symbol, size: 16).foregroundStyle(color)
            if !text.isEmpty {
                Text(text).font(.footnote).fontWeight(bold ? .semibold : .regular).foregroundStyle(textColor ?? color)
            }
        }
        .lineLimit(1)
    }
}

extension View {
    /// A row drawn as a card of its own, as on the iPhone: the list's row has no background,
    /// separator or insets beyond 16 at the sides and 1 above and below (2 between cards).
    func cardRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 1, leading: 16, bottom: 1, trailing: 16))
    }
}

extension View {
    /// A section heading among a list's cards, as on the iPhone: 15 semibold in the buttons' colour,
    /// 22 from the screen's edge, about 22 from the card above.
    func listHeading(_ session: Session) -> some View {
        font(.subheadline).fontWeight(.semibold)
            .foregroundStyle(Color(css: session.colors.buttons))
            .frame(maxWidth: .infinity, minHeight: 39, alignment: .leading)
            .padding(.top, 5)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 16))
    }
}

/// Home's search, at the bottom as on the iPhone: a capsule with a ✕ that stops searching.
struct SearchField: View {
    let session: Session
    @Binding var query: String
    @FocusState var focused: Bool

    var body: some View {
        let colors = session.colors
        HStack(spacing: 10) {
            WxImage("magnifyingglass", size: 24).foregroundStyle(Color(css: colors.fgPrimary))
            TextField("Search", text: $query).focused($focused)
            if !query.isEmpty {
                Button {
                    query = ""
                    focused = false
                } label: {
                    WxImage("xmark", size: 16).foregroundStyle(Color(css: colors.bgRaised))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color(css: colors.fgPrimary)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Stop searching"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 50)
        .background(Capsule().fill(Color(css: colors.bgRaised)))
        .overlay(Capsule().stroke(Color(css: colors.borderSubtle), lineWidth: 0.5))
        .shadow(color: Color.black.opacity(colors.dark ? 0.4 : 0.08), radius: 8, y: 2)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

/// WxCore's hexagon, scaled from its 20 grid to the frame.
struct AgentHexagon: Shape {
    func path(in r: CGRect) -> Path {
        let s = min(r.width, r.height) / 20
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + x * s, y: r.minY + y * s) }
        var path = Path()
        for segment in AgentAvatar.hexagon {
            switch segment {
            case let .move(x, y): path.move(to: p(x, y))
            case let .line(x, y): path.addLine(to: p(x, y))
            case let .quad(cx, cy, x, y): path.addQuadCurve(to: p(x, y), control: p(cx, cy))
            case .close: path.closeSubpath()
            }
        }
        return path
    }
}

extension View {
    /// A row of a to-do's page: no card, separator or background, 20 from the sides.
    func pageRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 2, trailing: 20))
    }
}

/// The newest comment at the bottom of a to-do while none is in view (the iPhone's
/// LatestCommentBubble): their picture, the words on one line, who and when, and how many.
struct LatestComment: View {
    let session: Session
    let latest: CommentRecord
    let count: Int
    let time: String?
    let open: () -> Void

    var body: some View {
        let colors = session.colors
        Button(action: open) {
            HStack(spacing: 10) {
                PersonDot(session: session, userID: latest.authorID, size: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(CommentText.plain(latest.text).replacingOccurrences(of: "\n", with: " "))
                        .font(.subheadline).foregroundStyle(Color(css: colors.fgPrimary)).lineLimit(1)
                    Text(session.name(latest.authorID) + (time.map { " · " + $0 } ?? ""))
                        .font(.caption).foregroundStyle(Color(css: colors.fgSecondary)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Text("\(count)")
                    .font(.subheadline).fontWeight(.bold)
                    .foregroundStyle(Color(css: colors.buttons))
                    .padding(.horizontal, 12)
                    .frame(minWidth: 34, minHeight: 34)
                    .background(Capsule().fill(Color(css: colors.bgBase)))
            }
            .padding(.leading, 9).padding(.trailing, 7)
            .frame(height: 50)
            .background(Capsule().fill(Color(css: colors.bgRaised)))
            .overlay(Capsule().stroke(Color(css: colors.borderSubtle), lineWidth: 0.5))
            .shadow(color: Color.black.opacity(colors.dark ? 0.4 : 0.08), radius: 8, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(count) comments. Newest: \(CommentText.plain(latest.text))"))
    }
}
