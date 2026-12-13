import Foundation

/// 双击识别的纯值输出；计时器由系统层负责调度，便于状态机保持确定性。
public enum TapSequenceEffect: Sendable, Equatable {
    case scheduleSingle(id: UInt64, gesture: GestureKind, delay: Double)
    case cancelSingle(id: UInt64)
    case dispatch(GestureKind)
}

/// 在单击与双击之间消歧：双击动作启用时暂缓单击，等待第二次轻触。
public struct TapSequenceRecognizer: Sendable, Equatable {
    public struct Pending: Sendable, Equatable {
        public let id: UInt64
        public let gesture: GestureKind
        public let timestamp: Double

        public init(id: UInt64, gesture: GestureKind, timestamp: Double) {
            self.id = id
            self.gesture = gesture
            self.timestamp = timestamp
        }
    }

    public static let doubleTapInterval: Double = 0.35

    public private(set) var pending: Pending?
    private var nextID: UInt64 = 1

    public init() {}

    /// 接收已通过位移与时长判定的四指单次轻触。
    public mutating func receiveTap(gesture: GestureKind, timestamp: Double) -> [TapSequenceEffect] {
        guard let doubleGesture = gesture.doubleTapCounterpart else { return [] }

        if let current = pending {
            let interval = timestamp - current.timestamp
            if current.gesture == gesture,
               interval >= 0,
               interval <= Self.doubleTapInterval + 1e-9 {
                pending = nil
                return [.cancelSingle(id: current.id), .dispatch(doubleGesture)]
            }

            let replacement = makePending(gesture: gesture, timestamp: timestamp)
            pending = replacement
            return [
                .cancelSingle(id: current.id),
                .dispatch(current.gesture),
                .scheduleSingle(
                    id: replacement.id,
                    gesture: replacement.gesture,
                    delay: Self.doubleTapInterval
                )
            ]
        }

        let first = makePending(gesture: gesture, timestamp: timestamp)
        pending = first
        return [
            .scheduleSingle(id: first.id, gesture: first.gesture, delay: Self.doubleTapInterval)
        ]
    }

    /// 单击等待超时后结算；旧计时器或已被双击取消的计时器无副作用。
    public mutating func resolveSingle(id: UInt64) -> [TapSequenceEffect] {
        guard let current = pending, current.id == id else { return [] }
        pending = nil
        return [.dispatch(current.gesture)]
    }

    /// 重置时返回需取消的单击计时器 ID。
    public mutating func reset() -> UInt64? {
        let id = pending?.id
        pending = nil
        return id
    }

    private mutating func makePending(gesture: GestureKind, timestamp: Double) -> Pending {
        let value = Pending(id: nextID, gesture: gesture, timestamp: timestamp)
        nextID &+= 1
        return value
    }
}
