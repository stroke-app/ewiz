import Testing
import Foundation
@testable import EWizKit

@Suite("Pause charging under heavy load")
struct LoadPauseTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    /// Feed one reading every 10 s, the helper's own cadence, and return the state after each.
    private func run(_ cpu: [Double?], from start: LoadPause.State = .init(), level: Int = 70,
                     threshold: Int = 60, floor: Int = 30, thermal: Bool = false,
                     startingAt offset: TimeInterval = 0) -> [LoadPause.State] {
        var state = start
        return cpu.enumerated().map { i, value in
            state = LoadPause.step(state, active: true, level: level,
                                   cpuThreshold: threshold, floor: floor,
                                   load: .init(cpuPercent: value, thermalPressure: thermal),
                                   now: t0.addingTimeInterval(offset + Double(i) * 10))
            return state
        }
    }

    @Test("A short spike doesn't hold charging; a sustained load does")
    func engagesOnlyAfterSustainedLoad() {
        let spike = run([90, 90, 10, 10])
        #expect(spike.allSatisfy { !$0.holdsCharging })

        let sustained = run([90, 90, 90, 90])
        #expect(sustained.map(\.holdsCharging) == [false, false, false, true])
    }

    @Test("Charging comes back only after the Mac has stayed calm")
    func releasesAfterCalm() {
        let busy = run([90, 90, 90, 90]).last!
        // Calm for 110 s: still held. At 120 s: released.
        let calm = run(Array(repeating: 10, count: 13), from: busy, startingAt: 40)
        #expect(calm[11].holdsCharging)
        #expect(!calm[12].holdsCharging)
    }

    @Test("A pause between build steps doesn't release the hold")
    func briefCalmKeepsHolding() {
        let busy = run([90, 90, 90, 90]).last!
        let dip = run([10, 10, 10, 90, 10, 10, 10], from: busy, startingAt: 40)
        #expect(dip.allSatisfy { $0.holdsCharging })
    }

    @Test("Load hovering just under the threshold neither engages nor releases")
    func bandChangesNothing() {
        #expect(run(Array(repeating: 50, count: 30)).allSatisfy { !$0.holdsCharging })
        let busy = run([90, 90, 90, 90]).last!
        #expect(run(Array(repeating: 50, count: 30), from: busy, startingAt: 40)
            .allSatisfy { $0.holdsCharging })
    }

    @Test("Thermal pressure counts as load whatever the CPU says")
    func thermalPressureEngages() {
        #expect(run([5, 5, 5, 5], thermal: true).last!.holdsCharging)
    }

    @Test("Under the floor charging runs, and keeps running until it is clear of it")
    func floorOverridesTheHold() {
        let busy = Array(repeating: Optional(90.0), count: 4)
        #expect(!run(busy, level: 29).last!.holdsCharging)

        let low = run(busy, level: 29).last!
        // Back at the floor isn't enough: 30…34 would flap around it.
        #expect(!run([90], from: low, level: 34, startingAt: 40).last!.holdsCharging)
        #expect(run([90], from: low, level: 35, startingAt: 40).last!.holdsCharging)
    }

    @Test("Switching off or unplugging forgets the load seen so far")
    func inactiveResets() {
        let busy = run([90, 90, 90, 90]).last!
        let off = LoadPause.step(busy, active: false, level: 70, cpuThreshold: 60, floor: 30,
                                 load: .init(cpuPercent: 90), now: t0.addingTimeInterval(50))
        #expect(off == LoadPause.State())
    }

    @Test("No CPU reading yet is not a load")
    func missingReadingDoesNothing() {
        #expect(run([nil, nil, nil, nil, nil]).allSatisfy { !$0.holdsCharging })
    }

    @Test("CPU share comes from tick deltas and survives the counters wrapping")
    func cpuPercent() {
        #expect(CPULoadSampler.percent(from: [0, 0, 0, 0], to: [30, 20, 40, 10]) == 60)
        #expect(CPULoadSampler.percent(from: [5, 5, 5, 5], to: [5, 5, 5, 5]) == nil)
        let nearMax = UInt32.max - 9
        #expect(CPULoadSampler.percent(from: [nearMax, 0, 0, 0], to: [40, 0, 50, 0]) == 50)
    }

    @Test("Older configs load with the switch off and the default thresholds")
    func decodesMissingKeys() throws {
        let cfg = try JSONDecoder().decode(EWizConfig.self, from: Data("{}".utf8))
        #expect(!cfg.pauseUnderLoad)
        #expect(cfg.pauseUnderLoadCpu == LoadPause.defaultCpuPercent)
        #expect(cfg.pauseUnderLoadFloor == LoadPause.defaultFloor)
    }

    @Test("The helper's reason reads as a load pause")
    func display() {
        let d = ChargeDisplay(ChargeDisplayInput(percentage: 62, isCharging: false, isPluggedIn: true,
                                                 pauseReason: "load"))
        #expect(d.state == .paused(.load))
        #expect(d.mark == .pause)
        #expect(d.headerNote == "Charging paused while the Mac works hard")
    }
}
