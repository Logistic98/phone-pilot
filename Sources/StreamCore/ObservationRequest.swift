import Foundation

public struct ObservationRequest {
    public let after: Int
    public let timeout: Double
    private let target: String?

    public init(_ action: Action) throws {
        let frame = action.args["after"] == nil ? 0 : try action.number("after", range: 0...1e12)
        guard let index = Int(exactly: frame) else { throw Failure("after 必须为非负整数") }
        after = index
        timeout = action.args["timeout"] == nil ? 2 : try action.number("timeout", range: 0...10)
        if action.args["waitForText"] != nil {
            guard let raw = action.args["waitForText"] as? String, raw.unicodeScalars.count <= 128 else {
                throw Failure("waitForText 必须是 1 到 128 个字符的字符串")
            }
            let text = Self.normalize(raw)
            guard !text.isEmpty else { throw Failure("waitForText 不能为空白") }
            target = text
        } else {
            target = nil
        }
    }

    public func matches(frame: Int, elements: [JSON]) -> Bool {
        guard frame > after else { return false }
        guard let target else { return true }
        // Do not concatenate unrelated controls into a false match.
        return elements.contains { box in
            guard let value = box["text"] as? String else { return false }
            return Self.normalize(value).contains(target)
        }
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil).filter { !$0.isWhitespace }
    }
}
