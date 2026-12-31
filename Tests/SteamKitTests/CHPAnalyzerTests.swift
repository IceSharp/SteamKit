//
//  CHPAnalyzerTests.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Testing
import Foundation
@testable import SteamKit

@Suite("CHPAnalyzer 热电联产热量法分摊与煤耗测试", .tags(.chp, .regression))
struct CHPAnalyzerTests {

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

    // MARK: - 1. 热量法分摊核心公式校验（含供热工况）
    @Test("热量法供热比、供电煤耗与供热煤耗精确校验")
    func verifyHeatMethodAllocation() throws {
        let totalCoalTon = 3200.0
        let powerSupplyMWh = 7200.0
        let heatSupplyGJ = 10800.0
        let boilerEff = 0.932
        let pipeEff = 0.99

        let result = try CHPAnalyzer.allocateByHeatMethod(
            totalCoalTon: totalCoalTon,
            powerSupplyMWh: powerSupplyMWh,
            heatSupplyGJ: heatSupplyGJ,
            boilerEfficiency: boilerEff,
            pipeEfficiency: pipeEff
        )

        // 手算基准核对：1 MW·h = 3.6 GJ
        let powerEnergyGJ = powerSupplyMWh * 3.6
        let expectedHeatRatio = heatSupplyGJ / (heatSupplyGJ + powerEnergyGJ)
        let expectedHeatCoalTon = totalCoalTon * expectedHeatRatio
        let expectedPowerCoalTon = totalCoalTon - expectedHeatCoalTon
        let expectedPowerCoalRate = (expectedPowerCoalTon * 1_000_000.0) / (powerSupplyMWh * 1000.0)
        let expectedHeatCoalRate = (expectedHeatCoalTon * 1000.0) / heatSupplyGJ

        expectClose(result.heatRatio, expectedHeatRatio, "供热比 α")
        expectClose(result.heatCoalTon, expectedHeatCoalTon, "供热分摊煤量")
        expectClose(result.powerCoalTon, expectedPowerCoalTon, "供电分摊煤量")
        expectClose(result.powerCoalTon + result.heatCoalTon, totalCoalTon, "分摊总煤量守恒")
        expectClose(result.powerCoalGPerKWh, expectedPowerCoalRate, "供电标准煤耗率 b_e")
        expectClose(result.heatCoalKgPerGJ, expectedHeatCoalRate, "供热标准煤耗率 b_h")
        expectClose(
            result.heatAsPowerEquivalentKWh,
            heatSupplyGJ * (1000.0 / 3.6),
            "供热量折算等价电功"
        )
    }

    // MARK: - 2. 纯凝边界工况校验（heatSupplyGJ == 0）
    @Test("纯凝边界工况：供热比为 0，全部耗煤分摊至供电")
    func verifyPureCondensingBoundary() throws {
        let totalCoalTon = 2100.0
        let powerSupplyMWh = 7000.0

        let result = try CHPAnalyzer.allocateByHeatMethod(
            totalCoalTon: totalCoalTon,
            powerSupplyMWh: powerSupplyMWh,
            heatSupplyGJ: 0.0
        )

        expectClose(result.heatRatio, 0.0, "纯凝供热比")
        expectClose(result.heatCoalTon, 0.0, "纯凝供热煤量")
        expectClose(result.powerCoalTon, totalCoalTon, "纯凝供电煤量")
        expectClose(result.heatCoalKgPerGJ, 0.0, "纯凝供热煤耗率应记为 0")
        expectClose(
            result.powerCoalGPerKWh,
            (totalCoalTon * 1_000_000.0) / (powerSupplyMWh * 1000.0),
            "纯凝供电煤耗率"
        )
    }

    // MARK: - 3. 抽汽瞬时供热量与理论供热煤耗校验
    @Test("单路供热抽汽瞬时供热量计算（联动 SteamTable）")
    func verifyHeatLoadGJH() throws {
        let qGJH = try CHPAnalyzer.heatLoadGJH(
            flowTH: 180.0,
            steamPressureMPa: 1.2,
            steamTempC: 260.0,
            returnWaterTempC: 25.0
        )
        #expect(qGJH > 400.0 && qGJH < 600.0, "180 t/h 工业抽汽供热量超出合理工程范围: \(qGJH)")

        let zeroFlow = try CHPAnalyzer.heatLoadGJH(
            flowTH: 0.0,
            steamPressureMPa: 1.2,
            steamTempC: 260.0
        )
        expectClose(zeroFlow, 0.0, "零流量供热量应为 0")
    }

    @Test("理论供热标准煤耗率快捷公式校验")
    func verifyTheoreticalHeatCoal() throws {
        let boilerEff = 0.93
        let pipeEff = 0.99
        let bh = try CHPAnalyzer.theoreticalHeatCoalKgPerGJ(
            boilerEfficiency: boilerEff,
            pipeEfficiency: pipeEff
        )
        let expected = 1_000_000.0 / (CHPAnalyzer.standardCoalLHV * boilerEff * pipeEff)
        expectClose(bh, expected, "理论供热标准煤耗率")
    }

    // MARK: - 4. 非法输入与异常拦截校验
    @Test("非法煤量、电量、供热量或效率参数时抛出 outOfRange")
    func verifyInvalidInputsThrow() {
        #expect(throws: SteamError.self) {
            _ = try CHPAnalyzer.allocateByHeatMethod(
                totalCoalTon: 0.0,
                powerSupplyMWh: 5000.0,
                heatSupplyGJ: 1000.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try CHPAnalyzer.allocateByHeatMethod(
                totalCoalTon: 2000.0,
                powerSupplyMWh: -100.0,
                heatSupplyGJ: 1000.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try CHPAnalyzer.allocateByHeatMethod(
                totalCoalTon: 2000.0,
                powerSupplyMWh: 5000.0,
                heatSupplyGJ: -50.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try CHPAnalyzer.theoreticalHeatCoalKgPerGJ(
                boilerEfficiency: 1.02,
                pipeEfficiency: 0.99
            )
        }
    }

    // MARK: - 5. 多线程并发安全性校验
    @Test("多线程并发调用 CHPAnalyzer 无数据竞争")
    func verifyConcurrencySafety() async {
        await withTaskGroup(of: Double?.self) { group in
            for heat in stride(from: 0.0, through: 18000.0, by: 2000.0) {
                group.addTask {
                    try? CHPAnalyzer.allocateByHeatMethod(
                        totalCoalTon: 3000.0,
                        powerSupplyMWh: 7000.0,
                        heatSupplyGJ: heat
                    ).heatRatio
                }
            }
            var count = 0
            for await ratio in group {
                #expect(ratio != nil)
                count += 1
            }
            #expect(count == 10)
        }
    }
}

extension Tag {
    @Tag static var chp: Self
}
