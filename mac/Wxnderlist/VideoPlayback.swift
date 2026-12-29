import AppKit
import AVFoundation
import AVKit
import WxCore

// Videos attached to a to-do: a frame from the video as its picture, a play button and its
// length on it, and a click plays it right there (AVKit's inline controls). Which files are
// videos and how a length reads: `Videos` in WxCore.

/// A video's picture and length, read from its local copy.
nonisolated struct VideoStill: Sendable {
    var picture: NSImage?
    /// Its length, as the tile shows it ("0:42"); nil if unknown.
    var length: String?

    /// A frame a little way in (the very first is often black), upright, at most `maxPixelSize`
    /// on its longer side; and the video's length.
    nonisolated static func load(_ url: URL, maxPixelSize: CGFloat = 1200) async -> VideoStill {
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? .nan
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        let at = seconds.isFinite ? min(0.5, seconds / 2) : 0
        let image = try? await generator.image(at: CMTime(seconds: at, preferredTimescale: 600)).image
        return VideoStill(picture: image.map { NSImage(cgImage: $0, size: .zero) }, length: Videos.lengthLabel(seconds: seconds))
    }
}

/// What's drawn over a video's picture: a play button in the middle (a 44 disc, dark and
/// see-through, a white triangle) and its length in a pill 8 in from the bottom right corner.
enum VideoBadge {
    static let disc: CGFloat = 44

    /// Draws them over `box` (the picture's box, in the current context's coordinates).
    static func draw(in box: NSRect, length: String?) {
        let flipped = NSGraphicsContext.current?.isFlipped ?? false
        let circle = NSRect(x: box.midX - disc / 2, y: box.midY - disc / 2, width: disc, height: disc)
        NSColor.black.withAlphaComponent(0.45).setFill()
        NSBezierPath(ovalIn: circle).fill()
        NSColor.white.withAlphaComponent(0.85).setStroke()
        let rim = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
        rim.lineWidth = 1.5
        rim.stroke()
        // The triangle, nudged right so it looks centred (its weight is left of its middle).
        let h: CGFloat = 16, w: CGFloat = 14
        let left = circle.midX - w / 2 + 2
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: left, y: circle.midY - h / 2))
        triangle.line(to: NSPoint(x: left + w, y: circle.midY))
        triangle.line(to: NSPoint(x: left, y: circle.midY + h / 2))
        triangle.close()
        NSColor.white.setFill()
        triangle.fill()

        guard let length else { return }
        let text = NSAttributedString(string: length, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        let pill = NSRect(x: box.maxX - 8 - ceil(size.width) - 12, y: flipped ? box.maxY - 8 - 20 : box.minY + 8,
                          width: ceil(size.width) + 12, height: 20)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 10, yRadius: 10).fill()
        text.draw(at: NSPoint(x: pill.minX + 6, y: pill.midY - size.height / 2))
    }
}

/// A video playing in place: AVKit's player with its inline controls, cut to rounded corners.
/// It plays from the start when made; it stops when it leaves the window.
final class InlineVideoView: NSView {
    let url: URL
    let playerView = AVPlayerView()

    init(url: URL, radius: CGFloat) {
        self.url = url
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        playerView.controlsStyle = .inline
        playerView.videoGravity = .resizeAspect
        playerView.showsFullScreenToggleButton = true
        playerView.player = AVPlayer(url: url)
        playerView.frame = bounds
        playerView.autoresizingMask = [.width, .height]
        addSubview(playerView)
        setAccessibilityLabel(url.lastPathComponent)
    }

    required init?(coder: NSCoder) { fatalError() }

    var isPlaying: Bool { (playerView.player?.rate ?? 0) != 0 }

    func play() { playerView.player?.play() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { playerView.player?.pause() }
    }
}

/// A video's play button and length (`VideoBadge`), drawn over its picture; clicks go through.
final class VideoBadgeView: NSView {
    var length: String? { didSet { if length != oldValue { needsDisplay = true } } }
    nonisolated override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { VideoBadge.draw(in: bounds, length: length) }
}
