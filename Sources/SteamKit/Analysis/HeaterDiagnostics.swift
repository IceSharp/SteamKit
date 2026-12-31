import Foundation

// 闭式表面式回热加热器的端差体检（可缺测点）与热平衡复核。
// 物性、TTD/DCA 与热平衡全部复用 HeaterAnalyzer；本文件只补充部分测点计算、
// 分类失败原因和工程诊断，不另建加热器计算引擎。

// MARK: - Classified failure

/// `HeaterAnalyzer` 热平衡及端差体检的分类拒绝：稳定代码 + 相关输入，供界面标注输入行。
public struct HeaterBalanceError: Error, LocalizedError, Sendable, Equatable {
    public enum Code: String, Sendable, Codable, CaseIterable {
        case invalidInput = "INVALID_INPUT"
        case nonPositiveAbsolutePressure = "NON_POSITIVE_ABSOLUTE_PRESSURE"
        case invalidSteamState = "INVALID_STEAM_STATE"
        case liquidStateInvalid = "LIQUID_STATE_INVALID"
        case drainNotLiquid = "DRAIN_NOT_LIQUID"
        case feedwaterNotHeated = "FEEDWATER_NOT_HEATED"
        case negativeDCA = "NEGATIVE_DCA"
        case outletAboveSteamTemperature = "OUTLET_ABOVE_STEAM_TEMPERATURE"
        case nonPositiveSteamRelease = "NON_POSITIVE_STEAM_RELEASE"
        case negativeExtractionFlow = "NEGATIVE_EXTRACTION_FLOW"
        case insufficientDesuperheat = "INSUFFICIENT_DESUPERHEAT"
        case nonFiniteResult = "NON_FINITE_RESULT"

        /// 简明中文标题。
        public var title: String {
            switch self {
            case .invalidInput: "输入超出有效范围"
            case .nonPositiveAbsolutePressure: "绝对压力必须大于零"
            case .invalidSteamState: "进汽状态无效"
            case .liquidStateInvalid: "给水不是液态或超出范围"
            case .drainNotLiquid: "疏水温度高于汽侧饱和温度"
            case .feedwaterNotHeated: "给水出口温度低于进口"
            case .negativeDCA: "下端差为负"
            case .outletAboveSteamTemperature: "给水出口高于进汽温度"
            case .nonPositiveSteamRelease: "抽汽放热不为正"
            case .negativeExtractionFlow: "计算抽汽量为负"
            case .insufficientDesuperheat: "负上端差缺少过热热量"
            case .nonFiniteResult: "计算出现非有限值"
            }
        }
    }

    public enum Field: String, Sendable, Codable, CaseIterable {
        case shellPressure, steamCondition, feedwaterPressure, feedwaterInlet, feedwaterOutlet
        case drain, feedwaterFlow, incomingDrains, heatLoss
    }

    public let code: Code
    public let fields: [Field]
    public let message: String
    /// The original property/validation error, rethrown unchanged by `analyzePerformance`.
    public let underlying: SteamError?

    public init(_ code: Code, _ fields: [Field], _ message: String, underlying: SteamError? = nil) {
        self.code = code
        self.fields = fields
        self.message = message
        self.underlying = underlying
    }

    public var errorDescription: String? { message }

    static func tag<T>(_ code: Code, _ fields: [Field], _ body: () throws -> T) throws(HeaterBalanceError) -> T {
        do {
            return try body()
        } catch let error as SteamError {
            throw HeaterBalanceError(code, fields, error.errorDescription ?? "\(error)", underlying: error)
        } catch {
            throw HeaterBalanceError(code, fields, error.localizedDescription)
        }
    }
}

// MARK: - Presets & references

/// 设备类型。只决定诊断指引与经验筛查带，不改写任何输入。
public enum HeaterPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case highPressure
    case lowPressure
    case general

    public var id: Self { self }

    public var name: String {
        switch self {
        case .highPressure: "高压加热器"
        case .lowPressure: "低压加热器"
        case .general: "通用表面式加热器"
        }
    }

    public var shortName: String {
        switch self {
        case .highPressure: "高压加热器"
        case .lowPressure: "低压加热器"
        case .general: "通用"
        }
    }

    /// 无设计值时的经验筛查带（℃）。量级参照 HEI 闭式给水加热器常见设计：带去过热段
    /// TTD 约 −1.7…0 ℃，无去过热段约 2.8 ℃；DCA 约 5.6 ℃。非设计保证值或验收标准。
    public var typicalTTDC: ClosedRange<Double> {
        switch self {
        case .highPressure: -2...3
        case .lowPressure: 1...6
        case .general: -2...6
        }
    }

    /// TTD 高于该值（且未提供设计值）时给出经验筛查提示（℃）。
    public var cautionTTDAboveC: Double {
        switch self {
        case .highPressure: 5
        case .lowPressure: 8
        case .general: 8
        }
    }

    public var typicalDCAC: ClosedRange<Double> {
        switch self {
        case .highPressure, .lowPressure: 5...10
        case .general: 3...12
        }
    }

    public var cautionDCAAboveC: Double {
        switch self {
        case .highPressure, .lowPressure: 12
        case .general: 14
        }
    }

    /// 是否通常设有去过热段（负TTD可由设计解释）。
    public var usuallyHasDesuperheatingZone: Bool { self == .highPressure }

    public var note: String {
        switch self {
        case .highPressure: "高加通常设去过热段和疏水冷却段，小幅负上端差可属设计工况。"
        case .lowPressure: "低加多数不设去过热段；部分低加无疏水冷却段，此时下端差不具判别意义。"
        case .general: "未区分结构；筛查带较宽，建议填写设计端差。"
        }
    }
}

/// 可选设计参考值（℃）；有值时以设计偏差代替经验筛查带。
public struct HeaterDesignReference: Codable, Sendable, Equatable {
    public let terminalTempDifferenceC: Double?
    public let drainCoolerApproachC: Double?

    public init(terminalTempDifferenceC: Double? = nil, drainCoolerApproachC: Double? = nil) {
        self.terminalTempDifferenceC = terminalTempDifferenceC
        self.drainCoolerApproachC = drainCoolerApproachC
    }

    public static let none = HeaterDesignReference()
}

// MARK: - Temperature screening

extension HeaterAnalyzer {
    /// 实际端差高于设计值超过该偏差（℃）时提示注意；约合 5 ℉，是经验筛查阈值而非故障判据。
    public static let designDeviationCautionC = 3.0
    /// 物理约束的测温容差（℃）：越界不超过该值按“注意”（可能为测量误差），超过按“严重”。
    public static let temperatureMeasurementToleranceC = 1.0

    /// 汽侧压力为绝压（MPa(a)）；缺测量填 nil，依赖它的结果也为 nil，绝不以 0 代替。
    public struct TemperatureScreeningInput: Codable, Sendable, Equatable {
        public let shellPressureMPa: Double?
        public let feedwaterInletTempC: Double?
        public let feedwaterOutletTempC: Double?
        public let drainOutletTempC: Double?
        public let preset: HeaterPreset
        public let design: HeaterDesignReference

        public init(shellPressureMPa: Double?, feedwaterInletTempC: Double?, feedwaterOutletTempC: Double?,
                    drainOutletTempC: Double?, preset: HeaterPreset = .general,
                    design: HeaterDesignReference = .none) {
            self.shellPressureMPa = shellPressureMPa
            self.feedwaterInletTempC = feedwaterInletTempC
            self.feedwaterOutletTempC = feedwaterOutletTempC
            self.drainOutletTempC = drainOutletTempC
            self.preset = preset
            self.design = design
        }
    }

    public struct TemperatureScreeningResult: Codable, Sendable, Equatable {
        public let input: TemperatureScreeningInput
        /// Tsat(Ps)。
        public let saturationTempC: Double?
        /// TTD = Tsat(Ps) − Two，允许为负。
        public let terminalTempDifferenceC: Double?
        /// DCA = Td − Twi。
        public let drainCoolerApproachC: Double?
        /// ΔTw = Two − Twi。
        public let feedwaterTempRiseC: Double?
        /// ΔTsub = Tsat(Ps) − Td。
        public let drainSubcoolingC: Double?
        /// TTD − 设计TTD。
        public let terminalTempDifferenceDeviationC: Double?
        /// DCA − 设计DCA。
        public let drainCoolerApproachDeviationC: Double?
        public let findings: [DiagnosticFinding]

        /// 至少有一项温度结果。
        public var hasAnyResult: Bool {
            [terminalTempDifferenceC, drainCoolerApproachC, feedwaterTempRiseC, drainSubcoolingC]
                .contains { $0 != nil }
        }
    }

    /// 由可得测点分别计算 TTD、DCA、温升与疏水过冷度；缺测点只使依赖它的结果缺省。
    /// 物理越界（给水降温、DCA 为负、疏水高于饱和温度）作为诊断返回，不抛出；
    /// 仅无效输入（非有限、绝压 ≤ 0、超出 IF97 液态/饱和范围）抛出 `HeaterBalanceError`。
    public static func screenTemperatures(
        _ input: TemperatureScreeningInput
    ) throws(HeaterBalanceError) -> TemperatureScreeningResult {
        try validateTemperature(input.feedwaterInletTempC, "给水进口温度", .feedwaterInlet)
        try validateTemperature(input.feedwaterOutletTempC, "给水出口温度", .feedwaterOutlet)
        try validateTemperature(input.drainOutletTempC, "疏水出口温度", .drain)
        for (value, name) in [(input.design.terminalTempDifferenceC, "设计上端差"),
                              (input.design.drainCoolerApproachC, "设计下端差")] {
            if let value, !value.isFinite { throw HeaterBalanceError(.invalidInput, [], "\(name)须为有限值") }
        }

        var ts: Double?
        if let p = input.shellPressureMPa {
            ts = try saturationTemperature(shellPressureMPa: p)
        }

        let twi = input.feedwaterInletTempC, two = input.feedwaterOutletTempC, td = input.drainOutletTempC
        let ttd = zip2(ts, two, -)
        let dca = zip2(td, twi, -)
        let rise = zip2(two, twi, -)
        let subcooling = zip2(ts, td, -)
        let ttdDeviation = zip2(ttd, input.design.terminalTempDifferenceC, -)
        let dcaDeviation = zip2(dca, input.design.drainCoolerApproachC, -)

        let partial = TemperatureScreeningResult(
            input: input, saturationTempC: ts, terminalTempDifferenceC: ttd, drainCoolerApproachC: dca,
            feedwaterTempRiseC: rise, drainSubcoolingC: subcooling,
            terminalTempDifferenceDeviationC: ttdDeviation, drainCoolerApproachDeviationC: dcaDeviation,
            findings: [])
        return TemperatureScreeningResult(
            input: input, saturationTempC: ts, terminalTempDifferenceC: ttd, drainCoolerApproachC: dca,
            feedwaterTempRiseC: rise, drainSubcoolingC: subcooling,
            terminalTempDifferenceDeviationC: ttdDeviation, drainCoolerApproachDeviationC: dcaDeviation,
            findings: screeningFindings(partial, negativeTTD: .unverified))
    }

    /// Tsat(Ps) with the classified validation shared by every heater workflow.
    static func saturationTemperature(shellPressureMPa p: Double) throws(HeaterBalanceError) -> Double {
        guard p.isFinite else {
            throw HeaterBalanceError(.invalidInput, [.shellPressure], "汽侧压力不是有效数值")
        }
        guard p > 0 else {
            throw HeaterBalanceError(.nonPositiveAbsolutePressure, [.shellPressure],
                String(format: "汽侧绝压为 %.6g MPa(a)，必须大于 0；请检查表压/绝压基准与当地大气压", p))
        }
        guard p >= SteamTable.minPressureMPa, p < SteamTable.criticalPressureMPa else {
            throw HeaterBalanceError(.invalidInput, [.shellPressure],
                String(format: "汽侧绝压 %.6g MPa(a) 超出饱和区（%.6g ~ %.3f MPa），无法确定饱和温度",
                       p, SteamTable.minPressureMPa, SteamTable.criticalPressureMPa))
        }
        return try HeaterBalanceError.tag(.invalidInput, [.shellPressure]) {
            try SteamTable.saturationTempC(pressureMPa: p)
        }
    }

    static func validateTemperature(_ value: Double?, _ name: String,
                                            _ field: HeaterBalanceError.Field) throws(HeaterBalanceError) {
        guard let value else { return }
        guard value.isFinite, value >= 0, value < SteamTable.criticalTempC else {
            throw HeaterBalanceError(.invalidInput, [field],
                String(format: "%@须在 0 ~ %.3f ℃ 之间（液态水范围）", name, SteamTable.criticalTempC))
        }
    }

    static func zip2(_ a: Double?, _ b: Double?, _ op: (Double, Double) -> Double) -> Double? {
        guard let a, let b else { return nil }
        return op(a, b)
    }

    // MARK: Findings

    /// 负TTD的证据等级：温度体检无法校核过热焓；热平衡已校核必要条件。
    enum NegativeTTDEvidence {
        case unverified
        case superheatSufficient
    }

    static func screeningFindings(_ r: TemperatureScreeningResult,
                                  negativeTTD evidence: NegativeTTDEvidence) -> [DiagnosticFinding] {
        let preset = r.input.preset
        let design = r.input.design
        let tol = temperatureMeasurementToleranceC
        var findings: [DiagnosticFinding] = []

        // 1. 物理约束：给水未被加热。
        if let rise = r.feedwaterTempRiseC, rise < 0 {
            findings.append(DiagnosticFinding(
                id: "FEEDWATER_NOT_HEATED", severity: .critical,
                title: "给水出口温度低于进口",
                detail: "给水温升 \(f1(rise)) ℃ < 0。运行中的加热器给水应被加热。",
                likelyCause: "加热器可能已解列或抽汽阀关闭，或进出口测点颠倒、测点位置不对应。建议核对加热器投运状态、抽汽阀位及两侧测点标识。"))
        }

        // 2. 物理约束：DCA 为负（疏水被冷却到低于给水进口温度）。
        if let dca = r.drainCoolerApproachC, dca < 0 {
            findings.append(DiagnosticFinding(
                id: "NEGATIVE_DCA", severity: dca < -tol ? .critical : .warning,
                title: "下端差为负",
                detail: "DCA = \(f1(dca)) ℃：疏水出口温度低于给水进口温度，单一加热器内不可能出现；"
                    + (dca < -tol ? "已超出 \(f1(tol)) ℃ 测温容差。" : "在 \(f1(tol)) ℃ 测温容差内，可能为测量误差。"),
                likelyCause: "疏水测点可能在疏水调阀后或与其他疏水汇合后，给水进口测点可能受旁路或混水影响。建议核对两个测点的实际位置与仪表校准。"))
        }

        // 3. 物理约束：疏水温度高于汽侧饱和温度。
        if let sub = r.drainSubcoolingC, let ts = r.saturationTempC, let td = r.input.drainOutletTempC, sub < 0 {
            findings.append(DiagnosticFinding(
                id: "DRAIN_ABOVE_SATURATION", severity: -sub > tol ? .critical : .warning,
                title: "疏水温度高于汽侧饱和温度",
                detail: "疏水 \(f1(td)) ℃ 高于 Tsat(Ps) = \(f1(ts)) ℃ 约 \(f1(-sub)) ℃；液态疏水不应高于汽侧饱和温度。",
                likelyCause: "汽侧压力可能取自抽汽口而非壳侧、表压/绝压口径有误，或疏水测点位置不当、疏水带汽。建议核对压力测点、口径和当地大气压。"))
        }

        // 4. 上端差。
        if let ttd = r.terminalTempDifferenceC {
            if ttd < 0 {
                findings.append(negativeTTDFinding(ttd, r, evidence))
            }
            if let deviation = r.terminalTempDifferenceDeviationC, let designTTD = design.terminalTempDifferenceC {
                if deviation > designDeviationCautionC {
                    findings.append(DiagnosticFinding(
                        id: "TTD_ABOVE_DESIGN", severity: .warning,
                        title: "上端差高于设计值",
                        detail: "TTD = \(f2(ttd)) ℃，设计 \(f2(designTTD)) ℃，偏差 +\(f2(deviation)) ℃，超过 \(f1(designDeviationCautionC)) ℃ 经验筛查阈值。",
                        likelyCause: ttdCause))
                }
            } else if ttd > preset.cautionTTDAboveC {
                findings.append(DiagnosticFinding(
                    id: "TTD_ABOVE_TYPICAL", severity: .warning,
                    title: "上端差偏大",
                    detail: "TTD = \(f2(ttd)) ℃，高于\(preset.shortName)经验筛查上限 \(f1(preset.cautionTTDAboveC)) ℃（典型 \(band(preset.typicalTTDC)) ℃；未提供设计值）。",
                    likelyCause: ttdCause))
            }
        }

        // 5. 下端差（物理越界已在上面处理）。
        if let dca = r.drainCoolerApproachC, dca >= 0 {
            if let deviation = r.drainCoolerApproachDeviationC, let designDCA = design.drainCoolerApproachC {
                if deviation > designDeviationCautionC {
                    findings.append(DiagnosticFinding(
                        id: "DCA_ABOVE_DESIGN", severity: .warning,
                        title: "下端差高于设计值",
                        detail: "DCA = \(f2(dca)) ℃，设计 \(f2(designDCA)) ℃，偏差 +\(f2(deviation)) ℃，超过 \(f1(designDeviationCautionC)) ℃ 经验筛查阈值。",
                        likelyCause: dcaCause))
                }
            } else if dca > preset.cautionDCAAboveC {
                findings.append(DiagnosticFinding(
                    id: "DCA_ABOVE_TYPICAL", severity: .warning,
                    title: "下端差偏大",
                    detail: "DCA = \(f2(dca)) ℃，高于\(preset.shortName)经验筛查上限 \(f1(preset.cautionDCAAboveC)) ℃（典型 \(band(preset.typicalDCAC)) ℃；未提供设计值）。",
                    likelyCause: dcaCause))
            }
        }

        // 6. 无异常时给出依据明确的正常结论。
        if findings.isEmpty, r.terminalTempDifferenceC != nil || r.drainCoolerApproachC != nil {
            var parts: [String] = []
            if let ttd = r.terminalTempDifferenceC { parts.append("TTD = \(f2(ttd)) ℃") }
            if let dca = r.drainCoolerApproachC { parts.append("DCA = \(f2(dca)) ℃") }
            let basis = (design.terminalTempDifferenceC != nil || design.drainCoolerApproachC != nil)
                ? "与设计值偏差不超过 \(f1(designDeviationCautionC)) ℃"
                : "未超过\(preset.shortName)经验筛查上限（非设计保证值）"
            findings.append(DiagnosticFinding(
                id: "TEMPERATURE_DIFFERENCES_WITHIN_REFERENCE", severity: .normal,
                title: "端差未见异常",
                detail: parts.joined(separator: "，") + "，\(basis)。",
                likelyCause: nil))
        }
        return findings
    }

    private static func negativeTTDFinding(_ ttd: Double, _ r: TemperatureScreeningResult,
                                           _ evidence: NegativeTTDEvidence) -> DiagnosticFinding {
        let preset = r.input.preset
        let head = "TTD = \(f2(ttd)) ℃：给水出口高于汽侧饱和温度，需由去过热段的过热蒸汽供热。"
        switch evidence {
        case .superheatSufficient:
            return DiagnosticFinding(
                id: "NEGATIVE_TTD", severity: .normal,
                title: "负上端差（过热热量满足必要条件）",
                detail: head + "热平衡已校核：进汽过热焓足以把给水加热到饱和温度以上。",
                likelyCause: "这只是热量上限的必要条件，未校核去过热段换热面积与局部夹点；如与设计值不符，仍应核对测点。")
        case .unverified:
            if let designTTD = r.input.design.terminalTempDifferenceC, designTTD < 0 {
                return DiagnosticFinding(
                    id: "NEGATIVE_TTD", severity: .normal,
                    title: "负上端差（设计亦为负）",
                    detail: head + "设计上端差 \(f2(designTTD)) ℃ 同为负值。温度体检缺少进汽温度，未校核过热焓。",
                    likelyCause: "可在“热平衡”模式输入进汽温度与给水流量，校核过热热量是否足够。")
            }
            let withinBand = preset.usuallyHasDesuperheatingZone && ttd >= preset.typicalTTDC.lowerBound
            return DiagnosticFinding(
                id: "NEGATIVE_TTD", severity: withinBand ? .normal : .warning,
                title: withinBand ? "负上端差（需去过热段）" : "负上端差，现有测点不足以判断",
                detail: head + (withinBand
                    ? "在\(preset.shortName)经验范围 \(band(preset.typicalTTDC)) ℃ 内。温度体检缺少进汽温度，未校核过热焓。"
                    : (preset.usuallyHasDesuperheatingZone
                        ? "低于\(preset.shortName)经验下限 \(f1(preset.typicalTTDC.lowerBound)) ℃，且缺少进汽温度，无法校核过热焓。"
                        : "\(preset.shortName)通常不设去过热段，且缺少进汽温度，无法判断该负值是否合理。")),
                likelyCause: "核对加热器是否设去过热段、进汽过热度、汽侧压力读数是否偏低（压力偏低使 Tsat 与 TTD 偏小）、给水出口测点是否受其他热源影响。可在“热平衡”模式输入进汽温度校核。")
        }
    }

    private static let ttdCause = "可能为换热面结垢或堵管、汽侧积聚不凝结气体、水位过高淹没管束、给水旁路或隔板泄漏，也可能是测量偏差（汽侧压力若取自抽汽口，管道压损会使 TTD 偏大）。建议核对汽侧压力测点与口径、给水旁路阀状态、水位及抽空气系统，再判断换热面状况。"
    private static let dcaCause = "可能为疏水水位偏低使蒸汽进入疏水冷却段、疏水冷却段旁路或包壳泄漏，也可能是测点位置不当。建议核对疏水水位、疏水调阀开度及测点位置。"

    private static func f1(_ v: Double) -> String { String(format: "%.1f", v) }
    private static func f2(_ v: Double) -> String { String(format: "%.2f", v) }
    private static func band(_ r: ClosedRange<Double>) -> String { "\(f1(r.lowerBound))…\(f1(r.upperBound))" }
}

// MARK: - Heat balance review

extension HeaterAnalyzer {
    /// 热平衡复核：端差体检 + `analyzePerformance` 的同一热平衡；失败时给出分类原因而非抛出。
    public struct HeatBalanceReview: Sendable, Equatable {
        public let input: PerformanceInput
        public let preset: HeaterPreset
        public let design: HeaterDesignReference
        /// 端差体检（失败时为 nil，错误见 `error`）。
        public let screening: TemperatureScreeningResult?
        public let result: PerformanceResult?
        public let error: HeaterBalanceError?
        /// 仅在有热平衡结果时给出：严重 → 注意 → 正常。
        public let findings: [DiagnosticFinding]

        /// 上级疏水放热量（kW）；无上级疏水时为 nil。
        public var incomingDrainHeatKW: Double? {
            guard let result, !input.incomingDrains.isEmpty else { return nil }
            return result.incomingDrainHeatKW
        }
    }

    /// `input.extraction` 的压力为汽侧绝压；给水压力为绝压，忽略管侧压降。
    public static func reviewHeatBalance(_ input: PerformanceInput, preset: HeaterPreset = .general,
                                         design: HeaterDesignReference = .none) -> HeatBalanceReview {
        let shellPressure: Double = switch input.extraction {
        case .pressureTemperature(let p, _), .pressureQuality(let p, _): p
        }
        func failed(_ error: HeaterBalanceError, _ screening: TemperatureScreeningResult?) -> HeatBalanceReview {
            HeatBalanceReview(input: input, preset: preset, design: design, screening: screening,
                              result: nil, error: error, findings: [])
        }
        let screening: TemperatureScreeningResult
        do {
            screening = try screenTemperatures(.init(
                shellPressureMPa: shellPressure, feedwaterInletTempC: input.feedwaterInletTempC,
                feedwaterOutletTempC: input.feedwaterOutletTempC, drainOutletTempC: input.drainOutletTempC,
                preset: preset, design: design))
        } catch {
            return failed(error, nil)
        }
        let result: PerformanceResult
        do {
            try validateFeedwaterPressure(input.feedwaterPressureMPa)
            result = try classifiedPerformance(input)
        } catch {
            return failed(error, screening)
        }

        var findings = screeningFindings(screening, negativeTTD: .superheatSufficient)
        let drainH = result.drainOutlet.enthalpy
        if let lowest = lowestColderIncomingDrainEnthalpy(result) {
            findings.append(DiagnosticFinding(
                id: "INCOMING_DRAIN_BELOW_DRAIN_OUTLET", severity: .warning,
                title: "上级疏水比焓低于本级疏水出口",
                detail: String(format: "上级疏水比焓 %.1f kJ/kg 低于本级疏水出口比焓 %.1f kJ/kg，该股疏水在本级吸热而非放热。", lowest, drainH),
                likelyCause: "上级疏水比焓应为节流前上级疏水出口的比焓（节流按等焓），请核对其来源，不要用本级饱和温度反推；也可能该疏水实际不进入本级。"))
        }
        // Critical → warning → normal, stable within a level.
        findings = findings.enumerated()
            .sorted { ($0.element.severity, $1.offset) > ($1.element.severity, $0.offset) }
            .map(\.element)
        return HeatBalanceReview(input: input, preset: preset, design: design, screening: screening,
                                 result: result, error: nil, findings: findings)
    }

    static func validateFeedwaterPressure(_ p: Double) throws(HeaterBalanceError) {
        if p.isFinite, p <= 0 {
            throw HeaterBalanceError(.nonPositiveAbsolutePressure, [.feedwaterPressure],
                String(format: "给水绝压为 %.6g MPa(a)，必须大于 0；请检查表压/绝压基准与当地大气压", p))
        }
    }

    /// Lowest enthalpy among incoming drains that enter colder than this heater's drain outlet
    /// (they absorb heat here instead of releasing it); nil when there is none.
    static func lowestColderIncomingDrainEnthalpy(_ result: PerformanceResult) -> Double? {
        let drainH = result.drainOutlet.enthalpy
        return result.input.incomingDrains
            .filter { $0.flowTH > 0 && $0.enthalpyKJPerKg < drainH }
            .map(\.enthalpyKJPerKg).min()
    }
}
