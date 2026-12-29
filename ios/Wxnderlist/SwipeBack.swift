import UIKit

/// A swipe in from the left edge goes back, as on any pushed screen, also where the
/// navigation bar is hidden (a to-do's detail: its navigation is at the bottom). UIKit
/// turns its own edge swipe off with the bar; this keeps it, with the navigation
/// controller as its delegate: it begins only when there's a screen to go back to.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === interactivePopGestureRecognizer else { return true }
        // In an iPhone's overview the cards swipe sideways, from the edge too.
        return viewControllers.count > 1 && transitionCoordinator == nil && AppState.latestSession?.deck.stage ?? .list == .list
    }

    /// The edge swipe goes first: a page's rows swipe sideways too (a picture or a link's tile
    /// across the page would take a swipe from the edge). It fails as soon as
    /// a touch starts away from the edge, so nothing else waits for long.
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === interactivePopGestureRecognizer && other.view?.isDescendant(of: view) == true
    }
}
