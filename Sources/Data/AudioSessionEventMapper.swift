enum AudioSessionEventMapper {
    static let interruptionTypeEnded: UInt = 0
    static let interruptionTypeBegan: UInt = 1
    static let interruptionOptionShouldResume: UInt = 1
    static let interruptionReasonAppWasSuspended: UInt = 1
    static let routeReasonNewDeviceAvailable: UInt = 1
    static let routeReasonOldDeviceUnavailable: UInt = 2

    static func interruptionEvent(
        type: UInt,
        reason: UInt?,
        options: UInt
    ) -> AudioFocusEvent? {
        switch type {
        case interruptionTypeBegan:
            guard reason != interruptionReasonAppWasSuspended else { return nil }
            return .interruptionBegan

        case interruptionTypeEnded:
            return .interruptionEnded(
                shouldResume: options & interruptionOptionShouldResume != 0
            )

        default:
            return nil
        }
    }

    static func routeChangeEvent(reason: UInt) -> AudioFocusEvent? {
        switch reason {
        case routeReasonNewDeviceAvailable:
            return .routeAvailable
        case routeReasonOldDeviceUnavailable:
            return .routeLost
        default:
            return nil
        }
    }
}
