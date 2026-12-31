import Foundation
import Testing
@testable import SteamKit

@Suite("冰相空气物性与 CoolProp 基准", .tags(.physics, .regression))
struct IceAirPropertiesTests {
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
        let frostPointC: Double?
        let iceBulbC: Double
        let iceTemperatureC: Double
        let iceSaturationPressureMPa: Double
        let iceEnthalpy: Double
        let dryDensity: Double
    }

    private func close(_ actual: Double, _ expected: Double, relative: Double = 0,
                       absolute: Double = 0, _ label: String = "",
                       sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * relative),
                "\(label): actual=\(actual), reference=\(expected)", sourceLocation: sourceLocation)
    }

    @Test("十二组冰面 RH、霜点、冰芯湿球独立基准")
    func coolPropRegression() throws {
        let url = try #require(Bundle.module.url(forResource: "coolprop-ice-air", withExtension: "json"))
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        #expect(fixture.coolPropVersion == "7.2.0")
        #expect(fixture.cases.count == 12)
        for row in fixture.cases {
            let air = try AirProperties.humidAir(temperatureC: row.temperatureC,
                pressureMPa: row.pressureMPa, relativeHumidity: row.relativeHumidity)
            close(air.humidityRatio, row.humidityRatio, relative: 0.02, "\(row.name) W")
            close(air.density, row.density, relative: 0.01, "\(row.name) density")
            close(air.enthalpy, row.enthalpy, relative: 0.02, absolute: 0.15, "\(row.name) h")
            close(try AirProperties.dryAirDensity(temperatureC: row.temperatureC, pressureMPa: row.pressureMPa),
                  row.dryDensity, relative: 0.01, "\(row.name) dry density")
            let frost = try AirProperties.frostPointTemperatureC(temperatureC: row.temperatureC,
                pressureMPa: row.pressureMPa, relativeHumidity: row.relativeHumidity)
            if let expected = row.frostPointC {
                close(try #require(frost), expected, absolute: 0.2, "\(row.name) frost point")
            } else {
                #expect(frost == nil)
            }
            let bulb = try AirProperties.iceBulbTemperatureC(temperatureC: row.temperatureC,
                pressureMPa: row.pressureMPa, relativeHumidity: row.relativeHumidity)
            close(bulb, row.iceBulbC, absolute: 0.15, "\(row.name) ice bulb")
            #expect(bulb <= min(0, row.temperatureC))
            if let frost { #expect(frost <= bulb + 1e-8) }
            close(try AirProperties.iceSaturationPressureMPa(temperatureC: row.iceTemperatureC),
                  row.iceSaturationPressureMPa, relative: 1e-12, "\(row.name) ice pressure")
            // Constant-cp engineering enthalpy is deliberately not the full ice Ih EOS.
            close(try AirProperties.iceEnthalpy(temperatureC: row.iceTemperatureC),
                  row.iceEnthalpy, absolute: 25, "\(row.name) approximate ice h")
        }
    }

    @Test("冰饱和端点与霜点正反闭环", arguments: [-100.0, -80, -40, -20, -0.001])
    func saturatedEndpoints(_ t: Double) throws {
        close(try #require(try AirProperties.frostPointTemperatureC(temperatureC: t, relativeHumidity: 1)),
              t, absolute: 1e-8)
        close(try AirProperties.iceBulbTemperatureC(temperatureC: t, relativeHumidity: 1), t, absolute: 1e-8)
        if t > -100 {
            let frost = try #require(try AirProperties.frostPointTemperatureC(temperatureC: t, relativeHumidity: 0.8))
            let actual = try AirProperties.iceSaturationPressureMPa(temperatureC: frost)
            let target = try AirProperties.iceSaturationPressureMPa(temperatureC: t) * 0.8
            close(actual, target, relative: 1e-8)
        }
    }

    @Test("冰芯补给焓守恒包含熔化潜热", arguments: [-40.0, -20, -5, 0, 2])
    func iceEnergyBalance(_ t: Double) throws {
        let air = try AirProperties.humidAir(temperatureC: t, relativeHumidity: 0.3)
        let bulb = try AirProperties.iceBulbTemperatureC(temperatureC: t, relativeHumidity: 0.3)
        let sat = try AirProperties.humidAir(temperatureC: bulb, relativeHumidity: 1)
        let hi = try AirProperties.iceEnthalpy(temperatureC: bulb)
        close(sat.enthalpy, air.enthalpy + (sat.humidityRatio - air.humidityRatio) * hi, absolute: 1e-7)
        #expect(hi < -333)
        #expect(sat.enthalpy < air.enthalpy)
    }

    @Test("零度附近独立液水/冰相分支，不将零下霜点标为液水露点")
    func phaseBranches() throws {
        for t in [-0.001, 0.0, 0.001] {
            #expect(try AirProperties.iceBulbTemperatureC(temperatureC: t, relativeHumidity: 0.5) < 0)
            #expect(try AirProperties.frostPointTemperatureC(temperatureC: t, relativeHumidity: 0.5) != nil)
            #expect(throws: SteamError.self) { try AirProperties.dewPointTemperatureC(temperatureC: t, relativeHumidity: 0.5) }
            #expect(throws: SteamError.self) { try AirProperties.wetBulbTemperatureC(temperatureC: t, relativeHumidity: 0.5) }
        }
        // The two wick phases can yield distinct physical roots for the same dry-bulb state.
        #expect(try AirProperties.iceBulbTemperatureC(temperatureC: 2, relativeHumidity: 0.7) < 0)
        #expect(try AirProperties.wetBulbTemperatureC(temperatureC: 2, relativeHumidity: 0.7) > 0)
        // 0 C liquid-water saturation is slightly above the ice saturation pressure at 0 C.
        #expect(throws: SteamError.self) { try AirProperties.frostPointTemperatureC(temperatureC: 0, relativeHumidity: 1) }
        #expect(throws: SteamError.self) { try AirProperties.iceBulbTemperatureC(temperatureC: 0, relativeHumidity: 1) }
        #expect(throws: SteamError.self) { try AirProperties.wetBulbTemperatureC(temperatureC: -5, relativeHumidity: 1) }
        #expect(throws: SteamError.self) { try AirProperties.dewPointTemperatureC(temperatureC: -5, relativeHumidity: 1) }
    }

    @Test("冰面饱和压力与含湿量单调性")
    func monotonicSaturation() throws {
        var previousPressure = 0.0
        var previousHumidity = 0.0
        for t in stride(from: -100.0, through: 0.0, by: 1) {
            let ps = try AirProperties.iceSaturationPressureMPa(temperatureC: t)
            let air = try AirProperties.humidAir(temperatureC: t, relativeHumidity: 1)
            #expect(ps > previousPressure)
            #expect(air.humidityRatio > previousHumidity)
            previousPressure = ps
            previousHumidity = air.humidityRatio
        }
    }

    @Test("无冰根、零湿度和非法输入")
    func invalidInputs() throws {
        #expect(try AirProperties.frostPointTemperatureC(temperatureC: -20, relativeHumidity: 0) == nil)
        #expect(try AirProperties.iceBulbTemperatureC(temperatureC: -20, relativeHumidity: 0) < -20)
        for t in [-100.01, 0.01, Double.nan, .infinity, -.infinity] {
            #expect(throws: SteamError.self) { try AirProperties.iceSaturationPressureMPa(temperatureC: t) }
            #expect(throws: SteamError.self) { try AirProperties.iceEnthalpy(temperatureC: t) }
        }
        for t in [-100.01, 200.01, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try AirProperties.frostPointTemperatureC(temperatureC: t, relativeHumidity: 0.5) }
            #expect(throws: SteamError.self) { try AirProperties.iceBulbTemperatureC(temperatureC: t, relativeHumidity: 0.5) }
        }
        for rh in [-0.1, 1.1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try AirProperties.frostPointTemperatureC(temperatureC: -20, relativeHumidity: rh) }
            #expect(throws: SteamError.self) { try AirProperties.iceBulbTemperatureC(temperatureC: -20, relativeHumidity: rh) }
        }
        for p in [0, 0.009, 0.201, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try AirProperties.frostPointTemperatureC(temperatureC: -20, pressureMPa: p, relativeHumidity: 0.5) }
            #expect(throws: SteamError.self) { try AirProperties.iceBulbTemperatureC(temperatureC: -20, pressureMPa: p, relativeHumidity: 0.5) }
        }
        for t in [-100.0, 20] {
            #expect(throws: SteamError.self) { try AirProperties.frostPointTemperatureC(temperatureC: t, relativeHumidity: 0.8) }
            #expect(throws: SteamError.self) { try AirProperties.iceBulbTemperatureC(temperatureC: t, relativeHumidity: 0.8) }
        }
    }
}
