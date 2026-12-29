import SwiftUI

/// A section of Settings: a card of rows, with a little more room above the first row and below
/// the last one, whichever rows show.
struct SettingsCard<Rows: View, Header: View, Footer: View>: View {
    static var edge: CGFloat { 6 }
    @ViewBuilder let rows: Rows
    @ViewBuilder let header: Header
    @ViewBuilder let footer: Footer

    var body: some View {
        Section {
            Group(subviews: rows) { rows in
                ForEach(rows) { row in
                    row.padding(.top, row.id == rows.first?.id ? Self.edge : 0)
                        .padding(.bottom, row.id == rows.last?.id ? Self.edge : 0)
                }
            }
        } header: { header } footer: { footer }
    }
}

extension SettingsCard where Header == EmptyView, Footer == EmptyView {
    init(@ViewBuilder rows: () -> Rows) { self.init(rows: rows, header: { EmptyView() }, footer: { EmptyView() }) }
}

extension SettingsCard where Header == Text, Footer == EmptyView {
    init(_ title: LocalizedStringKey, @ViewBuilder rows: () -> Rows) { self.init(rows: rows, header: { Text(title) }, footer: { EmptyView() }) }
}

extension SettingsCard where Header == EmptyView {
    init(@ViewBuilder rows: () -> Rows, @ViewBuilder footer: () -> Footer) { self.init(rows: rows, header: { EmptyView() }, footer: footer) }
}

extension SettingsCard where Footer == EmptyView {
    init(@ViewBuilder rows: () -> Rows, @ViewBuilder header: () -> Header) { self.init(rows: rows, header: header, footer: { EmptyView() }) }
}

/// As tall as its content, rounded up to a whole point. A row that ends on half a pixel puts what's under it
/// a pixel up or down, not the same way after a change as at a fresh launch.
struct WholeHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
