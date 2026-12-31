//
//  CondenserAnalyzerTests.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Testing
import Foundation
@testable import SteamKit

@Suite("CondenserAnalyzer 凝汽器端差、过冷度与冷端背压影响测试", .tags(.condenser, .regression))
struct CondenserAnalyzerTests {

    // 辅助函数：断言浮点数在容差范围内
    private func expectClose(
        _ actual: Double,
        _ expected: Double,
        relTol: Double = 1e-6,
        absTol: Double = 1e-9,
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

    // MARK: - 1. 凝汽器常规运行指标校验（端差 / 过冷度 / 温升）
    @Test("端差 TTD、过冷度与循环水温升精确公式校验")
    func verifyPerformanceMetrics() throws {
        let backPressureMPa = 0.0072 // 7.2 kPa abs
        let tw1 = 28.0
        let tw2 = 36.0
        let tCond = 38.8

        let result = try CondenserAnalyzer.analyzePerformance(
            backPressureMPa: backPressureMPa,
            coolingWaterInletTempC: tw1,
            coolingWaterOutletTempC: tw2,
            condensateTempC: tCond
        )

        let expectedTSat = try SteamTable.saturationTempC(pressureMPa: backPressureMPa)
        expectClose(result.backPressureKPa, 7.2, "背压 kPa 换算")
        expectClose(result.saturationTempC, expectedTSat, "排汽饱和温度 Tsat")
        expectClose(result.terminalTempDifferenceC, expectedTSat - tw2, "端差 TTD = Tsat - Tw2")
        expectClose(result.subcoolingC, expectedTSat - tCond, "过冷度 Δts = Tsat - Tcond")
        expectClose(result.coolingWaterTempRiseC, tw2 - tw1, "循环水温升 Δtw = Tw2 - Tw1")

        // 7.2 kPa 对应饱和温度约为 39.5 ℃，端差约 3.5 ℃，过冷度约 0.7 ℃，均在常规工程区间
        #expect(result.terminalTempDifferenceC > 0.0 && result.terminalTempDifferenceC < 10.0)
        #expect(result.subcoolingC >= 0.0 && result.subcoolingC < 5.0)
    }

    // MARK: - 2. 背压偏差对发电功率与标准煤耗影响校验
    @Test("夏季真空恶化（背压升高）：煤耗上升、出力下降与多耗煤量校验")
    func verifyBackPressureDegradation() throws {
        let actualP = 0.0072   // 7.2 kPa
        let designP = 0.0049   // 4.9 kPa
        let powerMW = 350.0
        let coalSens = 2.0     // g/(kW·h)/kPa
        let powerSens = 0.008  // 0.8%/kPa

        let impact = try CondenserAnalyzer.estimateBackPressureImpact(
            actualBackPressureMPa: actualP,
            designBackPressureMPa: designP,
            ratedPowerMW: powerMW,
            coalSensitivityGPerKWhPerKPa: coalSens,
            powerSensitivityRatioPerKPa: powerSens
        )

        let expectedDeltaKPa = 7.2 - 4.9
        let expectedCoalDelta = expectedDeltaKPa * coalSens
        let expectedPowerLoss = powerMW * (expectedDeltaKPa * powerSens)
        let expectedExtraCoal = expectedCoalDelta * powerMW // (g/kWh * MW * 1000) / 1000

        expectClose(impact.pressureDeltaKPa, expectedDeltaKPa, "背压偏差 ΔP (kPa)")
        expectClose(impact.coalRateDeltaGPerKWh, expectedCoalDelta, "煤耗变化 Δb (g/kWh)")
        expectClose(impact.powerLossMW, expectedPowerLoss, "出力损失 ΔPe (MW)")
        expectClose(impact.extraCoalKgPerH, expectedExtraCoal, "每小时多耗标准煤 (kg/h)")
        #expect(impact.coalRateDeltaGPerKWh > 0.0)
        #expect(impact.powerLossMW > 0.0)
    }

    @Test("冬季高真空（背压低于设计值）：煤耗下降、出力增加")
    func verifyBackPressureImprovement() throws {
        let impact = try CondenserAnalyzer.estimateBackPressureImpact(
            actualBackPressureMPa: 0.0035, // 3.5 kPa
            designBackPressureMPa: 0.0049, // 4.9 kPa
            ratedPowerMW: 350.0
        )

        #expect(impact.pressureDeltaKPa < 0.0)
        #expect(impact.coalRateDeltaGPerKWh < 0.0)
        #expect(impact.powerLossMW < 0.0)
        #expect(impact.extraCoalKgPerH < 0.0)
    }

    @Test("实际背压等于设计背压时各项偏差均为 0")
    func verifyZeroBackPressureDelta() throws {
        let impact = try CondenserAnalyzer.estimateBackPressureImpact(
            actualBackPressureMPa: 0.0049,
            designBackPressureMPa: 0.0049,
            ratedPowerMW: 350.0
        )

        expectClose(impact.pressureDeltaKPa, 0.0, "零背压偏差")
        expectClose(impact.coalRateDeltaGPerKWh, 0.0, "零煤耗变化")
        expectClose(impact.powerLossMW, 0.0, "零出力损失")
        expectClose(impact.extraCoalKgPerH, 0.0, "零额外煤耗")
    }

    // MARK: - 3. 边界条件与异常拦截校验
    @Test("非法背压、循水倒挂温度或非正功率抛出 outOfRange")
    func verifyInvalidInputsThrow() {
        #expect(throws: SteamError.self) {
            _ = try CondenserAnalyzer.analyzePerformance(
                backPressureMPa: 0.0,
                coolingWaterInletTempC: 20.0,
                coolingWaterOutletTempC: 28.0,
                condensateTempC: 30.0
            )
        }
        #expect(throws: SteamError.self) {
            // 循环水出口温度低于进口温度
            _ = try CondenserAnalyzer.analyzePerformance(
                backPressureMPa: 0.005,
                coolingWaterInletTempC: 30.0,
                coolingWaterOutletTempC: 25.0,
                condensateTempC: 32.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try CondenserAnalyzer.estimateBackPressureImpact(
                actualBackPressureMPa: 0.006,
                designBackPressureMPa: 0.005,
                ratedPowerMW: 0.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try CondenserAnalyzer.estimateBackPressureImpact(
                actualBackPressureMPa: 0.006,
                designBackPressureMPa: 0.005,
                ratedPowerMW: 350.0,
                coalSensitivityGPerKWhPerKPa: -1.0
            )
        }
    }

    // MARK: - 4. 多线程并发安全性校验
    @Test("多线程并发调用 CondenserAnalyzer 无数据竞争")
    func verifyConcurrencySafety() async {
        await withTaskGroup(of: Double?.self) { group in
            for pKPa in stride(from: 3.0, through: 10.0, by: 1.0) {
                group.addTask {
                    try? CondenserAnalyzer.analyzePerformance(
                        backPressureMPa: pKPa / 1000.0,
                        coolingWaterInletTempC: 20.0,
                        coolingWaterOutletTempC: 28.0,
                        condensateTempC: 30.0
                    ).terminalTempDifferenceC
                }
            }
            var count = 0
            for await ttd in group {
                #expect(ttd != nil)
                count += 1
            }
            #expect(count == 8)
        }
    }
}

extension Tag {
    @Tag static var condenser: Self
}
