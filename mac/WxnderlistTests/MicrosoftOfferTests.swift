import AppKit
import Testing
import WxCore
@testable import Wxnderlist

/// Import's dialog is modal: the server's answer has to reach its menu while it's open.
@MainActor struct MicrosoftOfferTests {
    /// The menu's titles after a modal dialog that closes itself a moment later.
    func titles(_ page: URL?) async -> [String] {
        await withCheckedContinuation { done in
            // From the run loop, as a menu's or a button's action is.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
                    popup.addItems(withTitles: ["Todoist", "Things"])
                    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    let offer = MicrosoftOffer(popup) {
                        try? await Task.sleep(for: .milliseconds(50))
                        return page
                    }
                    let close = Timer(timeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { NSApp.stopModal() } }
                    RunLoop.main.add(close, forMode: .common)
                    NSApp.runModal(for: window)
                    window.close()
                    #expect(offer.page == page)
                    done.resume(returning: popup.itemTitles)
                }
            }
        }
    }

    @Test func itIsOfferedWhileTheDialogIsOpen() async {
        #expect(await titles(URL(string: "https://wx.example.com/import/microsoft")) == ["Todoist", "Things", "Microsoft To Do"])
    }

    @Test func aServerWithoutItLeavesTheMenuAlone() async {
        #expect(await titles(nil) == ["Todoist", "Things"])
    }
}
