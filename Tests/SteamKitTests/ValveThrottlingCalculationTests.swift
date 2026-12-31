import Foundation
import Testing
@testable import SteamKit

/// R4 阀门节流计算：P-T / P-x 入口、可选流量、汽液分配与参考温度。
/// P-T 期望值取自 iapws-valve.json（iapws 1.5.5）；P-x 期望值为 iapws 1.5.5 独立计算的字面量：
/// `IAPWS97(P=p1, x=x1)` → `IAPWS97(P=p2, h=a.h)`。
@Suite("R4 阀门节流计算", .tags(.analysis, .exergy, .regression))
struct ValveThrottlingCalculationTests {
    private typealias Valve = ValveThrottlingAnalyzer

    private func close(_ actual: Double?, _ expected: Double, relative: Double = 1e-7, absolute: Double = 1e-6,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        guard let actual else {
            Issue.record("actual=nil, expected=\(expected)", sourceLocation: sourceLocation)
            return
        }
        #expect(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * relative),
                "actual=\(actual), expected=\(expected)", sourceLocation: sourceLocation)
    }

    private func expectError(_ code: ValveThrottlingCalculationError.Code,
                             _ fields: [ValveThrottlingCalculationError.Field],
                             sourceLocation: SourceLocation = #_sourceLocation,
                             _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch let error as ValveThrottlingCalculationError {
            #expect(error.code == code, sourceLocation: sourceLocation)
            #expect(error.fields == fields, sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: R4-01 / R4-02 / R4-03

    @Test("R4-01 无流量：比量完整（iapws industrial-steam）")
    func specificQuantitiesWithoutFlow() throws {
        let s = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 3.5, temperatureC: 330),
                                         outletPressureMPa: 1.2)
        close(s.inlet.enthalpy, 3055.6894373468986)
        close(s.outlet.temperatureC, 304.28050813878303)
        close(s.temperatureDropC, 25.719491861216966)
        close(s.entropyIncreaseKJPerKgK, 0.4698751351538917)
        close(s.relativePressureDrop, 0.6571428571428571)
        close(s.pressureDropMPa, 2.3)
        #expect(s.outletPhase == .superheatedVapor)
        #expect(s.outletQuality == nil)  // iapws reports x = 1 for superheated steam; not a defined quality
        let e = try Valve.exergyDestruction(of: s, referenceTemperatureC: Valve.defaultReferenceTemperatureC)
        close(e.specificKJPerKg, 140.0932715461328)
        #expect(try Valve.phaseDistribution(of: s, massFlowTH: 100) == nil)  // single-phase outlet
    }

    @Test("R4-02 零流量：比量保留，总量为 0")
    func zeroFlow() throws {
        let s = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 3.5, temperatureC: 220),
                                         outletPressureMPa: 0.3)
        let e = try Valve.exergyDestruction(of: s, referenceTemperatureC: 25)
        close(e.specificKJPerKg, 28.835308375581693)
        #expect(try Valve.exergyDestructionRateKW(e, massFlowTH: 0) == 0)
        let d = try #require(try Valve.phaseDistribution(of: s, massFlowTH: 0))
        #expect(d.vaporFlowTH == 0 && d.liquidFlowTH == 0)
        close(d.quality, 0.17680571221428623)
    }

    @Test("R4-03 无效流量只拒绝流量相关结果", arguments: [-1.0, -.infinity, .nan, .infinity])
    func invalidFlow(_ flow: Double) throws {
        let s = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 3.5, temperatureC: 220),
                                         outletPressureMPa: 0.3)
        let e = try Valve.exergyDestruction(of: s, referenceTemperatureC: 25)
        let code: ValveThrottlingCalculationError.Code = flow.isFinite ? .negativeMassFlow : .nonFiniteInput
        expectError(code, [.massFlow]) { _ = try Valve.phaseDistribution(of: s, massFlowTH: flow) }
        expectError(code, [.massFlow]) { _ = try Valve.exergyDestructionRateKW(e, massFlowTH: flow) }
        close(s.outlet.temperatureC, 133.52535794654545)  // state stays valid
        close(e.specificKJPerKg, 28.835308375581693)
    }

    @Test("R4-03 流量溢出")
    func flowOverflow() throws {
        let s = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 3.5, temperatureC: 330),
                                         outletPressureMPa: 1.2)
        let e = try Valve.exergyDestruction(of: s, referenceTemperatureC: 25)
        expectError(.nonFiniteResult, [.massFlow]) { _ = try Valve.exergyDestructionRateKW(e, massFlowTH: 1e308) }
    }

    // MARK: R4-04 – R4-07

    @Test("R4-04 P-x 饱和水 x=0 节流闪蒸")
    func saturatedLiquid() throws {
        let s = try Valve.calculateState(inlet: .pressureQuality(pressureMPa: 3.5, quality: 0), outletPressureMPa: 0.3)
        #expect(s.inletPhase == .saturatedLiquid)
        close(s.inlet.temperatureC, 242.56171159061591)
        close(s.inlet.enthalpy, 1049.7753295380767)
        close(s.inlet.entropy, 2.7253905793032756)
        close(s.inlet.specificVolume, 0.0012349826824428083)
        close(s.outlet.temperatureC, 133.52535794654545)
        close(s.outletQuality, 0.22571495594523178)
        close(s.entropyIncreaseKJPerKgK, 0.1471327997197931)
        close(try Valve.exergyDestruction(of: s, referenceTemperatureC: 25).specificKJPerKg, 43.86764423645631)
        let d = try #require(try Valve.phaseDistribution(of: s, massFlowTH: 100))
        #expect(d.isFlashFromLiquid)
        close(d.vaporFlowTH, 22.571495594523178)
    }

    @Test("R4-05 P-x 干饱和蒸汽 x=1")
    func drySaturatedSteam() throws {
        let s = try Valve.calculateState(inlet: .pressureQuality(pressureMPa: 3.5, quality: 1), outletPressureMPa: 1.0)
        #expect(s.inletPhase == .saturatedVapor)
        close(s.inletQuality, 1)
        close(s.inlet.enthalpy, 2802.7435407002813)
        close(s.inlet.entropy, 6.124513635534844)
        close(s.outlet.temperatureC, 189.69318470181935)
        close(s.outlet.entropy, 6.6409430288662366)
        #expect(s.outletPhase == .superheatedVapor)
        #expect(s.outletQuality == nil)
    }

    @Test("R4-06 P-x 湿蒸汽：等焓且汽相不称为闪蒸")
    func wetSteam() throws {
        let s = try Valve.calculateState(inlet: .pressureQuality(pressureMPa: 3.5, quality: 0.9), outletPressureMPa: 0.5)
        close(s.inlet.enthalpy, 2627.4467195840607)
        #expect(abs(s.outlet.enthalpy - s.inlet.enthalpy) <= 1e-4)
        close(s.outlet.temperatureC, 151.83624387684512)
        close(s.outletQuality, 0.9427583757432044)
        close(s.entropyIncreaseKJPerKgK, 0.7520620566728908)
        let d = try #require(try Valve.phaseDistribution(of: s, massFlowTH: 50))
        #expect(!d.isFlashFromLiquid)
    }

    @Test("R4-07 饱和线上的 P-T 不静默取液或汽")
    func saturationAmbiguity() throws {
        let p = try SteamTable.saturationPressureMPa(temperatureC: 200)
        expectError(.saturationAmbiguity, [.inletTemperature]) {
            _ = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: p, temperatureC: 200),
                                         outletPressureMPa: 0.5)
        }
        let error = ValveThrottlingCalculationError(.saturationAmbiguity, fields: [], message: "")
        #expect(error.category == .ambiguousState)
    }

    @Test("P-x 干度与压力范围")
    func qualityValidation() {
        for x in [-0.01, 1.01, Double.nan] {
            expectError(.qualityOutOfRange, [.inletQuality]) {
                _ = try Valve.calculateState(inlet: .pressureQuality(pressureMPa: 1, quality: x), outletPressureMPa: 0.5)
            }
        }
        expectError(.outsideSupportedRange, [.inletPressure]) {
            _ = try Valve.calculateState(inlet: .pressureQuality(pressureMPa: 23, quality: 0), outletPressureMPa: 1)
        }
    }

    // MARK: R4-08 – R4-11

    @Test("R4-08 闪蒸质量守恒（iapws flashing-water）")
    func flashMassConservation() throws {
        let s = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 3.5, temperatureC: 220),
                                         outletPressureMPa: 0.3)
        #expect(s.inletPhase == .compressedLiquid)
        #expect(s.outletPhase == .twoPhase)
        let d = try #require(try Valve.phaseDistribution(of: s, massFlowTH: 100))
        #expect(d.isFlashFromLiquid)
        close(d.quality, 0.17680571221428623)
        close(d.vaporFlowTH, 17.680571221428623)
        close(d.liquidFlowTH, 82.31942877857138)
        close(d.vaporFlowTH + d.liquidFlowTH, 100, relative: 1e-12, absolute: 1e-12)
    }

    @Test("R4-09 液态水节流升温：ΔT 保留负号，单相不给干度")
    func liquidHeating() throws {
        let s = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 10, temperatureC: 30),
                                         outletPressureMPa: 0.1)
        close(s.outlet.temperatureC, 32.15280779575676)
        close(s.temperatureDropC, -2.1528077957567575)
        #expect(s.outletPhase == .compressedLiquid)
        #expect(s.outletQuality == nil)
        close(s.relativePressureDrop, 0.99)
    }

    @Test("R4-10 压力顺序在绝压下校验")
    func pressureOrdering() {
        let inlet = ValveThrottlingAnalyzer.InletSpecification.pressureTemperature(pressureMPa: 3.5, temperatureC: 330)
        for p2 in [3.5, 4.0] {
            expectError(.pressureNotDecreasing, [.inletPressure, .outletPressure]) {
                _ = try Valve.calculateState(inlet: inlet, outletPressureMPa: p2)
            }
        }
        expectError(.nonPositivePressure, [.outletPressure]) { _ = try Valve.calculateState(inlet: inlet, outletPressureMPa: -0.01) }
        expectError(.nonFiniteInput, [.outletPressure]) { _ = try Valve.calculateState(inlet: inlet, outletPressureMPa: .nan) }
        expectError(.nonPositivePressure, [.inletPressure]) {
            _ = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 0, temperatureC: 30), outletPressureMPa: 0.1)
        }
    }

    @Test("R4-11 参考温度只影响㶲损")
    func referenceTemperatureIndependence() throws {
        let s = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 3.5, temperatureC: 330),
                                         outletPressureMPa: 1.2)
        let e25 = try Valve.exergyDestruction(of: s, referenceTemperatureC: 25)
        let e35 = try Valve.exergyDestruction(of: s, referenceTemperatureC: 35)
        close(e35.specificKJPerKg, 308.15 * 0.4698751351538917)
        close(e35.entropyIncreaseKJPerKgK, e25.entropyIncreaseKJPerKgK, relative: 0, absolute: 0)
        close(try Valve.exergyDestructionRateKW(e25, massFlowTH: 100), 100 / 3.6 * 140.0932715461328)
        expectError(.invalidReferenceTemperature, [.referenceTemperature]) {
            _ = try Valve.exergyDestruction(of: s, referenceTemperatureC: -274)
        }
    }

    @Test("共用核心：与 throttlingLoss 的阀后状态一致")
    func sharedCoreMatchesLegacy() throws {
        let legacy = try ExergyAnalyzer.throttlingLoss(inletPressureMPa: 3.5, inletTempC: 330,
                                                       outletPressureMPa: 1.2, flowTH: 100)
        let s = try Valve.calculateState(inlet: .pressureTemperature(pressureMPa: 3.5, temperatureC: 330),
                                         outletPressureMPa: 1.2)
        #expect(s.outlet == legacy.outlet)
        #expect(s.inlet == legacy.inlet)
    }
}
