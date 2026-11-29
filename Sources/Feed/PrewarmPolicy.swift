enum PrewarmDirection: String, Equatable {
    case next
    case previous
}

enum PrewarmPolicy {
    static let enterThreshold: Double = 0.25

    static func direction(
        current: PrewarmDirection,
        deltaPages: Double
    ) -> PrewarmDirection {
        switch current {
        case .next:
            return deltaPages <= -enterThreshold ? .previous : .next
        case .previous:
            return deltaPages >= enterThreshold ? .next : .previous
        }
    }

    static func targetIndex(
        anchor: Int,
        direction: PrewarmDirection,
        count: Int
    ) -> Int? {
        guard count > 0, anchor >= 0, anchor < count else { return nil }
        let index = direction == .next ? anchor + 1 : anchor - 1
        return (0..<count).contains(index) ? index : nil
    }
}

enum CellRole: Equatable {
    case active
    case prewarm
    case none

    static func of(
        streamId: Int64,
        active: Int64,
        prewarm: Int64?
    ) -> CellRole {
        if streamId == active { return .active }
        if let prewarm, streamId == prewarm { return .prewarm }
        return .none
    }
}
