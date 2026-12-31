import Foundation
import Testing
@testable import SteamKit

@Suite("加热器端差体检（缺测点）与热平衡复核", .tags(.analysis, .regression))
struct HeaterDiagnosticsTests {
    private typealias Heater = HeaterAnalyzer

    // MARK: Independent iapws 1.5.5 references (Scripts/export_heater_reference.py)

    private struct Fixture: Decodable {
        let iapwsVersion: String
        let screening: [Screening]
        let samples: [Sample]
    }
    private struct Screening: Decodable {
        struct Expected: Decodable {
            let saturationTempC: Double?
            let ttd: Double?
            let dca: Double?
            let rise: Double?
            let subcooling: Double?
        }
        let name: String
        let shellPressureMPa: Double?
        let inletTempC: Double?
        let outletTempC: Double?
        let drainTempC: Double?
        let expected: Expected
    }
    private struct Sample: Decodable {
        struct Expected: Decodable {
            let ttd: Double
            let dca: Double
            let heatKW: Double
            let incomingHeatKW: Double
            let extractionTH: Double
            let totalDrainTH: Double
            let inletH: Double
            let outletH: Double
            let drainH: Double
            let saturationTempC: Double
            let subcooling: Double
            let steamH: Double
        }
        let name: String
        let preset: HeaterPreset
        let steamPressureMPa: Double
        let steamTempC: Double
        let feedwaterPressureMPa: Double
        let inletTempC: Double
        let outletTempC: Double
        let drainTempC: Double
        let flowTH: Double
        let incomingDrains: [Heater.IncomingDrain]
        let expected: Expected
    }

    private func load() throws -> Fixture {
        let url = try #require(Bundle.module.url(forResource: "iapws-heater", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.iapwsVersion == "1.5.5")
        return fixture
    }

    /// R2 acceptance: temperatures and enthalpies ≤ 0.01 absolute; flows and duty ≤ 0.01 % relative.
    private func near(_ a: Double?, _ b: Double?, absolute: Double = 0.01,
                      sourceLocation: SourceLocation = #_sourceLocation) {
        guard let b else {
            #expect(a == nil, "expected no value, got \(String(describing: a))", sourceLocation: sourceLocation)
            return
        }
        guard let a else {
            Issue.record("missing value, reference \(b)", sourceLocation: sourceLocation)
            return
        }
        #expect(a.isFinite && abs(a - b) <= absolute, "actual=\(a), reference=\(b)", sourceLocation: sourceLocation)
    }

    private func relative(_ a: Double, _ b: Double, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(a.isFinite && abs(a - b) <= max(1e-6, abs(b) * 1e-4), "actual=\(a), reference=\(b)",
                sourceLocation: sourceLocation)
    }

    @Test("端差体检与 iapws 独立基准一致，缺测点结果缺省而非以 0 代替")
    func screeningReference() throws {
        let fixture = try load()
        #expect(fixture.screening.count == 5)
        for c in fixture.screening {
            let r = try Heater.screenTemperatures(.init(
                shellPressureMPa: c.shellPressureMPa, feedwaterInletTempC: c.inletTempC,
                feedwaterOutletTempC: c.outletTempC, drainOutletTempC: c.drainTempC))
            near(r.saturationTempC, c.expected.saturationTempC)
            near(r.terminalTempDifferenceC, c.expected.ttd)
            near(r.drainCoolerApproachC, c.expected.dca)
            near(r.feedwaterTempRiseC, c.expected.rise)
            near(r.drainSubcoolingC, c.expected.subcooling)
        }
    }

    @Test("五组应用示例：热平衡与 iapws 基准一致，诊断符合示例用途")
    func sampleReference() throws {
        let fixture = try load()
        #expect(fixture.samples.map(\.name) == ["hp-heater", "lp-heater", "negative-ttd", "ttd-high", "cascade-drain"])
        for c in fixture.samples {
            let review = Heater.reviewHeatBalance(.init(
                extraction: .pressureTemperature(pressureMPa: c.steamPressureMPa, temperatureC: c.steamTempC),
                feedwaterPressureMPa: c.feedwaterPressureMPa, feedwaterInletTempC: c.inletTempC,
                feedwaterOutletTempC: c.outletTempC, drainOutletTempC: c.drainTempC,
                feedwaterFlowTH: c.flowTH, incomingDrains: c.incomingDrains), preset: c.preset)
            let r = try #require(review.result, "\(c.name): \(String(describing: review.error))")
            let s = try #require(review.screening)
            let e = c.expected
            near(r.saturationTempC, e.saturationTempC)
            near(r.terminalTempDifferenceC, e.ttd)
            near(r.drainCoolerApproachC, e.dca)
            near(s.drainSubcoolingC, e.subcooling)
            near(r.extraction.enthalpy, e.steamH)
            near(r.feedwaterInlet.enthalpy, e.inletH)
            near(r.feedwaterOutlet.enthalpy, e.outletH)
            near(r.drainOutlet.enthalpy, e.drainH)
            relative(r.feedwaterHeatKW, e.heatKW)
            relative(r.extractionFlowTH, e.extractionTH)
            relative(r.totalDrainFlowTH, e.totalDrainTH)
            relative(r.incomingDrainHeatKW, e.incomingHeatKW)

            let ids = Dictionary(review.findings.map { ($0.id, $0.severity) }, uniquingKeysWith: { a, _ in a })
            switch c.name {
            case "hp-heater", "lp-heater":
                #expect(ids == ["TEMPERATURE_DIFFERENCES_WITHIN_REFERENCE": .normal], "\(c.name)")
            case "negative-ttd":
                #expect(r.terminalTempDifferenceC < 0)
                #expect(ids["NEGATIVE_TTD"] == .normal, "superheat verified by the balance")
            case "ttd-high":
                #expect(ids == ["TTD_ABOVE_TYPICAL": .warning])
            case "cascade-drain":
                #expect(review.incomingDrainHeatKW != nil)
                #expect(r.extractionFlowTH < fixture.samples[0].expected.extractionTH, "cascade drains displace extraction")
            default:
                Issue.record("unexpected sample \(c.name)")
            }
        }
    }

    // MARK: Partial measurements

    @Test("缺测点只阻断依赖它的结果")
    func partialMeasurements() throws {
        let ttdOnly = try Heater.screenTemperatures(.init(shellPressureMPa: 3.9, feedwaterInletTempC: nil,
            feedwaterOutletTempC: 246.5, drainOutletTempC: nil))
        #expect(ttdOnly.terminalTempDifferenceC != nil)
        #expect(ttdOnly.drainCoolerApproachC == nil && ttdOnly.feedwaterTempRiseC == nil && ttdOnly.drainSubcoolingC == nil)

        let noPressure = try Heater.screenTemperatures(.init(shellPressureMPa: nil, feedwaterInletTempC: 100,
            feedwaterOutletTempC: 124.6, drainOutletTempC: 105.6, preset: .lowPressure))
        #expect(noPressure.saturationTempC == nil && noPressure.terminalTempDifferenceC == nil)
        #expect(abs((noPressure.drainCoolerApproachC ?? .nan) - 5.6) < 1e-9)
        #expect(abs((noPressure.feedwaterTempRiseC ?? .nan) - 24.6) < 1e-9)
        #expect(noPressure.findings.map(\.id) == ["TEMPERATURE_DIFFERENCES_WITHIN_REFERENCE"])

        let empty = try Heater.screenTemperatures(.init(shellPressureMPa: nil, feedwaterInletTempC: nil,
            feedwaterOutletTempC: nil, drainOutletTempC: nil))
        #expect(!empty.hasAnyResult && empty.findings.isEmpty)
    }

    // MARK: Negative TTD context

    @Test("负TTD按设备类型、设计值与证据分级，不一律判严重")
    func negativeTTDContext() throws {
        func screen(_ preset: HeaterPreset, outlet: Double, design: Double? = nil) throws -> DiagnosticFinding? {
            try Heater.screenTemperatures(.init(shellPressureMPa: 5.9, feedwaterInletTempC: 246.5,
                feedwaterOutletTempC: outlet, drainOutletTempC: 252, preset: preset,
                design: .init(terminalTempDifferenceC: design))).findings.first { $0.id == "NEGATIVE_TTD" }
        }
        let ts = try SteamTable.saturationTempC(pressureMPa: 5.9)
        #expect(try screen(.highPressure, outlet: ts + 1.5)?.severity == .normal, "HP within DSH band")
        #expect(try screen(.highPressure, outlet: ts + 6)?.severity == .warning, "beyond the HP band")
        #expect(try screen(.lowPressure, outlet: ts + 1)?.severity == .warning, "LP usually without DSH zone")
        #expect(try screen(.lowPressure, outlet: ts + 1, design: -1)?.severity == .normal, "negative by design")
        #expect(try screen(.general, outlet: ts + 0.5)?.title.contains("不足以判断") == true)
        for preset in HeaterPreset.allCases {
            #expect(try screen(preset, outlet: ts + 8)?.severity != .critical)
        }
    }

    // MARK: Physical constraints vs empirical screening

    @Test("物理越界按测温容差分注意/严重，经验筛查只给注意")
    func physicalConstraints() throws {
        func ids(ps: Double? = 0.25, ti: Double? = 100, to: Double? = 124.6, td: Double? = 105.6,
                 design: HeaterDesignReference = .none) throws -> [String: DiagnosticSeverity] {
            let r = try Heater.screenTemperatures(.init(shellPressureMPa: ps, feedwaterInletTempC: ti,
                feedwaterOutletTempC: to, drainOutletTempC: td, preset: .lowPressure, design: design))
            return Dictionary(r.findings.map { ($0.id, $0.severity) }, uniquingKeysWith: { a, _ in a })
        }
        #expect(try ids(to: 99)["FEEDWATER_NOT_HEATED"] == .critical)
        #expect(try ids(td: 99.5)["NEGATIVE_DCA"] == .warning)
        #expect(try ids(td: 97)["NEGATIVE_DCA"] == .critical)
        let ts = try SteamTable.saturationTempC(pressureMPa: 0.25)
        #expect(try ids(to: 120, td: ts + 0.5)["DRAIN_ABOVE_SATURATION"] == .warning)
        #expect(try ids(to: 120, td: ts + 5)["DRAIN_ABOVE_SATURATION"] == .critical)
        #expect(try ids(to: ts - 9)["TTD_ABOVE_TYPICAL"] == .warning)
        #expect(try ids(td: 113)["DCA_ABOVE_TYPICAL"] == .warning)
        // A design reference replaces the empirical band.
        let design = HeaterDesignReference(terminalTempDifferenceC: 7, drainCoolerApproachC: 12)
        #expect(try ids(to: ts - 9, td: 113, design: design) == ["TEMPERATURE_DIFFERENCES_WITHIN_REFERENCE": .normal])
        let tight = HeaterDesignReference(terminalTempDifferenceC: 2.8, drainCoolerApproachC: 2)
        let deviated = try ids(design: tight)
        #expect(deviated["DCA_ABOVE_DESIGN"] == .warning, "5.6 vs 2 exceeds the 3 ℃ screening deviation")
        #expect(deviated["TTD_ABOVE_DESIGN"] == nil, "2.81 vs 2.8 is within it")
        let r = try Heater.screenTemperatures(.init(shellPressureMPa: 0.25, feedwaterInletTempC: 100,
            feedwaterOutletTempC: 124.6, drainOutletTempC: 105.6, design: tight))
        #expect(abs((r.drainCoolerApproachDeviationC ?? .nan) - 3.6) < 1e-9)
        #expect(abs((r.terminalTempDifferenceDeviationC ?? .nan) - (ts - 124.6 - 2.8)) < 1e-12)
    }

    @Test("无效输入抛出分类错误并标明输入")
    func invalidScreeningInput() {
        func code(ps: Double? = 1, ti: Double? = 100) -> (HeaterBalanceError.Code, [HeaterBalanceError.Field])? {
            do {
                _ = try Heater.screenTemperatures(.init(shellPressureMPa: ps, feedwaterInletTempC: ti,
                    feedwaterOutletTempC: 120, drainOutletTempC: 105))
                return nil
            } catch {
                return (error.code, error.fields)
            }
        }
        #expect(code(ps: 0)?.0 == .nonPositiveAbsolutePressure)
        #expect(code(ps: -0.02)?.1 == [.shellPressure])
        #expect(code(ps: 23)?.0 == .invalidInput)
        #expect(code(ps: .nan)?.0 == .invalidInput)
        #expect(code(ti: -1)?.1 == [.feedwaterInlet])
        #expect(code(ti: 400)?.1 == [.feedwaterInlet])
        #expect(code() == nil)
    }

    // MARK: Heat balance review

    private func input(steam: Heater.ExtractionSteam = .pressureTemperature(pressureMPa: 0.5, temperatureC: 220),
                       pw: Double = 10, ti: Double = 100, to: Double = 135, td: Double = 110, flow: Double = 1000,
                       drains: [Heater.IncomingDrain] = [], loss: Double = 0) -> Heater.PerformanceInput {
        .init(extraction: steam, feedwaterPressureMPa: pw, feedwaterInletTempC: ti, feedwaterOutletTempC: to,
              drainOutletTempC: td, feedwaterFlowTH: flow, incomingDrains: drains, heatLossKW: loss)
    }

    @Test("热平衡失败给出分类代码，analyzePerformance 仍抛 SteamError")
    func classifiedBalanceFailures() throws {
        let ts = try SteamTable.saturationTempC(pressureMPa: 0.5)
        let cases: [(Heater.PerformanceInput, HeaterBalanceError.Code)] = [
            (input(to: 90), .feedwaterNotHeated),
            (input(td: 95), .negativeDCA),
            (input(to: 230, td: 140), .outletAboveSteamTemperature),
            (input(to: 160), .insufficientDesuperheat),
            (input(td: 160), .drainNotLiquid),
            (input(drains: [.init(flowTH: 1000, enthalpyKJPerKg: 3000)]), .negativeExtractionFlow),
            (input(steam: .pressureQuality(pressureMPa: 0.5, quality: 1e-10), to: 135, td: ts), .nonPositiveSteamRelease),
            (input(steam: .pressureTemperature(pressureMPa: 0.5, temperatureC: ts)), .invalidSteamState),
            (input(steam: .pressureQuality(pressureMPa: 0.5, quality: 1.2)), .invalidSteamState),
            (input(pw: -0.1), .nonPositiveAbsolutePressure),
            (input(pw: 0.1), .liquidStateInvalid),
            (input(flow: -5), .invalidInput),
            (input(loss: -1), .invalidInput),
        ]
        for (value, expected) in cases {
            let review = Heater.reviewHeatBalance(value)
            #expect(review.result == nil && review.findings.isEmpty)
            #expect(review.error?.code == expected, "\(value) → \(String(describing: review.error))")
            #expect(review.error?.message.isEmpty == false)
            if expected != .nonPositiveAbsolutePressure {
                #expect(throws: SteamError.self) { try Heater.analyzePerformance(value) }
            }
        }
        #expect(Heater.reviewHeatBalance(input(flow: -5)).error?.fields == [.feedwaterFlow])
        #expect(Heater.reviewHeatBalance(input(td: 160)).screening?.findings
            .contains { $0.id == "DRAIN_ABOVE_SATURATION" } == true, "screening still explains the rejection")
    }

    @Test("湿蒸汽、过热蒸汽、上级疏水与散热损失复用同一热平衡")
    func balanceVariants() throws {
        let base = try #require(Heater.reviewHeatBalance(input()).result)
        let direct = try Heater.analyzePerformance(input())
        #expect(base == direct, "review returns exactly the validated balance")
        let wet = try #require(Heater.reviewHeatBalance(input(steam: .pressureQuality(pressureMPa: 0.5, quality: 0.9))).result)
        #expect(wet.extractionFlowTH > base.extractionFlowTH)
        let loss = try #require(Heater.reviewHeatBalance(input(loss: 500)).result)
        #expect(abs((loss.extractionFlowTH - base.extractionFlowTH) / 3.6
            * (loss.extraction.enthalpy - loss.drainOutlet.enthalpy) - 500) < 1e-6)
        let cascade = Heater.reviewHeatBalance(input(drains: [.init(flowTH: 20, enthalpyKJPerKg: 700)]))
        let cascaded = try #require(cascade.result)
        #expect(cascaded.extractionFlowTH < base.extractionFlowTH)
        #expect(abs(cascaded.totalDrainFlowTH - cascaded.extractionFlowTH - 20) < 1e-9)
        #expect(cascade.incomingDrainHeatKW == cascaded.incomingDrainHeatKW)
        #expect(Heater.reviewHeatBalance(input()).incomingDrainHeatKW == nil)

        let colder = Heater.reviewHeatBalance(input(drains: [.init(flowTH: 20, enthalpyKJPerKg: 300)]))
        #expect(colder.findings.first { $0.id == "INCOMING_DRAIN_BELOW_DRAIN_OUTLET" }?.severity == .warning)
        #expect(cascade.findings.contains { $0.id == "INCOMING_DRAIN_BELOW_DRAIN_OUTLET" } == false)
    }

    @Test("诊断严重程度排序稳定，结果 Codable")
    func orderingAndCodable() throws {
        let review = Heater.reviewHeatBalance(input(to: 140, td: 125,
            drains: [.init(flowTH: 20, enthalpyKJPerKg: 300)]), preset: .lowPressure)
        let severities = review.findings.map(\.severity)
        #expect(severities == severities.sorted(by: >))
        let screening = try #require(review.screening)
        let data = try JSONEncoder().encode(screening)
        #expect(try JSONDecoder().decode(Heater.TemperatureScreeningResult.self, from: data) == screening)
    }
}
