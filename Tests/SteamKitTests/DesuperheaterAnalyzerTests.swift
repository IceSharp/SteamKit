//
//  DesuperheaterAnalyzerTests.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Testing
import Foundation
@testable import SteamKit

@Suite("DesuperheaterAnalyzer 减温减压器质量/能量守恒与火用损测试", .tags(.desuperheater, .regression))
struct DesuperheaterAnalyzerTests {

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

    // MARK: - 1. 质量守恒与能量守恒校验（正算：已知进口流量）
    @Test("已知进口流量时的质量守恒、能量守恒与喷水比例校验")
    func verifyMassAndEnergyBalanceFromInletFlow() throws {
        let inletFlowTH = 100.0
        let result = try DesuperheaterAnalyzer.analyzeFromInletFlow(
            inletPressureMPa: 3.5,
            inletTempC: 330.0,
            sprayPressureMPa: 4.0,
            sprayTempC: 105.0,
            outletPressureMPa: 1.2,
            outletTempC: 220.0,
            inletFlowTH: inletFlowTH
        )

        // 1. 质量守恒：m_out = m_in + m_w
        expectClose(
            result.outletFlowTH,
            result.inletFlowTH + result.sprayWaterFlowTH,
            "质量守恒 m_out = m_in + m_w"
        )

        // 2. 能量守恒：m_in * h_in + m_w * h_w = m_out * h_out
        let energyIn = result.inletFlowTH * result.inletSteam.enthalpy
            + result.sprayWaterFlowTH * result.sprayWater.enthalpy
        let energyOut = result.outletFlowTH * result.outletSteam.enthalpy
        expectClose(energyOut, energyIn, relTol: 1e-6, "能量守恒")

        // 3. 喷水比例定义：sprayRatio = m_w / m_in
        expectClose(
            result.sprayRatio,
            result.sprayWaterFlowTH / result.inletFlowTH,
            "喷水比例定义"
        )
        #expect(result.sprayWaterFlowTH > 0.0)
        #expect(result.outletFlowTH > inletFlowTH)
    }

    // MARK: - 2. 正反算闭环一致性校验（InletFlow <-> OutletFlow）
    @Test("正算与反算双向闭环一致性校验")
    func verifyRoundTripConsistency() throws {
        let inletFlowTH = 100.0

        let forward = try DesuperheaterAnalyzer.analyzeFromInletFlow(
            inletPressureMPa: 3.5,
            inletTempC: 330.0,
            sprayPressureMPa: 4.0,
            sprayTempC: 105.0,
            outletPressureMPa: 1.2,
            outletTempC: 220.0,
            inletFlowTH: inletFlowTH
        )

        let inverse = try DesuperheaterAnalyzer.analyzeFromOutletFlow(
            inletPressureMPa: 3.5,
            inletTempC: 330.0,
            sprayPressureMPa: 4.0,
            sprayTempC: 105.0,
            outletPressureMPa: 1.2,
            outletTempC: 220.0,
            outletFlowTH: forward.outletFlowTH
        )

        expectClose(inverse.inletFlowTH, forward.inletFlowTH, "反算进口流量闭环")
        expectClose(inverse.sprayWaterFlowTH, forward.sprayWaterFlowTH, "反算喷水流量闭环")
        expectClose(inverse.sprayRatio, forward.sprayRatio, "反算喷水比例闭环")
        expectClose(inverse.totalExergyLossKW, forward.totalExergyLossKW, "反算总火用损闭环")
        expectClose(inverse.exergyEfficiency, forward.exergyEfficiency, "反算火用效率闭环")
    }

    // MARK: - 3. 火用损联动与古依-斯托多拉定理校验
    @Test("火用损、熵产率与折算等效标准煤损联动精度校验")
    func verifyExergyLossLinkage() throws {
        let env = ExergyAnalyzer.EnvironmentState.standard
        let plantEff = 0.40

        let result = try DesuperheaterAnalyzer.analyzeFromOutletFlow(
            inletPressureMPa: 3.5,
            inletTempC: 330.0,
            sprayPressureMPa: 4.0,
            sprayTempC: 105.0,
            outletPressureMPa: 1.2,
            outletTempC: 220.0,
            outletFlowTH: 120.0,
            environment: env,
            plantEfficiency: plantEff
        )

        // 不可逆过程必有正火用损与正熵产
        #expect(result.totalExergyLossKW > 0.0)
        #expect(result.entropyGenerationKWPerK > 0.0)
        #expect(result.exergyEfficiency > 0.0 && result.exergyEfficiency < 1.0)

        // 古依-斯托多拉关系校验：I = T0 * S_gen
        expectClose(
            result.totalExergyLossKW,
            env.temperatureK * result.entropyGenerationKWPerK,
            relTol: 1e-5,
            "古依-斯托多拉 I = T0 * S_gen"
        )

        // 等效标准煤损校验
        let expectedCoalLoss = (result.totalExergyLossKW * 3600.0)
            / (DesuperheaterAnalyzer.standardCoalLHV * plantEff)
        expectClose(result.coalLossKgPerH, expectedCoalLoss, "折算等效标准煤损 (kg/h)")
    }

    // MARK: - 4. 边界条件与异常拦截校验
    @Test("零流量边界工况校验")
    func verifyZeroFlowBoundary() throws {
        let result = try DesuperheaterAnalyzer.analyzeFromInletFlow(
            inletPressureMPa: 3.5,
            inletTempC: 330.0,
            sprayPressureMPa: 4.0,
            sprayTempC: 105.0,
            outletPressureMPa: 1.2,
            outletTempC: 220.0,
            inletFlowTH: 0.0
        )

        expectClose(result.sprayWaterFlowTH, 0.0, "零流量喷水量")
        expectClose(result.outletFlowTH, 0.0, "零流量出口流量")
        expectClose(result.totalExergyLossKW, 0.0, "零流量火用损")
        expectClose(result.coalLossKgPerH, 0.0, "零流量煤损")
    }

    @Test("负流量、进口焓低于出口焓或非法效率抛出 outOfRange")
    func verifyInvalidInputsThrow() {
        #expect(throws: SteamError.self) {
            _ = try DesuperheaterAnalyzer.analyzeFromInletFlow(
                inletPressureMPa: 3.5,
                inletTempC: 330.0,
                sprayPressureMPa: 4.0,
                sprayTempC: 105.0,
                outletPressureMPa: 1.2,
                outletTempC: 220.0,
                inletFlowTH: -10.0
            )
        }
        #expect(throws: SteamError.self) {
            // 进口温度过低导致 h_in < h_out
            _ = try DesuperheaterAnalyzer.analyzeFromOutletFlow(
                inletPressureMPa: 1.2,
                inletTempC: 200.0,
                sprayPressureMPa: 4.0,
                sprayTempC: 105.0,
                outletPressureMPa: 1.2,
                outletTempC: 350.0,
                outletFlowTH: 100.0
            )
        }
        #expect(throws: SteamError.self) {
            _ = try DesuperheaterAnalyzer.analyzeFromInletFlow(
                inletPressureMPa: 3.5,
                inletTempC: 330.0,
                sprayPressureMPa: 4.0,
                sprayTempC: 105.0,
                outletPressureMPa: 1.2,
                outletTempC: 220.0,
                inletFlowTH: 100.0,
                plantEfficiency: 1.1
            )
        }
    }

    // MARK: - 5. 多线程并发安全性校验
    @Test("多线程并发调用 DesuperheaterAnalyzer 无数据竞争")
    func verifyConcurrencySafety() async {
        await withTaskGroup(of: Double?.self) { group in
            for flow in stride(from: 20.0, through: 200.0, by: 20.0) {
                group.addTask {
                    try? DesuperheaterAnalyzer.analyzeFromOutletFlow(
                        inletPressureMPa: 3.5,
                        inletTempC: 330.0,
                        sprayPressureMPa: 4.0,
                        sprayTempC: 105.0,
                        outletPressureMPa: 1.2,
                        outletTempC: 220.0,
                        outletFlowTH: flow
                    ).sprayWaterFlowTH
                }
            }
            var count = 0
            for await spray in group {
                #expect(spray != nil)
                count += 1
            }
            #expect(count == 10)
        }
    }
}

extension Tag {
    @Tag static var desuperheater: Self
}
