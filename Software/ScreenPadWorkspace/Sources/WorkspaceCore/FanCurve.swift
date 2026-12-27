/// How the fans run. The numbers up to 2 are the firmware's.
public enum FanMode: Int32 {
    case quiet = 1
    case standard = 0
    case performance = 2
    case full = 3
    case custom = 4

    /// What the laptop offers by itself, slowest to fastest, the order of the fan key.
    public static let builtIn: [FanMode] = [.quiet, .standard, .performance, .full]

    public var label: String {
        switch self {
        case .standard: return "Standard"
        case .quiet: return "Quiet"
        case .performance: return "Performance"
        case .full: return "Full speed"
        case .custom: return "Custom"
        }
    }

    public var icon: String {
        switch self {
        case .standard: return "fanblades"
        case .quiet: return "leaf"
        case .performance: return "speedometer"
        case .full: return "wind"
        case .custom: return "chart.xyaxis.line"
        }
    }
}

/// What one fan does by itself: eight steps, each with the temperature of the processor it starts at and its speed.
/// Below the first step the fan stands still. PanelFirmware.kext refuses a curve that breaks these rules.
public struct FanCurve: Equatable {
    public struct Step: Equatable {
        public var from, rpm: Int
        public init(from: Int, rpm: Int) {
            self.from = from
            self.rpm = rpm
        }
    }

    public static let count = 8
    public static let temperatures = 30...95
    /// The slowest and the fastest speed in ASUS's own tables.
    public static let speeds = 1_500...5_500
    /// From 80 degrees on, a fan turns at least as fast as ASUS lets it in Quiet.
    public static let hot = Step(from: 80, rpm: 2_300)

    public private(set) var steps: [Step]

    public init?(_ steps: [Step]) {
        guard steps.count == Self.count,
            steps.allSatisfy({
                Self.temperatures.contains($0.from) && Self.speeds.contains($0.rpm) && $0.rpm % 100 == 0
            }),
            zip(steps, steps.dropFirst()).allSatisfy({ $0.from <= $1.from && $0.rpm <= $1.rpm })
        else { return nil }
        self.steps = steps
        guard rpm(at: Self.hot.from) >= Self.hot.rpm else { return nil }
    }

    /// One speed at every temperature, but never less than the hot one.
    public init(constant rpm: Int) {
        let rpm = min(max(rpm, Self.speeds.lowerBound), Self.speeds.upperBound) / 100 * 100
        steps = Array(repeating: Step(from: Self.temperatures.lowerBound, rpm: rpm), count: Self.count)
        if rpm < Self.hot.rpm { steps[Self.count - 1] = Self.hot }
    }

    /// The speed of a curve that has only one.
    public var constant: Int? { Self(constant: steps[0].rpm) == self ? steps[0].rpm : nil }

    public func rpm(at temperature: Int) -> Int { steps.last { $0.from <= temperature }?.rpm ?? 0 }

    /// Move one step as far as its neighbors and the rules allow.
    public func moving(_ index: Int, to step: Step) -> Self {
        guard steps.indices.contains(index) else { return self }
        let low = index > 0 ? steps[index - 1] : Step(from: Self.temperatures.lowerBound, rpm: Self.speeds.lowerBound)
        let high =
            index + 1 < steps.count
            ? steps[index + 1] : Step(from: Self.temperatures.upperBound, rpm: Self.speeds.upperBound)
        func moved(from: Int, rpm: Int) -> Self? {
            var next = steps
            next[index] = Step(
                from: min(max(from, low.from), high.from), rpm: (min(max(rpm, low.rpm), high.rpm) + 50) / 100 * 100)
            return Self(next)
        }
        // Where both together break a rule, one of them can still follow.
        return moved(from: step.from, rpm: step.rpm) ?? moved(from: steps[index].from, rpm: step.rpm)
            ?? moved(from: step.from, rpm: steps[index].rpm) ?? self
    }
}

/// Both fans in the form the driver takes: for each fan eight temperatures, then eight speeds in hundreds of rpm.
public struct FanCurves: Equatable {
    public var left, right: FanCurve

    public init(left: FanCurve, right: FanCurve) {
        self.left = left
        self.right = right
    }

    public init?(bytes: [UInt8]) {
        guard bytes.count == 32 else { return nil }
        func fan(_ start: Int) -> FanCurve? {
            FanCurve((start..<start + 8).map { .init(from: Int(bytes[$0]), rpm: Int(bytes[$0 + 8]) * 100) })
        }
        guard let left = fan(0), let right = fan(16) else { return nil }
        self.init(left: left, right: right)
    }

    public var bytes: [UInt8] {
        [left, right].flatMap { fan in fan.steps.map { UInt8($0.from) } + fan.steps.map { UInt8($0.rpm / 100) } }
    }
}

/// The user's own curves, on top of the mode that still sets the power limits of the processor.
public struct FanProfile: Equatable {
    public var curves: FanCurves
    public let base: FanMode

    /// The driver and the settings keep it in this form.
    public init?(bytes: [UInt8], base: Int32) {
        guard let curves = FanCurves(bytes: bytes), let mode = FanMode(rawValue: base), mode.rawValue < 3
        else { return nil }
        self.curves = curves
        self.base = mode
    }

    /// What ASUS does in a mode, from the tables in the fan controller of this laptop. Full speed is Performance with
    /// the fans let loose.
    public init(asus mode: FanMode) {
        let bytes: [UInt8]
        switch mode {
        case .quiet:
            bytes = [
                52, 54, 58, 61, 63, 63, 63, 63, 15, 18, 19, 22, 23, 23, 23, 23,
                52, 54, 58, 61, 64, 64, 64, 64, 15, 17, 19, 21, 23, 23, 23, 23,
            ]
        case .standard, .custom:
            bytes = [
                52, 54, 58, 63, 65, 69, 72, 76, 15, 18, 19, 21, 23, 25, 28, 34,
                54, 58, 61, 64, 69, 71, 73, 75, 15, 17, 19, 20, 23, 25, 28, 34,
            ]
        case .performance, .full:
            bytes = [
                52, 58, 65, 68, 71, 74, 77, 80, 18, 22, 28, 33, 38, 43, 48, 55,
                52, 58, 65, 68, 71, 74, 77, 79, 18, 22, 28, 33, 38, 43, 48, 55,
            ]
        }
        // The tests check that these three keep the rules.
        curves = FanCurves(bytes: bytes)!
        base = mode == .full ? .performance : mode == .custom ? .standard : mode
    }
}
