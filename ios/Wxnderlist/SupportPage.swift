import SwiftUI
import WxCore

/// Settings ▸ Support Us (docs/tip-jar.md): a thank-you, the tips, Wxnderlist on your other devices,
/// and who makes it.
/// Without tips (the server has them off, or the App Store has none to sell) it's Other Devices,
/// without the first two.
struct SupportPage: View {
    @CurrentSession var session
    let tips: TipJarStore?

    var body: some View {
        let _ = session.version
        Form {
            if let tips { TipsSection(store: tips, dark: session.swatch.dark) }
            OtherDevicesSection(server: session.account.server, guest: session.isGuest, heading: tips != nil)
            MakersSection()
        }
    }
}

private struct TipsSection: View {
    let store: TipJarStore
    let dark: Bool

    var body: some View {
        Section {
            VStack(spacing: 0) {
                Image(Theme.named(nil).appIconPicture).resizable().frame(width: 68, height: 68).accessibilityHidden(true)
                    .environment(\.colorScheme, dark ? .dark : .light)
                Text(store.progress.title).font(.title2.bold()).padding(.top, 10).padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("tip-title")
                Text(store.progress.intro).font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: 480)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 20)
            .modifier(OnTheBackground())
            // One row where four fit (the iPad), else two.
            ViewThatFits(in: .horizontal) {
                cards(4)
                cards(2)
            }
            .modifier(OnTheBackground())
        } footer: {
            Text(store.progress.note()).accessibilityIdentifier("tip-message")
        }
    }

    private func cards(_ across: Int) -> some View {
        let tiers = store.tiers
        return Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            ForEach(Array(stride(from: 0, to: tiers.count, by: across)), id: \.self) { start in
                GridRow {
                    ForEach(tiers[start..<min(start + across, tiers.count)], id: \.tier.id) { tier, price in
                        TipCard(tier: tier, price: price, state: store.progress.card(tier.id)) { Task { await store.tip(tier) } }
                    }
                }
            }
        }
    }
}

/// A row with no card behind it.
private struct OnTheBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.listRowBackground(Color.clear).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
    }
}

private struct TipCard: View {
    let tier: TipJar.Tier
    let price: String
    let state: TipProgress.Card
    let give: () -> Void

    var body: some View {
        Button(action: give) {
            VStack(spacing: 0) {
                Text(tier.symbol).font(.system(size: 28)).padding(.bottom, 4)
                Text(tier.label).font(.subheadline.weight(.medium)).foregroundStyle(Color.primary).lineLimit(1)
                switch state {
                case .paying: ProgressView().controlSize(.small)
                case .given:
                    HStack(spacing: 4) {
                        WxImage("checkmark", size: .iconSmall)
                        Text("Thank you").fontWeight(.semibold)
                    }
                    .font(.subheadline).foregroundStyle(.green)
                default: Text(price).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 124, maxWidth: .infinity, minHeight: 98)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
            .contentShape(RoundedRectangle(cornerRadius: 22))
            .opacity(state == .waiting ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(state == .paying || state == .waiting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state == .given ? "\(tier.label), thank you" : "\(tier.label), \(price)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("tip-\(tier.id)")
    }
}

/// Where else to get Wxnderlist. Each row shares its link, to send it to that device. No other phone's
/// system here: Apple's App Review guideline 2.3.10.
private struct OtherDevicesSection: View {
    @CurrentSession var session
    let server: String
    let guest: Bool
    /// Off when the page itself is called Other Devices.
    let heading: Bool

    var body: some View {
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        SettingsCard {
            row(.mac, "laptopcomputer", name: OtherDevice.mac.name, detail: OtherDevice.mac.address)
            row(.iPhone, pad ? "iphone" : "ipad", name: pad ? "iPhone" : "iPad", detail: OtherDevice.iPhone.note)
            row(.web(server: server), "globe", name: "Web", detail: OtherDevice.web(server: server).note)
        } header: { Text(heading ? OtherDevice.heading : "Get Wxnderlist") } footer: { Text(OtherDevice.signIn(server: server, guest: guest)) }
    }

    private func row(_ device: OtherDevice, _ symbol: String, name: String, detail: String) -> some View {
        ShareLink(item: device.url) {
            HStack(spacing: 14) {
                WxImage(symbol).foregroundStyle(session.swatch.navIcon)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).foregroundStyle(Color.primary)
                    // Color.secondary: in a link, .secondary is a paler tint.
                    Text(detail).font(.footnote).foregroundStyle(Color.secondary)
                }
                Spacer()
                WxImage("square.and.arrow.up").foregroundStyle(.tint)
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Share the link for \(name)")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("device-\(device.id)")
    }
}

/// Who makes it, as on the website.
private struct MakersSection: View {
    var body: some View {
        Section {
            VStack(spacing: 10) {
                Text(Maker.line).foregroundStyle(.secondary)
                HStack(spacing: 20) {
                    ForEach(Maker.all) { maker in
                        Link(destination: maker.url) {
                            HStack(spacing: 8) {
                                Image(maker.picture).resizable().frame(width: 24, height: 24).clipShape(Circle()).accessibilityHidden(true)
                                Text(maker.name).foregroundStyle(Color.primary)
                            }
                        }
                        .accessibilityIdentifier("maker-\(maker.id)")
                    }
                }
                .buttonStyle(.borderless)
            }
            .font(.footnote)
            .frame(maxWidth: .infinity)
            .modifier(OnTheBackground())
        }
    }
}
