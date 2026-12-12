import Foundation

/// "Pause charging under heavy load": hold charging while the Mac is working hard, and let
/// it resume by itself once the work is over.
///
/// What this buys is heat, not watts. macOS already feeds the system first and charges the
/// battery with what the adapter has left, so holding the charge hands no extra power to
/// the apps. But charging warms the pack, and the pack sits in the same chassis the SoC is
/// trying to shed heat through. A battery left alone during a render or a build is one
/// heat source fewer, so the Mac reaches its thermal limit later.
///
/// Pure, and beside the other one-switch settings for the same reason they are: when to
/// engage, when to let go and when the floor overrides both is the part most likely to be
/// quietly wrong, and here it can be tested without root, a socket or a busy Mac.
public enum LoadPause {
    public static let defaultCpuPercent = 60
    public static let defaultFloor = 30
    public static let cpuRange = 20...95
    public static let floorRange = 10...90

    /// How long the load has to last before charging is held. A launch or a page load
    /// spikes the CPU for a few seconds and is not what this is for.
    public static let engageAfter: TimeInterval = 30
    /// How long the Mac has to stay calm before charging comes back. Long on purpose:
    /// a build pauses between steps, and a charger that clicks on and off with each one
    /// is worse than either state.
    public static let releaseAfter: TimeInterval = 120
    /// How far under the threshold the CPU has to fall to count as calm. Between the two
    /// nothing changes, so a load hovering at the threshold doesn't flap.
    public static let releaseBand = 15.0
    /// Under the floor charging always runs, and it keeps running until the level is
    /// this far back above it.
    public static let floorBand = 5

    public struct State: Equatable, Sendable {
        /// The load has lasted long enough that charging should be held.
        public var engaged = false
        /// The level fell under the floor: charge until it is back above the band.
        public var refilling = false
        public var busySince: Date?
        public var calmSince: Date?

        public init() {}

        /// Whether charging is held right now.
        public var holdsCharging: Bool { engaged && !refilling }
    }

    /// One reading of the load.
    public struct Load: Equatable, Sendable {
        /// System-wide CPU use, 0-100. Nil before there is a baseline to measure against.
        public var cpuPercent: Double?
        /// macOS reports thermal pressure high enough to cost performance.
        public var thermalPressure: Bool

        public init(cpuPercent: Double?, thermalPressure: Bool = false) {
            self.cpuPercent = cpuPercent
            self.thermalPressure = thermalPressure
        }
    }

    /// The state after one more reading.
    ///
    /// - Parameter active: the switch is on, the adapter is in and nothing that asked for
    ///   a charge (a top-up, a charge window, a calibration) is running. Anything else
    ///   forgets the load seen so far, so the hold never outlives its reason.
    public static func step(_ state: State, active: Bool, level: Int,
                            cpuThreshold: Int, floor: Int,
                            load: Load, now: Date) -> State {
        guard active else { return State() }
        var s = state

        let threshold = Double(cpuThreshold.clamped(to: cpuRange))
        let busy = load.thermalPressure || (load.cpuPercent.map { $0 >= threshold } ?? false)
        let calm = !load.thermalPressure
            && (load.cpuPercent.map { $0 < threshold - releaseBand } ?? false)

        if busy {
            s.calmSince = nil
            let since = s.busySince ?? now
            s.busySince = since
            if now.timeIntervalSince(since) >= engageAfter { s.engaged = true }
        } else if calm {
            s.busySince = nil
            let since = s.calmSince ?? now
            s.calmSince = since
            if now.timeIntervalSince(since) >= releaseAfter { s.engaged = false }
        } else {
            // Between the two thresholds, or no reading yet: neither clock runs.
            s.busySince = nil
            s.calmSince = nil
        }

        let low = floor.clamped(to: floorRange)
        if level < low {
            s.refilling = true
        } else if level >= low + floorBand {
            s.refilling = false
        }
        return s
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int {
        Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
    }
}

/// System-wide CPU use, as the change in the kernel's tick counters between two readings.
///
/// One `host_statistics` call and no process spawned, so it costs the helper's loop
/// nothing worth counting.
public struct CPULoadSampler: Sendable {
    private var previous: (ticks: [UInt32], at: Date)?
    private var last: Double?

    /// Readings closer together than this reuse the last answer. The helper's loop also
    /// runs when a command arrives, and a window of a few milliseconds is mostly noise.
    public static let minimumWindow: TimeInterval = 5

    public init() {}

    /// Percent busy since the previous reading, nil until there are two to compare.
    public mutating func sample(now: Date = Date()) -> Double? {
        if let previous, now.timeIntervalSince(previous.at) < Self.minimumWindow { return last }
        guard let ticks = Self.readTicks() else { return last }
        defer { previous = (ticks, now) }
        guard let previous else { return nil }
        last = Self.percent(from: previous.ticks, to: ticks) ?? last
        return last
    }

    /// Forget the baseline, so the next reading starts a fresh window.
    public mutating func reset() {
        previous = nil
        last = nil
    }

    /// Busy share between two tick readings (user, system, idle, nice), nil when no ticks
    /// passed. The counters wrap, hence the wrapping subtraction.
    static func percent(from old: [UInt32], to new: [UInt32]) -> Double? {
        guard old.count == 4, new.count == 4 else { return nil }
        let delta = zip(new, old).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return min(100, (delta[0] + delta[1] + delta[3]) / total * 100)
    }

    private static func readTicks() -> [UInt32]? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
    }
}
