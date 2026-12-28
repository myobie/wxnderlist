import SwiftUI
import WxCore

/// The filter pills above a list. A pill that stays through a pick is the same view: its place,
/// width, corners and colours change together (WxCore PillMoves). One that would pass a pill that
/// stays fades out where it was and in at its new place. With Reduce Motion nothing slides.
struct FilterPills: View {
    let bar: ItemFilter.Bar
    let swatch: Swatch
    let pick: (ItemFilter) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turns = Turns()

    static let motion = Animation.timingCurve(PillMoves.curve.x1, PillMoves.curve.y1, PillMoves.curve.x2, PillMoves.curve.y2, duration: PillMoves.duration)
    static let gap: CGFloat = 6, cutGap: CGFloat = 2, round: CGFloat = 15, cut: CGFloat = 5

    /// Which pills are new views in this row. Not something the row shows: only how it gets there.
    @MainActor final class Turns {
        private var row: [PillMoves.Slot] = [], turn: [String: Int] = [:]

        /// A pill's identity: another one each time it has to fade out and in.
        func ids(_ bar: ItemFilter.Bar) -> [String] {
            let next = bar.pills.map { PillMoves.Slot(id: $0.filter.id, on: $0.on) }
            if next != row {
                for (id, step) in PillMoves.plan(from: row, to: next) where step == .refades { turn[id, default: 0] += 1 }
                row = next
            }
            return next.map { "\($0.id) \(turn[$0.id] ?? 0)" }
        }
    }

    struct Entry: Identifiable {
        let id: String, place: Int, pill: ItemFilter.Pill
    }

    var body: some View {
        let entries = zip(turns.ids(bar), bar.pills).enumerated().map { Entry(id: $1.0, place: $0, pill: $1.1) }
        FadingPillScroller {
            HStack(spacing: 0) {
                if bar.clears {
                    Button { pick(.all) } label: { RoundPill(symbol: "xmark", ink: swatch.fgSecondary, fill: swatch.bgSunken) }
                        .buttonStyle(.plain)
                        .padding(.trailing, Self.gap)
                        .accessibilityLabel("Show everything")
                        .accessibilityIdentifier("filter-clear")
                        .transition(Self.comesAndGoes)
                }
                ForEach(entries) { entry in
                    // A tag and a kind picked are one pill, cut in two: 2 between them, 5 round the cut.
                    let pill = entry.pill, cutAfter = bar.joined && entry.place == 0, cutBefore = bar.joined && entry.place == 1
                    Button { pick(pill.pick) } label: {
                        Inked(ink: pill.on ? swatch.onFilterOn : swatch.fgSecondary) {
                            Text(pill.label).font(.footnote.weight(.semibold)).lineLimit(1).fixedSize()
                        }
                        .padding(.leading, cutBefore ? 10 : 12).padding(.trailing, cutAfter ? 10 : 12).frame(height: 30)
                        .background(pill.on ? swatch.filterOn : swatch.bgSunken,
                                    in: UnevenRoundedRectangle(topLeadingRadius: cutBefore ? Self.cut : Self.round, bottomLeadingRadius: cutBefore ? Self.cut : Self.round,
                                                               bottomTrailingRadius: cutAfter ? Self.cut : Self.round, topTrailingRadius: cutAfter ? Self.cut : Self.round))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, cutAfter ? Self.cutGap : entry.place == bar.pills.count - 1 ? 0 : Self.gap)
                    .accessibilityLabel("\(pill.label), \(pill.count)")
                    .accessibilityAddTraits(pill.on ? .isSelected : [])
                    .accessibilityIdentifier("filter-" + pill.filter.id)
                    .zIndex(pill.on ? 1 : 0)
                    .transition(Self.comesAndGoes)
                }
            }
            .animation(Automation.noAnimations || reduceMotion ? nil : Self.motion, value: bar.selected)
        }
    }

    static var comesAndGoes: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.linear(duration: PillMoves.duration - PillMoves.comes).delay(PillMoves.comes)),
                    removal: .opacity.animation(.linear(duration: PillMoves.leaves)))
    }
}

/// Words or an icon in a colour that can change gradually: the colour itself, showing through them.
/// (A Text whose colour changes is two Texts crossfading.)
struct Inked<Content: View>: View {
    let ink: Color
    @ViewBuilder let content: Content

    var body: some View {
        content.hidden().overlay { Rectangle().fill(ink).mask { content } }
    }
}

/// An icon on a circle as high as the pills: the × and Group by.
struct RoundPill: View {
    let symbol: String
    let ink: Color, fill: Color

    var body: some View {
        Inked(ink: ink) { WxImage(symbol, size: .iconSmall) }
            .frame(width: 30, height: 30).background(fill, in: Circle()).contentShape(Circle())
    }
}
