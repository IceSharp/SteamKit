//
//  TurbineAnalyzerTests.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Testing
import Foundation
@testable import SteamKit

@Suite("TurbineAnalyzer 汽轮机效率、热耗率与煤耗分析测试", .tags(.analysis, .regression))
struct TurbineAnalyzerTests {

    // 辅助函数：断言浮点数在容差范围内
    private func expectClose(
        _ actual: Double,
        _ expected: Double,
        relTol: Double = 1e-6,
        _ label: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let diff = abs(actual - expected)
        let limit = max(abs(expected) * relTol, 1e-9)
        #expect(
            diff <= limit,
            "\(label) 超出容差: 实际=\(actual), 期望=\(expected), 误差=\(diff)",
            sourceLocation: sourceLocation
        )
    }

    // MARK: - 1. 高压缸相对内效率校验
    @Test("高压缸相对内效率计算精度与热力学守恒校验")
    func verifyHPCylinderEfficiency() throws {
        let result = try TurbineAnalyzer.cylinderEfficiency(
            inletPressureMPa: 16.7,
            inletTempC: 538.0,
            exhaustPressureMPa: 3.5,
            exhaustTempC: 330.0
        )

        // 1. 等熵膨胀终点的比熵必须与进汽一致
        expectClose(result.exhaustIdeal.entropy, result.inlet.entropy, relTol: 1e-5, "等熵比熵守恒")
        // 2. 实际排汽比焓高于理想等熵排汽比焓
        #expect(result.exhaustActual.enthalpy > result.exhaustIdeal.enthalpy)
        // 3. 实际焓降 = 进汽焓 - 实际排汽焓
        expectClose(
            result.actualEnthalpyDrop,
            result.inlet.enthalpy - result.exhaustActual.enthalpy,
            "实际焓降定义"
        )
        // 4. 相对内效率 = 实际焓降 / 理想焓降
        expectClose(
            result.relativeInternalEfficiency,
            result.actualEnthalpyDrop / result.idealEnthalpyDrop,
            "相对内效率定义"
        )
        // 5. 典型工程范围校验（通常在 75% ~ 92% 之间）
        #expect(result.efficiencyPercent > 75.0 && result.efficiencyPercent < 92.0)
    }

    // MARK: - 2. 低压缸末级湿蒸汽效率校验
    @Test("低压缸末级湿蒸汽排汽相对内效率校验", arguments: [0.88, 0.91, 0.94])
    func verifyLPCylinderEfficiency(_ quality: Double) throws {
        let result = try TurbineAnalyzer.lpCylinderEfficiency(
            inletPressureMPa: 0.8,
            inletTempC: 310.0,
            exhaustPressureMPa: 0.005,
            exhaustQuality: quality
        )

        #expect(result.exhaustActual.region == .region4Mixture)
        expectClose(result.exhaustActual.quality ?? -1.0, quality, "排汽干度")
        expectClose(result.exhaustIdeal.entropy, result.inlet.entropy, relTol: 1e-5, "等熵比熵守恒")
        #expect(result.actualEnthalpyDrop > 0)
        #expect(result.idealEnthalpyDrop > 0)
    }

    // MARK: - 3. 热耗率与发电标准煤耗率校验
    @Test("再热机组热耗率与发电标准煤耗率精确公式校验")
    func verifyHeatRateAndCoalWithReheat() throws {
        let powerMW = 350.0
        let mainFlow = 1050.0
        let mainH = 3397.8
        let fwH = 1210.0
        let rhFlow = 900.0
        let hotRH = 3538.0
        let coldRH = 3052.0
        let boilerEff = 0.935
        let pipeEff = 0.99

        let result = try TurbineAnalyzer.estimateHeatRateAndCoal(
            powerMW: powerMW,
            mainSteamFlowTH: mainFlow,
            mainSteamEnthalpy: mainH,
            feedwaterEnthalpy: fwH,
            reheatSteamFlowTH: rhFlow,
            hotReheatEnthalpy: hotRH,
            coldReheatEnthalpy: coldRH,
            boilerEfficiency: boilerEff,
            pipeEfficiency: pipeEff
        )

        // 手算基准核对
        let expectedTotalHeatKJPerH =
            mainFlow * 1000.0 * (mainH - fwH) + rhFlow * 1000.0 * (hotRH - coldRH)
        let expectedHR = expectedTotalHeatKJPerH / (powerMW * 1000.0)
        let expectedThermalEff = 3600.0 / expectedHR
        let expectedCoal = (expectedHR / (TurbineAnalyzer.standardCoalLHV * boilerEff * pipeEff)) * 1000.0

        expectClose(result.heatRateKJPerKWh, expectedHR, "热耗率 HR")
        expectClose(result.thermalEfficiency, expectedThermalEff, "汽轮机绝对热效率")
        expectClose(result.coalConsumptionGPerKWh, expectedCoal, "发电标准煤耗率 b")
    }

    @Test("快捷方法由热耗率直接折算标准煤耗率")
    func verifyCoalShortcut() throws {
        let heatRate = 7800.0 // kJ/(kW·h)
        let coal = try TurbineAnalyzer.coalConsumptionGPerKWh(
            fromHeatRateKJPerKWh: heatRate,
            boilerEfficiency: 0.93,
            pipeEfficiency: 0.99
        )
        let expected = (7800.0 / (29307.6 * 0.93 * 0.99)) * 1000.0
        expectClose(coal, expected, "快捷煤耗折算")
    }

    // MARK: - 4. 边界条件与异常拦截校验
    @Test("排汽压力不低于进汽压力时抛出 outOfRange")
    func invalidPressureOrderThrows() {
        #expect(throws: SteamError.self) {
            _ = try TurbineAnalyzer.cylinderEfficiency(
                inletPressureMPa: 3.5,
                inletTempC: 330.0,
                exhaustPressureMPa: 3.5,
                exhaustTempC: 300.0
            )
        }
    }

    @Test("非法发电功率或效率参数时抛出 outOfRange")
    func invalidHeatRateInputsThrow() {
        #expect(throws: SteamError.self) {
            _ = try TurbineAnalyzer.estimateHeatRateAndCoal(
                powerMW: 0.0,
                mainSteamFlowTH: 1000.0,
                mainSteamEnthalpy: 3400.0,
                feedwaterEnthalpy: 1200.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try TurbineAnalyzer.coalConsumptionGPerKWh(
                fromHeatRateKJPerKWh: 7800.0,
                boilerEfficiency: 1.05,
                pipeEfficiency: 0.99
            )
        }
    }

    // MARK: - 5. 多线程并发安全性校验
    @Test("多线程并发调用 TurbineAnalyzer 无数据竞争")
    func verifyConcurrencySafety() async {
        await withTaskGroup(of: Double?.self) { group in
            for exhaustT in stride(from: 315.0, through: 355.0, by: 5.0) {
                group.addTask {
                    try? TurbineAnalyzer.cylinderEfficiency(
                        inletPressureMPa: 16.7,
                        inletTempC: 538.0,
                        exhaustPressureMPa: 3.5,
                        exhaustTempC: exhaustT
                    ).efficiencyPercent
                }
            }
            var count = 0
            for await eff in group {
                #expect(eff != nil)
                count += 1
            }
            #expect(count == 9)
        }
    }
}

extension Tag {
    @Tag static var analysis: Self
}
