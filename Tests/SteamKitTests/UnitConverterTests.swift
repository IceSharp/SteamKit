//
//  SteamUnitConverterTests.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Testing
import Foundation
@testable import SteamKit

@Suite("SteamUnitConverter 工程单位双向换算测试", .tags(.units, .regression))
struct SteamUnitConverterTests {

    // 辅助函数：断言浮点数在容差范围内
    private func expectClose(
        _ actual: Double,
        _ expected: Double,
        relTol: Double = 1e-10,
        _ label: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let diff = abs(actual - expected)
        let limit = max(abs(expected) * relTol, 1e-12)
        #expect(
            diff <= limit,
            "\(label) 超出容差: 实际=\(actual), 期望=\(expected), 误差=\(diff)",
            sourceLocation: sourceLocation
        )
    }

    // MARK: - 1. 压力单位换算测试
    @Test("压力单位转 MPa(a) 基准校验")
    func pressureToMPaAbs() {
        expectClose(SteamUnitConverter.toMPaAbs(16.7, from: .mpaAbs), 16.7, "MPa(a) -> MPa(a)")
        expectClose(SteamUnitConverter.toMPaAbs(16.6, from: .mpaGauge), 16.701325, "MPa(g) -> MPa(a)")
        expectClose(SteamUnitConverter.toMPaAbs(10.0, from: .bar), 1.0, "bar -> MPa(a)")
        expectClose(SteamUnitConverter.toMPaAbs(14.503773773, from: .psi), 0.1, relTol: 1e-7, "psi -> MPa(a)")
    }

    @Test("自定义当地大气压下的表压/绝压换算")
    func pressureWithCustomAtmosphere() {
        let localAtm = 0.098 // 例如高海拔电厂大气压 0.098 MPa
        let pAbs = SteamUnitConverter.toMPaAbs(1.0, from: .mpaGauge, atmMPa: localAtm)
        expectClose(pAbs, 1.098, "自定义大气压 MPa(g) -> MPa(a)")
        let pGauge = SteamUnitConverter.fromMPaAbs(pAbs, to: .mpaGauge, atmMPa: localAtm)
        expectClose(pGauge, 1.0, "自定义大气压 MPa(a) -> MPa(g)")
    }

    @Test("压力全单位双向往返无损校验", arguments: SteamUnitConverter.PressureUnit.allCases)
    func pressureRoundTrip(_ unit: SteamUnitConverter.PressureUnit) {
        let original = 12.3456
        let mpaAbs = SteamUnitConverter.toMPaAbs(original, from: unit)
        let restored = SteamUnitConverter.fromMPaAbs(mpaAbs, to: unit)
        expectClose(restored, original, "往返校验 \(unit.rawValue)")
    }

    @Test("任意两个压力单位直接互转")
    func pressureCrossConversion() {
        let bar = SteamUnitConverter.convertPressure(16.7, from: .mpaAbs, to: .bar)
        expectClose(bar, 167.0, "16.7 MPa(a) -> bar")

        let psi = SteamUnitConverter.convertPressure(1.0, from: .bar, to: .psi)
        expectClose(psi, 14.503773773, relTol: 1e-7, "1 bar -> psi")

        let same = SteamUnitConverter.convertPressure(5.2, from: .mpaGauge, to: .mpaGauge)
        expectClose(same, 5.2, "同单位直返")
    }

    // MARK: - 2. 温度单位换算测试
    @Test("温度单位 ℃ / K 基准校验")
    func temperatureConversion() {
        expectClose(SteamUnitConverter.toCelsius(273.15, from: .kelvin), 0.0, "273.15 K -> 0 ℃")
        expectClose(SteamUnitConverter.toCelsius(647.096, from: .kelvin), 373.946, "临界温度 K -> ℃")
        expectClose(SteamUnitConverter.fromCelsius(538.0, to: .kelvin), 811.15, "538 ℃ -> K")
        expectClose(SteamUnitConverter.convertTemperature(100.0, from: .celsius, to: .kelvin), 373.15, "100 ℃ -> K")
    }

    @Test("温度全单位双向往返无损校验", arguments: SteamUnitConverter.TemperatureUnit.allCases)
    func temperatureRoundTrip(_ unit: SteamUnitConverter.TemperatureUnit) {
        let original = 538.125
        let celsius = SteamUnitConverter.toCelsius(original, from: unit)
        let restored = SteamUnitConverter.fromCelsius(celsius, to: unit)
        expectClose(restored, original, "往返校验 \(unit.rawValue)")
    }

    // MARK: - 3. 比焓 / 比能单位换算测试
    @Test("比焓 kJ/kg 与 kcal/kg 基准校验")
    func specificEnergyConversion() {
        expectClose(SteamUnitConverter.toKJPerKg(100.0, from: .kcalPerKg), 418.4, "100 kcal/kg -> kJ/kg")
        expectClose(SteamUnitConverter.fromKJPerKg(418.4, to: .kcalPerKg), 100.0, "418.4 kJ/kg -> kcal/kg")
        expectClose(
            SteamUnitConverter.convertSpecificEnergy(3397.8, from: .kjPerKg, to: .kcalPerKg),
            3397.8 / 4.184,
            "3397.8 kJ/kg -> kcal/kg"
        )
    }

    @Test("比焓全单位双向往返无损校验", arguments: SteamUnitConverter.SpecificEnergyUnit.allCases)
    func specificEnergyRoundTrip(_ unit: SteamUnitConverter.SpecificEnergyUnit) {
        let original = 2675.432
        let kj = SteamUnitConverter.toKJPerKg(original, from: unit)
        let restored = SteamUnitConverter.fromKJPerKg(kj, to: unit)
        expectClose(restored, original, "往返校验 \(unit.rawValue)")
    }

    // MARK: - 4. 并发安全性测试
    @Test("能量独立基准：IT卡、热量与电量")
    func energyReferenceValues() {
        expectClose(SteamUnitConverter.convertEnergy(1, from: .kcal, to: .mj), 0.0041868)
        expectClose(SteamUnitConverter.convertEnergy(1, from: .gcal, to: .gj), 4.1868)
        expectClose(SteamUnitConverter.convertEnergy(1, from: .kwh, to: .mj), 3.6)
        expectClose(SteamUnitConverter.convertEnergy(1, from: .mwh, to: .gj), 3.6)
        expectClose(SteamUnitConverter.convertEnergy(1, from: .gcal, to: .mwh), 1.163)
        expectClose(SteamUnitConverter.convertEnergy(1, from: .mwh, to: .kwh), 1000)
    }

    @Test("六种能量单位所有组合往返闭环", arguments: SteamUnitConverter.EnergyUnit.allCases)
    func energyRoundTrip(_ source: SteamUnitConverter.EnergyUnit) {
        for target in SteamUnitConverter.EnergyUnit.allCases {
            for value in [0.0, -123.456, 1e-6, 12.3456, 1e9] {
                let result = SteamUnitConverter.convertEnergy(value, from: source, to: target)
                expectClose(SteamUnitConverter.convertEnergy(result, from: target, to: source), value)
                expectClose(SteamUnitConverter.fromMJ(SteamUnitConverter.toMJ(value, from: source), to: target), result)
            }
        }
    }

    @Test("多线程并发调用 SteamUnitConverter 无数据竞争")
    func concurrencySafety() async {
        await withTaskGroup(of: Double.self) { group in
            for i in 1...10 {
                let value = Double(i)
                group.addTask {
                    let mpa = SteamUnitConverter.toMPaAbs(value, from: .mpaGauge)
                    return SteamUnitConverter.fromMPaAbs(mpa, to: .bar)
                }
            }
            var count = 0
            for await _ in group {
                count += 1
            }
            #expect(count == 10)
        }
    }
}

extension Tag {
    @Tag static var units: Self
}
