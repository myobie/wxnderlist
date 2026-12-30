import SwiftUI
import WxCore

// The small message at the bottom (`Toast`): a glass pill, just over the bar at the screen's bottom.

/// Where the message goes besides the screen's bottom.
@MainActor @Observable final class ToastPlace {
    static let shared = ToastPlace()
    /// The middle of an iPad's list, on the screen: the message is over the list, not the open to-do.
    var listMiddle: CGFloat?
    /// How many newest comments' bubbles are up over the bottom bar (the message goes over them).
    var bubbles = 0
}

/// Puts the message in a window of its own, in front of whatever is open: a sheet covers everything in the app's window.
struct ToastHost: UIViewRepresentable {
    let session: Session

    func makeUIView(context: Context) -> Holder { Holder(session: session) }
    func updateUIView(_ holder: Holder, context: Context) { holder.shows(session.toast != nil) }
    static func dismantleUIView(_ holder: Holder, coordinator: ()) { holder.close() }

    final class Holder: UIView {
        private let session: Session
        private var over: ToastWindow?

        init(session: Session) {
            self.session = session
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard over == nil, let scene = window?.windowScene else { return }
            let over = ToastWindow(windowScene: scene)
            over.windowLevel = .normal + 1
            over.backgroundColor = .clear
            let host = UIHostingController(rootView: ToastLayer(place: { [weak over] in over?.pill = $0 }).environment(session))
            host.view.backgroundColor = .clear
            over.rootViewController = host
            self.over = over
            shows(session.toast != nil)
        }

        /// The window is only there while there's a message (and while it fades).
        func shows(_ message: Bool) {
            if message { over?.isHidden = false; return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                if let self, session.toast == nil { over?.isHidden = true }
            }
        }

        func close() {
            over?.isHidden = true
            over = nil
        }
    }
}

/// Only the message takes touches; everything else goes to the app under it.
final class ToastWindow: UIWindow {
    var pill = CGRect.zero
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { pill.insetBy(dx: -4, dy: -4).contains(point) }
    override var canBecomeKey: Bool { false }
}

private struct ToastLayer: View {
    let place: (CGRect) -> Void
    @CurrentSession var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How much of the screen's bottom the keyboard covers.
    @State private var keyboard: CGFloat = 0
    private typealias D = PhoneDetail

    var body: some View {
        let swatch = session.swatch, toast = session.toast
        GeometryReader { screen in
            let middle = sheetIsUp ? nil : ToastPlace.shared.listMiddle
            ZStack {
                if let toast {
                    ToastPill(toast: toast, swatch: swatch) { session.tapToast() }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place($0) }
                        .onDisappear { if session.toast == nil { place(.zero) } }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                }
            }
            .padding(.horizontal, D.navSide)
            .padding(.bottom, above)
            .frame(width: screen.size.width, height: screen.size.height, alignment: .bottom)
            .offset(x: middle.map { $0 - screen.size.width / 2 } ?? 0)
        }
        .ignoresSafeArea()
        .animation(Automation.noAnimations ? nil : .snappy(duration: 0.25), value: toast)
        .animation(Automation.noAnimations ? nil : .snappy(duration: 0.25), value: keyboard)
        .modifier(Themed(swatch: swatch))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let screen = (note.object as? UIScreen)?.bounds else { return }
            keyboard = max(0, screen.maxY - end.minY)
        }
    }

    /// From the screen's bottom: 10 over the bottom bar, wherever that is. A sheet and an iPad's list have no bar there.
    private var above: CGFloat {
        if sheetIsUp { return keyboard > 0 ? keyboard + D.navGap : 44 }
        if ToastPlace.shared.listMiddle != nil { return keyboard + 24 }
        let bar = (keyboard > 0 ? keyboard + D.navAboveKeyboard : D.navAbove) + D.navControl + D.navGap
        return bar + (ToastPlace.shared.bubbles > 0 && keyboard == 0 ? D.bubbleHeight + D.navGap : 0)
    }

    private var sheetIsUp: Bool {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController?.presentedViewController != nil
    }
}

/// The message: as small as its words. All of it is the button when there's something to undo, or a to-do to follow to its new list.
struct ToastPill: View {
    let toast: Toast
    let swatch: Swatch
    let tap: () -> Void

    var body: some View {
        // In a glass container, as the bottom bar's buttons are.
        GlassEffectContainer {
            if toast.isButton {
                Button(action: tap) { pill }
                    .buttonStyle(PressScale())
                    .accessibilityLabel(toast.undoes ? toast.words : toast.message)
                    .accessibilityValue(toast.undoes ? toast.message : "")
                    .accessibilityIdentifier(toast.undoes ? "toast-undo" : "toast-moved")
            } else {
                pill
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(toast.message)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
    }

    private var pill: some View {
        HStack(spacing: 6) {
            if let symbol = toast.symbol {
                WxImage(symbol, size: 18).foregroundStyle(toast.kind == .problem ? swatch.fgDanger : toast.isButton ? swatch.fgPrimary : swatch.fgSecondary)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(toast.words)
                .font(DetailFont.font(PhoneDetail.bubbleText, toast.isButton ? .semibold : .medium))
                .foregroundStyle(swatch.fgPrimary)
                .lineLimit(2)
        }
        .padding(.leading, 12)
        .padding(.trailing, 15)
        .padding(.vertical, 8)
        .frame(minHeight: 36)
        .contentShape(.rect)
        // Round ends on one line, the same corners on two.
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
