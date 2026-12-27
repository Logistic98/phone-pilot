import Foundation

/// Keep the button and all movement on the same HID mouse. iOS applies its own
/// pointer acceleration to relative motion, so distances are approximate.
public struct PointerDrag {
    private let axes: PointerAxes
    private let scaleX: Double
    private let scaleY: Double
    private var remainderX = 0.0
    private var remainderY = 0.0

    public init(width: Int, height: Int, axes: PointerAxes) {
        self.axes = axes
        // Approximate counts across the short edge at normal iOS tracking speed.
        let unit = 630.0 / Double(max(1,min(width,height)))
        scaleX = unit * Double(width)
        scaleY = unit * Double(height)
    }

    public mutating func move(dx: Double, dy: Double) -> [[UInt8]] {
        // Displacements rotate with the native axes but have no origin offset.
        let u = dx * scaleX, v = dy * scaleY
        switch axes {
        case .portrait: remainderX += u; remainderY += v
        case .inverted: remainderX -= u; remainderY -= v
        case .landscape: remainderX -= v; remainderY += u
        case .oppositeLandscape: remainderX += v; remainderY -= u
        }
        var x = Int(remainderX.rounded()), y = Int(remainderY.rounded())
        remainderX -= Double(x)
        remainderY -= Double(y)
        let count = (max(abs(x),abs(y)) + 126) / 127
        var reports = [[UInt8]]()
        for remaining in stride(from:count, through:1, by:-1) {
            let sx = Int8(x / remaining), sy = Int8(y / remaining)
            reports.append([1,UInt8(bitPattern:sx),UInt8(bitPattern:sy),0])
            x -= Int(sx)
            y -= Int(sy)
        }
        return reports
    }
}
