//
//  TurbineAndDesuperheaterTests.swift
//  SteamKit
//
//  汽缸效率诊断与减温减压诊断：数值合理性、守恒、往返与异常触发。
//

import Testing
import Foundation
@testable import SteamKit

private func codes(_ findings: [DiagnosticFinding]) -> [String] { findings.map(\.id) }

// MARK: - Shared model

@Suite("DiagnosticFinding 共享诊断模型", .tags(.diagnostics))
struct DiagnosticFindingTests {
    @Test("overallSeverity 取最高级别，空数组为正常")
    func overallSeverity() {
        #expect([DiagnosticFinding]().overallSeverity == .normal)
        let findings: [DiagnosticFinding] = [
            .init(id: "A", severity: .warning, title: "a", detail: "a"),
            .init(id: "B", severity: .critical, title: "b", detail: "b", likelyCause: "c"),
            .init(id: "C", severity: .normal, title: "c", detail: "c"),
        ]
        #expect(findings.overallSeverity == .critical)
        #expect(findings.worstSeverity == .critical)
        #expect(DiagnosticSeverity.normal < .warning && DiagnosticSeverity.warning < .critical)
    }

    @Test("Codable 往返且 code 与 id 一致")
    func codableRoundTrip() throws {
        let finding = DiagnosticFinding(code: "X_Y", severity: .warning, title: "t", detail: "d", likelyCause: "c")
        #expect(finding.id == "X_Y" && finding.code == "X_Y")
        let decoded = try JSONDecoder().decode(DiagnosticFinding.self, from: JSONEncoder().encode(finding))
        #expect(decoded == finding)
    }
}

// MARK: - Turbine cylinder

@Suite("TurbineCylinderAnalyzer 汽缸相对内效率诊断", .tags(.diagnostics, .analysis))
struct TurbineCylinderAnalyzerTests {

    private func hpInput(
        exhaustTemperatureC: Double = 325,
        massFlow: Double? = 360
    ) -> TurbineCylinderInput {
        TurbineCylinderInput(
            inletPressureMPa: 16.7, inletTemperatureC: 538,
            exhaustPressureMPa: 3.6, exhaust: .pressureTemperature(temperatureC: exhaustTemperatureC),
            massFlowTPerHour: massFlow, preset: .hp
        )
    }

    @Test("高压缸 16.7 MPa/538 ℃ → 3.6 MPa/325 ℃，360 t/h")
    func hpSanityPoint() throws {
        let r = try TurbineCylinderAnalyzer.analyze(hpInput())

        #expect(r.actualEnthalpyDropKJPerKg > 0)
        #expect(r.isentropicEnthalpyDropKJPerKg > r.actualEnthalpyDropKJPerKg)
        #expect((78.0...90.0).contains(r.relativeInternalEfficiencyPercent))
        #expect(r.entropyIncreaseKJPerKgK > 0)
        #expect(r.actualExhaustState.entropy > r.inletState.entropy)

        let power = try #require(r.internalPowerMW)
        #expect(abs(power - 360 * r.actualEnthalpyDropKJPerKg / 3600) < 1e-12)
        let steamRate = try #require(r.steamRateKgPerKWh)
        #expect(abs(steamRate - 3600 / r.actualEnthalpyDropKJPerKg) < 1e-12)

        let tSat = try SteamTable.saturationTempC(pressureMPa: 3.6)
        #expect(abs(try #require(r.exhaustSuperheatC) - (325 - tSat)) < 1e-9)
        #expect(r.exhaustQuality == nil)
        #expect(codes(r.findings) == ["WITHIN_TYPICAL_BAND"])
        #expect(r.overallSeverity == .normal)

        // 核心指标与 SteamTable 直接计算一致（未复制 IF97 公式）。
        let h1 = try SteamTable.fromPT(pressureMPa: 16.7, temperatureC: 538)
        let h2s = try SteamTable.fromPS(pressureMPa: 3.6, entropy: h1.entropy)
        #expect(abs(r.isentropicEnthalpyDropKJPerKg - (h1.enthalpy - h2s.enthalpy)) < 1e-9)
    }

    @Test("无流量时不输出功率与汽耗率")
    func withoutMassFlow() throws {
        let r = try TurbineCylinderAnalyzer.analyze(hpInput(massFlow: nil))
        #expect(r.internalPowerMW == nil && r.steamRateKgPerKWh == nil)
        let zero = try TurbineCylinderAnalyzer.analyze(hpInput(massFlow: 0))
        #expect(zero.internalPowerMW == nil)
    }

    @Test("P-h 排汽方式与 P-T 方式结果一致")
    func enthalpyModeMatchesTemperatureMode() throws {
        let pt = try TurbineCylinderAnalyzer.analyze(hpInput())
        var input = hpInput()
        input.exhaust = .pressureEnthalpy(enthalpyKJPerKg: pt.actualExhaustState.enthalpy)
        let ph = try TurbineCylinderAnalyzer.analyze(input)
        #expect(abs(ph.relativeInternalEfficiencyPercent - pt.relativeInternalEfficiencyPercent) < 1e-6)
        #expect(abs(ph.actualExhaustState.temperatureC - 325) < 1e-4)
    }

    @Test("湿蒸汽 P-x 排汽：0.8 MPa/260 ℃ → 0.005 MPa，x = 0.90 / 0.85")
    func wetSteamQualityMode() throws {
        func input(_ x: Double) -> TurbineCylinderInput {
            TurbineCylinderInput(
                inletPressureMPa: 0.8, inletTemperatureC: 260,
                exhaustPressureMPa: 0.005, exhaust: .pressureQuality(quality: x), preset: .lp
            )
        }
        let r = try TurbineCylinderAnalyzer.analyze(input(0.90))
        let expectedH2 = try SteamTable.fromPx(pressureMPa: 0.005, quality: 0.90).enthalpy
        #expect(abs(r.actualExhaustState.enthalpy - expectedH2) < 1e-9)
        #expect(r.exhaustQuality == 0.90)
        let x2s = try #require(r.isentropicExhaustQuality)
        #expect(x2s > 0 && x2s < 0.90)
        #expect(r.exhaustSuperheatC == nil)
        let eta = r.actualEnthalpyDropKJPerKg / r.isentropicEnthalpyDropKJPerKg * 100
        #expect(abs(r.relativeInternalEfficiencyPercent - eta) < 1e-12)
        #expect((70.0...91.0).contains(r.relativeInternalEfficiencyPercent))
        #expect(!codes(r.findings).contains("EXHAUST_WETNESS_RISK"))

        let wet = try TurbineCylinderAnalyzer.analyze(input(0.85))
        let finding = try #require(wet.findings.first { $0.id == "EXHAUST_WETNESS_RISK" })
        #expect(finding.severity == .warning)
        #expect(finding.detail.contains("0.850"))
    }

    @Test("干度越界抛出 qualityOutOfRange")
    func qualityOutOfRange() {
        let input = TurbineCylinderInput(
            inletPressureMPa: 0.8, inletTemperatureC: 260,
            exhaustPressureMPa: 0.005, exhaust: .pressureQuality(quality: 1.2), preset: .lp
        )
        #expect(throws: TurbineDiagnosticError.qualityOutOfRange(1.2)) {
            try TurbineCylinderAnalyzer.analyze(input)
        }
    }

    @Test("排汽温度过低 → η > 100%，判为严重并伴随熵减")
    func efficiencyOver100() throws {
        let r = try TurbineCylinderAnalyzer.analyze(hpInput(exhaustTemperatureC: 270))
        #expect(r.relativeInternalEfficiencyPercent > 100)
        let finding = try #require(r.findings.first { $0.id == "EFFICIENCY_OVER_100" })
        #expect(finding.severity == .critical)
        #expect(finding.likelyCause != nil)
        #expect(codes(r.findings).contains("ENTROPY_DECREASE"))
        #expect(!codes(r.findings).contains("WITHIN_TYPICAL_BAND"))
        #expect(r.overallSeverity == .critical)
    }

    @Test("表压误设为绝压时，基准互换提示回到合理效率")
    func basisFlipHint() throws {
        // 真实工况（绝压）：1.0 MPa/300 ℃ → 0.2 MPa，η = 85%。
        let h1 = try SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 300)
        let h2s = try SteamTable.fromPS(pressureMPa: 0.2, entropy: h1.entropy).enthalpy
        let h2 = h1.enthalpy - 0.85 * (h1.enthalpy - h2s)
        // 用户误将绝压读数标为表压。
        let input = TurbineCylinderInput(
            inletPressureMPa: 1.0, inletTemperatureC: 300,
            exhaustPressureMPa: 0.2, exhaust: .pressureEnthalpy(enthalpyKJPerKg: h2),
            pressureBasis: .gauge, preset: .backPressure
        )
        let r = try TurbineCylinderAnalyzer.analyze(input)
        #expect(r.relativeInternalEfficiencyPercent > 100)
        let finding = try #require(r.findings.first { $0.id == "EFFICIENCY_OVER_100" })
        #expect(finding.likelyCause?.contains("绝压") == true)
        #expect(finding.likelyCause?.contains("85.00") == true)
    }

    @Test("表压 16.6 MPa(g) 与绝压 16.701325 MPa(a) 结果一致")
    func gaugeMatchesAbsolute() throws {
        let absolute = try TurbineCylinderAnalyzer.analyze(TurbineCylinderInput(
            inletPressureMPa: 16.701325, inletTemperatureC: 538,
            exhaustPressureMPa: 3.6, exhaust: .pressureTemperature(temperatureC: 325)
        ))
        let gauge = try TurbineCylinderAnalyzer.analyze(TurbineCylinderInput(
            inletPressureMPa: 16.6, inletTemperatureC: 538,
            exhaustPressureMPa: 3.498675, exhaust: .pressureTemperature(temperatureC: 325),
            pressureBasis: .gauge
        ))
        #expect(abs(gauge.inletAbsolutePressureMPa - 16.701325) < 1e-12)
        #expect(abs(gauge.exhaustAbsolutePressureMPa - 3.6) < 1e-12)
        #expect(abs(gauge.relativeInternalEfficiencyPercent - absolute.relativeInternalEfficiencyPercent) < 1e-9)
        #expect(abs(gauge.actualEnthalpyDropKJPerKg - absolute.actualEnthalpyDropKJPerKg) < 1e-9)

        // 当地大气压参与换算：95 kPa 高原。
        let plateau = try TurbineCylinderAnalyzer.analyze(TurbineCylinderInput(
            inletPressureMPa: 16.6, inletTemperatureC: 538,
            exhaustPressureMPa: 3.5, exhaust: .pressureTemperature(temperatureC: 325),
            pressureBasis: .gauge, atmosphericPressurePa: 95_000
        ))
        #expect(abs(plateau.inletAbsolutePressureMPa - 16.695) < 1e-12)
        #expect(abs(plateau.exhaustAbsolutePressureMPa - 3.595) < 1e-12)
    }

    @Test("排汽压力不低于进汽压力时抛出")
    func exhaustNotBelowInlet() {
        for p2 in [16.7, 18.0] {
            let input = TurbineCylinderInput(
                inletPressureMPa: 16.7, inletTemperatureC: 538,
                exhaustPressureMPa: p2, exhaust: .pressureTemperature(temperatureC: 540)
            )
            #expect(throws: TurbineDiagnosticError.exhaustPressureNotBelowInlet(inletAbsMPa: 16.7, exhaustAbsMPa: p2)) {
                try TurbineCylinderAnalyzer.analyze(input)
            }
        }
    }

    @Test("P-T 排汽接近或低于饱和温度时拒绝给出过热焓值")
    func saturatedTemperatureExhaust() throws {
        let tSat = try SteamTable.saturationTempC(pressureMPa: 3.6)
        for t2 in [tSat + 0.2, tSat - 5] {
            do {
                _ = try TurbineCylinderAnalyzer.analyze(hpInput(exhaustTemperatureC: t2))
                Issue.record("应抛出 outletSaturatedOrWet")
            } catch let error as TurbineDiagnosticError {
                #expect(error.code == "OUTLET_SATURATED_OR_WET")
                #expect(error.errorDescription?.contains("P-x") == true)
            }
        }
    }

    @Test("无效输入：非有限值、非正绝压、超出 IF97")
    func invalidInputs() {
        var nan = hpInput(); nan.inletTemperatureC = .nan
        #expect(throws: TurbineDiagnosticError.nonFiniteInput(field: "进汽温度")) {
            try TurbineCylinderAnalyzer.analyze(nan)
        }
        var vacuum = hpInput(); vacuum.pressureBasis = .gauge; vacuum.exhaustPressureMPa = -0.2
        #expect(throws: TurbineDiagnosticError.self) { try TurbineCylinderAnalyzer.analyze(vacuum) }
        var tooHot = hpInput(); tooHot.inletTemperatureC = 2500
        do {
            _ = try TurbineCylinderAnalyzer.analyze(tooHot)
            Issue.record("应抛出 propertyLookup")
        } catch let error as TurbineDiagnosticError {
            #expect(error.code == "PROPERTY_LOOKUP")
        } catch {
            Issue.record("错误类型不符：\(error)")
        }
    }

    @Test("效率偏低、偏高与进汽低过热度")
    func bandWarnings() throws {
        // 排汽温度偏高 → 效率偏低。
        let low = try TurbineCylinderAnalyzer.analyze(hpInput(exhaustTemperatureC: 380))
        #expect(low.relativeInternalEfficiencyPercent < CylinderPreset.hp.cautionLowPercent)
        #expect(low.findings.first { $0.id == "EFFICIENCY_LOW" }?.severity == .warning)

        // 由效率反求排汽焓：95% → 高于 HP 注意上限 93%。
        let base = try TurbineCylinderAnalyzer.analyze(hpInput())
        let h2 = base.inletState.enthalpy - 0.95 * base.isentropicEnthalpyDropKJPerKg
        var high = hpInput(); high.exhaust = .pressureEnthalpy(enthalpyKJPerKg: h2)
        let highResult = try TurbineCylinderAnalyzer.analyze(high)
        #expect(abs(highResult.relativeInternalEfficiencyPercent - 95) < 1e-6)
        #expect(codes(highResult.findings) == ["EFFICIENCY_UNUSUALLY_HIGH"])

        // 进汽过热度 < 10 ℃。
        let tSat1 = try SteamTable.saturationTempC(pressureMPa: 1.0)
        let lowSH = try TurbineCylinderAnalyzer.analyze(TurbineCylinderInput(
            inletPressureMPa: 1.0, inletTemperatureC: tSat1 + 5,
            exhaustPressureMPa: 0.1, exhaust: .pressureQuality(quality: 0.92), preset: .general
        ))
        #expect(lowSH.findings.first { $0.id == "INLET_LOW_SUPERHEAT" }?.severity == .warning)
    }

    @Test("实际焓降为负 → NEGATIVE_ENTHALPY_DROP，且不重复报效率偏低")
    func negativeEnthalpyDrop() throws {
        var input = hpInput()
        input.exhaust = .pressureEnthalpy(enthalpyKJPerKg: 3500)
        let r = try TurbineCylinderAnalyzer.analyze(input)
        #expect(r.actualEnthalpyDropKJPerKg < 0)
        #expect(r.findings.first { $0.id == "NEGATIVE_ENTHALPY_DROP" }?.severity == .critical)
        #expect(!codes(r.findings).contains("EFFICIENCY_LOW"))
        #expect(r.steamRateKgPerKWh == nil)
    }

    @Test("旧输入 JSON 解码不变（共享 pressureBasis）")
    func legacyInputJSON() throws {
        let json = """
        {"inletPressureMPa":16.6,"inletTemperatureC":538,"exhaustPressureMPa":3.498675,
         "exhaust":{"pressureTemperature":{"temperatureC":325}},
         "pressureBasis":"gauge","atmosphericPressurePa":101325,"massFlowTPerHour":360,"preset":"hp"}
        """
        let input = try JSONDecoder().decode(TurbineCylinderInput.self, from: Data(json.utf8))
        #expect(input == TurbineCylinderInput(
            inletPressureMPa: 16.6, inletTemperatureC: 538,
            exhaustPressureMPa: 3.498675, exhaust: .pressureTemperature(temperatureC: 325),
            pressureBasis: .gauge, massFlowTPerHour: 360, preset: .hp
        ))
        let quality = try JSONDecoder().decode(ExhaustSpecification.self,
                                               from: Data(#"{"pressureQuality":{"quality":0.9}}"#.utf8))
        #expect(quality == .pressureQuality(quality: 0.9))
    }

    @Test("旧入口仍保留整体翻转提示与原派生输出")
    func legacyHintAndDerivedOutputs() throws {
        let r = try TurbineCylinderAnalyzer.analyze(hpInput(exhaustTemperatureC: 285))
        let finding = try #require(r.findings.first { $0.id == "EFFICIENCY_OVER_100" })
        #expect(finding.likelyCause?.contains("基准混用") == true)
        // 旧接口：正流量时输出内功率（含负焓降时的负值），汽耗率仅在正焓降时给出。
        var heating = hpInput()
        heating.exhaust = .pressureEnthalpy(enthalpyKJPerKg: 3500)
        let h = try TurbineCylinderAnalyzer.analyze(heating)
        #expect(try #require(h.internalPowerMW) < 0)
        #expect(h.steamRateKgPerKWh == nil)
    }

    @Test("预设区间自洽，结果可 Codable 往返")
    func presetsAndCodable() throws {
        for preset in CylinderPreset.allCases {
            #expect(preset.cautionLowPercent < preset.typicalBandPercent.lowerBound)
            #expect(preset.cautionHighPercent > preset.typicalBandPercent.upperBound)
        }
        let r = try TurbineCylinderAnalyzer.analyze(hpInput())
        let decoded = try JSONDecoder().decode(TurbineCylinderResult.self, from: JSONEncoder().encode(r))
        #expect(decoded == r)
    }
}

// MARK: - Desuperheater / PRDS

@Suite("DesuperheaterAnalyzer.analyze 减温减压诊断", .tags(.diagnostics, .desuperheater))
struct DesuperheaterDiagnosticsTests {

    private func prds(
        outletTemperatureC: Double = 220,
        sprayPressureMPa: Double = 2.0,
        flowBasis: DesuperheaterFlowBasis = .givenInletSteam,
        flow: Double = 100,
        measured: Double? = nil
    ) -> DesuperheaterInput {
        DesuperheaterInput(
            inletPressureMPa: 3.6, inletTemperatureC: 330,
            outletPressureMPa: 1.0, outletTemperatureC: outletTemperatureC,
            sprayWaterPressureMPa: sprayPressureMPa, sprayWaterTemperatureC: 104,
            flowBasis: flowBasis, flowTPerHour: flow,
            measuredSprayWaterFlowTPerHour: measured
        )
    }

    @Test("典型 PRDS：质量/能量守恒、熵产为正、工况正常")
    func conservation() throws {
        let r = try DesuperheaterAnalyzer.analyze(prds())
        let m1 = r.inletFlowTPerHour, mw = r.sprayWaterFlowTPerHour, m2 = r.outletFlowTPerHour

        #expect(m1 == 100)
        #expect(mw > 0)
        #expect(abs(m1 + mw - m2) < 1e-9)
        #expect(abs(m1 * r.h1 + mw * r.hw - m2 * r.h2) < 1e-6)
        #expect(abs(r.energyBalanceResidualKJPerS) < 1e-6)
        #expect(r.entropyGenerationKWPerK > 0)
        #expect(abs(r.exergyDestructionKW - 298.15 * r.entropyGenerationKWPerK) < 1e-9)

        #expect(abs(r.waterToInletRatio - mw / m1) < 1e-15)
        #expect(abs(r.waterToOutletRatio - mw / m2) < 1e-15)
        #expect(abs(r.waterToInletPercent - r.waterToInletRatio * 100) < 1e-12)
        #expect(abs(r.outletHeatDutyGJPerHour - m2 * r.h2 / 1000) < 1e-12)
        #expect(abs(r.sprayWaterDeltaPMPa - 1.0) < 1e-12)

        let tSat = try SteamTable.saturationTempC(pressureMPa: 1.0)
        #expect(abs(try #require(r.outletSuperheatC) - (220 - tSat)) < 1e-9)
        #expect(r.tSatSprayWaterC != nil)
        #expect(codes(r.findings) == ["NORMAL"])
        #expect(r.overallSeverity == .normal)

        // 与旧版 analyzeFromInletFlow 相互印证。
        let legacy = try DesuperheaterAnalyzer.analyzeFromInletFlow(
            inletPressureMPa: 3.6, inletTempC: 330, sprayPressureMPa: 2.0, sprayTempC: 104,
            outletPressureMPa: 1.0, outletTempC: 220, inletFlowTH: 100
        )
        #expect(abs(legacy.sprayWaterFlowTH - mw) < 1e-9)
    }

    @Test("已知出口汽量的往返：回代 m₂ 恢复 m₁ 与 m_w")
    func roundTrip() throws {
        let forward = try DesuperheaterAnalyzer.analyze(prds())
        let inverse = try DesuperheaterAnalyzer.analyze(
            prds(flowBasis: .givenOutletSteam, flow: forward.outletFlowTPerHour)
        )
        #expect(abs(inverse.inletFlowTPerHour - forward.inletFlowTPerHour) < 1e-9)
        #expect(abs(inverse.sprayWaterFlowTPerHour - forward.sprayWaterFlowTPerHour) < 1e-9)
        #expect(abs(inverse.outletFlowTPerHour - forward.outletFlowTPerHour) < 1e-12)
    }

    @Test("减温水压力不高于出口 → SPRAY_PRESSURE_LOW 严重；压差偏小 → 注意")
    func lowSprayPressure() throws {
        let critical = try DesuperheaterAnalyzer.analyze(prds(sprayPressureMPa: 0.9))
        #expect(critical.findings.first { $0.id == "SPRAY_PRESSURE_LOW" }?.severity == .critical)
        #expect(critical.sprayWaterDeltaPMPa < 0)

        let marginal = try DesuperheaterAnalyzer.analyze(prds(sprayPressureMPa: 1.2))
        #expect(marginal.findings.first { $0.id == "SPRAY_PRESSURE_LOW" }?.severity == .warning)
    }

    @Test("出口 T₂ = Tsat + 5 ℃ → LOW_SUPERHEAT_MARGIN；T₂ ≤ Tsat + 0.5 ℃ → OUTLET_WET_OR_SATURATED")
    func lowSuperheatMargin() throws {
        let tSat = try SteamTable.saturationTempC(pressureMPa: 1.0)
        let low = try DesuperheaterAnalyzer.analyze(prds(outletTemperatureC: tSat + 5))
        #expect(abs(try #require(low.outletSuperheatC) - 5) < 1e-9)
        #expect(low.findings.first { $0.id == "LOW_SUPERHEAT_MARGIN" }?.severity == .warning)

        let wet = try DesuperheaterAnalyzer.analyze(prds(outletTemperatureC: tSat + 0.3))
        #expect(wet.findings.first { $0.id == "OUTLET_WET_OR_SATURATED" }?.severity == .critical)
        #expect(!codes(wet.findings).contains("LOW_SUPERHEAT_MARGIN"))
    }

    @Test("实测喷水量 +15% → SPRAY_FLOW_AUDIT_MISMATCH 严重；+8% → 注意；+3% → 无")
    func auditMismatch() throws {
        let mw = try DesuperheaterAnalyzer.analyze(prds()).sprayWaterFlowTPerHour

        let critical = try DesuperheaterAnalyzer.analyze(prds(measured: mw * 1.15))
        #expect(abs(try #require(critical.sprayFlowDeviationPercent) - 15) < 1e-9)
        #expect(abs(try #require(critical.sprayFlowDeviationTPerHour) - 0.15 * mw) < 1e-9)
        #expect(critical.findings.first { $0.id == "SPRAY_FLOW_AUDIT_MISMATCH" }?.severity == .critical)

        let warning = try DesuperheaterAnalyzer.analyze(prds(measured: mw * 1.08))
        #expect(warning.findings.first { $0.id == "SPRAY_FLOW_AUDIT_MISMATCH" }?.severity == .warning)

        let fine = try DesuperheaterAnalyzer.analyze(prds(measured: mw * 1.03))
        #expect(codes(fine.findings) == ["NORMAL"])
    }

    @Test("出口比焓高于进口 → HEATING_NOT_COOLING，喷水量为负但数值可显示")
    func heatingNotCooling() throws {
        let r = try DesuperheaterAnalyzer.analyze(prds(outletTemperatureC: 340))
        #expect(r.h2 >= r.h1)
        #expect(r.sprayWaterFlowTPerHour < 0)
        #expect(r.findings.first { $0.id == "HEATING_NOT_COOLING" }?.severity == .critical)
        #expect(abs(r.inletFlowTPerHour + r.sprayWaterFlowTPerHour - r.outletFlowTPerHour) < 1e-9)
    }

    @Test("压力关系、汽化与高喷水比例")
    func otherAnomalies() throws {
        var raise = prds(); raise.outletPressureMPa = 4.0; raise.outletTemperatureC = 300
        raise.sprayWaterPressureMPa = 6.0
        let raised = try DesuperheaterAnalyzer.analyze(raise)
        #expect(raised.findings.first { $0.id == "NO_PRESSURE_DROP" }?.severity == .critical)

        var equal = prds(); equal.outletPressureMPa = 3.6; equal.outletTemperatureC = 280
        equal.sprayWaterPressureMPa = 6.0
        let attemperator = try DesuperheaterAnalyzer.analyze(equal)
        #expect(attemperator.findings.first { $0.id == "NO_PRESSURE_DROP" }?.severity == .warning)

        var flashing = prds(); flashing.sprayWaterTemperatureC = 212  // Tsat(2.0 MPa) ≈ 212.4 ℃
        let flashed = try DesuperheaterAnalyzer.analyze(flashing)
        #expect(flashed.findings.first { $0.id == "SPRAY_WATER_FLASHING" }?.severity == .critical)

        var heavy = prds(); heavy.inletTemperatureC = 600; heavy.inletPressureMPa = 9.8
        heavy.sprayWaterPressureMPa = 12.0; heavy.outletTemperatureC = 200
        let heavyResult = try DesuperheaterAnalyzer.analyze(heavy)
        #expect(heavyResult.waterToInletRatio > 0.30)
        #expect(heavyResult.findings.first { $0.id == "HIGH_SPRAY_RATIO" }?.severity == .warning)
    }

    @Test("表压输入换算与无效输入")
    func basisAndInvalidInputs() throws {
        let atm = SteamUnitConverter.standardAtmospherePa / 1e6
        var gauge = prds()
        gauge.pressureBasis = .gauge
        gauge.inletPressureMPa = 3.6 - atm
        gauge.outletPressureMPa = 1.0 - atm
        gauge.sprayWaterPressureMPa = 2.0 - atm
        let g = try DesuperheaterAnalyzer.analyze(gauge)
        let a = try DesuperheaterAnalyzer.analyze(prds())
        #expect(abs(g.sprayWaterFlowTPerHour - a.sprayWaterFlowTPerHour) < 1e-9)

        #expect(throws: DesuperheaterDiagnosticError.nonPositiveFlow(0)) {
            try DesuperheaterAnalyzer.analyze(prds(flow: 0))
        }
        var nan = prds(); nan.outletTemperatureC = .infinity
        #expect(throws: DesuperheaterDiagnosticError.nonFiniteInput(field: "出口温度")) {
            try DesuperheaterAnalyzer.analyze(nan)
        }
        #expect(throws: DesuperheaterDiagnosticError.negativeMeasuredSprayFlow(-1)) {
            try DesuperheaterAnalyzer.analyze(prds(measured: -1))
        }
    }

    @Test("结果可 Codable 往返")
    func codable() throws {
        let r = try DesuperheaterAnalyzer.analyze(prds(measured: 9))
        let decoded = try JSONDecoder().decode(DesuperheaterResult.self, from: JSONEncoder().encode(r))
        #expect(decoded == r)
    }
}

extension Tag {
    @Tag static var diagnostics: Self
}
