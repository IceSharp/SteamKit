import Testing
import Foundation
@testable import SteamKit

/// R3 condenser calculation (calculation first). Expected values are hand arithmetic from the
/// definitions or independent IAPWS-IF97 references; none come from the functions under test.
@Suite("CondenserCalculation 凝汽器计算（R3）", .tags(.condenser, .regression))
struct CondenserCalculationTests {
    private typealias C = CondenserAnalyzer
    private typealias E = CondenserCalculationError

    private func close(_ actual: Double?, _ expected: Double, tol: Double = 1e-9,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        guard let actual else {
            Issue.record("值缺失，期望 \(expected)", sourceLocation: sourceLocation)
            return
        }
        #expect(abs(actual - expected) <= tol, "实际 \(actual)，期望 \(expected)", sourceLocation: sourceLocation)
    }

    private func codes(_ issues: [E]) -> [E.Code] { issues.map(\.code) }

    // MARK: Independent IF97 reference

    /// Saturation temperatures from iapws 1.5.5 (`IAPWS97(P=p/1000, x=0).T − 273.15`), generated
    /// once with `uv run --python 3.12 --with iapws==1.5.5` and fixed here; independent of SteamKit.
    /// Both implement the IF97 Region 4 equation, so agreement is expected to ~1e-9 ℃; 1e-6 ℃ leaves
    /// room for floating-point ordering only.
    @Test("CND-REF 饱和温度对照 iapws 1.5.5", arguments: [
        (3.0, 24.079941253834022),
        (4.9, 32.51638373881235),
        (7.2, 39.526421825964064),
        (10.0, 45.8075482070235),
        (20.0, 60.05864266005824),
    ])
    func saturationReference(kPa: Double, expected: Double) {
        let c = C.calculateOperating(.init(backPressure: .absolute(kPa)))
        close(c.saturationTempC, expected, tol: 1e-6)
        #expect(c.issues.isEmpty)
    }

    // MARK: Pressure representations

    @Test("CND-01 绝压、表压、真空度换算到同一绝对压力")
    func equivalentRepresentations() throws {
        let atm = 101.325
        let pa = 7.2
        let gauge = pa - atm                       // −94.125
        let vacuum = (atm - pa) / atm * 100        // ≈ 92.894
        close(gauge, -94.125, tol: 1e-12)
        close(vacuum, 92.894152479644, tol: 1e-9)
        for reading in [C.PressureReading.absolute(pa), .gauge(gauge), .vacuumPercent(vacuum),
                        .absolute(0.0072, unit: .mpa), .gauge(gauge / 1000, unit: .mpa)] {
            close(try C.absolutePressureKPa(reading, atmosphericPressureKPa: atm), pa, tol: 1e-9)
        }
        let eq = C.pressureEquivalents(absoluteKPa: pa, atmosphericPressureKPa: atm)
        close(eq.gaugeKPa, -94.125, tol: 1e-12)
        close(eq.vacuumPercent, vacuum, tol: 1e-12)
        let ts = C.calculateOperating(.init(backPressure: .absolute(pa))).saturationTempC
        let tsVacuum = C.calculateOperating(.init(backPressure: .vacuumPercent(vacuum), atmosphericPressureKPa: atm)).saturationTempC
        close(tsVacuum, try #require(ts), tol: 1e-9)
    }

    @Test("CND-02 负表压在换算绝压有效时被接受")
    func negativeGauge() {
        let c = C.calculateOperating(.init(backPressure: .gauge(-96.4), atmosphericPressureKPa: 101.325))
        close(c.pressure?.absoluteKPa, 4.925, tol: 1e-9)
        #expect(c.saturationTempC != nil)
        #expect(c.issues.isEmpty)
        // Below −atmosphere: rejected after conversion, not because the reading is negative.
        let deep = C.calculateOperating(.init(backPressure: .gauge(-102), atmosphericPressureKPa: 101.325))
        #expect(codes(deep.issues) == [.nonPositiveAbsolutePressure])
        #expect(deep.pressure == nil && deep.saturationTempC == nil)
    }

    @Test("CND-03 零或负的绝压被拒绝", arguments: [0.0, -1.0])
    func nonPositiveAbsolute(kPa: Double) {
        let c = C.calculateOperating(.init(backPressure: .absolute(kPa), coolingWaterInletTempC: 28, coolingWaterOutletTempC: 36))
        #expect(codes(c.issues) == [.nonPositiveAbsolutePressure])
        #expect(c.saturationTempC == nil && c.pressure == nil)
        close(c.coolingWaterTempRiseC, 8)
    }

    @Test("CND-04 无效真空度（含 100%）不产生压力", arguments: [100.0, 100.5, -0.1])
    func invalidVacuum(percent: Double) {
        let c = C.calculateOperating(.init(backPressure: .vacuumPercent(percent), atmosphericPressureKPa: 101.325))
        #expect(codes(c.issues) == [.vacuumPercentOutOfRange])
        #expect(c.pressure == nil && c.saturationTempC == nil)
        // 0% is valid: the pressure equals the atmosphere.
        let zero = C.calculateOperating(.init(backPressure: .vacuumPercent(0), atmosphericPressureKPa: 101.325))
        close(zero.pressure?.absoluteKPa, 101.325, tol: 1e-12)
        // A vacuum reading needs an atmosphere; missing is reported, nothing is assumed.
        let missing = C.calculateOperating(.init(backPressure: .vacuumPercent(93)))
        #expect(codes(missing.issues) == [.atmosphereRequired])
        #expect(missing.pressure == nil)
    }

    @Test("CND-05 修改大气压只改变换算结果，读数本身不变")
    func atmosphereChange() {
        let reading = C.PressureReading.gauge(-94.125)
        let a = C.calculateOperating(.init(backPressure: reading, atmosphericPressureKPa: 101.325))
        let b = C.calculateOperating(.init(backPressure: reading, atmosphericPressureKPa: 95.46))
        close(a.pressure?.absoluteKPa, 7.2, tol: 1e-9)
        close(b.pressure?.absoluteKPa, 95.46 - 94.125, tol: 1e-9)
        #expect(b.input.backPressure == reading)
        // An absolute reading does not depend on the atmosphere; an invalid one only removes the
        // gauge / vacuum equivalents.
        let absolute = C.calculateOperating(.init(backPressure: .absolute(7.2), atmosphericPressureKPa: -5))
        close(absolute.saturationTempC, 39.526421825964064, tol: 1e-6)
        #expect(absolute.pressure?.gaugeKPa == nil && absolute.pressure?.vacuumPercent == nil)
        #expect(codes(absolute.issues) == [.invalidAtmosphere])
        // Above the atmosphere a positive vacuum does not exist; the pressure itself stays valid.
        let high = C.calculateOperating(.init(backPressure: .absolute(120), atmosphericPressureKPa: 101.325))
        #expect(high.pressure?.vacuumNotApplicable == true)
        #expect(high.saturationTempC != nil)
    }

    // MARK: Independent operating quantities

    @Test("CND-06…09 各量只依赖自己的测点")
    func independentQuantities() {
        let only = C.calculateOperating(.init(backPressure: .absolute(7.2)))
        #expect(only.saturationTempC != nil)
        #expect(only.terminalTempDifferenceC == nil && only.subcoolingC == nil && only.coolingWaterTempRiseC == nil)

        let ttd = C.calculateOperating(.init(backPressure: .absolute(7.2), coolingWaterOutletTempC: 36))
        close(ttd.terminalTempDifferenceC, 39.526421825964064 - 36, tol: 1e-6)
        #expect(ttd.subcoolingC == nil && ttd.coolingWaterTempRiseC == nil)

        let sub = C.calculateOperating(.init(backPressure: .absolute(7.2), condensateTempC: 38.8))
        close(sub.subcoolingC, 39.526421825964064 - 38.8, tol: 1e-6)
        #expect(sub.terminalTempDifferenceC == nil)

        let rise = C.calculateOperating(.init(coolingWaterInletTempC: 28, coolingWaterOutletTempC: 36))
        close(rise.coolingWaterTempRiseC, 8)
        #expect(rise.saturationTempC == nil && rise.issues.isEmpty)

        let all = C.calculateOperating(.init(backPressure: .absolute(7.2), coolingWaterInletTempC: 28,
                                             coolingWaterOutletTempC: 36, condensateTempC: 38.8))
        #expect(all.isComplete && all.notes.isEmpty)
    }

    @Test("CND-10 负的温差保留符号")
    func signedDifferences() {
        let c = C.calculateOperating(.init(backPressure: .absolute(7.2), coolingWaterInletTempC: 36,
                                           coolingWaterOutletTempC: 40, condensateTempC: 41))
        close(c.terminalTempDifferenceC, 39.526421825964064 - 40, tol: 1e-6)
        close(c.subcoolingC, 39.526421825964064 - 41, tol: 1e-6)
        let drop = C.calculateOperating(.init(coolingWaterInletTempC: 36, coolingWaterOutletTempC: 34))
        close(drop.coolingWaterTempRiseC, -2)
        #expect(drop.notes.map(\.id) == ["COOLING_WATER_TEMPERATURE_DROP"])
        #expect(drop.issues.isEmpty)
    }

    @Test("CND-11 压力无效不影响循环水温升")
    func invalidPressureKeepsRise() {
        let c = C.calculateOperating(.init(backPressure: .absolute(30_000), coolingWaterInletTempC: 28,
                                           coolingWaterOutletTempC: 36, condensateTempC: 38.8))
        #expect(codes(c.issues) == [.outsideSaturationRange])
        #expect(c.issues.first?.category == .unsupportedState)
        #expect(c.saturationTempC == nil && c.terminalTempDifferenceC == nil && c.subcoolingC == nil)
        close(c.coolingWaterTempRiseC, 8)
    }

    @Test("CND-12 非有限输入与溢出不会产生看似有效的结果")
    func nonFinite() {
        let c = C.calculateOperating(.init(backPressure: .absolute(.nan), coolingWaterInletTempC: .infinity,
                                           coolingWaterOutletTempC: 36, condensateTempC: -300))
        #expect(Set(codes(c.issues)) == [.nonFiniteInput, .belowAbsoluteZero])
        #expect(!c.hasAnyResult)
        let overflow = C.calculateOperating(.init(backPressure: .absolute(1e306, unit: .mpa)))
        #expect(codes(overflow.issues) == [.nonFiniteInput])
        let atm = C.calculateOperating(.init(backPressure: .gauge(-94), atmosphericPressureKPa: .infinity))
        #expect(codes(atm.issues) == [.nonFiniteInput])
        #expect(atm.issues.first?.fields == [.atmosphere])
    }

    @Test("CND-13 旧接口行为不变")
    func legacyCompatibility() throws {
        let legacy = try C.estimateBackPressureImpact(actualBackPressureMPa: 0.0072, designBackPressureMPa: 0.0049,
                                                      ratedPowerMW: 350)
        close(legacy.pressureDeltaKPa, 2.3, tol: 1e-9)
        close(legacy.coalRateDeltaGPerKWh, 4.6, tol: 1e-9)
        close(legacy.powerLossMW, 6.44, tol: 1e-9)
        let performance = try C.analyzePerformance(backPressureMPa: 0.0072, coolingWaterInletTempC: 28,
                                                   coolingWaterOutletTempC: 36, condensateTempC: 38.8)
        let current = C.calculateOperating(.init(backPressure: .absolute(7.2), coolingWaterInletTempC: 28,
                                                 coolingWaterOutletTempC: 36, condensateTempC: 38.8))
        close(current.saturationTempC, performance.saturationTempC, tol: 1e-9)
        close(current.terminalTempDifferenceC, performance.terminalTempDifferenceC, tol: 1e-9)
        close(current.subcoolingC, performance.subcoolingC, tol: 1e-9)
        close(current.coolingWaterTempRiseC, performance.coolingWaterTempRiseC, tol: 1e-9)
        // The legacy complete API still rejects an outlet below the inlet.
        #expect(throws: SteamError.self) {
            _ = try C.analyzePerformance(backPressureMPa: 0.0072, coolingWaterInletTempC: 36,
                                         coolingWaterOutletTempC: 34, condensateTempC: 38.8)
        }
    }

    @Test("输入结构可编码往返")
    func codable() throws {
        let input = C.OperatingInput(backPressure: .vacuumPercent(92.9), atmosphericPressureKPa: 101.325,
                                     coolingWaterOutletTempC: 36)
        let decoded = try JSONDecoder().decode(C.OperatingInput.self, from: JSONEncoder().encode(input))
        #expect(decoded == input)
    }
}
