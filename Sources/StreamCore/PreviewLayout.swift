import CoreGraphics

/// On iPad the pointer follows the display. A landscape iPhone still uses
/// its native portrait HID axes. Keep absolute and relative reports in sync.
public enum PointerAxes: String {
    case portrait = "display"
    case inverted, landscape, oppositeLandscape

    public static func resolve(family: DeviceFamily?, landscape: Bool, reversed: Bool) -> Self {
        guard landscape else { return .portrait }
        if family == .pad { return reversed ? .inverted : .portrait }
        return reversed ? .oppositeLandscape : .landscape
    }

    public func devicePoint(_ x: Double, _ y: Double) -> (Double,Double) {
        switch self {
        case .portrait: return (x,y)
        case .inverted: return (1-x,1-y)
        case .landscape: return (1-y,x)
        case .oppositeLandscape: return (y,1-x)
        }
    }
}

/// AppKit frame sizes include the title bar. Only the video area rotates.
public struct PreviewLayout {
    private var aspect: CGFloat?
    private var portraitWidth: CGFloat?
    private var landscapeWidth: CGFloat?
    private var hadPanel = false

    public init() {}

    /// Matches AVLayerVideoGravity.resizeAspect in an unflipped AppKit view.
    public static func videoRect(in bounds: CGRect, video: CGSize) -> CGRect {
        guard bounds.width > 0, bounds.height > 0, video.width > 0, video.height > 0 else { return .zero }
        let scale = min(bounds.width / video.width, bounds.height / video.height)
        let w = video.width * scale, h = video.height * scale
        return CGRect(x:bounds.midX - w/2, y:bounds.midY - h/2, width:w, height:h)
    }

    public static func phonePoint(_ point: CGPoint, in bounds: CGRect, video: CGSize) -> CGPoint? {
        let image = videoRect(in:bounds,video:video)
        guard !image.isEmpty, image.contains(point) else { return nil }
        return CGPoint(x:(point.x - image.minX) / image.width, y:(image.maxY - point.y) / image.height)
    }

    public mutating func rememberResize(_ preview: CGSize) {
        guard let aspect, preview.width > 0, preview.height > 0 else { return }
        let width = min(preview.width, preview.height * aspect)
        if aspect > 1 { landscapeWidth = width } else { portraitWidth = width }
    }

    /// Refit once per new aspect, leaving the user's window alone between rotations.
    public mutating func fit(video: CGSize, current: CGRect, preview: CGSize, minimum: CGSize,
                             visible: CGRect, panelWidth: CGFloat? = nil) -> CGRect? {
        guard video.width > 0, video.height > 0, preview.width > 0, preview.height > 0,
              visible.width > 0, visible.height > 0 else { return nil }
        var availableWidth = visible.width
        if let panelWidth, visible.width - panelWidth - 10 >= max(600, minimum.width) {
            availableWidth -= panelWidth + 10
        }
        let needsRoom = !hadPanel && panelWidth != nil && current.width > availableWidth
        hadPanel = panelWidth != nil
        let ratio = video.width / video.height
        if let aspect, abs(ratio / aspect - 1) < 0.003, !needsRoom { return nil }
        aspect = ratio
        let chrome = CGSize(width: current.width - preview.width, height: current.height - preview.height)
        let defaultPortrait = max(348, min(620, ratio * (visible.height - chrome.height) * 0.9))
        let preferred = ratio > 1 ? landscapeWidth ?? min(920, visible.width * 0.68) : portraitWidth ?? defaultPortrait
        let minimumVideo = max(minimum.width - chrome.width, (minimum.height - chrome.height) * ratio)
        let width = max(1, min(max(preferred, minimumVideo), availableWidth - chrome.width,
                               (visible.height - chrome.height) * ratio))
        let size = CGSize(width: max(minimum.width, (width + chrome.width).rounded()),
                          height: max(minimum.height, (width / ratio + chrome.height).rounded()))
        // Round each half separately so a round trip between odd/even heights cannot drift.
        return Self.clamped(CGRect(x: current.minX + floor(current.width/2) - floor(size.width/2),
                                   y: current.minY + floor(current.height/2) - floor(size.height/2),
                                   width: size.width, height: size.height), to: visible)
    }

    /// Keep the inspector beside the preview, moving the main window only if necessary.
    public static func arrange(main: CGRect, panel: CGSize, visible: CGRect) -> (main: CGRect, panel: CGRect) {
        let gap: CGFloat = 10
        let right = visible.maxX - main.maxX
        let left = main.minX - visible.minX
        let onRight = right >= panel.width + gap || right >= left
        var frame = main
        if main.width + panel.width + gap <= visible.width {
            frame.origin.x = onRight ? min(main.minX, visible.maxX - main.width - panel.width - gap)
                                     : max(main.minX, visible.minX + panel.width + gap)
        }
        let x = onRight ? frame.maxX + gap : frame.minX - panel.width - gap
        let neighbor = CGRect(origin: CGPoint(x:x, y:frame.maxY - panel.height), size: panel)
        return (frame, clamped(neighbor, to: visible))
    }

    private static func clamped(_ frame: CGRect, to visible: CGRect) -> CGRect {
        var result = frame
        result.origin.x = max(visible.minX, min(frame.minX.rounded(), visible.maxX - frame.width))
        result.origin.y = max(visible.minY, min(frame.minY.rounded(), visible.maxY - frame.height))
        return result
    }
}
