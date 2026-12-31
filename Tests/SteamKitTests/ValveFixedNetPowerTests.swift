import Foundation
import Testing
@testable import SteamKit

@Suite("阀门节流固定净出力补煤与固定燃料对照", .tags(.analysis, .exergy, .regression))
struct ValveFixedNetPowerTests {
    private typealias Valve = ValveThrottlingAnalyzer
    private let reference = Valve.SupplyCoalReference(netPowerMW: 300, coalConsumptionGPerKWh: 280)

    private func close(_ actual: Double, _ expected: Double, relative: Double = 1e-7,
                       absolute: Double = 1e-7, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * relative),
                "actual=\(actual), expected=\(expected)", sourceLocation: sourceLocation)
    }

    private func analyze(eta: Double? = 0.4, hours: Double = 1, flow: Double = 100,
                         fixedFuel: Bool = false, baseline: Valve.SupplyCoalReference? = nil,
                         plantEfficiency: Double = 0.4) throws -> Valve.TurbineImpactResult {
        let baseline = baseline ?? reference
        let fixedNetPower = eta.map {
            Valve.FixedNetPowerInput(reference: baseline, marginalNetEfficiency: $0, durationHours: hours)
        }
        let result = try Valve.analyze(inletPressureMPa: 3.5, inletTempC: 330,
            outletPressureMPa: 1.2, flowTH: flow, plantEfficiency: plantEfficiency,
            expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85,
                mechanicalGeneratorEfficiency: 0.98, auxiliaryPowerFraction: 0.05,
                coalReference: fixedFuel ? baseline : nil, fixedNetPower: fixedNetPower))
        return try #require(result.turbineImpact)
    }

    @Test("独立物性基准下的补煤量、能量守恒及净供电煤耗")
    func compensationBalance() throws {
        let r = try analyze(hours: 8)
        let c = try #require(r.fixedNetPowerImpact)
        // 由 iapws 独立基准的净损失 3850.12933046 kW、ηm=0.4、LHV=29307.6 得到。
        close(c.additionalCoalKgPerH, 1182.3269040854643)
        close(c.additionalCoalKg, 9458.615232683715)
        close(c.coalIncreaseGPerKWh, 3.941089680284881)
        close(c.additionalFuelHeatKW * 0.4, r.netSupplyPowerLossKW)
        close(c.additionalCoalKgPerH * ExergyAnalyzer.standardCoalLHV / 3600, c.additionalFuelHeatKW)
        // 基准煤量 + 补煤量 = 固定净出力 × 新供电煤耗率；MW 与 g/kWh 的千倍相消。
        close(c.compensatedCoalConsumptionGPerKWh * reference.netPowerMW,
              reference.coalConsumptionGPerKWh * reference.netPowerMW + c.additionalCoalKgPerH)
        #expect(r.coalImpact == nil)
    }

    @Test("平均净效率与节流后平均净效率下的两种口径对照")
    func compareFixedFuel() throws {
        let eta0 = 3_600_000 / (reference.coalConsumptionGPerKWh * ExergyAnalyzer.standardCoalLHV)
        let first = try analyze(eta: eta0, fixedFuel: true)
        let fixedFuel = try #require(first.coalImpact)
        let fixedNet = try #require(first.fixedNetPowerImpact)
        let r = first.netSupplyPowerLossKW / (reference.netPowerMW * 1000)
        // ηm=η0：固定净出力 Δb=b0*r，是固定燃料增量的 (1-r) 倍。
        close(fixedNet.coalIncreaseGPerKWh, reference.coalConsumptionGPerKWh * r)
        close(fixedNet.coalIncreaseGPerKWh, fixedFuel.coalIncreaseGPerKWh * (1 - r))
        #expect(fixedNet.coalIncreaseGPerKWh < fixedFuel.coalIncreaseGPerKWh)

        // ηm=(1-r)η0：按节流后平均净效率补偿，两种煤耗率增量恰好相等。
        let second = try analyze(eta: eta0 * (1 - r), fixedFuel: true)
        let compensated = try #require(second.fixedNetPowerImpact)
        close(compensated.coalIncreaseGPerKWh, fixedFuel.coalIncreaseGPerKWh)
        close(compensated.compensatedCoalConsumptionGPerKWh, fixedFuel.throttledCoalConsumptionGPerKWh)
        #expect(compensated.additionalCoalKgPerH > 0)
        // 新增边际效率不改变既有固定燃料模型或膨胀损失。
        #expect(second.coalImpact == first.coalImpact)
        #expect(second.netSupplyPowerLossKW == first.netSupplyPowerLossKW)
    }

    @Test("边际净效率反比、流量缩放与时长只影响累计量", arguments: [0.0, 0.5, 24])
    func scaling(_ hours: Double) throws {
        let a = try #require(try analyze(hours: hours).fixedNetPowerImpact)
        let b = try #require(try analyze(eta: 0.2, hours: hours).fixedNetPowerImpact)
        let doubleFlow = try #require(try analyze(hours: hours, flow: 200).fixedNetPowerImpact)
        let hourly = try #require(try analyze().fixedNetPowerImpact)
        close(b.additionalCoalKgPerH, 2 * a.additionalCoalKgPerH)
        close(b.coalIncreaseGPerKWh, 2 * a.coalIncreaseGPerKWh)
        close(a.additionalCoalKg, hourly.additionalCoalKgPerH * hours)
        close(a.additionalCoalKgPerH, hourly.additionalCoalKgPerH)
        close(a.coalIncreaseGPerKWh, hourly.coalIncreaseGPerKWh)
        close(doubleFlow.additionalCoalKg, 2 * a.additionalCoalKg)
        close(doubleFlow.additionalCoalKgPerH, 2 * a.additionalCoalKgPerH)
        if hours == 0 { #expect(a.additionalCoalKg == 0 && a.additionalCoalKgPerH > 0) }
        let perfect = try #require(try analyze(eta: 1).fixedNetPowerImpact)
        close(perfect.additionalCoalKgPerH, hourly.additionalCoalKgPerH * 0.4)
    }

    @Test("零流量、历史火用等效煤效率与边际净效率独立")
    func zeroAndEfficiencyIndependence() throws {
        let zero = try analyze(flow: 0, fixedFuel: true)
        let c = try #require(zero.fixedNetPowerImpact)
        #expect(c.additionalFuelHeatKW == 0 && c.additionalCoalKgPerH == 0 && c.additionalCoalKg == 0)
        #expect(c.coalIncreaseGPerKWh == 0)
        #expect(c.compensatedCoalConsumptionGPerKWh == reference.coalConsumptionGPerKWh)
        #expect(try #require(zero.coalImpact).coalIncreaseGPerKWh == 0)
        let a = try analyze(plantEfficiency: 0.2)
        let b = try analyze(plantEfficiency: 0.8)
        #expect(a.fixedNetPowerImpact == b.fixedNetPowerImpact)
    }

    @Test("可选模型独立启用及旧 JSON 缺字段兼容")
    func optionalModelsAndCodable() throws {
        let neither = try analyze(eta: nil)
        #expect(neither.coalImpact == nil && neither.fixedNetPowerImpact == nil)
        let oldOnly = try analyze(eta: nil, fixedFuel: true)
        #expect(oldOnly.coalImpact != nil && oldOnly.fixedNetPowerImpact == nil)
        let both = try analyze(fixedFuel: true)
        #expect(both.coalImpact != nil && both.fixedNetPowerImpact != nil)
        #expect(both.coalImpact == oldOnly.coalImpact)
        let data = try JSONEncoder().encode(both)
        #expect(try JSONDecoder().decode(Valve.TurbineImpactResult.self, from: data) == both)
        var legacy = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "fixedNetPowerImpact")
        var input = try #require(legacy["input"] as? [String: Any])
        input.removeValue(forKey: "fixedNetPower")
        legacy["input"] = input
        let decoded = try JSONDecoder().decode(Valve.TurbineImpactResult.self,
            from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.fixedNetPowerImpact == nil && decoded.input.fixedNetPower == nil)
        #expect(decoded.coalImpact == oldOnly.coalImpact)
    }

    @Test("非法边际效率、时长、基准及溢出明确拒绝")
    func invalidInputs() {
        for eta in [0.0, -0.1, 1.01, Double.nan, .infinity, -.infinity, .leastNonzeroMagnitude] {
            #expect(throws: SteamError.self) { try analyze(eta: eta) }
        }
        for hours in [-1.0, Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            #expect(throws: SteamError.self) { try analyze(hours: hours) }
        }
        for value in [0.0, -1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try analyze(baseline: .init(netPowerMW: value, coalConsumptionGPerKWh: 280))
            }
            #expect(throws: SteamError.self) {
                try analyze(baseline: .init(netPowerMW: 300, coalConsumptionGPerKWh: value))
            }
        }
        #expect(throws: SteamError.self) {
            try analyze(baseline: .init(netPowerMW: .leastNonzeroMagnitude, coalConsumptionGPerKWh: 280))
        }
    }
}
