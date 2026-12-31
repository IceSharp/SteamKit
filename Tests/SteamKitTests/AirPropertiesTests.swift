import Foundation
import Testing
@testable import SteamKit

@Suite("空气物性与 CoolProp 独立基准", .tags(.physics, .regression))
struct AirPropertiesTests {
    private struct Fixture: Decodable {
        let coolPropVersion: String
        let cases: [Row]
    }

    private struct Row: Decodable {
        let name: String
        let temperatureC: Double
        let pressureMPa: Double
        let relativeHumidity: Double
        let humidityRatio: Double
        let density: Double
        let enthalpy: Double
        let dewPointC: Double
        let wetBulbC: Double
        let dryCp: Double
        let dryEnthalpy: Double
        let dryDensity: Double
    }

    private func close(_ actual: Double, _ expected: Double, relative: Double = 0,
                       absolute: Double = 0, _ label: String = "",
                       sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * relative),
                "\(label): actual=\(actual), reference=\(expected)", sourceLocation: sourceLocation)
    }

    @Test("六组 HAPropsSI/PropsSI 导出数据（容差体现理想气体近似）")
    func coolPropRegression() throws {
        let url = try #require(Bundle.module.url(forResource: "coolprop-air", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.coolPropVersion == "7.2.0")
        #expect(fixture.cases.count == 6)
        for row in fixture.cases {
            let air = try AirProperties.humidAir(temperatureC: row.temperatureC,
                pressureMPa: row.pressureMPa, relativeHumidity: row.relativeHumidity)
            close(air.humidityRatio, row.humidityRatio, relative: 0.01, "\(row.name) W")
            close(air.density, row.density, relative: 0.003, "\(row.name) density")
            close(air.enthalpy, row.enthalpy, relative: 0.01, "\(row.name) h")
            let dew = try #require(try AirProperties.dewPointTemperatureC(temperatureC: row.temperatureC,
                pressureMPa: row.pressureMPa, relativeHumidity: row.relativeHumidity))
            close(dew, row.dewPointC, absolute: 0.2, "\(row.name) dew point")
            let wet = try AirProperties.wetBulbTemperatureC(temperatureC: row.temperatureC,
                pressureMPa: row.pressureMPa, relativeHumidity: row.relativeHumidity)
            close(wet, row.wetBulbC, absolute: 0.3, "\(row.name) wet bulb")
            #expect(dew <= wet && wet <= row.temperatureC)
            close(try AirProperties.cpDryAir(temperatureC: row.temperatureC),
                  row.dryCp, relative: 2e-4, "\(row.name) dry cp")
            close(try AirProperties.dryAirEnthalpy(temperatureC: row.temperatureC),
                  row.dryEnthalpy, relative: 0.01, "\(row.name) dry h")
            close(try AirProperties.dryAirDensity(temperatureC: row.temperatureC, pressureMPa: row.pressureMPa),
                  row.dryDensity, relative: 0.003, "\(row.name) dry density")
        }
    }

    @Test("解析焓导数等于 cp，零点与空预器温度范围", arguments: [-39.9, 0.01, 20, 180, 399.9])
    func enthalpyDerivative(_ t: Double) throws {
        let delta = 0.001
        let derivative = try (AirProperties.dryAirEnthalpy(temperatureC: t + delta)
            - AirProperties.dryAirEnthalpy(temperatureC: t - delta)) / (2 * delta)
        close(derivative, try AirProperties.cpDryAir(temperatureC: t), relative: 1e-8)
        #expect(try AirProperties.dryAirEnthalpy(temperatureC: 0) == 0)
        #expect(try AirProperties.cpDryAir(temperatureC: 400) > 1)
    }

    @Test("干空气、饱和空气和补水焓能量平衡")
    func limitingStates() throws {
        let dry = try AirProperties.humidAir(temperatureC: 30, relativeHumidity: 0)
        #expect(dry.humidityRatio == 0)
        close(dry.density, try AirProperties.dryAirDensity(temperatureC: 30, pressureMPa: dry.pressureMPa), relative: 1e-12)
        #expect(try AirProperties.dewPointTemperatureC(temperatureC: 30, relativeHumidity: 0) == nil)
        #expect(try AirProperties.wetBulbTemperatureC(temperatureC: 30, relativeHumidity: 0) > 0)
        for t in [0.0, 30, 80] {
            close(try #require(try AirProperties.dewPointTemperatureC(temperatureC: t, relativeHumidity: 1)), t, absolute: 1e-12)
            close(try AirProperties.wetBulbTemperatureC(temperatureC: t, relativeHumidity: 1), t, absolute: 1e-12)
        }
        let air = try AirProperties.humidAir(temperatureC: 80, relativeHumidity: 0.1)
        let tw = try AirProperties.wetBulbTemperatureC(temperatureC: 80, relativeHumidity: 0.1)
        let sat = try AirProperties.humidAir(temperatureC: tw, relativeHumidity: 1)
        let ps = try SteamTable.saturationPressureMPa(temperatureC: tw)
        let p0 = try SteamTable.saturationPressureMPa(temperatureC: 0)
        let hf = try SteamTable.fromPx(pressureMPa: ps, quality: 0).enthalpy
            - SteamTable.fromPx(pressureMPa: p0, quality: 0).enthalpy
        close(sat.enthalpy, air.enthalpy + (sat.humidityRatio - air.humidityRatio) * hf, absolute: 1e-6)
        #expect(abs(sat.enthalpy - air.enthalpy) > 0.1)
    }

    @Test("热风允许饱和压力超过总压，只约束实际分压")
    func hotAir() throws {
        #expect(try SteamTable.saturationPressureMPa(temperatureC: 180) > 0.101325)
        #expect(try AirProperties.humidAir(temperatureC: 180, relativeHumidity: 0.005).density > 0)
        #expect(try AirProperties.wetBulbTemperatureC(temperatureC: 180, relativeHumidity: 0.005) < 100)
        #expect(throws: SteamError.self) {
            try AirProperties.humidAir(temperatureC: 180, relativeHumidity: 1)
        }
    }

    @Test("非法输入及液水分支范围明确失败")
    func invalidInputs() {
        for t in [-100.01, 200.01, Double.nan, .infinity, -.infinity] {
            #expect(throws: SteamError.self) { try AirProperties.humidAir(temperatureC: t, relativeHumidity: 0.5) }
        }
        for t in [-40.01, 400.01, Double.nan, .infinity] {
            #expect(throws: AirPropertiesError.self) { try AirProperties.cpDryAir(temperatureC: t) }
            #expect(throws: AirPropertiesError.self) { try AirProperties.dryAirEnthalpy(temperatureC: t) }
        }
        for p in [0.0, -1, 0.009, 0.201, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try AirProperties.humidAir(temperatureC: 20, pressureMPa: p, relativeHumidity: 0.5) }
            #expect(throws: SteamError.self) { try AirProperties.dryAirDensity(temperatureC: 20, pressureMPa: p) }
        }
        for rh in [-0.1, 1.1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try AirProperties.humidAir(temperatureC: 20, relativeHumidity: rh) }
            #expect(throws: SteamError.self) { try AirProperties.dewPointTemperatureC(temperatureC: 20, relativeHumidity: rh) }
            #expect(throws: SteamError.self) { try AirProperties.wetBulbTemperatureC(temperatureC: 20, relativeHumidity: rh) }
        }
        #expect(throws: SteamError.self) { try AirProperties.dewPointTemperatureC(temperatureC: 5, relativeHumidity: 0.1) }
        #expect(throws: SteamError.self) { try AirProperties.wetBulbTemperatureC(temperatureC: 0, relativeHumidity: 0) }
    }
}

// MARK: - Psychrometric module benchmarks (kPa / RH % interface)

/// Reference values: CoolProp 7.2.0 (HAPropsSI, PropsSI "CP0MASS"), regenerated by
/// Scripts/export_psychrometric_reference.py. The engineering model is ideal-gas
/// (no enhancement factor), so humidity ratio / vapour pressure sit ~0.4% below CoolProp.
@Suite("湿空气焓湿图模块：ASHRAE / CoolProp 基准", .tags(.physics, .regression))
struct PsychrometricBenchmarkTests {
    private func close(_ actual: Double?, _ expected: Double, relative: Double = 0,
                       absolute: Double = 0, _ label: String = "",
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let value = actual ?? .nan
        #expect(value.isFinite && abs(value - expected) <= max(absolute, abs(expected) * relative),
                "\(label): actual=\(String(describing: actual)), reference=\(expected)",
                sourceLocation: sourceLocation)
    }

    @Test("标准空气 25 ℃ / 50% / 101.325 kPa")
    func standardAir() throws {
        let air = try AirProperties.humidAir(dryBulbC: 25, relativeHumidity: 50, pressureKPa: 101.325)
        // ASHRAE ideal-gas psychrometrics
        close(air.humidityRatioGPerKg, 9.88, absolute: 0.02, "d g/kg")
        close(air.enthalpy, 50.3, absolute: 0.1, "h")
        close(air.wetBulbC, 17.8, absolute: 0.1, "Twb")
        close(air.dewPointC, 13.9, absolute: 0.1, "Tdp")
        close(air.relativeHumidity, 50, absolute: 1e-12, "RH")
        close(air.humidityRatio, air.humidityRatioGPerKg / 1000, relative: 1e-15, "d kg/kg")
        // CoolProp 7.2.0 HAPropsSI (real-gas, with enhancement factor)
        close(air.humidityRatio, 0.009925739296161223, relative: 0.006, "W vs CoolProp")
        close(air.enthalpy, 50.42345039075705, relative: 0.004, "h vs CoolProp")
        close(air.wetBulbC, 17.883486810309023, absolute: 0.1, "Twb vs CoolProp")
        close(air.dewPointC, 13.866886648880438, absolute: 0.05, "Tdp vs CoolProp")
        close(air.specificVolume, 0.8577882434265997, relative: 0.001, "v vs CoolProp Vda")
        close(air.vaporPressureKPa, 1.5916634077783223, relative: 0.006, "Pw vs CoolProp")
        close(air.density, (1 + air.humidityRatio) / air.specificVolume, relative: 1e-12, "rho")
        #expect(air.pressureKPa == 101.325)
    }

    /// CoolProp 7.2.0 ideal-gas cp0 of air (Lemmon et al. 2000).
    @Test("干空气变比热 cp 对 CoolProp CP0MASS", arguments: [
        (-40.0, 1.0027460444409841), (0.0, 1.003682162442293), (25.0, 1.0046865477213758),
        (100.0, 1.0102770188853214), (200.0, 1.0244134640592912),
        (300.0, 1.0447544629400547), (400.0, 1.068266794752917),
    ])
    func dryAirSpecificHeat(_ t: Double, _ reference: Double) throws {
        close(try AirProperties.cpDryAir(temperatureC: t), reference, relative: 1.2e-4, "cp(\(t))")
    }

    @Test("空预器高温干空气 300 ℃：cp ≈ 1.045 kJ/(kg·K)")
    func airPreheaterCp() throws {
        close(try AirProperties.cpDryAir(temperatureC: 300), 1.045, absolute: 0.001, "cp(300)")
        // Analytic integral against composite Simpson quadrature of cp.
        let n = 400
        let step = 300.0 / Double(n)
        var simpson = try AirProperties.cpDryAir(temperatureC: 0) + AirProperties.cpDryAir(temperatureC: 300)
        for i in 1..<n {
            simpson += Double(i.isMultiple(of: 2) ? 2 : 4) * (try AirProperties.cpDryAir(temperatureC: Double(i) * step))
        }
        simpson *= step / 3
        close(try AirProperties.dryAirEnthalpy(temperatureC: 300), simpson, relative: 1e-10, "h(300)")
        #expect(try AirProperties.dryAirEnthalpy(temperatureC: -40) < 0)
        // Ideal gas at 101.325 kPa; CoolProp PropsSI("D") = 1.204575 kg/m³ at 20 ℃.
        close(try AirProperties.dryAirDensity(temperatureC: 20, pressureKPa: 101.325), 1.204575, relative: 0.003, "rho(20)")
        close(try AirProperties.dryAirDensity(temperatureC: 300, pressureKPa: 101.325),
              try AirProperties.dryAirDensity(temperatureC: 300, pressureMPa: 0.101325), relative: 1e-12, "kPa vs MPa")
    }

    @Test("(T_db, RH) → (T_db, T_wb) / (T_db, T_dp) 往返一致", arguments: [
        (25.0, 50.0, 101.325), (35.0, 60.0, 101.325), (5.0, 80.0, 101.325), (60.0, 90.0, 101.325),
        (15.0, 60.0, 70.0), (120.0, 5.0, 101.325), (2.0, 30.0, 101.325),
        (-10.0, 70.0, 70.0), (-20.0, 50.0, 101.325), (30.0, 100.0, 101.325),
    ])
    func roundTrip(_ t: Double, _ rh: Double, _ p: Double) throws {
        let base = try AirProperties.humidAir(dryBulbC: t, relativeHumidity: rh, pressureKPa: p)
        let fromWet = try AirProperties.humidAir(dryBulbC: t, wetBulbC: base.wetBulbC, pressureKPa: p)
        close(fromWet.relativeHumidity, rh, absolute: 1e-5, "RH via Twb")
        close(fromWet.humidityRatio, base.humidityRatio, relative: 1e-6, absolute: 1e-10, "d via Twb")
        close(fromWet.enthalpy, base.enthalpy, absolute: 1e-5, "h via Twb")
        close(fromWet.dewPointC, try #require(base.dewPointC), absolute: 1e-5, "Tdp via Twb")

        let dew = try #require(base.dewPointC)
        let fromDew = try AirProperties.humidAir(dryBulbC: t, dewPointC: dew, pressureKPa: p)
        close(fromDew.relativeHumidity, rh, absolute: 1e-6, "RH via Tdp")
        close(fromDew.wetBulbC, base.wetBulbC, absolute: 1e-6, "Twb via Tdp")
        #expect(base.dewPointC! <= base.wetBulbC + 1e-9 && base.wetBulbC <= t + 1e-9)
    }

    @Test("干湿球计反算对 CoolProp HAPropsSI(T, B)", arguments: [
        (25.0, 17.8, 0.009822696111565632, 49.48899990869137, 13.708921793515458),
        (35.0, 25.0, 0.015924623518064496, 44.735413039709043, 21.201204021086994),
        (5.0, 2.0, 0.003165227762748139, 58.55983145929091, -2.15812250410994),
        (60.0, 40.0, 0.04012478089753958, 30.609080517256987, 36.498588294315425),
    ])
    func psychrometer(_ t: Double, _ twb: Double, _ w: Double, _ rh: Double, _ dew: Double) throws {
        let air = try AirProperties.humidAir(dryBulbC: t, wetBulbC: twb)
        close(air.humidityRatio, w, relative: 0.012, "W")
        close(air.relativeHumidity, rh, absolute: 0.5, "RH")
        close(air.dewPointC, dew, absolute: 0.15, "Tdp")
        #expect(air.wetBulbC == twb)
    }

    @Test("露点反算对 CoolProp HAPropsSI(T, D)", arguments: [
        (25.0, 13.9, 0.009947462185186983, 50.1077044208675, 17.90105076328672),
        (30.0, 20.0, 0.014760495260628845, 55.06907675835718, 22.933764043487486),
    ])
    func dewPointMode(_ t: Double, _ dew: Double, _ w: Double, _ rh: Double, _ twb: Double) throws {
        let air = try AirProperties.humidAir(dryBulbC: t, dewPointC: dew)
        close(air.humidityRatio, w, relative: 0.006, "W")
        close(air.relativeHumidity, rh, absolute: 0.3, "RH")
        close(air.wetBulbC, twb, absolute: 0.1, "Twb")
        #expect(air.dewPointC == dew)
    }

    @Test("绝干空气与 Codable 往返")
    func dryAirAndCodable() throws {
        let dry = try AirProperties.humidAir(dryBulbC: 30, relativeHumidity: 0)
        #expect(dry.humidityRatio == 0 && dry.vaporPressureKPa == 0 && dry.dewPointC == nil)
        close(dry.density, try AirProperties.dryAirDensity(temperatureC: 30, pressureKPa: 101.325), relative: 1e-12, "rho dry")
        let fromWet = try AirProperties.humidAir(dryBulbC: 30, wetBulbC: dry.wetBulbC)
        close(fromWet.humidityRatio, 0, absolute: 1e-10, "d at dry wet bulb")

        let air = try AirProperties.humidAir(dryBulbC: 25, relativeHumidity: 50)
        let decoded = try JSONDecoder().decode(HumidAirState.self, from: JSONEncoder().encode(air))
        #expect(decoded == air)
    }

    @Test("非法输入抛出类型化 AirPropertiesError")
    func invalidInputs() throws {
        #expect(throws: AirPropertiesError.wetBulbAboveDryBulb(wetBulbC: 26, dryBulbC: 25)) {
            try AirProperties.humidAir(dryBulbC: 25, wetBulbC: 26)
        }
        #expect(throws: AirPropertiesError.dewPointAboveDryBulb(dewPointC: 25.5, dryBulbC: 25)) {
            try AirProperties.humidAir(dryBulbC: 25, dewPointC: 25.5)
        }
        for rh in [-0.1, 100.1, Double.nan, .infinity] {
            #expect(throws: AirPropertiesError.self) { try AirProperties.humidAir(dryBulbC: 25, relativeHumidity: rh) }
        }
        #expect(throws: AirPropertiesError.relativeHumidityOutOfRange(percent: 120)) {
            try AirProperties.humidAir(dryBulbC: 25, relativeHumidity: 120)
        }
        for p in [0.0, -5] {
            #expect(throws: AirPropertiesError.nonPositivePressure(kPa: p)) {
                try AirProperties.humidAir(dryBulbC: 25, relativeHumidity: 50, pressureKPa: p)
            }
            #expect(throws: AirPropertiesError.nonPositivePressure(kPa: p)) {
                try AirProperties.humidAir(dryBulbC: 25, wetBulbC: 20, pressureKPa: p)
            }
            #expect(throws: AirPropertiesError.nonPositivePressure(kPa: p)) {
                try AirProperties.dryAirDensity(temperatureC: 25, pressureKPa: p)
            }
        }
        for p in [5.0, 250, Double.nan, .infinity] {
            #expect(throws: AirPropertiesError.self) {
                try AirProperties.humidAir(dryBulbC: 25, dewPointC: 10, pressureKPa: p)
            }
        }
        for t in [-100.01, 200.01, Double.nan] {
            #expect(throws: AirPropertiesError.self) { try AirProperties.humidAir(dryBulbC: t, relativeHumidity: 50) }
        }

        // 25 ℃ bone-dry air: CoolProp HAPropsSI(B, R=0) = 8.2431 ℃; 0 ℃ would need negative humidity.
        let tooLow = #expect(throws: AirPropertiesError.self) {
            try AirProperties.humidAir(dryBulbC: 25, wetBulbC: 0)
        }
        guard case .wetBulbBelowDryAirLimit(let wet, let limit)? = tooLow else {
            Issue.record("unexpected error \(String(describing: tooLow))")
            return
        }
        #expect(wet == 0)
        close(limit, 8.243148034809622, absolute: 0.1, "dry-air wet bulb limit")

        // Saturation pressure at 120 ℃ (~198.7 kPa) exceeds the 101.325 kPa total pressure.
        let saturated = #expect(throws: AirPropertiesError.self) {
            try AirProperties.humidAir(dryBulbC: 120, relativeHumidity: 100)
        }
        guard case .vaporPressureExceedsTotal? = saturated else {
            Issue.record("unexpected error \(String(describing: saturated))")
            return
        }
        #expect(saturated?.errorDescription?.isEmpty == false)
    }
}

// MARK: - Named constructors, DryAirState and anchor values

@Suite("湿空气命名构造、干空气状态与锚点", .tags(.physics, .regression))
struct AirPropertiesAnchorTests {
    private func close(_ actual: Double?, _ expected: Double, absolute: Double, _ label: String,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let value = actual ?? .nan
        #expect(value.isFinite && abs(value - expected) <= absolute,
                "\(label): actual=\(String(describing: actual)), reference=\(expected)",
                sourceLocation: sourceLocation)
    }

    @Test("标准环境空气 25 ℃ / 50% / 101.325 kPa 全字段")
    func standardAmbient() throws {
        let air = try HumidAirState.fromDryBulbAndRelativeHumidity(dryBulbC: 25, relativeHumidity: 50, pressureKPa: 101.325)
        close(air.saturationVaporPressureKPa, 3.169, absolute: 0.005, "Pws")
        close(air.vaporPressureKPa, air.saturationVaporPressureKPa / 2, absolute: 1e-12, "Pw")
        close(air.humidityRatioGPerKg, 9.88, absolute: 0.02, "d")
        close(air.humidityRatioKgPerKg, 0.00988, absolute: 0.00002, "d kg/kg")
        close(air.enthalpy, 50.3, absolute: 0.1, "h")
        close(air.dewPointC, 13.9, absolute: 0.1, "Tdp")
        #expect((17.75...17.95).contains(air.wetBulbC), "Twb=\(air.wetBulbC)")
        close(air.specificVolume, 0.858, absolute: 0.001, "v")
        close(air.density, 1.177, absolute: 0.002, "rho")
        close(air.dryAirCp, 1.005, absolute: 0.004, "dry-air cp at 25 ℃")
    }

    @Test("干空气 cp 锚点 ±0.004 kJ/(kg·K)", arguments: [
        (0.0, 1.006), (100.0, 1.011), (200.0, 1.025), (300.0, 1.045), (400.0, 1.069),
    ])
    func cpAnchors(_ t: Double, _ expected: Double) throws {
        close(try AirProperties.cpDryAir(temperatureC: t), expected, absolute: 0.004, "cp(\(t))")
    }

    @Test("干空气焓零点与 300 ℃，DryAirState 一致")
    func dryAirState() throws {
        #expect(try AirProperties.dryAirEnthalpy(temperatureC: 0) == 0)
        close(try AirProperties.dryAirEnthalpy(temperatureC: 300), 306, absolute: 2, "h(300)")

        let hot = try DryAirState(temperatureC: 300, pressureKPa: 101.325)
        #expect(hot.cp == (try AirProperties.cpDryAir(temperatureC: 300)))
        #expect(hot.enthalpy == (try AirProperties.dryAirEnthalpy(temperatureC: 300)))
        close(hot.density, 101.325 / (0.287042 * 573.15), absolute: 1e-12, "rho(300)")
        close(hot.specificVolume * hot.density, 1, absolute: 1e-12, "v·rho")
        let decoded = try JSONDecoder().decode(DryAirState.self, from: JSONEncoder().encode(hot))
        #expect(decoded == hot)

        #expect(throws: AirPropertiesError.self) { try DryAirState(temperatureC: 450) }
        #expect(throws: AirPropertiesError.nonPositivePressure(kPa: 0)) {
            try DryAirState(temperatureC: 20, pressureKPa: 0)
        }
    }

    @Test("三种命名构造互相往返，湿球落在 [露点, 干球]", arguments: [
        (25.0, 50.0), (32.0, 75.0), (40.0, 30.0), (10.0, 95.0), (45.0, 20.0), (2.0, 30.0), (-15.0, 60.0),
    ])
    func namedConstructorsRoundTrip(_ t: Double, _ rh: Double) throws {
        let base = try HumidAirState.fromDryBulbAndRelativeHumidity(dryBulbC: t, relativeHumidity: rh)
        let dew = try #require(base.dewPointC)
        #expect(dew < base.wetBulbC && base.wetBulbC < t)

        let fromWet = try HumidAirState.fromDryBulbAndWetBulb(dryBulbC: t, wetBulbC: base.wetBulbC)
        close(fromWet.relativeHumidity, rh, absolute: 1e-5, "RH via Twb")
        close(fromWet.dewPointC, dew, absolute: 1e-5, "Tdp via Twb")

        let fromDew = try HumidAirState.fromDryBulbAndDewPoint(dryBulbC: t, dewPointC: dew)
        close(fromDew.relativeHumidity, rh, absolute: 1e-6, "RH via Tdp")
        close(fromDew.wetBulbC, base.wetBulbC, absolute: 1e-6, "Twb via Tdp")
        close(fromDew.enthalpy, base.enthalpy, absolute: 1e-6, "h via Tdp")
    }

    @Test("dryAirCp 超出关联式范围为 nil，命名构造错误类型")
    func boundsAndErrors() throws {
        let cold = try HumidAirState.fromDryBulbAndRelativeHumidity(dryBulbC: -60, relativeHumidity: 50)
        #expect(cold.dryAirCp == nil)
        let hot = try HumidAirState.fromDryBulbAndRelativeHumidity(dryBulbC: 150, relativeHumidity: 1)
        #expect(hot.saturationVaporPressureKPa > hot.pressureKPa && hot.dryAirCp != nil)

        #expect(throws: AirPropertiesError.wetBulbAboveDryBulb(wetBulbC: 30, dryBulbC: 25)) {
            try HumidAirState.fromDryBulbAndWetBulb(dryBulbC: 25, wetBulbC: 30)
        }
        #expect(throws: AirPropertiesError.dewPointAboveDryBulb(dewPointC: 30, dryBulbC: 25)) {
            try HumidAirState.fromDryBulbAndDewPoint(dryBulbC: 25, dewPointC: 30)
        }
        #expect(throws: AirPropertiesError.relativeHumidityOutOfRange(percent: -5)) {
            try HumidAirState.fromDryBulbAndRelativeHumidity(dryBulbC: 25, relativeHumidity: -5)
        }
        #expect(throws: AirPropertiesError.nonPositivePressure(kPa: -1)) {
            try HumidAirState.fromDryBulbAndDewPoint(dryBulbC: 25, dewPointC: 10, pressureKPa: -1)
        }
        let boiling = #expect(throws: AirPropertiesError.self) {
            try HumidAirState.fromDryBulbAndDewPoint(dryBulbC: 150, dewPointC: 120)
        }
        guard case .vaporPressureExceedsTotal? = boiling else {
            Issue.record("unexpected error \(String(describing: boiling))")
            return
        }
        #expect(boiling?.errorDescription?.isEmpty == false)
    }
}
