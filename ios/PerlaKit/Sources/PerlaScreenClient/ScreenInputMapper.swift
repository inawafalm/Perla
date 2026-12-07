#if os(iOS)
import Foundation
import CoreGraphics

/// Pure viewport math for the screen viewer: aspect-fit letterboxing, pinch
/// zoom about an anchor, pan clamping, live-resize center preservation, and
/// view-point → remote-normalized-coordinate mapping.
///
/// Model: the content view (same size as the view) is transformed by
/// translate(pan) ∘ scale(zoom) with anchor at .zero; the video occupies
/// `fittedRect` inside the untransformed content. Deliberately Foundation +
/// CoreGraphics only — no UIKit/AVFoundation — so it compiles in a CLI test
/// harness.
nonisolated struct ScreenViewport: Equatable {
    var viewSize: CGSize
    var remoteSize: CGSize
    private(set) var zoom: CGFloat = 1
    private(set) var pan: CGPoint = .zero

    init(viewSize: CGSize = .zero, remoteSize: CGSize = .zero) {
        self.viewSize = viewSize
        self.remoteSize = remoteSize
    }

    /// Aspect-fit rect of the remote display inside the view (letterboxed).
    var fittedRect: CGRect {
        guard viewSize.width > 0, viewSize.height > 0,
              remoteSize.width > 0, remoteSize.height > 0 else { return .zero }
        let scale = min(viewSize.width / remoteSize.width, viewSize.height / remoteSize.height)
        let w = remoteSize.width * scale
        let h = remoteSize.height * scale
        return CGRect(
            x: (viewSize.width - w) / 2,
            y: (viewSize.height - h) / 2,
            width: w,
            height: h
        )
    }

    /// Zoomed taps get sub-point precision; ceiling ≈ 1 remote pixel per
    /// view point (or 2×, whichever is larger — tiny remotes still zoom).
    var maxZoom: CGFloat {
        let fitted = fittedRect
        guard fitted.width > 0 else { return 2 }
        return max(2, remoteSize.width / fitted.width)
    }

    /// Zoom at which the video covers the whole view (aspect-fill — the
    /// letterbox disappears, edges crop). "Video-game fullscreen".
    var fillZoom: CGFloat {
        let fitted = fittedRect
        guard fitted.width > 0, fitted.height > 0 else { return 1 }
        return max(viewSize.width / fitted.width, viewSize.height / fitted.height)
    }

    var contentTransform: CGAffineTransform {
        CGAffineTransform(translationX: pan.x, y: pan.y).scaledBy(x: zoom, y: zoom)
    }

    // MARK: - Mapping

    /// View point → remote normalized 0–1. nil in the letterbox (taps there
    /// are rejected; drags use the clamped variant instead).
    func normalizedPoint(for viewPoint: CGPoint) -> CGPoint? {
        let n = unclampedNormalized(viewPoint)
        guard (0...1).contains(n.x), (0...1).contains(n.y) else { return nil }
        return n
    }

    /// Clamped to [0,1] — drags that wander into the letterbox still
    /// complete sensibly at the edge.
    func clampedNormalizedPoint(for viewPoint: CGPoint) -> CGPoint {
        let n = unclampedNormalized(viewPoint)
        return CGPoint(x: min(max(n.x, 0), 1), y: min(max(n.y, 0), 1))
    }

    /// View-space pan delta → remote points (for scroll events).
    func remoteScrollDelta(forViewDelta d: CGSize) -> CGSize {
        let fitted = fittedRect
        guard fitted.width > 0 else { return .zero }
        let pointsPerViewPoint = remoteSize.width / (fitted.width * zoom)
        return CGSize(width: d.width * pointsPerViewPoint, height: d.height * pointsPerViewPoint)
    }

    private func unclampedNormalized(_ viewPoint: CGPoint) -> CGPoint {
        let fitted = fittedRect
        guard fitted.width > 0, zoom > 0 else { return CGPoint(x: -1, y: -1) }
        // Invert translate∘scale, then normalize within the fitted rect.
        let cx = (viewPoint.x - pan.x) / zoom
        let cy = (viewPoint.y - pan.y) / zoom
        return CGPoint(
            x: (cx - fitted.minX) / fitted.width,
            y: (cy - fitted.minY) / fitted.height
        )
    }

    // MARK: - Mutation

    /// Zoom about a view-space anchor: the content under the finger stays
    /// under the finger. Snap-back below 1, clamp above maxZoom.
    mutating func setZoom(_ newZoom: CGFloat, anchor: CGPoint) {
        let z = min(max(newZoom, 1), maxZoom)
        guard z != zoom else { clampPan(); return }
        // Content point currently under the anchor…
        let cx = (anchor.x - pan.x) / zoom
        let cy = (anchor.y - pan.y) / zoom
        zoom = z
        // …stays under it at the new zoom.
        pan = CGPoint(x: anchor.x - cx * z, y: anchor.y - cy * z)
        clampPan()
    }

    mutating func panBy(_ delta: CGPoint) {
        pan.x += delta.x
        pan.y += delta.y
        clampPan()
    }

    /// Live resize (Stage Manager, rotation): keep the remote point at the
    /// viewport center at the new center; zoom carries over unchanged.
    mutating func resize(to newViewSize: CGSize) {
        guard newViewSize != viewSize else { return }
        let oldCenter = CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let n = unclampedNormalized(oldCenter)
        viewSize = newViewSize
        let fitted = fittedRect
        guard fitted.width > 0 else { pan = .zero; return }
        let cx = fitted.minX + n.x * fitted.width
        let cy = fitted.minY + n.y * fitted.height
        pan = CGPoint(
            x: newViewSize.width / 2 - cx * zoom,
            y: newViewSize.height / 2 - cy * zoom
        )
        clampPan()
    }

    /// The stream's pixel size changed. The host steps resolution down and up
    /// with bandwidth (a busy screen does it), and that keeps the aspect: the
    /// fitted rect is unchanged, so zoom and pan stay. Only a new shape
    /// (another display, an adapted window) starts over.
    mutating func setRemoteSize(_ newSize: CGSize) {
        let old = remoteSize
        remoteSize = newSize
        guard old.width > 0, old.height > 0, newSize.width > 0, newSize.height > 0,
              abs(old.width / old.height - newSize.width / newSize.height) < 0.01
        else { reset(); return }
        zoom = min(zoom, maxZoom)
        clampPan()
    }

    mutating func reset() {
        zoom = 1
        pan = .zero
        clampPan()
    }

    /// Keep the zoomed video covering the viewport: per axis, the transformed
    /// fitted rect must span the view; when it's smaller (zoom ≈ 1), center —
    /// which lands pan at zero for the fitted axis.
    mutating func clampPan() {
        let fitted = fittedRect
        guard fitted.width > 0 else { pan = .zero; return }
        pan.x = Self.clampAxis(pan.x, lo: fitted.minX, hi: fitted.maxX, span: viewSize.width, zoom: zoom)
        pan.y = Self.clampAxis(pan.y, lo: fitted.minY, hi: fitted.maxY, span: viewSize.height, zoom: zoom)
    }

    private static func clampAxis(_ pan: CGFloat, lo: CGFloat, hi: CGFloat, span: CGFloat, zoom: CGFloat) -> CGFloat {
        let lower = span - zoom * hi   // rightmost allowed (content edge at view edge)
        let upper = -zoom * lo         // leftmost allowed
        if lower > upper {
            // Content smaller than the view on this axis → center it.
            return (span - zoom * (hi - lo)) / 2 - zoom * lo
        }
        return min(max(pan, lower), upper)
    }
}
#endif
