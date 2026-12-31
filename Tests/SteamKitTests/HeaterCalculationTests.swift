import Foundation
import Testing
@testable import SteamKit

/// R2.1 calculation-first heater API: numerical results, physical/model consistency and optional
/// signed design comparison, with no equipment classification and no empirical verdicts.
/// Reference values come from the independent iapws 1.5.5 export (`iapws-heater.json`).
@Suite("加热器计算（计算优先）", .tags(.analysis, .regression))
struct HeaterCalculationTests {
    private typealias Heater = HeaterAnalyzer

    private struct Fixture: Decodable {
        struct Screening: Decodable {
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
        struct Sample: Decodable {
            struct Expected: Decodable {
                let ttd: Double
                let heatKW: Double
                let extractionTH: Double
                let steamH: Double
            }
            let name: String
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
        let iapwsVersion: String
        let screening: [Screening]
        let samples: [Sample]
    }

    private func load() throws -> Fixture {
        let url = try #require(Bundle.module.url(forResource: "iapws-heater", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.iapwsVersion == "1.5.5")
        return fixture
    }

    private func near(_ a: Double?, _ b: Double?, _ tolerance: Double = 0.01,
                      sourceLocation: SourceLocation = #_sourceLocation) {
        guard let b else {
            #expect(a == nil, "expected no value, got \(String(describing: a))", sourceLocation: sourceLocation)
            return
        }
        guard let a else {
            Issue.record("missing value, reference \(b)", sourceLocation: sourceLocation)
            return
        }
        #expect(a.isFinite && abs(a - b) <= tolerance, "actual=\(a), reference=\(b)", sourceLocation: sourceLocation)
    }

    private func input(_ p: Double? = 3.9, _ twi: Double? = 212, _ two: Double? = 246.5,
                       _ td: Double? = 217.6) -> Heater.TemperatureCalculationInput {
        .init(shellPressureMPa: p, feedwaterInletTempC: twi, feedwaterOutletTempC: two, drainOutletTempC: td)
    }

    private func balanceInput(_ sample: Fixture.Sample) -> Heater.PerformanceInput {
        .init(extraction: .pressureTemperature(pressureMPa: sample.steamPressureMPa, temperatureC: sample.steamTempC),
              feedwaterPressureMPa: sample.feedwaterPressureMPa, feedwaterInletTempC: sample.inletTempC,
              feedwaterOutletTempC: sample.outletTempC, drainOutletTempC: sample.drainTempC,
              feedwaterFlowTH: sample.flowTH, incomingDrains: sample.incomingDrains)
    }

    @Test("CAL-24 temperature differences match iapws, including partial measurements")
    func iapwsReference() throws {
        for c in try load().screening {
            let r = Heater.calculateTemperatures(.init(
                shellPressureMPa: c.shellPressureMPa, feedwaterInletTempC: c.inletTempC,
                feedwaterOutletTempC: c.outletTempC, drainOutletTempC: c.drainTempC))
            near(r.saturationTempC, c.expected.saturationTempC)
            near(r.terminalTempDifferenceC, c.expected.ttd)
            near(r.drainCoolerApproachC, c.expected.dca)
            near(r.feedwaterTempRiseC, c.expected.rise)
            near(r.drainSubcoolingC, c.expected.subcooling)
            #expect(r.issues.isEmpty, "\(c.name)")
        }
    }

    @Test("CAL-01/02 one model, no classification; legacy presets yield identical numbers")
    func unified() throws {
        let r = Heater.calculateTemperatures(input())
        for preset in HeaterPreset.allCases {
            let legacy = try Heater.screenTemperatures(.init(
                shellPressureMPa: 3.9, feedwaterInletTempC: 212, feedwaterOutletTempC: 246.5,
                drainOutletTempC: 217.6, preset: preset))
            #expect(legacy.saturationTempC == r.saturationTempC)
            #expect(legacy.terminalTempDifferenceC == r.terminalTempDifferenceC)
            #expect(legacy.drainCoolerApproachC == r.drainCoolerApproachC)
            #expect(legacy.feedwaterTempRiseC == r.feedwaterTempRiseC)
        }
        #expect(r.notes.isEmpty && r.issues.isEmpty, "a valid calculation carries no verdict")
        #expect(Heater.compareWithDesign(r, design: .none) == .none)
    }

    @Test("CAL-05/07/08 negative TTD, large TTD and large DCA produce numbers only")
    func noForcedDiagnosis() {
        let negative = Heater.calculateTemperatures(input(5.9, 246.5, 276, 252))
        near(negative.terminalTempDifferenceC, -1.508062837621651)
        #expect(negative.notes.isEmpty)

        let largeTTD = Heater.calculateTemperatures(input(3.9, 212, 225, 217.6))
        #expect((largeTTD.terminalTempDifferenceC ?? 0) > 20)
        #expect(largeTTD.notes.isEmpty)

        let largeDCA = Heater.calculateTemperatures(input(3.9, 212, 246.5, 240))
        near(largeDCA.drainCoolerApproachC, 28, 1e-9)
        #expect(largeDCA.notes.isEmpty)
    }

    @Test("CAL-11/12 missing or invalid inputs suppress only dependent quantities")
    func independentQuantities() {
        let noDrain = Heater.calculateTemperatures(input(3.9, 212, 246.5, nil))
        near(noDrain.terminalTempDifferenceC, 2.3606536189142844)
        near(noDrain.feedwaterTempRiseC, 34.5, 1e-9)
        #expect(noDrain.drainCoolerApproachC == nil && noDrain.drainSubcoolingC == nil)

        for p in [-0.5, .nan, 30.0] {
            let bad = Heater.calculateTemperatures(input(p))
            #expect(bad.saturationTempC == nil && bad.terminalTempDifferenceC == nil && bad.drainSubcoolingC == nil)
            near(bad.drainCoolerApproachC, 5.6, 1e-9)
            near(bad.feedwaterTempRiseC, 34.5, 1e-9)
            #expect(bad.issues.map(\.fields) == [[.shellPressure]])
        }
        #expect(Heater.calculateTemperatures(input(-0.5)).issues.first?.code == .nonPositiveAbsolutePressure)

        let badDrain = Heater.calculateTemperatures(input(3.9, 212, 246.5, 500))
        near(badDrain.terminalTempDifferenceC, 2.3606536189142844)
        #expect(badDrain.drainCoolerApproachC == nil)
        #expect(badDrain.issues.map(\.fields) == [[HeaterBalanceError.Field.drain]])
    }

    @Test("CAL-13/14/15/16 independent signed design comparisons without thresholds")
    func designComparison() {
        let r = Heater.calculateTemperatures(input())
        let ttdOnly = Heater.compareWithDesign(r, design: .init(terminalTempDifferenceC: -1.5))
        #expect(ttdOnly.entries.map(\.metric) == [.terminalTempDifference])
        near(ttdOnly.entry(.terminalTempDifference)?.deviationC, 2.3606536189142844 + 1.5)

        let dcaOnly = Heater.compareWithDesign(r, design: .init(drainCoolerApproachC: 8))
        #expect(dcaOnly.entries.map(\.metric) == [.drainCoolerApproach])
        near(dcaOnly.entry(.drainCoolerApproach)?.deviationC, -2.4, 1e-9)

        let zero = Heater.compareWithDesign(r, design: .init(drainCoolerApproachC: 5.6))
        near(zero.entry(.drainCoolerApproach)?.deviationC, 0, 1e-9)

        // Far beyond the legacy +3 ℃ screening line: still only a number.
        let large = Heater.compareWithDesign(r, design: .init(terminalTempDifferenceC: -10))
        near(large.entry(.terminalTempDifference)?.deviationC, 12.3606536189142844)

        // No actual value → no comparison row, even with a design value.
        let noDrain = Heater.calculateTemperatures(input(3.9, 212, 246.5, nil))
        #expect(Heater.compareWithDesign(noDrain, design: .init(drainCoolerApproachC: 8)).entries.isEmpty)
    }

    @Test("CAL-18 a non-finite design reference never affects actual results")
    func invalidReference() {
        let r = Heater.calculateTemperatures(input())
        let c = Heater.compareWithDesign(r, design: .init(terminalTempDifferenceC: .nan, drainCoolerApproachC: 8))
        #expect(c.entries.map(\.metric) == [.drainCoolerApproach])
        near(r.terminalTempDifferenceC, 2.3606536189142844)
    }

    @Test("CAL-19/21 physical consistency stays detectable; signed DCA stays available")
    func physicalConsistency() throws {
        let negativeDCA = Heater.calculateTemperatures(input(3.9, 212, 246.5, 210))
        near(negativeDCA.drainCoolerApproachC, -2, 1e-9)
        #expect(negativeDCA.notes.map(\.id) == ["NEGATIVE_DCA"])
        #expect(negativeDCA.notes.allSatisfy { $0.kind == .inputCheck })

        let drop = Heater.calculateTemperatures(input(3.9, 212, 205, nil))
        #expect(drop.notes.map(\.id) == ["FEEDWATER_TEMPERATURE_DROP"])
        let hotDrain = Heater.calculateTemperatures(input(3.9, 212, 246.5, 252))
        #expect(hotDrain.notes.map(\.id) == ["DRAIN_ABOVE_SATURATION"])

        let sample = try #require(try load().samples.first)
        let base = balanceInput(sample)
        let balance = Heater.calculateHeatBalance(.init(
            extraction: base.extraction, feedwaterPressureMPa: base.feedwaterPressureMPa,
            feedwaterInletTempC: 212, feedwaterOutletTempC: 246.5, drainOutletTempC: 210,
            feedwaterFlowTH: base.feedwaterFlowTH))
        #expect(balance.result == nil && balance.error?.code == .negativeDCA, "model constraint kept")
        let notHeated = Heater.calculateHeatBalance(.init(
            extraction: base.extraction, feedwaterPressureMPa: base.feedwaterPressureMPa,
            feedwaterInletTempC: 212, feedwaterOutletTempC: 205, drainOutletTempC: 217.6,
            feedwaterFlowTH: base.feedwaterFlowTH))
        #expect(notHeated.error?.code == .feedwaterNotHeated)
    }

    @Test("CAL-04/24 heat balance matches iapws and the legacy review exactly")
    func heatBalanceReference() throws {
        for sample in try load().samples {
            let input = balanceInput(sample)
            let c = Heater.calculateHeatBalance(input)
            let r = try #require(c.result, "\(sample.name)")
            near(r.terminalTempDifferenceC, sample.expected.ttd)
            near(r.extraction.enthalpy, sample.expected.steamH)
            near(r.feedwaterHeatKW, sample.expected.heatKW, sample.expected.heatKW * 1e-4)
            near(r.extractionFlowTH, sample.expected.extractionTH, sample.expected.extractionTH * 1e-4)
            #expect(c.result == Heater.reviewHeatBalance(input).result)
            #expect(c.result == (try Heater.analyzePerformance(input)))
        }
    }

    @Test("CAL-20 superheat check stays enforced and is reported only as a necessary condition")
    func superheatVerification() throws {
        let negative = try #require(try load().samples.first { $0.name == "negative-ttd" })
        let ok = Heater.calculateHeatBalance(balanceInput(negative))
        #expect(ok.notes.map(\.id) == ["SUPERHEAT_SUFFICIENT"])
        #expect(ok.notes.first?.kind == .verifiedCondition)
        #expect(ok.notes.first?.text.contains("必要") == true && ok.notes.first?.text.contains("未校核") == true)

        // Saturated (x = 1) steam carries no superheat: a negative TTD is rejected, as before.
        let saturated = Heater.calculateHeatBalance(.init(
            extraction: .pressureQuality(pressureMPa: 5.9, quality: 1), feedwaterPressureMPa: 20,
            feedwaterInletTempC: 246.5, feedwaterOutletTempC: 276, drainOutletTempC: 252, feedwaterFlowTH: 950))
        #expect(saturated.result == nil)
        #expect(saturated.error?.code == .outletAboveSteamTemperature || saturated.error?.code == .insufficientDesuperheat)
    }

    @Test("CAL-22 invalid inputs and non-finite values fabricate no result")
    func numericalSafety() throws {
        let temperatures = Heater.calculateTemperatures(input(.infinity, .nan, 246.5, nil))
        #expect(temperatures.saturationTempC == nil && temperatures.feedwaterTempRiseC == nil)
        #expect(temperatures.issues.count == 2)

        let sample = try #require(try load().samples.first)
        let base = balanceInput(sample)
        for flow in [-5.0, .nan, .infinity] {
            let c = Heater.calculateHeatBalance(.init(
                extraction: base.extraction, feedwaterPressureMPa: base.feedwaterPressureMPa,
                feedwaterInletTempC: 212, feedwaterOutletTempC: 246.5, drainOutletTempC: 217.6, feedwaterFlowTH: flow))
            #expect(c.result == nil && c.error != nil)
        }
        let pressure = Heater.calculateHeatBalance(.init(
            extraction: base.extraction, feedwaterPressureMPa: -1,
            feedwaterInletTempC: 212, feedwaterOutletTempC: 246.5, drainOutletTempC: 217.6, feedwaterFlowTH: 950))
        #expect(pressure.error?.code == .nonPositiveAbsolutePressure && pressure.error?.fields == [.feedwaterPressure])
    }

    @Test("CAL-23 legacy preset APIs and payloads keep their behavior")
    func legacyCompatibility() throws {
        // The legacy screening still applies its preset band; the new API never does.
        let legacy = try Heater.screenTemperatures(.init(
            shellPressureMPa: 3.9, feedwaterInletTempC: 212, feedwaterOutletTempC: 240,
            drainOutletTempC: 217.6, preset: .highPressure))
        #expect(legacy.findings.map(\.id) == ["TTD_ABOVE_TYPICAL"])
        #expect(Heater.calculateTemperatures(input(3.9, 212, 240, 217.6)).notes.isEmpty)

        let json = Data(#"{"shellPressureMPa":3.9,"feedwaterInletTempC":212,"feedwaterOutletTempC":246.5,"drainOutletTempC":217.6,"preset":"lowPressure","design":{"terminalTempDifferenceC":3}}"#.utf8)
        let decoded = try JSONDecoder().decode(Heater.TemperatureScreeningInput.self, from: json)
        #expect(decoded.preset == .lowPressure && decoded.design.terminalTempDifferenceC == 3)
    }
}
