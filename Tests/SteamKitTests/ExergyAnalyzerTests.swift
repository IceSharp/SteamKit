//
//  ExergyAnalyzerTests.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Testing
import Foundation
@testable import SteamKit

@Suite("ExergyAnalyzer 火用计算、节流/换热火用损与并发测试", .tags(.exergy, .regression))
struct ExergyAnalyzerTests {

    // 辅助函数：断言浮点数在容差范围内
    private func expectClose(
        _ actual: Double,
        _ expected: Double,
        relTol: Double = 1e-5,
        absTol: Double = 1e-6,
        _ label: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let diff = abs(actual - expected)
        let limit = max(abs(expected) * relTol, absTol)
        #expect(
            diff <= limit,
            "\(label) 超出容差: 实际=\(actual), 期望=\(expected), 误差=\(diff)",
            sourceLocation: sourceLocation
        )
    }

    // MARK: - 1. 单点比火用校验
    @Test("环境死态自身比火用必须为 0")
    func verifyDeadStateExergyIsZero() throws {
        let env = ExergyAnalyzer.EnvironmentState.standard
        let e0 = try ExergyAnalyzer.specificExergy(
            pressureMPa: env.pressureMPa,
            temperatureC: env.temperatureC,
            environment: env
        )
        expectClose(e0, 0.0, absTol: 1e-9, "死态比火用")
    }

    @Test("过热主蒸汽物理比火用与定义式校验")
    func verifySpecificExergyDefinition() throws {
        let env = ExergyAnalyzer.EnvironmentState.standard
        let state = try SteamTable.fromPT(pressureMPa: 16.7, temperatureC: 538.0)
        let dead = try SteamTable.fromPT(pressureMPa: env.pressureMPa, temperatureC: env.temperatureC)

        let expected = (state.enthalpy - dead.enthalpy) - env.temperatureK * (state.entropy - dead.entropy)
        let actual = try ExergyAnalyzer.specificExergy(of: state, environment: env)

        expectClose(actual, expected, "主蒸汽比火用定义式")
        // 高参数主汽比火用通常在 1300 ~ 1600 kJ/kg 之间
        #expect(actual > 1300.0 && actual < 1600.0, "主蒸汽比火用超出合理工程范围: \(actual)")
    }

    // MARK: - 2. 绝热节流火用损校验（等焓、熵增、折算煤损）
    @Test("减压阀等焓节流火用损与等效煤损校验")
    func verifyThrottlingLoss() throws {
        let flowTH = 100.0
        let plantEff = 0.40
        let env = ExergyAnalyzer.EnvironmentState.standard

        let result = try ExergyAnalyzer.throttlingLoss(
            inletPressureMPa: 3.5,
            inletTempC: 330.0,
            outletPressureMPa: 1.2,
            flowTH: flowTH,
            environment: env,
            plantEfficiency: plantEff
        )

        // 1. 绝热节流保持等焓
        expectClose(result.outlet.enthalpy, result.inlet.enthalpy, relTol: 1e-5, "节流等焓 h2 = h1")
        // 2. 不可逆过程必有熵增与正火用损
        #expect(result.outlet.entropy > result.inlet.entropy)
        #expect(result.exergyLossKJPerKg > 0.0)
        #expect(result.outletExergyKJPerKg < result.inletExergyKJPerKg)
        #expect(result.exergyEfficiency > 0.0 && result.exergyEfficiency < 1.0)

        // 3. 古依-斯托多拉（Gouy-Stodola）关系校验：Δe = e1 - e2 = T0 * (s2 - s1)
        expectClose(
            result.inletExergyKJPerKg - result.outletExergyKJPerKg,
            result.exergyLossKJPerKg,
            relTol: 1e-5,
            "火用损平衡 e1 - e2 = T0*(s2-s1)"
        )

        // 4. 总火用损功率与折算煤损核对
        let massFlowKgPerS = flowTH * 1000.0 / 3600.0
        let expectedLossKW = massFlowKgPerS * result.exergyLossKJPerKg
        let expectedCoalKgPerH = (expectedLossKW * 3600.0) / (ExergyAnalyzer.standardCoalLHV * plantEff)
        expectClose(result.totalLossKW, expectedLossKW, "总火用损功率 (kW)")
        expectClose(result.coalLossKgPerH, expectedCoalKgPerH, "折算等效标准煤损 (kg/h)")
    }

    // MARK: - 3. 换热器火用损与火用效率校验
    @Test("双股流换热器火用损、火用效率与熵产率校验")
    func verifyHeatExchangerLoss() throws {
        // 模拟一台表面式加热器：热侧过热蒸汽降温放热，冷侧给水升温吸热
        let hotIn = try SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 260.0)
        let hotOut = try SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 190.0)
        let coldIn = try SteamTable.fromPT(pressureMPa: 18.0, temperatureC: 140.0)
        let coldOut = try SteamTable.fromPT(pressureMPa: 18.0, temperatureC: 170.0)

        let hotFlowTH = 120.0
        // 由能量守恒大致匹配冷侧流量，使热量交换合理
        let qHot = hotFlowTH * (hotIn.enthalpy - hotOut.enthalpy)
        let coldFlowTH = qHot / (coldOut.enthalpy - coldIn.enthalpy)

        let env = ExergyAnalyzer.EnvironmentState.standard
        let result = try ExergyAnalyzer.heatExchangerLoss(
            hotInlet: hotIn,
            hotOutlet: hotOut,
            hotFlowTH: hotFlowTH,
            coldInlet: coldIn,
            coldOutlet: coldOut,
            coldFlowTH: coldFlowTH,
            environment: env
        )

        #expect(result.hotExergyDropKW > 0.0)
        #expect(result.coldExergyGainKW > 0.0)
        #expect(result.exergyLossKW > 0.0)
        #expect(result.exergyEfficiency > 0.0 && result.exergyEfficiency < 1.0)
        expectClose(
            result.hotExergyDropKW - result.coldExergyGainKW,
            result.exergyLossKW,
            "换热火用平衡"
        )
        expectClose(
            result.exergyLossKW / env.temperatureK,
            result.entropyGenerationKWPerK,
            "熵产率 S_gen = I / T0"
        )
    }

    // MARK: - 4. 非法输入与异常拦截校验
    @Test("非法压力顺序、负流量或越界效率抛出 outOfRange")
    func verifyInvalidInputsThrow() {
        #expect(throws: SteamError.self) {
            _ = try ExergyAnalyzer.throttlingLoss(
                inletPressureMPa: 1.2,
                inletTempC: 250.0,
                outletPressureMPa: 1.5,
                flowTH: 50.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try ExergyAnalyzer.throttlingLoss(
                inletPressureMPa: 3.5,
                inletTempC: 330.0,
                outletPressureMPa: 1.2,
                flowTH: -10.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try ExergyAnalyzer.throttlingLoss(
                inletPressureMPa: 3.5,
                inletTempC: 330.0,
                outletPressureMPa: 1.2,
                flowTH: 50.0,
                plantEfficiency: 1.2
            )
        }
    }

    // MARK: - 5. 多线程并发安全性校验
    @Test("多线程并发调用 ExergyAnalyzer 无数据竞争")
    func verifyConcurrencySafety() async {
        await withTaskGroup(of: Double?.self) { group in
            for outletP in stride(from: 0.4, through: 2.0, by: 0.2) {
                group.addTask {
                    try? ExergyAnalyzer.throttlingLoss(
                        inletPressureMPa: 3.5,
                        inletTempC: 330.0,
                        outletPressureMPa: outletP,
                        flowTH: 100.0
                    ).totalLossKW
                }
            }
            var count = 0
            for await loss in group {
                #expect(loss != nil)
                count += 1
            }
            #expect(count == 9)
        }
    }
}

extension Tag {
    @Tag static var exergy: Self
}
