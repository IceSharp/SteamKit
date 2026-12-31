import Foundation
import Testing
@testable import SteamKit

@Suite("阀门节流、接续膨胀及供电煤耗", .tags(.analysis, .exergy, .regression))
struct ValveThrottlingAnalyzerTests {
    private typealias Valve = ValveThrottlingAnalyzer

    private func close(_ actual: Double, _ expected: Double, relative: Double = 1e-7,
                       absolute: Double = 1e-6,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * relative),
                "actual=\(actual), expected=\(expected)", sourceLocation: sourceLocation)
    }

    private func analyze(flow: Double = 100, environment: ExergyAnalyzer.EnvironmentState = .standard,
                         expansion: Valve.TurbineExpansionInput? = nil) throws -> Valve.Result {
        try Valve.analyze(inletPressureMPa: 3.5, inletTempC: 330,
            outletPressureMPa: 1.2, flowTH: flow, environment: environment, expansion: expansion)
    }

    private struct Fixture: Decodable {
        let iapwsVersion: String
        let cases: [Row]
    }

    private struct Row: Decodable {
        let name: String
        let inletPressureMPa: Double
        let inletTempC: Double
        let outletPressureMPa: Double
        let inletEnthalpy: Double
        let outletTempC: Double
        let outletQuality: Double
        let entropyIncrease: Double
        let exergyLoss: Double
        let temperatureDrop: Double
        let relativePressureLoss: Double
        let exhaustPressureMPa: Double?
        let isentropicEfficiency: Double?
        let noValveIdealH: Double?
        let throttledIdealH: Double?
        let noValveWork: Double?
        let throttledWork: Double?
        let workLoss: Double?
        let noValveActualH: Double?
        let throttledActualH: Double?
    }

    @Test("iapws 五组独立基准：湿排汽、过热排汽、液水升温及闪蒸")
    func independentRegression() throws {
        let url = try #require(Bundle.module.url(forResource: "iapws-valve", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.iapwsVersion == "1.5.5")
        #expect(fixture.cases.count == 5)
        for c in fixture.cases {
            let expansion: Valve.TurbineExpansionInput?
            if let pe = c.exhaustPressureMPa, let eta = c.isentropicEfficiency {
                expansion = .init(exhaustPressureMPa: pe, isentropicEfficiency: eta)
            } else { expansion = nil }
            let r = try Valve.analyze(inletPressureMPa: c.inletPressureMPa, inletTempC: c.inletTempC,
                outletPressureMPa: c.outletPressureMPa, flowTH: 100, expansion: expansion)
            close(r.throttling.inlet.enthalpy, c.inletEnthalpy, absolute: 1e-4)
            close(r.throttling.outlet.enthalpy, c.inletEnthalpy, absolute: 1e-4)
            close(r.throttling.outlet.temperatureC, c.outletTempC, absolute: 1e-4)
            close(r.throttling.entropyIncreaseKJPerKgK, c.entropyIncrease, absolute: 2e-6)
            close(r.throttling.exergyLossKJPerKg, c.exergyLoss, relative: 1e-5, absolute: 1e-3)
            close(r.throttling.temperatureDropC, c.temperatureDrop, absolute: 1e-4)
            close(r.throttling.relativePressureLoss, c.relativePressureLoss)
            if let x = r.throttling.outlet.quality { close(x, c.outletQuality, absolute: 1e-6) }
            if let e = r.turbineImpact {
                close(e.noValveExhaustIdeal.enthalpy, try #require(c.noValveIdealH), absolute: 1e-3)
                close(e.throttledExhaustIdeal.enthalpy, try #require(c.throttledIdealH), absolute: 1e-3)
                close(e.noValveWorkKJPerKg, try #require(c.noValveWork), absolute: 1e-3)
                close(e.throttledWorkKJPerKg, try #require(c.throttledWork), absolute: 1e-3)
                close(e.workLossKJPerKg, try #require(c.workLoss), relative: 1e-5, absolute: 1e-3)
                close(e.noValveExhaustActual.enthalpy, try #require(c.noValveActualH), absolute: 1e-3)
                close(e.throttledExhaustActual.enthalpy, try #require(c.throttledActualH), absolute: 1e-3)
                #expect(e.coalImpact == nil)
                if c.name == "industrial-steam" {
                    #expect(e.workLossKJPerKg > r.throttling.exergyLossKJPerKg)
                }
            } else { #expect(expansion == nil) }
            if c.name == "liquid-heating" { #expect(r.throttling.temperatureDropC < 0) }
            if c.name == "flashing-water" {
                let x = try #require(r.throttling.outlet.quality)
                #expect(x > 0 && x < 1)
            }
        }
    }

    @Test("共同湿蒸汽排压的独立恒等式 Δw=ηTsatΔs", arguments: [0.5, 0.85, 1.0])
    func wetExhaustIdentity(_ eta: Double) throws {
        let r = try Valve.analyze(inletPressureMPa: 16.7, inletTempC: 538,
            outletPressureMPa: 15, flowTH: 1000,
            expansion: .init(exhaustPressureMPa: 0.005, isentropicEfficiency: eta))
        let e = try #require(r.turbineImpact)
        #expect(e.noValveExhaustIdeal.quality != nil && e.throttledExhaustIdeal.quality != nil)
        let tk = try SteamTable.saturationTempC(pressureMPa: 0.005) + 273.15
        // IF97 的独立饱和液/汽拟合在此点有约 2.49e-6 的 Gibbs 一致性误差；
        // iapws 1.5.5 也得到 hfg/sfg=306.02472785 K，而 Tsat=306.02548952 K。
        close(e.workLossKJPerKg, eta * tk * r.throttling.entropyIncreaseKJPerKgK, relative: 3e-6)
        let liquid = try SteamTable.fromPx(pressureMPa: 0.005, quality: 0)
        let vapor = try SteamTable.fromPx(pressureMPa: 0.005, quality: 1)
        let endpointSlope = (vapor.enthalpy - liquid.enthalpy) / (vapor.entropy - liquid.entropy)
        close(e.workLossKJPerKg, eta * endpointSlope * r.throttling.entropyIncreaseKJPerKgK, absolute: 1e-7)
        close(r.throttling.totalLossKW, 1000 / 3.6 * r.throttling.exergyLossKJPerKg)
        close(r.throttling.entropyGenerationKWPerK, 1000 / 3.6 * r.throttling.entropyIncreaseKJPerKgK)
    }

    @Test("实际膨胀终态能量平衡、效率和机电/厂用电缩放")
    func expansionAndElectricLoss() throws {
        let full = try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 1))
        let r = try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.8,
            mechanicalGeneratorEfficiency: 0.97, auxiliaryPowerFraction: 0.06))
        let e = try #require(r.turbineImpact)
        close(e.workLossKJPerKg, try #require(full.turbineImpact).workLossKJPerKg * 0.8)
        close(e.noValveWorkKJPerKg, r.throttling.inlet.enthalpy - e.noValveExhaustActual.enthalpy, absolute: 1e-4)
        close(e.throttledWorkKJPerKg, r.throttling.inlet.enthalpy - e.throttledExhaustActual.enthalpy, absolute: 1e-4)
        close(e.shaftPowerLossKW, e.workLossKJPerKg * 100 / 3.6)
        close(e.electricPowerLossKW, e.shaftPowerLossKW * 0.97)
        close(e.netSupplyPowerLossKW, e.electricPowerLossKW * 0.94)
        #expect(e.noValveExhaustActual.entropy >= r.throttling.inlet.entropy)
        #expect(e.throttledExhaustActual.entropy >= r.throttling.outlet.entropy)
    }

    @Test("固定燃料的净供电煤耗增量，非火用等效补煤")
    func supplyCoalImpact() throws {
        let r = try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85,
            mechanicalGeneratorEfficiency: 0.98, auxiliaryPowerFraction: 0.05,
            coalReference: .init(netPowerMW: 300, coalConsumptionGPerKWh: 280)))
        let e = try #require(r.turbineImpact)
        let coal = try #require(e.coalImpact)
        let p1 = 300_000 - e.netSupplyPowerLossKW
        close(coal.throttledNetPowerMW, p1 / 1000)
        close(coal.throttledCoalConsumptionGPerKWh * p1, 280 * 300_000)
        close(coal.coalIncreaseGPerKWh, coal.throttledCoalConsumptionGPerKWh - 280)
        #expect(coal.coalIncreaseGPerKWh > 0)
    }

    @Test("环境温度仅改变火用损，不改变实际膨胀功损")
    func environmentIndependence() throws {
        let input = Valve.TurbineExpansionInput(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85)
        let cold = try analyze(environment: .init(temperatureC: 10), expansion: input)
        let hot = try analyze(environment: .init(temperatureC: 40), expansion: input)
        close(hot.throttling.exergyLossKJPerKg / cold.throttling.exergyLossKJPerKg, 313.15 / 283.15)
        close(try #require(hot.turbineImpact).workLossKJPerKg, try #require(cold.turbineImpact).workLossKJPerKg)
        #expect(abs(try #require(hot.turbineImpact).workLossKJPerKg - hot.throttling.exergyLossKJPerKg) > 1)
    }

    @Test("零流量比损仍有效，总损为零；流量翻倍功率翻倍")
    func flowScaling() throws {
        let input = Valve.TurbineExpansionInput(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85,
            coalReference: .init(netPowerMW: 300, coalConsumptionGPerKWh: 280))
        let zero = try analyze(flow: 0, expansion: input)
        #expect(zero.throttling.totalLossKW == 0 && zero.throttling.entropyGenerationKWPerK == 0)
        #expect(zero.throttling.exergyLossKJPerKg > 0)
        #expect(try #require(zero.turbineImpact).netSupplyPowerLossKW == 0)
        #expect(try #require(zero.turbineImpact?.coalImpact).coalIncreaseGPerKWh == 0)
        let one = try analyze(flow: 100, expansion: input)
        let two = try analyze(flow: 200, expansion: input)
        close(two.throttling.totalLossKW, 2 * one.throttling.totalLossKW)
        close(try #require(two.turbineImpact).netSupplyPowerLossKW, 2 * (try #require(one.turbineImpact).netSupplyPowerLossKW))
        #expect(try analyze().turbineImpact == nil)
    }

    @Test("非法物性/流量、排压、效率及供电基准拒绝")
    func invalidInputs() {
        for flow in [-1.0, Double.nan, .infinity, .greatestFiniteMagnitude] {
            #expect(throws: SteamError.self) { try analyze(flow: flow) }
        }
        for pe in [0.0, -1, 1.2, 2, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try analyze(expansion: .init(exhaustPressureMPa: pe, isentropicEfficiency: 0.85)) }
        }
        for eta in [0.0, -1, 1.1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: eta)) }
            #expect(throws: SteamError.self) { try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85, mechanicalGeneratorEfficiency: eta)) }
        }
        for aux in [-0.1, 1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85, auxiliaryPowerFraction: aux)) }
        }
        for v in [0.0, -1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85, coalReference: .init(netPowerMW: v, coalConsumptionGPerKWh: 280))) }
            #expect(throws: SteamError.self) { try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85, coalReference: .init(netPowerMW: 300, coalConsumptionGPerKWh: v))) }
        }
        #expect(throws: SteamError.self) { try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85, coalReference: .init(netPowerMW: 0.001, coalConsumptionGPerKWh: 280))) }
        for p in [3.5, 4, 0, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try Valve.analyze(inletPressureMPa: 3.5, inletTempC: 330, outletPressureMPa: p, flowTH: 100) }
        }
        for t in [Double.nan, .infinity, -1] {
            #expect(throws: SteamError.self) { try Valve.analyze(inletPressureMPa: 3.5, inletTempC: t, outletPressureMPa: 1.2, flowTH: 100) }
            #expect(throws: SteamError.self) { try analyze(environment: .init(temperatureC: t)) }
        }
    }

    @Test("并发调用和结果 Codable 闭环")
    func concurrentAndCodable() async throws {
        let r = try analyze(expansion: .init(exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85))
        let data = try JSONEncoder().encode(r)
        #expect(try JSONDecoder().decode(Valve.Result.self, from: data) == r)
        try await withThrowingTaskGroup(of: Valve.Result.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try Valve.analyze(inletPressureMPa: 3.5, inletTempC: 330, outletPressureMPa: 1.2, flowTH: 100)
                }
            }
            for try await value in group { #expect(value.throttling == r.throttling) }
        }
    }
}
