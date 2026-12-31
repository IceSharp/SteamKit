//
//  TurbinePressureReview.swift
//  SteamKit
//
//  缸效口径复核（R1）：进汽、排汽各自携带表压/绝压口径；一次请求返回主工况
//  结论（成功结果或带字段的错误）以及可追溯的三项独立口径候选检查。
//  候选仅供核对：不修改输入、不替换主工况、不按效率区间筛选或打分。
//

import Foundation

// MARK: - Request

/// 口径复核请求。两端压力读数 (MPa) 各自带明确的 `PressureBasis`。
public struct TurbineCylinderReviewInput: Sendable, Codable, Equatable {
    public var inletPressureMPa: Double
    public var inletPressureBasis: PressureBasis
    public var inletTemperatureC: Double
    public var exhaustPressureMPa: Double
    public var exhaustPressureBasis: PressureBasis
    public var exhaust: ExhaustSpecification
    public var atmosphericPressurePa: Double
    /// 可选进汽流量 (t/h)，仅用于扩展估算。
    public var massFlowTPerHour: Double?
    public var preset: CylinderPreset

    public init(
        inletPressureMPa: Double,
        inletPressureBasis: PressureBasis = .absolute,
        inletTemperatureC: Double,
        exhaustPressureMPa: Double,
        exhaustPressureBasis: PressureBasis = .absolute,
        exhaust: ExhaustSpecification,
        atmosphericPressurePa: Double = SteamUnitConverter.standardAtmospherePa,
        massFlowTPerHour: Double? = nil,
        preset: CylinderPreset = .hp
    ) {
        self.inletPressureMPa = inletPressureMPa
        self.inletPressureBasis = inletPressureBasis
        self.inletTemperatureC = inletTemperatureC
        self.exhaustPressureMPa = exhaustPressureMPa
        self.exhaustPressureBasis = exhaustPressureBasis
        self.exhaust = exhaust
        self.atmosphericPressurePa = atmosphericPressurePa
        self.massFlowTPerHour = massFlowTPerHour
        self.preset = preset
    }

    /// 显式适配旧输入：共享口径复制到两端。
    public init(_ legacy: TurbineCylinderInput) {
        self.init(
            inletPressureMPa: legacy.inletPressureMPa,
            inletPressureBasis: legacy.pressureBasis,
            inletTemperatureC: legacy.inletTemperatureC,
            exhaustPressureMPa: legacy.exhaustPressureMPa,
            exhaustPressureBasis: legacy.pressureBasis,
            exhaust: legacy.exhaust,
            atmosphericPressurePa: legacy.atmosphericPressurePa,
            massFlowTPerHour: legacy.massFlowTPerHour,
            preset: legacy.preset
        )
    }

    /// 切换指定端的口径，读数保持不变。
    public func flippingBasis(of end: PressureReviewEnd) -> Self {
        var copy = self
        if end != .exhaust { copy.inletPressureBasis = copy.inletPressureBasis.flipped }
        if end != .inlet { copy.exhaustPressureBasis = copy.exhaustPressureBasis.flipped }
        return copy
    }
}

extension PressureBasis {
    /// 另一种口径。
    public var flipped: PressureBasis { self == .absolute ? .gauge : .absolute }
}

/// 候选检查中被切换口径的一端。
public enum PressureReviewEnd: String, CaseIterable, Identifiable, Sendable, Codable {
    case inlet
    case exhaust
    case both

    public var id: Self { self }

    public var name: String {
        switch self {
        case .inlet: "仅改进汽"
        case .exhaust: "仅改排汽"
        case .both: "两端都改"
        }
    }
}

/// 复核请求中可被指认的输入字段。
public enum TurbineReviewInputField: String, CaseIterable, Sendable, Codable {
    case inletPressure
    case inletTemperature
    case exhaustPressure
    case exhaustTemperature
    case exhaustQuality
    case exhaustEnthalpy
    case atmosphericPressure
    case massFlow

    public var name: String {
        switch self {
        case .inletPressure: "进汽压力"
        case .inletTemperature: "进汽温度"
        case .exhaustPressure: "排汽压力"
        case .exhaustTemperature: "排汽温度"
        case .exhaustQuality: "排汽干度"
        case .exhaustEnthalpy: "排汽比焓"
        case .atmosphericPressure: "当地大气压"
        case .massFlow: "蒸汽流量"
        }
    }
}

// MARK: - Errors

/// 复核入口的统一错误：输入校验错误单独表达，计算错误包装既有 `TurbineDiagnosticError`。
public enum TurbineReviewError: Error, LocalizedError, Sendable, Equatable {
    case nonFiniteInput(field: TurbineReviewInputField)
    case nonPositiveAtmosphericPressure(pa: Double)
    case qualityOutOfRange(Double)
    case negativeMassFlow(Double)
    /// 有限输入在换算或乘法后溢出为非有限值。
    case derivedValueNotFinite(field: TurbineReviewInputField)
    case nonPositiveAbsolutePressure(field: TurbineReviewInputField, absoluteMPa: Double)
    case calculation(TurbineDiagnosticError)

    public var code: String {
        switch self {
        case .nonFiniteInput: "NON_FINITE_INPUT"
        case .nonPositiveAtmosphericPressure: "NON_POSITIVE_ATMOSPHERIC_PRESSURE"
        case .qualityOutOfRange: "QUALITY_OUT_OF_RANGE"
        case .negativeMassFlow: "NEGATIVE_MASS_FLOW"
        case .derivedValueNotFinite: "DERIVED_VALUE_NOT_FINITE"
        case .nonPositiveAbsolutePressure: "NON_POSITIVE_ABSOLUTE_PRESSURE"
        case .calculation(let error): error.code
        }
    }

    /// 相关输入字段；通用越界（物性查询失败）没有可靠字段信息，返回空集。
    public var fields: Set<TurbineReviewInputField> {
        switch self {
        case .nonFiniteInput(let field), .derivedValueNotFinite(let field),
             .nonPositiveAbsolutePressure(let field, _):
            [field]
        case .nonPositiveAtmosphericPressure: [.atmosphericPressure]
        case .qualityOutOfRange: [.exhaustQuality]
        case .negativeMassFlow: [.massFlow]
        case .calculation(let error):
            switch error {
            case .exhaustPressureNotBelowInlet: [.inletPressure, .exhaustPressure]
            case .outletSaturatedOrWet: [.exhaustTemperature]
            case .nonPositiveIsentropicDrop: [.inletPressure, .inletTemperature, .exhaustPressure]
            case .qualityOutOfRange: [.exhaustQuality]
            case .unitConversion: [.atmosphericPressure]
            case .nonFiniteInput, .nonPositiveAbsolutePressure, .propertyLookup: []
            }
        }
    }

    /// 输入校验错误（不触发口径候选）。
    public var isInputValidation: Bool {
        switch self {
        case .nonFiniteInput, .nonPositiveAtmosphericPressure, .qualityOutOfRange,
             .negativeMassFlow, .derivedValueNotFinite:
            true
        case .nonPositiveAbsolutePressure, .calculation:
            false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .nonFiniteInput(let field):
            return "\(field.name)不是有效数值"
        case .nonPositiveAtmosphericPressure(let pa):
            return String(format: "当地大气压 %.6g Pa 必须大于 0", pa)
        case .qualityOutOfRange(let x):
            return String(format: "排汽干度 x = %.4f 超出 0 ~ 1", x)
        case .negativeMassFlow(let m):
            return String(format: "蒸汽流量 %.4g t/h 不能为负", m)
        case .derivedValueNotFinite(let field):
            return "\(field.name)数值过大，换算后超出可表示范围"
        case .nonPositiveAbsolutePressure(let field, let p):
            return String(format: "%@换算为绝压 %.6g MPa(a)，必须大于 0；请核对表压/绝压口径", field.name, p)
        case .calculation(let error):
            return error.errorDescription
        }
    }
}

// MARK: - Report

/// 触发口径候选检查的依据。
public enum TurbinePressureReviewTrigger: Sendable, Equatable, Hashable {
    /// 主工况错误代码，如 `EXHAUST_PRESSURE_NOT_BELOW_INLET`、`OUTLET_SATURATED_OR_WET`。
    case mainError(code: String)
    /// 主工况诊断代码，如 `EFFICIENCY_OVER_100`。
    case finding(id: String)
}

/// 扩展估算：单流模型下的内功率与内功比汽耗。
public enum TurbineExtendedEstimate: Sendable, Equatable {
    case flowMissing
    case zeroFlow
    /// 实际焓降非正，估算不适用（效率与诊断仍保留）。
    case notApplicable(actualEnthalpyDropKJPerKg: Double)
    /// Pi = m (h₁ − h₂) / 3600；d = 3600 / (h₁ − h₂)，与流量大小无关。
    case singleFlow(massFlowTPerHour: Double, internalPowerMW: Double, internalSteamRateKgPerKWh: Double)
}

/// 单项口径候选：从原始输入独立派生，记录切换端、两端口径、可获得的绝压与结果或错误。
public struct TurbinePressureCandidate: Sendable, Equatable, Identifiable {
    public let changedEnd: PressureReviewEnd
    public let inletPressureBasis: PressureBasis
    public let exhaustPressureBasis: PressureBasis
    public let inletAbsolutePressureMPa: Double?
    public let exhaustAbsolutePressureMPa: Double?
    public let outcome: Result<TurbineCylinderResult, TurbineReviewError>

    public var id: PressureReviewEnd { changedEnd }

    public var result: TurbineCylinderResult? { try? outcome.get() }

    public var error: TurbineReviewError? {
        if case .failure(let error) = outcome { error } else { nil }
    }
}

/// 一次复核的完整报告。`input` 为原始请求（复核与复制依据）；结果内的 `input`
/// 是换算为绝压后的归一化输入，仅用于计算。
public struct TurbinePressureReview: Sendable, Equatable {
    public let input: TurbineCylinderReviewInput
    public let main: Result<TurbineCylinderResult, TurbineReviewError>
    /// 主工况两端绝压（换算成功时有值，即便随后求解失败）。
    public let inletAbsolutePressureMPa: Double?
    public let exhaustAbsolutePressureMPa: Double?
    public let triggers: [TurbinePressureReviewTrigger]
    /// 按进汽、排汽、两端顺序；未触发时为空。
    public let candidates: [TurbinePressureCandidate]
    /// 主工况成功时的扩展估算。
    public let extendedEstimate: TurbineExtendedEstimate?

    public var result: TurbineCylinderResult? { try? main.get() }

    public var error: TurbineReviewError? {
        if case .failure(let error) = main { error } else { nil }
    }

    public var isCandidateCheckTriggered: Bool { !triggers.isEmpty }

    /// 已触发且三个候选全部失败（区别于未触发）。
    public var allCandidatesFailed: Bool {
        isCandidateCheckTriggered && !candidates.isEmpty && candidates.allSatisfy { $0.result == nil }
    }
}

// MARK: - Review entry

extension TurbineCylinderAnalyzer {

    /// 触发口径候选检查的主工况诊断代码。
    public static let candidateTriggerFindingIDs: [String] = [
        "EFFICIENCY_OVER_100", "EFFICIENCY_UNUSUALLY_HIGH", "ENTROPY_DECREASE",
    ]

    /// 口径复核：校验原始字段 → 两端分别换算绝压 → 主工况单次求解 → 按规则检查三个候选。
    /// 同一请求最多求解一次主工况与三个候选；候选不递归。
    public static func review(_ input: TurbineCylinderReviewInput) -> TurbinePressureReview {
        if let error = validate(input) {
            return TurbinePressureReview(
                input: input, main: .failure(error),
                inletAbsolutePressureMPa: nil, exhaustAbsolutePressureMPa: nil,
                triggers: [], candidates: [], extendedEstimate: nil
            )
        }

        let main = solveReview(input)
        let triggers = triggers(for: main.outcome)
        let candidates: [TurbinePressureCandidate] = triggers.isEmpty ? [] : PressureReviewEnd.allCases.map { end in
            let flipped = input.flippingBasis(of: end)
            let solved = solveReview(flipped)
            return TurbinePressureCandidate(
                changedEnd: end,
                inletPressureBasis: flipped.inletPressureBasis,
                exhaustPressureBasis: flipped.exhaustPressureBasis,
                inletAbsolutePressureMPa: solved.inletAbsMPa,
                exhaustAbsolutePressureMPa: solved.exhaustAbsMPa,
                outcome: solved.outcome
            )
        }

        var outcome = main.outcome
        var estimate: TurbineExtendedEstimate?
        if case .success(let result) = main.outcome {
            switch extendedEstimate(for: result, massFlowTPerHour: input.massFlowTPerHour) {
            case .success(let value): estimate = value
            case .failure(let error): outcome = .failure(error)
            }
        }

        return TurbinePressureReview(
            input: input, main: outcome,
            inletAbsolutePressureMPa: main.inletAbsMPa, exhaustAbsolutePressureMPa: main.exhaustAbsMPa,
            triggers: outcome == main.outcome ? triggers : [],
            candidates: outcome == main.outcome ? candidates : [],
            extendedEstimate: estimate
        )
    }

    // MARK: Validation

    /// 原始字段校验，先于压力换算，避免非法干度等被压差错误遮蔽。负表压允许。
    static func validate(_ input: TurbineCylinderReviewInput) -> TurbineReviewError? {
        let finite: [(Double, TurbineReviewInputField)] = [
            (input.inletPressureMPa, .inletPressure),
            (input.inletTemperatureC, .inletTemperature),
            (input.exhaustPressureMPa, .exhaustPressure),
            (input.atmosphericPressurePa, .atmosphericPressure),
        ]
        for (value, field) in finite where !value.isFinite {
            return .nonFiniteInput(field: field)
        }
        switch input.exhaust {
        case .pressureTemperature(let t):
            if !t.isFinite { return .nonFiniteInput(field: .exhaustTemperature) }
        case .pressureQuality(let x):
            if !x.isFinite { return .nonFiniteInput(field: .exhaustQuality) }
        case .pressureEnthalpy(let h):
            if !h.isFinite { return .nonFiniteInput(field: .exhaustEnthalpy) }
        }
        if let m = input.massFlowTPerHour, !m.isFinite { return .nonFiniteInput(field: .massFlow) }

        if input.atmosphericPressurePa <= 0 { return .nonPositiveAtmosphericPressure(pa: input.atmosphericPressurePa) }
        if case .pressureQuality(let x) = input.exhaust, !(0.0...1.0).contains(x) { return .qualityOutOfRange(x) }
        if let m = input.massFlowTPerHour, m < 0 { return .negativeMassFlow(m) }
        return nil
    }

    // MARK: Single solve

    private struct ReviewSolve {
        let inletAbsMPa: Double?
        let exhaustAbsMPa: Double?
        let outcome: Result<TurbineCylinderResult, TurbineReviewError>
    }

    /// 换算两端绝压并单次求解（无整体翻转提示）。假定 `validate` 已通过。
    private static func solveReview(_ input: TurbineCylinderReviewInput) -> ReviewSolve {
        let p1: Double, p2: Double
        do {
            p1 = try absolute(input.inletPressureMPa, input.inletPressureBasis, .inletPressure, input)
            p2 = try absolute(input.exhaustPressureMPa, input.exhaustPressureBasis, .exhaustPressure, input)
        } catch let error as TurbineReviewError {
            return ReviewSolve(inletAbsMPa: nil, exhaustAbsMPa: nil, outcome: .failure(error))
        } catch {
            return ReviewSolve(inletAbsMPa: nil, exhaustAbsMPa: nil,
                               outcome: .failure(.nonFiniteInput(field: .atmosphericPressure)))
        }

        func fail(_ error: TurbineReviewError) -> ReviewSolve {
            ReviewSolve(inletAbsMPa: p1, exhaustAbsMPa: p2, outcome: .failure(error))
        }
        guard p1 > 0 else { return fail(.nonPositiveAbsolutePressure(field: .inletPressure, absoluteMPa: p1)) }
        guard p2 > 0 else { return fail(.nonPositiveAbsolutePressure(field: .exhaustPressure, absoluteMPa: p2)) }

        let normalized = TurbineCylinderInput(
            inletPressureMPa: p1, inletTemperatureC: input.inletTemperatureC,
            exhaustPressureMPa: p2, exhaust: input.exhaust,
            pressureBasis: .absolute, atmosphericPressurePa: input.atmosphericPressurePa,
            massFlowTPerHour: input.massFlowTPerHour, preset: input.preset
        )
        do {
            let result = try solve(normalized, includeBasisFlipHint: false)
            return ReviewSolve(inletAbsMPa: p1, exhaustAbsMPa: p2, outcome: .success(result))
        } catch let error as TurbineDiagnosticError {
            return fail(.calculation(error))
        } catch {
            return fail(.calculation(.propertyLookup(.outOfRange(error.localizedDescription))))
        }
    }

    private static func absolute(
        _ value: Double, _ basis: PressureBasis, _ field: TurbineReviewInputField,
        _ input: TurbineCylinderReviewInput
    ) throws -> Double {
        let p: Double
        do {
            p = try SteamUnitConverter.convertPressure(
                value, from: .mpa, fromBasis: basis, to: .mpa, toBasis: .absolute,
                atmosphericPressurePa: input.atmosphericPressurePa
            )
        } catch let error as UnitConversionError {
            throw TurbineReviewError.calculation(.unitConversion(error))
        }
        guard p.isFinite else { throw TurbineReviewError.derivedValueNotFinite(field: field) }
        return p
    }

    // MARK: Triggers

    private static func triggers(
        for outcome: Result<TurbineCylinderResult, TurbineReviewError>
    ) -> [TurbinePressureReviewTrigger] {
        switch outcome {
        case .success(let result):
            let ids = Set(result.findings.map(\.id))
            return candidateTriggerFindingIDs.filter(ids.contains).map { .finding(id: $0) }
        case .failure(let error):
            let triggers: Bool = switch error {
            case .nonPositiveAbsolutePressure: true
            case .calculation(.exhaustPressureNotBelowInlet),
                 .calculation(.nonPositiveIsentropicDrop),
                 .calculation(.outletSaturatedOrWet),
                 .calculation(.propertyLookup(.atSaturationLine)):
                true
            default: false
            }
            return triggers ? [.mainError(code: error.code)] : []
        }
    }

    // MARK: Extended estimate

    private static func extendedEstimate(
        for result: TurbineCylinderResult, massFlowTPerHour: Double?
    ) -> Result<TurbineExtendedEstimate, TurbineReviewError> {
        guard let m = massFlowTPerHour else { return .success(.flowMissing) }
        guard m > 0 else { return .success(.zeroFlow) }
        let drop = result.actualEnthalpyDropKJPerKg
        guard drop > 0 else { return .success(.notApplicable(actualEnthalpyDropKJPerKg: drop)) }
        let power = m * drop / 3600.0
        let rate = 3600.0 / drop
        guard power.isFinite, rate.isFinite else { return .failure(.derivedValueNotFinite(field: .massFlow)) }
        return .success(.singleFlow(massFlowTPerHour: m, internalPowerMW: power, internalSteamRateKgPerKWh: rate))
    }
}
