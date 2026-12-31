import Foundation

// 闭式表面式加热器计算（计算优先，R2.1）：数值结果、物理/模型一致性核查与可选设计值对比。
// 不区分高/低压加热器，不需要结构参数，不做经验筛查或性能结论。热力计算全部复用 HeaterAnalyzer
// （同一 Tsat、同一 classifiedPerformance 热平衡）；旧的 HeaterPreset / DiagnosticFinding
// 工作流保留给既有调用方，本文件不依赖它。

// MARK: - Notes

/// 计算附注：输入核查（测量/模型一致性）或已校核的必要条件。不是性能结论。
public struct HeaterCalculationNote: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// 测点之间与计算前提不一致，需核对输入。
        case inputCheck
        /// 热平衡已校核的必要条件（不代表设备性能正常）。
        case verifiedCondition
    }

    public let id: String
    public let kind: Kind
    public let text: String

    public init(id: String, kind: Kind, text: String) {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

// MARK: - Temperature differences

extension HeaterAnalyzer {
    /// 汽侧压力为绝压（MPa(a)）。缺测量填 nil：只使依赖它的结果缺省，绝不以 0 代替。
    public struct TemperatureCalculationInput: Codable, Sendable, Equatable {
        public let shellPressureMPa: Double?
        public let feedwaterInletTempC: Double?
        public let feedwaterOutletTempC: Double?
        public let drainOutletTempC: Double?

        public init(shellPressureMPa: Double?, feedwaterInletTempC: Double?,
                    feedwaterOutletTempC: Double?, drainOutletTempC: Double?) {
            self.shellPressureMPa = shellPressureMPa
            self.feedwaterInletTempC = feedwaterInletTempC
            self.feedwaterOutletTempC = feedwaterOutletTempC
            self.drainOutletTempC = drainOutletTempC
        }
    }

    public struct TemperatureCalculation: Sendable, Equatable {
        public let input: TemperatureCalculationInput
        /// Tsat(Ps)。
        public let saturationTempC: Double?
        /// TTD = Tsat(Ps) − Two，保留符号。
        public let terminalTempDifferenceC: Double?
        /// DCA = Td − Twi，保留符号。
        public let drainCoolerApproachC: Double?
        /// ΔTw = Two − Twi。
        public let feedwaterTempRiseC: Double?
        /// ΔTsub = Tsat(Ps) − Td。
        public let drainSubcoolingC: Double?
        /// 无效输入（每个输入单独校验）；只有依赖它的结果缺省，其余照常计算。
        public let issues: [HeaterBalanceError]
        /// 仅输入核查类附注（测点之间的物理一致性），无性能判断。
        public let notes: [HeaterCalculationNote]

        public var hasAnyResult: Bool {
            [terminalTempDifferenceC, drainCoolerApproachC, feedwaterTempRiseC, drainSubcoolingC, saturationTempC]
                .contains { $0 != nil }
        }
    }

    /// 按各量自身所需输入独立计算 Tsat、TTD、DCA、温升与疏水过冷度。无效的汽侧压力不影响
    /// DCA 和温升，无效的疏水温度不影响 TTD 和温升。与设计值无关。
    public static func calculateTemperatures(_ input: TemperatureCalculationInput) -> TemperatureCalculation {
        var issues: [HeaterBalanceError] = []
        func checked(_ value: Double?, _ name: String, _ field: HeaterBalanceError.Field) -> Double? {
            do {
                try validateTemperature(value, name, field)
                return value
            } catch {
                issues.append(error)
                return nil
            }
        }
        var ts: Double?
        if let p = input.shellPressureMPa {
            do {
                ts = try saturationTemperature(shellPressureMPa: p)
            } catch {
                issues.append(error)
            }
        }
        let twi = checked(input.feedwaterInletTempC, "给水进口温度", .feedwaterInlet)
        let two = checked(input.feedwaterOutletTempC, "给水出口温度", .feedwaterOutlet)
        let td = checked(input.drainOutletTempC, "疏水出口温度", .drain)

        let rise = zip2(two, twi, -)
        let dca = zip2(td, twi, -)
        let subcooling = zip2(ts, td, -)
        return TemperatureCalculation(
            input: input, saturationTempC: ts, terminalTempDifferenceC: zip2(ts, two, -),
            drainCoolerApproachC: dca, feedwaterTempRiseC: rise, drainSubcoolingC: subcooling,
            issues: issues,
            notes: consistencyNotes(rise: rise, dca: dca, subcooling: subcooling))
    }

    /// 测点间的物理一致性：只说明与计算前提哪里不一致，不推断故障原因。
    static func consistencyNotes(rise: Double?, dca: Double?, subcooling: Double?) -> [HeaterCalculationNote] {
        let tol = temperatureMeasurementToleranceC
        func tolerance(_ excess: Double) -> String {
            excess <= tol ? "（在 \(f1(tol)) ℃ 测温容差内）" : ""
        }
        var notes: [HeaterCalculationNote] = []
        if let rise, rise < 0 {
            notes.append(.init(id: "FEEDWATER_TEMPERATURE_DROP", kind: .inputCheck,
                text: "给水出口温度低于进口 \(f2(-rise)) ℃\(tolerance(-rise))，与给水在加热器内被加热的计算前提不一致；热平衡模式不接受该工况。请核对两侧测点。"))
        }
        if let dca, dca < 0 {
            notes.append(.init(id: "NEGATIVE_DCA", kind: .inputCheck,
                text: "下端差为负：疏水出口低于给水进口 \(f2(-dca)) ℃\(tolerance(-dca))，与单台加热器内的换热关系不一致；热平衡模式不接受该工况。请核对两侧测点位置。"))
        }
        if let subcooling, subcooling < 0 {
            notes.append(.init(id: "DRAIN_ABOVE_SATURATION", kind: .inputCheck,
                text: "疏水温度高于汽侧饱和温度 \(f2(-subcooling)) ℃\(tolerance(-subcooling))，与液态疏水不一致。请核对汽侧压力测点及表压/绝压口径。"))
        }
        return notes
    }

    private static func f1(_ v: Double) -> String { String(format: "%.1f", v) }
    private static func f2(_ v: Double) -> String { String(format: "%.2f", v) }
}

// MARK: - Design reference comparison

public enum HeaterMetric: String, CaseIterable, Codable, Sendable {
    case terminalTempDifference = "TTD"
    case drainCoolerApproach = "DCA"

    public var name: String {
        switch self {
        case .terminalTempDifference: "上端差 TTD"
        case .drainCoolerApproach: "下端差 DCA"
        }
    }
}

extension HeaterAnalyzer {
    /// 单项数值对比：偏差 = 实际 − 设计，保留符号。不含允许偏差或合格判定。
    public struct DesignComparison: Codable, Sendable, Equatable {
        public let metric: HeaterMetric
        public let actualC: Double
        public let designC: Double
        public var deviationC: Double { actualC - designC }
    }

    public struct ReferenceComparison: Sendable, Equatable {
        /// 只含实际值与设计值都存在的指标；缺设计值的指标没有条目。
        public let entries: [DesignComparison]

        public func entry(_ metric: HeaterMetric) -> DesignComparison? {
            entries.first { $0.metric == metric }
        }

        public static let none = ReferenceComparison(entries: [])
    }

    /// 各指标独立对比：设计 TTD 只影响 TTD，设计 DCA 只影响 DCA。纯数值偏差，
    /// 不应用任何经验阈值、+3 ℃ 筛查线或合格判定；非有限设计值不参与对比。
    public static func compareWithDesign(_ calculation: TemperatureCalculation,
                                         design: HeaterDesignReference) -> ReferenceComparison {
        func finite(_ v: Double?) -> Double? { v.flatMap { $0.isFinite ? $0 : nil } }
        var entries: [DesignComparison] = []
        if let actual = calculation.terminalTempDifferenceC, let reference = finite(design.terminalTempDifferenceC) {
            entries.append(.init(metric: .terminalTempDifference, actualC: actual, designC: reference))
        }
        if let actual = calculation.drainCoolerApproachC, let reference = finite(design.drainCoolerApproachC) {
            entries.append(.init(metric: .drainCoolerApproach, actualC: actual, designC: reference))
        }
        return ReferenceComparison(entries: entries)
    }
}

// MARK: - Heat balance

extension HeaterAnalyzer {
    public struct HeatBalanceCalculation: Sendable, Equatable {
        public let input: PerformanceInput
        public let result: PerformanceResult?
        /// 无效输入或热平衡模型不成立（与 `analyzePerformance` 同一组检查）。
        public let error: HeaterBalanceError?
        /// 输入核查（上级疏水比焓低于本级疏水）与已校核的必要条件（负 TTD 的过热焓）。
        public let notes: [HeaterCalculationNote]

        /// 上级疏水放热量（kW）；无上级疏水时为 nil。
        public var incomingDrainHeatKW: Double? {
            guard let result, !input.incomingDrains.isEmpty else { return nil }
            return result.incomingDrainHeatKW
        }
    }

    /// 与 `analyzePerformance` 同一焓基热平衡（含上级疏水、散热损失与负 TTD 过热焓校核），
    /// 失败时返回分类原因而非抛出。与设计值无关。
    public static func calculateHeatBalance(_ input: PerformanceInput) -> HeatBalanceCalculation {
        func failed(_ error: HeaterBalanceError) -> HeatBalanceCalculation {
            HeatBalanceCalculation(input: input, result: nil, error: error, notes: [])
        }
        let shellPressure: Double = switch input.extraction {
        case .pressureTemperature(let p, _), .pressureQuality(let p, _): p
        }
        let result: PerformanceResult
        do {
            _ = try saturationTemperature(shellPressureMPa: shellPressure)
            try validateTemperature(input.feedwaterInletTempC, "给水进口温度", .feedwaterInlet)
            try validateTemperature(input.feedwaterOutletTempC, "给水出口温度", .feedwaterOutlet)
            try validateTemperature(input.drainOutletTempC, "疏水出口温度", .drain)
            try validateFeedwaterPressure(input.feedwaterPressureMPa)
            result = try classifiedPerformance(input)
        } catch {
            return failed(error)
        }

        var notes: [HeaterCalculationNote] = []
        if result.terminalTempDifferenceC < 0 {
            // classifiedPerformance has already verified this necessary condition (or thrown).
            notes.append(.init(id: "SUPERHEAT_SUFFICIENT", kind: .verifiedCondition,
                text: "上端差为负：按热平衡，抽汽及上级疏水的过热焓足以把给水加热到饱和温度以上，满足该工况的必要热量条件；未校核去过热段换热面积与局部温差。"))
        }
        if let lowest = lowestColderIncomingDrainEnthalpy(result) {
            notes.append(.init(id: "INCOMING_DRAIN_BELOW_DRAIN_OUTLET", kind: .inputCheck,
                text: String(format: "上级疏水比焓 %.1f kJ/kg 低于本级疏水出口比焓 %.1f kJ/kg，该股疏水在本级吸热而非放热。上级疏水比焓应为节流前上级疏水出口比焓。",
                             lowest, result.drainOutlet.enthalpy)))
        }
        return HeatBalanceCalculation(input: input, result: result, error: nil, notes: notes)
    }
}
