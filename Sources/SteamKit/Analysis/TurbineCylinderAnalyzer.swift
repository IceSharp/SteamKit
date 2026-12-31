//
//  TurbineCylinderAnalyzer.swift
//  SteamKit
//
//  汽缸相对内效率诊断：进汽 / 等熵排汽 / 实际排汽三态 + 结构化异常诊断。
//  物性全部复用 `SteamTable`（IF97），压力基准换算复用 `SteamUnitConverter`。
//

import Foundation

// MARK: - Presets

/// 汽缸类型预设，提供相对内效率的典型筛查区间与注意限。
///
/// - Important: 以下区间是**典型工程筛查经验值**（screening heuristics），
///   用于提示“数值是否值得复核”，并非设计保证值或验收标准。具体机组请以
///   制造厂热平衡图与性能试验数据为准。
public enum CylinderPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case hp
    case ip
    case backPressure
    case lp
    case general

    public var id: Self { self }

    public var name: String {
        switch self {
        case .hp: "高压缸"
        case .ip: "中压缸"
        case .backPressure: "背压供汽"
        case .lp: "低压缸"
        case .general: "通用"
        }
    }

    /// 典型相对内效率区间 (%)。
    public var typicalBandPercent: ClosedRange<Double> {
        switch self {
        case .hp: 78...90
        case .ip: 82...93
        case .backPressure: 72...86
        case .lp: 74...87
        case .general: 65...92
        }
    }

    /// 低于该值给出 `EFFICIENCY_LOW` (%)。
    public var cautionLowPercent: Double {
        switch self {
        case .hp: 75
        case .ip: 78
        case .backPressure: 68
        case .lp: 70
        case .general: 60
        }
    }

    /// 高于该值（且 ≤ 100%）给出 `EFFICIENCY_UNUSUALLY_HIGH` (%)。
    public var cautionHighPercent: Double {
        switch self {
        case .hp: 93
        case .ip: 95
        case .backPressure: 90
        case .lp: 91
        case .general: 95
        }
    }

    /// 预设补充说明。
    public var note: String? {
        switch self {
        case .lp: "低压缸末级通常处于湿蒸汽区，排汽请使用 P-x 或 P-h 方式输入并关注排汽湿度。"
        default: nil
        }
    }
}

// MARK: - Inputs

/// 实际排汽状态的给定方式。
public enum ExhaustSpecification: Sendable, Codable, Equatable {
    /// 过热排汽：已知排汽温度（默认方式）。
    case pressureTemperature(temperatureC: Double)
    /// 湿蒸汽排汽：已知排汽干度 x（0.0...1.0），常用于低压缸末级。
    case pressureQuality(quality: Double)
    /// 直接给定排汽比焓（例如由热平衡反算）。
    case pressureEnthalpy(enthalpyKJPerKg: Double)
}

/// 汽缸效率诊断输入。压力数值按 `pressureBasis` 解释，单位 MPa。
public struct TurbineCylinderInput: Sendable, Codable, Equatable {
    public var inletPressureMPa: Double
    public var inletTemperatureC: Double
    public var exhaustPressureMPa: Double
    public var exhaust: ExhaustSpecification
    public var pressureBasis: PressureBasis
    public var atmosphericPressurePa: Double
    /// 可选进汽流量 (t/h)；> 0 时输出内功率与汽耗率。
    public var massFlowTPerHour: Double?
    public var preset: CylinderPreset

    public init(
        inletPressureMPa: Double,
        inletTemperatureC: Double,
        exhaustPressureMPa: Double,
        exhaust: ExhaustSpecification,
        pressureBasis: PressureBasis = .absolute,
        atmosphericPressurePa: Double = SteamUnitConverter.standardAtmospherePa,
        massFlowTPerHour: Double? = nil,
        preset: CylinderPreset = .hp
    ) {
        self.inletPressureMPa = inletPressureMPa
        self.inletTemperatureC = inletTemperatureC
        self.exhaustPressureMPa = exhaustPressureMPa
        self.exhaust = exhaust
        self.pressureBasis = pressureBasis
        self.atmosphericPressurePa = atmosphericPressurePa
        self.massFlowTPerHour = massFlowTPerHour
        self.preset = preset
    }
}

// MARK: - Errors

/// 仅在输入无法求解（非有限值、非正绝压、超出 IF97、排汽状态无法唯一确定）时抛出。
/// 物理上可疑但状态可查的工况以 `DiagnosticFinding` 形式返回，便于界面继续显示数值。
public enum TurbineDiagnosticError: Error, LocalizedError, Sendable, Equatable {
    case nonFiniteInput(field: String)
    case nonPositiveAbsolutePressure(field: String, absoluteMPa: Double)
    case exhaustPressureNotBelowInlet(inletAbsMPa: Double, exhaustAbsMPa: Double)
    case qualityOutOfRange(Double)
    /// P-T 排汽方式下排汽温度不高于 Tsat + 0.5 ℃：P-T 无法确定湿蒸汽状态。
    case outletSaturatedOrWet(exhaustTempC: Double, saturationTempC: Double)
    case nonPositiveIsentropicDrop(Double)
    case unitConversion(UnitConversionError)
    case propertyLookup(SteamError)

    /// 稳定代码，与 `DiagnosticFinding.id` 命名风格一致。
    public var code: String {
        switch self {
        case .nonFiniteInput: "NON_FINITE_INPUT"
        case .nonPositiveAbsolutePressure: "NON_POSITIVE_ABSOLUTE_PRESSURE"
        case .exhaustPressureNotBelowInlet: "EXHAUST_PRESSURE_NOT_BELOW_INLET"
        case .qualityOutOfRange: "QUALITY_OUT_OF_RANGE"
        case .outletSaturatedOrWet: "OUTLET_SATURATED_OR_WET"
        case .nonPositiveIsentropicDrop: "NON_POSITIVE_ISENTROPIC_DROP"
        case .unitConversion: "UNIT_CONVERSION"
        case .propertyLookup: "PROPERTY_LOOKUP"
        }
    }

    public var errorDescription: String? {
        switch self {
        case let .nonFiniteInput(field):
            return "\(field) 不是有效数值"
        case let .nonPositiveAbsolutePressure(field, p):
            return String(format: "%@ 绝压为 %.6g MPa(a)，必须大于 0；请检查表压/绝压基准", field, p)
        case let .exhaustPressureNotBelowInlet(p1, p2):
            return String(format: "排汽绝压 %.4f MPa(a) 必须低于进汽绝压 %.4f MPa(a)", p2, p1)
        case let .qualityOutOfRange(x):
            return String(format: "排汽干度 x = %.4f 超出 0 ~ 1", x)
        case let .outletSaturatedOrWet(t2, tSat):
            let advice = "请改用 P-x（干度）或 P-h（焓值）排汽方式，干度或焓值需另有来源"
            let margin = TurbineCylinderAnalyzer.saturationMarginC
            let dt = t2 - tSat
            if abs(dt) < 1e-9 {
                return String(format: "排汽温度 %.2f ℃ 正处该压力下饱和温度，P-T 无法区分干饱和蒸汽与湿蒸汽；%@", t2, advice)
            } else if dt < 0 {
                return String(format: "排汽温度 %.2f ℃ 低于该压力下饱和温度 %.2f ℃（差 %.2f ℃），P-T 将落入过冷水区，不能代表排汽状态；%@", t2, tSat, -dt, advice)
            }
            return String(format: "排汽温度 %.2f ℃ 仅高于饱和温度 %.2f ℃ 约 %.2f ℃，未越过 %.1f ℃ 工程保护裕量（物理上 P-T 仍可求解，但测温误差足以掩盖带湿）；%@", t2, tSat, dt, margin, advice)
        case let .nonPositiveIsentropicDrop(dh):
            return String(format: "等熵焓降 %.3f kJ/kg 不为正，无法计算相对内效率", dh)
        case let .unitConversion(error):
            return error.errorDescription
        case let .propertyLookup(error):
            return error.errorDescription
        }
    }
}

// MARK: - Result

public struct TurbineCylinderResult: Sendable, Codable, Equatable {
    public let input: TurbineCylinderInput
    public let inletAbsolutePressureMPa: Double
    public let exhaustAbsolutePressureMPa: Double

    /// 状态 1：进汽。
    public let inletState: SteamState
    /// 状态 2s：等熵排汽 (P2, s1)。
    public let isentropicExhaustState: SteamState
    /// 状态 2：实际排汽。
    public let actualExhaustState: SteamState

    public let actualEnthalpyDropKJPerKg: Double
    public let isentropicEnthalpyDropKJPerKg: Double
    public let relativeInternalEfficiencyPercent: Double
    public let entropyIncreaseKJPerKgK: Double

    /// 进汽过热度 (℃)；超临界进汽为 nil。
    public let inletSuperheatC: Double?
    /// 排汽压力下饱和温度 (℃)；超临界排汽压力为 nil。
    public let exhaustSaturationTempC: Double?
    /// 排汽过热度 (℃)，仅过热排汽有值。
    public let exhaustSuperheatC: Double?
    /// 实际排汽干度，仅在饱和/两相区有值。
    public let exhaustQuality: Double?
    /// 等熵排汽干度，仅在饱和/两相区有值。
    public let isentropicExhaustQuality: Double?

    /// 内功率 (MW)，需提供流量。
    public let internalPowerMW: Double?
    /// 汽耗率 (kg/(kW·h))，需提供流量且实际焓降为正。
    public let steamRateKgPerKWh: Double?

    public let findings: [DiagnosticFinding]

    public var overallSeverity: DiagnosticSeverity { findings.overallSeverity }
}

// MARK: - Analyzer

/// 汽缸相对内效率诊断引擎（无状态、纯函数）。
public enum TurbineCylinderAnalyzer {

    /// 排汽 P-T 方式下判定“可能已饱和/带湿”的过热度阈值 (℃)。
    public static let saturationMarginC: Double = 0.5
    /// 进汽过热度低于该值给出 `INLET_LOW_SUPERHEAT` (℃)。
    public static let inletLowSuperheatC: Double = 10
    /// 排汽干度低于该值给出 `EXHAUST_WETNESS_RISK`。
    public static let exhaustWetnessLimit: Double = 0.88
    /// 熵减判定容差 (kJ/(kg·K))。
    public static let entropyTolerance: Double = 1e-4
    /// 基准互换提示的“合理效率”区间 (%)。
    public static let plausibleFlippedEfficiencyPercent: ClosedRange<Double> = 50...95

    public static func analyze(_ input: TurbineCylinderInput) throws -> TurbineCylinderResult {
        try solve(input, includeBasisFlipHint: true)
    }

    /// 单次求解：压力按 `input.pressureBasis` 解释。`includeBasisFlipHint` 仅供旧入口
    /// `analyze` 使用；口径复核 (`review`) 自行给出独立候选，不附加整体翻转文案。
    static func solve(_ input: TurbineCylinderInput, includeBasisFlipHint: Bool) throws -> TurbineCylinderResult {
        let e = try evaluate(input)

        let h1 = e.inlet.enthalpy, h2 = e.actual.enthalpy, h2s = e.ideal.enthalpy
        let actualDrop = h1 - h2
        let isentropicDrop = h1 - h2s
        let efficiency = actualDrop / isentropicDrop * 100.0
        let entropyIncrease = e.actual.entropy - e.inlet.entropy

        let inletSuperheat = e.inletTsat.map { e.inlet.temperatureC - $0 }
        let exhaustSuperheat: Double? = e.exhaustTsat.flatMap { tSat in
            e.actual.quality == nil && e.actual.temperatureC > tSat ? e.actual.temperatureC - tSat : nil
        }

        var power: Double?
        var steamRate: Double?
        if let m = input.massFlowTPerHour, m > 0 {
            power = m * actualDrop / 3600.0
            steamRate = actualDrop > 0 ? 3600.0 / actualDrop : nil
        }

        let findings = diagnose(
            input: input, e: e,
            actualDrop: actualDrop, isentropicDrop: isentropicDrop,
            efficiency: efficiency, entropyIncrease: entropyIncrease,
            inletSuperheat: inletSuperheat, includeBasisFlipHint: includeBasisFlipHint
        )

        return TurbineCylinderResult(
            input: input,
            inletAbsolutePressureMPa: e.p1,
            exhaustAbsolutePressureMPa: e.p2,
            inletState: e.inlet,
            isentropicExhaustState: e.ideal,
            actualExhaustState: e.actual,
            actualEnthalpyDropKJPerKg: actualDrop,
            isentropicEnthalpyDropKJPerKg: isentropicDrop,
            relativeInternalEfficiencyPercent: efficiency,
            entropyIncreaseKJPerKgK: entropyIncrease,
            inletSuperheatC: inletSuperheat,
            exhaustSaturationTempC: e.exhaustTsat,
            exhaustSuperheatC: exhaustSuperheat,
            exhaustQuality: e.actual.quality,
            isentropicExhaustQuality: e.ideal.quality,
            internalPowerMW: power,
            steamRateKgPerKWh: steamRate,
            findings: findings
        )
    }

    // MARK: State evaluation

    private struct Evaluation {
        let p1: Double
        let p2: Double
        let inlet: SteamState
        let ideal: SteamState
        let actual: SteamState
        let inletTsat: Double?
        let exhaustTsat: Double?
    }

    private static func evaluate(_ input: TurbineCylinderInput) throws -> Evaluation {
        try requireFinite(input.inletPressureMPa, "进汽压力")
        try requireFinite(input.inletTemperatureC, "进汽温度")
        try requireFinite(input.exhaustPressureMPa, "排汽压力")
        try requireFinite(input.atmosphericPressurePa, "当地大气压")
        if let m = input.massFlowTPerHour { try requireFinite(m, "进汽流量") }
        switch input.exhaust {
        case let .pressureTemperature(t): try requireFinite(t, "排汽温度")
        case let .pressureQuality(x): try requireFinite(x, "排汽干度")
        case let .pressureEnthalpy(h): try requireFinite(h, "排汽比焓")
        }

        let p1 = try absoluteMPa(input.inletPressureMPa, input)
        let p2 = try absoluteMPa(input.exhaustPressureMPa, input)
        guard p1 > 0 else { throw TurbineDiagnosticError.nonPositiveAbsolutePressure(field: "进汽压力", absoluteMPa: p1) }
        guard p2 > 0 else { throw TurbineDiagnosticError.nonPositiveAbsolutePressure(field: "排汽压力", absoluteMPa: p2) }
        guard p2 < p1 else {
            throw TurbineDiagnosticError.exhaustPressureNotBelowInlet(inletAbsMPa: p1, exhaustAbsMPa: p2)
        }

        let inlet = try lookup { try SteamTable.fromPT(pressureMPa: p1, temperatureC: input.inletTemperatureC) }
        let ideal = try lookup { try SteamTable.fromPS(pressureMPa: p2, entropy: inlet.entropy) }
        let inletTsat = saturationTemperature(p1)
        let exhaustTsat = saturationTemperature(p2)

        let actual: SteamState
        switch input.exhaust {
        case let .pressureTemperature(t2):
            if let tSat = exhaustTsat, t2 <= tSat + saturationMarginC {
                throw TurbineDiagnosticError.outletSaturatedOrWet(exhaustTempC: t2, saturationTempC: tSat)
            }
            actual = try lookup { try SteamTable.fromPT(pressureMPa: p2, temperatureC: t2) }
        case let .pressureQuality(x):
            guard (0.0...1.0).contains(x) else { throw TurbineDiagnosticError.qualityOutOfRange(x) }
            actual = try lookup { try SteamTable.fromPx(pressureMPa: p2, quality: x) }
        case let .pressureEnthalpy(h2):
            actual = try lookup { try SteamTable.fromPH(pressureMPa: p2, enthalpy: h2) }
        }

        let isentropicDrop = inlet.enthalpy - ideal.enthalpy
        guard isentropicDrop > 1e-9 else {
            throw TurbineDiagnosticError.nonPositiveIsentropicDrop(isentropicDrop)
        }

        return Evaluation(p1: p1, p2: p2, inlet: inlet, ideal: ideal, actual: actual,
                          inletTsat: inletTsat, exhaustTsat: exhaustTsat)
    }

    // MARK: Diagnostics

    private static func diagnose(
        input: TurbineCylinderInput,
        e: Evaluation,
        actualDrop: Double,
        isentropicDrop: Double,
        efficiency: Double,
        entropyIncrease: Double,
        inletSuperheat: Double?,
        includeBasisFlipHint: Bool
    ) -> [DiagnosticFinding] {
        var findings: [DiagnosticFinding] = []
        let preset = input.preset
        let band = preset.typicalBandPercent
        let etaText = fmt(efficiency, 2)

        let negativeDrop = e.actual.enthalpy >= e.inlet.enthalpy
        if negativeDrop {
            findings.append(.init(
                id: "NEGATIVE_ENTHALPY_DROP", severity: .critical,
                title: "实际焓降非正",
                detail: "排汽比焓 \(fmt(e.actual.enthalpy, 1)) kJ/kg ≥ 进汽比焓 \(fmt(e.inlet.enthalpy, 1)) kJ/kg（实际焓降 \(fmt(actualDrop, 1)) kJ/kg），汽缸未对外做功。",
                likelyCause: "排汽温度测点偏高、测点位置错误（混入其他汽源）或进/排汽参数填反。"
            ))
        }

        if efficiency > 100.0 {
            var cause = "绝热膨胀的相对内效率不可能超过 100%。常见原因：表压/绝压基准混用、排汽温度测点漂移偏低、或汽缸存在外部加热/抽汽回流。"
            if includeBasisFlipHint, let flip = flippedBasisEfficiency(input) {
                cause += "若按\(flip.basis.name)解释压力，效率为 \(fmt(flip.efficiency, 2))%，回到合理范围——请先核对压力基准。"
            }
            findings.append(.init(
                id: "EFFICIENCY_OVER_100", severity: .critical,
                title: "相对内效率超过 100%",
                detail: "η_oi = \(etaText)%（实际焓降 \(fmt(actualDrop, 1)) kJ/kg > 等熵焓降 \(fmt(isentropicDrop, 1)) kJ/kg），违反绝热膨胀规律。",
                likelyCause: cause
            ))
        } else if efficiency > preset.cautionHighPercent {
            findings.append(.init(
                id: "EFFICIENCY_UNUSUALLY_HIGH", severity: .warning,
                title: "相对内效率异常偏高",
                detail: "η_oi = \(etaText)%，高于\(preset.name)注意上限 \(fmt(preset.cautionHighPercent, 0))%（典型 \(fmt(band.lowerBound, 0))–\(fmt(band.upperBound, 0))%）。",
                likelyCause: "排汽温度测点偏低（散热、测点插深不足）或压力表基准/零点误差，建议复核测点。"
            ))
        } else if efficiency < preset.cautionLowPercent && !negativeDrop {
            findings.append(.init(
                id: "EFFICIENCY_LOW", severity: .warning,
                title: "相对内效率偏低",
                detail: "η_oi = \(etaText)%，低于\(preset.name)注意下限 \(fmt(preset.cautionLowPercent, 0))%（典型 \(fmt(band.lowerBound, 0))–\(fmt(band.upperBound, 0))%）。",
                likelyCause: "可能存在级间/汽封漏汽、通流部分结垢或叶片损伤、调门节流（偏离设计工况），或排汽温度测点偏高。"
            ))
        }

        if let sh = inletSuperheat, let tSat = e.inletTsat, sh < inletLowSuperheatC {
            let title: String
            let detail: String
            let severity: DiagnosticSeverity
            if sh < 0 {
                severity = .critical
                title = "进汽低于饱和温度"
                detail = "进汽温度 \(fmt(e.inlet.temperatureC, 2)) ℃ 低于饱和温度 \(fmt(tSat, 2)) ℃（差 \(fmt(-sh, 2)) ℃），P-T 查得的是压缩水状态，效率结果不可信。"
            } else if sh <= saturationMarginC {
                severity = .critical
                title = "进汽过热度裕量不足"
                detail = "进汽仅高于饱和温度 \(fmt(tSat, 2)) ℃ 约 \(fmt(sh, 2)) ℃，未越过 \(fmt(saturationMarginC, 1)) ℃ 保护裕量；P-T 在饱和线附近无法排除带水，效率结果需复核。"
            } else {
                severity = .warning
                title = "进汽过热度偏低"
                detail = "进汽过热度仅 \(fmt(sh, 1)) ℃（< \(fmt(inletLowSuperheatC, 0)) ℃），进汽可能带水，存在水冲击风险。"
            }
            findings.append(.init(
                id: "INLET_LOW_SUPERHEAT", severity: severity, title: title, detail: detail,
                likelyCause: "核对进汽温度测点与压力基准；低过热度通常意味着上游减温过量或锅炉汽温失控。"
            ))
        }

        if let x2 = e.actual.quality, x2 < exhaustWetnessLimit {
            findings.append(.init(
                id: "EXHAUST_WETNESS_RISK", severity: .warning,
                title: "排汽湿度偏大",
                detail: "排汽干度 x = \(fmt(x2, 3))（湿度 \(fmt((1 - x2) * 100, 1))%），低于 \(fmt(exhaustWetnessLimit, 2))，末级叶片水蚀风险增加。",
                likelyCause: "背压过低或进汽温度偏低；也可能是干度估算/热平衡反算误差。"
            ))
        }

        if entropyIncrease < -entropyTolerance {
            findings.append(.init(
                id: "ENTROPY_DECREASE", severity: .critical,
                title: "膨胀过程熵减",
                detail: "s₂ − s₁ = \(fmt(entropyIncrease, 4)) kJ/(kg·K) < 0，违反绝热过程热力学第二定律。",
                likelyCause: "排汽温度测点偏低（散热损失、测点漂移）或压力基准错误，与效率超 100% 同源。"
            ))
        }

        if !findings.contains(where: { $0.severity != .normal }) {
            let position: String
            if band.contains(efficiency) {
                position = "处于\(preset.name)典型区间 \(fmt(band.lowerBound, 0))–\(fmt(band.upperBound, 0))% 内"
            } else if efficiency > band.upperBound {
                position = "略高于\(preset.name)典型区间上限 \(fmt(band.upperBound, 0))%，但未超出注意限"
            } else {
                position = "略低于\(preset.name)典型区间下限 \(fmt(band.lowerBound, 0))%，但未超出注意限"
            }
            findings.append(.init(
                id: "WITHIN_TYPICAL_BAND", severity: .normal,
                title: "效率处于合理范围",
                detail: "η_oi = \(etaText)%，\(position)。"
            ))
        }
        return findings
    }

    /// 以相反压力基准重算效率；若落入合理区间则返回，用于提示基准混用。
    private static func flippedBasisEfficiency(
        _ input: TurbineCylinderInput
    ) -> (basis: PressureBasis, efficiency: Double)? {
        var alt = input
        alt.pressureBasis = input.pressureBasis == .absolute ? .gauge : .absolute
        guard let e = try? evaluate(alt) else { return nil }
        let eta = (e.inlet.enthalpy - e.actual.enthalpy) / (e.inlet.enthalpy - e.ideal.enthalpy) * 100.0
        return plausibleFlippedEfficiencyPercent.contains(eta) ? (alt.pressureBasis, eta) : nil
    }

    // MARK: Helpers

    private static func requireFinite(_ value: Double, _ field: String) throws {
        guard value.isFinite else { throw TurbineDiagnosticError.nonFiniteInput(field: field) }
    }

    private static func absoluteMPa(_ value: Double, _ input: TurbineCylinderInput) throws -> Double {
        do {
            return try SteamUnitConverter.convertPressure(
                value, from: .mpa, fromBasis: input.pressureBasis,
                to: .mpa, toBasis: .absolute,
                atmosphericPressurePa: input.atmosphericPressurePa
            )
        } catch let error as UnitConversionError {
            throw TurbineDiagnosticError.unitConversion(error)
        }
    }

    private static func lookup(_ body: () throws -> SteamState) throws -> SteamState {
        do {
            return try body()
        } catch let error as SteamError {
            throw TurbineDiagnosticError.propertyLookup(error)
        }
    }

    /// 亚临界压力下的饱和温度；超临界返回 nil。
    private static func saturationTemperature(_ pMPa: Double) -> Double? {
        pMPa < SteamTable.criticalPressureMPa ? try? SteamTable.saturationTempC(pressureMPa: pMPa) : nil
    }

    private static func fmt(_ value: Double, _ digits: Int) -> String {
        String(format: "%.\(digits)f", value)
    }
}
