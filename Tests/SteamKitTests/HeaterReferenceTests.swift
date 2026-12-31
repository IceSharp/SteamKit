import Foundation
import Testing
@testable import SteamKit

@Suite("回热加热器 iapws 独立物性基准", .tags(.analysis, .regression))
struct HeaterReferenceTests {
    private typealias Heater = HeaterAnalyzer
    private struct Fixture: Decodable {
        let iapwsVersion: String
        let performance: [Performance]
        let deterioration: [Deterioration]
        let bypass: [Bypass]
    }
    private struct Balance: Decodable {
        let ttd: Double
        let dca: Double
        let heatKW: Double
        let incomingHeatKW: Double
        let extractionTH: Double
        let totalDrainTH: Double
        let inletH: Double
        let outletH: Double
        let drainH: Double
    }
    private struct Performance: Decodable {
        let name: String
        let steamPressureMPa: Double
        let steamTempC: Double?
        let steamQuality: Double?
        let feedwaterPressureMPa: Double
        let inletTempC: Double
        let outletTempC: Double
        let drainTempC: Double
        let flowTH: Double
        let incomingDrains: [Heater.IncomingDrain]
        let heatLossKW: Double
        let expected: Balance
    }
    private struct Deterioration: Decodable {
        let cascade: Bool
        let baselineLower: Balance
        let actualLower: Balance
        let baselineHigher: Balance
        let actualHigher: Balance
        let lowerChangeTH: Double
        let higherChangeTH: Double
        let lowerRemainingWork: Double
        let higherRemainingWork: Double
        let powerLossKW: Double
        let coalChangeKgPerH: Double
    }
    private struct Bypass: Decodable {
        let name: String
        let pressureMPa: Double
        let coldTempC: Double
        let hotTempC: Double
        let mixedTempC: Double
        let fraction: Double
        let flowTH: Double
        let deficitKW: Double
    }

    private func load() throws -> Fixture {
        let url = try #require(Bundle.module.url(forResource: "iapws-heater", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.iapwsVersion == "1.5.5")
        return fixture
    }

    private func close(_ a: Double, _ b: Double, absolute: Double = 1e-4,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(a.isFinite && abs(a - b) <= max(absolute, abs(b) * 1e-6),
                "actual=\(a), reference=\(b)", sourceLocation: sourceLocation)
    }

    private func compare(_ actual: Heater.PerformanceResult, _ expected: Balance) {
        close(actual.terminalTempDifferenceC, expected.ttd)
        close(actual.drainCoolerApproachC, expected.dca)
        close(actual.feedwaterHeatKW, expected.heatKW)
        close(actual.incomingDrainHeatKW, expected.incomingHeatKW)
        close(actual.extractionFlowTH, expected.extractionTH)
        close(actual.totalDrainFlowTH, expected.totalDrainTH)
        close(actual.feedwaterInlet.enthalpy, expected.inletH)
        close(actual.feedwaterOutlet.enthalpy, expected.outletH)
        close(actual.drainOutlet.enthalpy, expected.drainH)
    }

    @Test("高加、负TTD及低加湿抽汽/级联疏水三组基准")
    func performanceRegression() throws {
        let fixture = try load()
        #expect(fixture.performance.count == 3)
        for c in fixture.performance {
            let extraction: Heater.ExtractionSteam
            if let t = c.steamTempC {
                extraction = .pressureTemperature(pressureMPa: c.steamPressureMPa, temperatureC: t)
            } else {
                extraction = .pressureQuality(pressureMPa: c.steamPressureMPa, quality: try #require(c.steamQuality))
            }
            let actual = try Heater.analyzePerformance(.init(extraction: extraction,
                feedwaterPressureMPa: c.feedwaterPressureMPa, feedwaterInletTempC: c.inletTempC,
                feedwaterOutletTempC: c.outletTempC, drainOutletTempC: c.drainTempC,
                feedwaterFlowTH: c.flowTH, incomingDrains: c.incomingDrains, heatLossKW: c.heatLossKW))
            compare(actual, c.expected)
        }
    }

    @Test("两级端差恶化：独立疏水与高级疏水级联两组基准")
    func deteriorationRegression() throws {
        let fixture = try load()
        #expect(fixture.deterioration.count == 2)
        let designTTD = try SteamTable.saturationTempC(pressureMPa: 0.5) - 145
        for c in fixture.deterioration {
            let actual = try Heater.estimateDeteriorationImpact(
                actualLower: .init(extraction: .pressureTemperature(pressureMPa: 0.5, temperatureC: 220),
                    feedwaterPressureMPa: 10, feedwaterInletTempC: 100, feedwaterOutletTempC: 135,
                    drainOutletTempC: 110, feedwaterFlowTH: 1000),
                designTTDC: designTTD, designDCAC: 5,
                higherHeater: .init(extraction: .pressureTemperature(pressureMPa: 2, temperatureC: 300),
                    feedwaterOutletTempC: 200, drainCoolerApproachC: 5),
                drainRouting: c.cascade ? .higherDrainsCascadeToLower : .independentDrains,
                mainSteamFlowTH: 1000,
                expansion: .init(exhaustPressureMPa: 0.005, isentropicEfficiency: 0.85, netConversionEfficiency: 0.95),
                economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4))
            compare(actual.baselineLower, c.baselineLower)
            compare(actual.actualLower, c.actualLower)
            compare(actual.baselineHigher, c.baselineHigher)
            compare(actual.actualHigher, c.actualHigher)
            close(actual.lowerExtractionChangeTH, c.lowerChangeTH)
            close(actual.higherExtractionChangeTH, c.higherChangeTH)
            close(actual.lowerRemainingNetWorkKJPerKg, c.lowerRemainingWork, absolute: 1e-3)
            close(actual.higherRemainingNetWorkKJPerKg, c.higherRemainingWork, absolute: 1e-3)
            close(actual.netPowerLossKW, c.powerLossKW, absolute: 0.02)
            close(try #require(actual.coalImpact).standardCoalChangeKgPerH, c.coalChangeKgPerH, absolute: 0.01)
        }
    }

    @Test("已知焓混合比例的高压/低压水两组独立合成测点")
    func bypassRegression() throws {
        let fixture = try load()
        #expect(fixture.bypass.count == 2)
        for c in fixture.bypass {
            let actual = try Heater.bypassLeakage(feedwaterPressureMPa: c.pressureMPa,
                bypassInletTempC: c.coldTempC, mixedOutletTempC: c.mixedTempC,
                totalFeedwaterFlowTH: c.flowTH, heaterOutlet: .measured(temperatureC: c.hotTempC))
            close(actual.bypassFraction, c.fraction, absolute: 1e-7)
            close(actual.feedwaterHeatShortfallKW, c.deficitKW, absolute: 0.002)
            close(actual.bypassFlowTH, c.flowTH * c.fraction)
        }
    }
}
