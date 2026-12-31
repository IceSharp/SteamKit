//
//  TurbinePressureReviewTests.swift
//  SteamKit
//
//  R1 缸效口径复核：两端独立口径、三项候选检查、触发与失败规则、扩展估算。
//

import Testing
import Foundation
@testable import SteamKit

/// 独立参考值：本机 Python iapws 1.5.5 `IAPWS97` 离线生成（温度换算为 K），比焓 kJ/kg，
/// 效率 = (h₁ − h₂)/(h₁ − h₂s) × 100。来源见 CYLINDER_DIAGNOSTICS_PLAN.md「独立数值基准」。
/// 期望值不由被测 SteamTable 生成。
private struct IAPWSReference: Sendable {
    let name: String
    let inletAbsMPa: Double
    let inletC: Double
    let exhaustAbsMPa: Double
    let exhaust: ExhaustSpecification
    let h1: Double
    let h2s: Double
    let h2: Double
    let efficiency: Double

    static let all: [IAPWSReference] = [
        .init(name: "P-T", inletAbsMPa: 16.7, inletC: 538, exhaustAbsMPa: 3.6,
              exhaust: .pressureTemperature(temperatureC: 325),
              h1: 3398.617120, h2s: 2966.094491, h2: 3040.449036, efficiency: 82.809097),
        .init(name: "P-x", inletAbsMPa: 0.8, inletC: 260, exhaustAbsMPa: 0.005,
              exhaust: .pressureQuality(quality: 0.90),
              h1: 2972.021911, h2s: 2158.969340, h2: 2318.465106, efficiency: 80.383093),
        .init(name: "P-h", inletAbsMPa: 1.0, inletC: 300, exhaustAbsMPa: 0.2,
              exhaust: .pressureEnthalpy(enthalpyKJPerKg: 2750),
              h1: 3051.703186, h2s: 2705.398006, h2: 2750.000000, efficiency: 87.120610),
    ]
}

/// 初验容差（计划建议值）。
private let enthalpyTolerance = 0.01
private let efficiencyTolerance = 0.01
private let pressureTolerance = 1e-9

private func reading(_ absMPa: Double, _ basis: PressureBasis, atmospherePa: Double) -> Double {
    basis == .gauge ? absMPa - atmospherePa / 1e6 : absMPa
}

private func hpInput(
    exhaustC: Double = 325,
    inletBasis: PressureBasis = .absolute,
    exhaustBasis: PressureBasis = .absolute,
    flow: Double? = nil,
    preset: CylinderPreset = .hp
) -> TurbineCylinderReviewInput {
    TurbineCylinderReviewInput(
        inletPressureMPa: 16.7, inletPressureBasis: inletBasis, inletTemperatureC: 538,
        exhaustPressureMPa: 3.6, exhaustPressureBasis: exhaustBasis,
        exhaust: .pressureTemperature(temperatureC: exhaustC),
        massFlowTPerHour: flow, preset: preset
    )
}

@Suite("TurbineCylinderAnalyzer.review 缸效口径复核 (R1)", .tags(.diagnostics, .analysis))
struct TurbinePressureReviewTests {

    // MARK: 三模式 × 四口径 × 两种大气压

    @Test("24 组等价工况与 iapws 独立参考值一致（含负表压）")
    func referenceMatrix() throws {
        var checked = 0
        for ref in IAPWSReference.all {
            for inletBasis in PressureBasis.allCases {
                for exhaustBasis in PressureBasis.allCases {
                    for atmosphere in [101_325.0, 95_000.0] {
                        let input = TurbineCylinderReviewInput(
                            inletPressureMPa: reading(ref.inletAbsMPa, inletBasis, atmospherePa: atmosphere),
                            inletPressureBasis: inletBasis,
                            inletTemperatureC: ref.inletC,
                            exhaustPressureMPa: reading(ref.exhaustAbsMPa, exhaustBasis, atmospherePa: atmosphere),
                            exhaustPressureBasis: exhaustBasis,
                            exhaust: ref.exhaust,
                            atmosphericPressurePa: atmosphere
                        )
                        let label = "\(ref.name) \(inletBasis.suffix)/\(exhaustBasis.suffix) @\(atmosphere) Pa"
                        let review = TurbineCylinderAnalyzer.review(input)
                        let r = try #require(review.result, "\(label)")
                        #expect(abs(try #require(review.inletAbsolutePressureMPa) - ref.inletAbsMPa) < pressureTolerance, "\(label)")
                        #expect(abs(try #require(review.exhaustAbsolutePressureMPa) - ref.exhaustAbsMPa) < pressureTolerance, "\(label)")
                        #expect(abs(r.inletAbsolutePressureMPa - ref.inletAbsMPa) < pressureTolerance, "\(label)")
                        #expect(abs(r.inletState.enthalpy - ref.h1) < enthalpyTolerance, "\(label) h1")
                        #expect(abs(r.isentropicExhaustState.enthalpy - ref.h2s) < enthalpyTolerance, "\(label) h2s")
                        #expect(abs(r.actualExhaustState.enthalpy - ref.h2) < enthalpyTolerance, "\(label) h2")
                        #expect(abs(r.relativeInternalEfficiencyPercent - ref.efficiency) < efficiencyTolerance, "\(label) η")
                        #expect(review.input == input, "\(label) 原始请求不变")
                        checked += 1
                    }
                }
            }
        }
        #expect(checked == 24)
        // P-x 排汽 0.005 MPa(a) 的表压读数为负：负表压允许参与换算。
        #expect(reading(0.005, .gauge, atmospherePa: 101_325) < 0)
    }

    // MARK: 保留读数切换

    @Test("单端切换口径只改变该端绝压；大气压变化不影响绝压端")
    func perEndBasisIsolation() throws {
        let base = TurbineCylinderAnalyzer.review(hpInput())
        let atm = SteamUnitConverter.standardAtmospherePa / 1e6

        let inletGauge = TurbineCylinderAnalyzer.review(hpInput(inletBasis: .gauge))
        #expect(abs(try #require(inletGauge.inletAbsolutePressureMPa) - (16.7 + atm)) < pressureTolerance)
        #expect(inletGauge.exhaustAbsolutePressureMPa == base.exhaustAbsolutePressureMPa)
        #expect(inletGauge.input.inletPressureMPa == 16.7)

        let exhaustGauge = TurbineCylinderAnalyzer.review(hpInput(exhaustBasis: .gauge))
        #expect(exhaustGauge.inletAbsolutePressureMPa == base.inletAbsolutePressureMPa)
        #expect(abs(try #require(exhaustGauge.exhaustAbsolutePressureMPa) - (3.6 + atm)) < pressureTolerance)

        var plateau = hpInput(exhaustBasis: .gauge)
        plateau.atmosphericPressurePa = 95_000
        let p = TurbineCylinderAnalyzer.review(plateau)
        #expect(p.inletAbsolutePressureMPa == base.inletAbsolutePressureMPa)
        #expect(abs(try #require(p.exhaustAbsolutePressureMPa) - 3.695) < pressureTolerance)
        #expect(p.input == plateau)
    }

    @Test("flippingBasis 只改口径，不改读数")
    func flippingKeepsReadings() {
        let input = hpInput()
        for end in PressureReviewEnd.allCases {
            let f = input.flippingBasis(of: end)
            #expect(f.inletPressureMPa == input.inletPressureMPa && f.exhaustPressureMPa == input.exhaustPressureMPa)
            #expect((f.inletPressureBasis != input.inletPressureBasis) == (end != .exhaust))
            #expect((f.exhaustPressureBasis != input.exhaustPressureBasis) == (end != .inlet))
        }
    }

    // MARK: 候选隔离

    @Test("主工况成功且超效率：三个候选按序、各自等于对应单次求解、无旧翻转文案")
    func candidatesOnSuspiciousSuccess() throws {
        let input = hpInput(exhaustC: 285)
        let review = TurbineCylinderAnalyzer.review(input)
        let main = try #require(review.result)
        #expect(main.relativeInternalEfficiencyPercent > 100)
        #expect(review.triggers == [.finding(id: "EFFICIENCY_OVER_100"), .finding(id: "ENTROPY_DECREASE")])
        #expect(review.candidates.map(\.changedEnd) == [.inlet, .exhaust, .both])
        #expect(Set(review.candidates.map(\.id)).count == 3)

        for candidate in review.candidates {
            let single = TurbineCylinderAnalyzer.review(input.flippingBasis(of: candidate.changedEnd))
            #expect(candidate.outcome == single.main)
            #expect(candidate.inletAbsolutePressureMPa == single.inletAbsolutePressureMPa)
            #expect(candidate.exhaustAbsolutePressureMPa == single.exhaustAbsolutePressureMPa)
            let r = try #require(candidate.result)
            // 候选保留严重诊断，不按 50–95% 过滤；不含旧入口的整体翻转提示。
            #expect(r.findings.allSatisfy { $0.likelyCause?.contains("若按") != true })
        }
        #expect(main.findings.allSatisfy { $0.likelyCause?.contains("若按") != true })
        #expect(!review.allCandidatesFailed)
    }

    @Test("主工况失败（排汽压力不低于进汽）：保留原错误，部分候选失败")
    func candidatesOnMainFailure() throws {
        // 计划示例：0.200 / 0.250 MPa 读数，两端绝压。
        let input = TurbineCylinderReviewInput(
            inletPressureMPa: 0.200, inletTemperatureC: 200,
            exhaustPressureMPa: 0.250, exhaust: .pressureTemperature(temperatureC: 150), preset: .general
        )
        let review = TurbineCylinderAnalyzer.review(input)
        #expect(review.error?.code == "EXHAUST_PRESSURE_NOT_BELOW_INLET")
        #expect(review.triggers == [.mainError(code: "EXHAUST_PRESSURE_NOT_BELOW_INLET")])
        #expect(review.extendedEstimate == nil)

        let byEnd = Dictionary(uniqueKeysWithValues: review.candidates.map { ($0.changedEnd, $0) })
        let inlet = try #require(byEnd[.inlet])
        #expect(abs(try #require(inlet.inletAbsolutePressureMPa) - 0.301325) < pressureTolerance)
        #expect(abs(try #require(inlet.exhaustAbsolutePressureMPa) - 0.25) < pressureTolerance)
        #expect(inlet.result != nil)
        #expect(byEnd[.exhaust]?.error?.code == "EXHAUST_PRESSURE_NOT_BELOW_INLET")
        #expect(abs(try #require(byEnd[.exhaust]?.exhaustAbsolutePressureMPa) - 0.351325) < pressureTolerance)
        #expect(byEnd[.both]?.error?.code == "EXHAUST_PRESSURE_NOT_BELOW_INLET")
        #expect(!review.allCandidatesFailed)
    }

    @Test("全部候选失败可与未触发区分")
    func allCandidatesFail() {
        let input = TurbineCylinderReviewInput(
            inletPressureMPa: 0.1, inletTemperatureC: 200,
            exhaustPressureMPa: 0.3, exhaust: .pressureTemperature(temperatureC: 180), preset: .general
        )
        let review = TurbineCylinderAnalyzer.review(input)
        #expect(review.isCandidateCheckTriggered)
        #expect(review.candidates.count == 3)
        #expect(review.allCandidatesFailed)

        let normal = TurbineCylinderAnalyzer.review(hpInput())
        #expect(!normal.isCandidateCheckTriggered && normal.candidates.isEmpty && !normal.allCandidatesFailed)
    }

    @Test("非正绝压（负表压过深）触发候选")
    func nonPositiveAbsoluteTriggers() throws {
        let input = TurbineCylinderReviewInput(
            inletPressureMPa: 1.0, inletTemperatureC: 300,
            exhaustPressureMPa: -0.2, exhaustPressureBasis: .gauge,
            exhaust: .pressureEnthalpy(enthalpyKJPerKg: 2750), preset: .general
        )
        let review = TurbineCylinderAnalyzer.review(input)
        #expect(review.error == .nonPositiveAbsolutePressure(field: .exhaustPressure,
                                                            absoluteMPa: try #require(review.exhaustAbsolutePressureMPa)))
        #expect(review.error?.fields == [.exhaustPressure])
        #expect(review.triggers == [.mainError(code: "NON_POSITIVE_ABSOLUTE_PRESSURE")])
        // 排汽改绝压：-0.2 MPa(a) 仍非正。
        let exhaust = try #require(review.candidates.first { $0.changedEnd == .exhaust })
        #expect(exhaust.error?.code == "NON_POSITIVE_ABSOLUTE_PRESSURE")
    }

    // MARK: 触发边界

    /// 由目标效率反求 P-h 排汽焓，精确构造边界工况。
    private func atEfficiency(_ eta: Double, preset: CylinderPreset = .hp) throws -> TurbineCylinderReviewInput {
        let base = try #require(TurbineCylinderAnalyzer.review(hpInput()).result)
        let h2 = base.inletState.enthalpy - eta / 100 * base.isentropicEnthalpyDropKJPerKg
        var input = hpInput(preset: preset)
        input.exhaust = .pressureEnthalpy(enthalpyKJPerKg: h2)
        return input
    }

    @Test("缸型注意上限与 100% 附近的触发边界")
    func efficiencyTriggerBoundaries() throws {
        let below = TurbineCylinderAnalyzer.review(try atEfficiency(92.9))
        #expect(below.triggers.isEmpty && below.candidates.isEmpty)

        let above = TurbineCylinderAnalyzer.review(try atEfficiency(93.1))
        #expect(above.triggers == [.finding(id: "EFFICIENCY_UNUSUALLY_HIGH")])
        #expect(above.candidates.count == 3)

        let near100 = TurbineCylinderAnalyzer.review(try atEfficiency(99.99))
        #expect(near100.triggers.first == .finding(id: "EFFICIENCY_UNUSUALLY_HIGH"))

        let over100 = TurbineCylinderAnalyzer.review(try atEfficiency(100.01))
        #expect(over100.triggers.contains(.finding(id: "EFFICIENCY_OVER_100")))
        // 同一工况在 IP 预设下注意上限为 95%：92.9% 不触发、95.1% 触发。
        #expect(TurbineCylinderAnalyzer.review(try atEfficiency(95.1, preset: .ip)).isCandidateCheckTriggered)
    }

    @Test("熵减容差两侧")
    func entropyToleranceBoundary() throws {
        let inlet = try SteamTable.fromPT(pressureMPa: 16.7, temperatureC: 538)
        func review(deltaS: Double) throws -> TurbinePressureReview {
            let state = try SteamTable.fromPS(pressureMPa: 3.6, entropy: inlet.entropy + deltaS)
            var input = hpInput()
            input.exhaust = .pressureEnthalpy(enthalpyKJPerKg: state.enthalpy)
            return TurbineCylinderAnalyzer.review(input)
        }
        let inside = try review(deltaS: -0.00005)
        #expect(!inside.triggers.contains(.finding(id: "ENTROPY_DECREASE")))
        let outside = try review(deltaS: -0.0002)
        #expect(outside.triggers.contains(.finding(id: "ENTROPY_DECREASE")))
        #expect(outside.triggers.contains(.finding(id: "EFFICIENCY_OVER_100")))
    }

    @Test("正常、单独低效率与无关错误不生成候选")
    func nonTriggeringCases() {
        let normal = TurbineCylinderAnalyzer.review(hpInput())
        #expect(normal.result?.findings.map(\.id) == ["WITHIN_TYPICAL_BAND"])
        #expect(normal.candidates.isEmpty)

        let low = TurbineCylinderAnalyzer.review(hpInput(exhaustC: 380))
        #expect(low.result?.findings.contains { $0.id == "EFFICIENCY_LOW" } == true)
        #expect(low.candidates.isEmpty)

        var outOfRange = hpInput()
        outOfRange.inletTemperatureC = 2500
        let failed = TurbineCylinderAnalyzer.review(outOfRange)
        #expect(failed.error?.code == "PROPERTY_LOOKUP")
        #expect(failed.error?.fields.isEmpty == true)
        #expect(failed.triggers.isEmpty && failed.candidates.isEmpty)
    }

    // MARK: 相态边界

    @Test("干度 0、1 可求解；越界为字段错误且不触发候选")
    func qualityBounds() {
        func input(_ x: Double) -> TurbineCylinderReviewInput {
            TurbineCylinderReviewInput(
                inletPressureMPa: 0.8, inletTemperatureC: 260,
                exhaustPressureMPa: 0.005, exhaust: .pressureQuality(quality: x), preset: .lp
            )
        }
        #expect(TurbineCylinderAnalyzer.review(input(0)).result != nil)
        #expect(TurbineCylinderAnalyzer.review(input(1)).result?.exhaustQuality == 1)
        for x in [-0.0001, 1.0001] {
            let r = TurbineCylinderAnalyzer.review(input(x))
            #expect(r.error == .qualityOutOfRange(x))
            #expect(r.error?.fields == [.exhaustQuality])
            #expect(r.candidates.isEmpty && r.triggers.isEmpty)
            #expect(r.inletAbsolutePressureMPa == nil)
        }
    }

    @Test("饱和线、低于饱和温度、裕量内与裕量外的 P-T 排汽")
    func saturationNeighbourhood() throws {
        let tSat = try SteamTable.saturationTempC(pressureMPa: 3.6)
        for (t2, phrase) in [(tSat, "正处"), (tSat - 3, "低于"), (tSat + 0.3, "未越过")] {
            let review = TurbineCylinderAnalyzer.review(hpInput(exhaustC: t2))
            #expect(review.error?.code == "OUTLET_SATURATED_OR_WET")
            #expect(review.error?.fields == [.exhaustTemperature])
            #expect(review.error?.errorDescription?.contains(phrase) == true, "\(t2)")
            #expect(review.triggers == [.mainError(code: "OUTLET_SATURATED_OR_WET")])
            #expect(review.input.exhaust == .pressureTemperature(temperatureC: t2), "保留输入模式")
            #expect(review.candidates.count == 3)
        }
        #expect(TurbineCylinderAnalyzer.review(hpInput(exhaustC: tSat + 0.6)).result != nil)
    }

    @Test("进汽过热度：裕量内不断言压缩水；超临界进汽不伪造饱和温度")
    func inletSuperheatWording() throws {
        let tSat = try SteamTable.saturationTempC(pressureMPa: 1.0)
        func review(_ t1: Double) -> TurbinePressureReview {
            TurbineCylinderAnalyzer.review(TurbineCylinderReviewInput(
                inletPressureMPa: 1.0, inletTemperatureC: t1,
                exhaustPressureMPa: 0.1, exhaust: .pressureQuality(quality: 0.95), preset: .general
            ))
        }
        let marginal = try #require(review(tSat + 0.3).result?.findings.first { $0.id == "INLET_LOW_SUPERHEAT" })
        #expect(marginal.severity == .critical)
        #expect(!marginal.detail.contains("压缩水"))
        #expect(marginal.detail.contains("保护裕量"))

        let below = try #require(review(tSat - 5).result?.findings.first { $0.id == "INLET_LOW_SUPERHEAT" })
        #expect(below.severity == .critical)
        #expect(below.detail.contains("低于饱和温度") && below.detail.contains("压缩水"))

        let supercritical = TurbineCylinderAnalyzer.review(TurbineCylinderReviewInput(
            inletPressureMPa: 25, inletTemperatureC: 600,
            exhaustPressureMPa: 4.5, exhaust: .pressureTemperature(temperatureC: 340), preset: .hp
        ))
        let r = try #require(supercritical.result)
        #expect(r.inletSuperheatC == nil)
        #expect(!r.findings.contains { $0.id == "INLET_LOW_SUPERHEAT" })
    }

    @Test("近零等熵焓降不得给出正常结论")
    func nearZeroIsentropicDrop() {
        let review = TurbineCylinderAnalyzer.review(TurbineCylinderReviewInput(
            inletPressureMPa: 1.0, inletTemperatureC: 300,
            exhaustPressureMPa: 1.0 * (1 - 1e-13), exhaust: .pressureTemperature(temperatureC: 299.9),
            preset: .general
        ))
        if let result = review.result {
            #expect(result.overallSeverity != .normal)
        } else {
            #expect(["NON_POSITIVE_ISENTROPIC_DROP", "PROPERTY_LOOKUP"].contains(review.error?.code ?? ""))
        }
    }

    // MARK: 流量与异常

    @Test("扩展估算：未填、零、负、正流量与非正实际焓降")
    func extendedEstimates() throws {
        #expect(TurbineCylinderAnalyzer.review(hpInput()).extendedEstimate == .flowMissing)
        #expect(TurbineCylinderAnalyzer.review(hpInput(flow: 0)).extendedEstimate == .zeroFlow)

        let negative = TurbineCylinderAnalyzer.review(hpInput(flow: -1))
        #expect(negative.error == .negativeMassFlow(-1))
        #expect(negative.error?.fields == [.massFlow])
        #expect(negative.candidates.isEmpty)

        let r360 = TurbineCylinderAnalyzer.review(hpInput(flow: 360))
        let r100 = TurbineCylinderAnalyzer.review(hpInput(flow: 100))
        let drop = try #require(r360.result).actualEnthalpyDropKJPerKg
        guard case let .singleFlow(m, power, rate) = r360.extendedEstimate,
              case let .singleFlow(_, _, rate100) = r100.extendedEstimate else {
            Issue.record("应为单流估算"); return
        }
        #expect(m == 360)
        #expect(abs(power - 360 * drop / 3600) < 1e-12)
        #expect(abs(rate - 3600 / drop) < 1e-12)
        #expect(rate == rate100, "内功比汽耗与流量大小无关")

        var heating = hpInput(flow: 360)
        heating.exhaust = .pressureEnthalpy(enthalpyKJPerKg: 3500)
        let h = TurbineCylinderAnalyzer.review(heating)
        let hr = try #require(h.result)
        #expect(hr.findings.contains { $0.id == "NEGATIVE_ENTHALPY_DROP" })
        #expect(h.extendedEstimate == .notApplicable(actualEnthalpyDropKJPerKg: hr.actualEnthalpyDropKJPerKg))
    }

    @Test("非有限输入与换算/乘法溢出返回字段错误")
    func nonFiniteAndOverflow() {
        var nanT = hpInput(); nanT.inletTemperatureC = .nan
        #expect(TurbineCylinderAnalyzer.review(nanT).error == .nonFiniteInput(field: .inletTemperature))

        var nanQ = hpInput(); nanQ.exhaust = .pressureQuality(quality: .infinity)
        #expect(TurbineCylinderAnalyzer.review(nanQ).error == .nonFiniteInput(field: .exhaustQuality))

        var atm = hpInput(); atm.atmosphericPressurePa = 0
        #expect(TurbineCylinderAnalyzer.review(atm).error == .nonPositiveAtmosphericPressure(pa: 0))

        var hugeP = hpInput(); hugeP.inletPressureMPa = 1e303
        let overflow = TurbineCylinderAnalyzer.review(hugeP)
        #expect(overflow.error == .derivedValueNotFinite(field: .inletPressure))
        #expect(overflow.candidates.isEmpty)

        let hugeFlow = TurbineCylinderAnalyzer.review(hpInput(flow: 1e306))
        #expect(hugeFlow.error == .derivedValueNotFinite(field: .massFlow))
        #expect(hugeFlow.candidates.isEmpty && hugeFlow.extendedEstimate == nil)
    }

    // MARK: 兼容与并发

    @Test("旧输入适配后与 analyze 同口径结果一致")
    func legacyParity() throws {
        let legacy = TurbineCylinderInput(
            inletPressureMPa: 16.6, inletTemperatureC: 538,
            exhaustPressureMPa: 3.498675, exhaust: .pressureTemperature(temperatureC: 325),
            pressureBasis: .gauge, massFlowTPerHour: 360
        )
        let adapted = TurbineCylinderReviewInput(legacy)
        #expect(adapted.inletPressureBasis == .gauge && adapted.exhaustPressureBasis == .gauge)
        let old = try TurbineCylinderAnalyzer.analyze(legacy)
        let new = try #require(TurbineCylinderAnalyzer.review(adapted).result)
        #expect(abs(new.relativeInternalEfficiencyPercent - old.relativeInternalEfficiencyPercent) < 1e-12)
        #expect(new.actualExhaustState == old.actualExhaustState)
        #expect(new.findings.map(\.id) == old.findings.map(\.id))
        #expect(new.input.pressureBasis == .absolute, "结果内为归一化输入")
    }

    @Test("请求可 Codable 往返")
    func requestCodable() throws {
        let input = hpInput(inletBasis: .gauge, flow: 360)
        let decoded = try JSONDecoder().decode(TurbineCylinderReviewInput.self, from: JSONEncoder().encode(input))
        #expect(decoded == input)
    }

    @Test("并发执行不同口径请求与串行结果一致")
    func concurrentMatchesSerial() async {
        let inputs: [TurbineCylinderReviewInput] = PressureBasis.allCases.flatMap { a in
            PressureBasis.allCases.flatMap { b in
                [325.0, 285.0].map { hpInput(exhaustC: $0, inletBasis: a, exhaustBasis: b) }
            }
        }
        let serial = inputs.map(TurbineCylinderAnalyzer.review)
        let parallel = await withTaskGroup(of: (Int, TurbinePressureReview).self) { group in
            for (index, input) in inputs.enumerated() {
                group.addTask { (index, TurbineCylinderAnalyzer.review(input)) }
            }
            var out = [TurbinePressureReview?](repeating: nil, count: inputs.count)
            for await (index, review) in group { out[index] = review }
            return out.compactMap { $0 }
        }
        #expect(parallel == serial)
    }
}
