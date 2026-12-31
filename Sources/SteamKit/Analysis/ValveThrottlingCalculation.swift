import Foundation

/// 阀门节流计算（R4）的输入或求解问题。`fields` 指向需要修改的输入。
public struct ValveThrottlingCalculationError: Error, Codable, Sendable, Equatable, LocalizedError {
    public enum Code: String, Codable, Sendable {
        case nonFiniteInput = "NON_FINITE_INPUT"
        case nonPositivePressure = "NON_POSITIVE_PRESSURE"
        case pressureNotDecreasing = "PRESSURE_NOT_DECREASING"
        case qualityOutOfRange = "QUALITY_OUT_OF_RANGE"
        /// P-T 恰在饱和线上：比焓不唯一，须改用 P-x。
        case saturationAmbiguity = "SATURATION_AMBIGUITY"
        case outsideSupportedRange = "OUTSIDE_SUPPORTED_RANGE"
        case negativeMassFlow = "NEGATIVE_MASS_FLOW"
        case invalidReferenceTemperature = "INVALID_REFERENCE_TEMPERATURE"
        case nonFiniteResult = "NON_FINITE_RESULT"
        case solverFailure = "SOLVER_FAILURE"
    }

    public enum Field: String, Codable, Sendable, CaseIterable {
        case inletPressure, inletTemperature, inletQuality, outletPressure, massFlow, referenceTemperature
    }

    public enum Category: String, Codable, Sendable {
        /// 输入格式、范围或顺序有误。
        case invalidInput
        /// 输入合法，但状态位于饱和线上，须改用另一输入方式。
        case ambiguousState
        /// 超出 IF97 实现范围。
        case unsupportedState
        /// 数值求解或结果校验失败。
        case calculationFailure
    }

    public let code: Code
    public let fields: [Field]
    public let message: String

    public init(_ code: Code, fields: [Field], message: String) {
        self.code = code
        self.fields = fields
        self.message = message
    }

    public var category: Category {
        switch code {
        case .saturationAmbiguity: .ambiguousState
        case .outsideSupportedRange: .unsupportedState
        case .nonFiniteResult, .solverFailure: .calculationFailure
        default: .invalidInput
        }
    }

    public var errorDescription: String? { message }
}

/// 阀门节流计算（R4）：入口 P-T 或 P-x → 等焓节流至阀后绝压。
/// 物性状态一次求得（`calculateState`），流量与参考温度相关的量在其上做简单算术，
/// 修改流量或参考温度不必重算 IF97。不含汽轮机影响、煤耗或设备判断。
extension ValveThrottlingAnalyzer {
    public typealias CalculationError = ValveThrottlingCalculationError

    /// 阀前状态的热力学输入方式（与设备类型无关）。
    public enum InletSpecification: Codable, Sendable, Hashable {
        case pressureTemperature(pressureMPa: Double, temperatureC: Double)
        /// x 为无量纲干度，闭区间 [0, 1]。
        case pressureQuality(pressureMPa: Double, quality: Double)

        public var pressureMPa: Double {
            switch self {
            case .pressureTemperature(let p, _), .pressureQuality(let p, _): p
            }
        }
    }

    /// 由 IF97 区域及温压确定的相态，用于展示，不推断干度。
    public enum FluidPhase: String, Codable, Sendable {
        case compressedLiquid, saturatedLiquid, twoPhase, saturatedVapor, superheatedVapor, supercritical

        public var title: String {
            switch self {
            case .compressedLiquid: "压缩水"
            case .saturatedLiquid: "饱和水"
            case .twoPhase: "汽液两相"
            case .saturatedVapor: "饱和蒸汽"
            case .superheatedVapor: "过热蒸汽"
            case .supercritical: "超临界流体"
            }
        }

        /// 含液相：压缩水或饱和水。
        public var isLiquid: Bool { self == .compressedLiquid || self == .saturatedLiquid }

        public init(_ state: SteamState) {
            switch state.region {
            case .region4Liquid: self = .saturatedLiquid
            case .region4Mixture: self = .twoPhase
            case .region4Vapor: self = .saturatedVapor
            case .region1, .region2, .region3, .region5:
                if state.pressureMPa > SteamTable.criticalPressureMPa,
                   state.temperatureC > SteamTable.criticalTempC {
                    self = .supercritical
                } else if state.region == .region1 {
                    self = .compressedLiquid
                } else if state.region == .region3 {
                    // 区域 3 的亚临界压力或低于临界温度的状态：按温度与饱和温度区分液、汽。
                    let reference = state.saturationTempC ?? SteamTable.criticalTempC
                    self = state.temperatureC < reference ? .compressedLiquid : .superheatedVapor
                } else {
                    self = .superheatedVapor
                }
            }
        }
    }

    /// 等焓节流的物性结果；只依赖阀前状态与阀后绝压。
    public struct StateCalculation: Codable, Sendable, Equatable {
        public let inlet: SteamState
        public let outlet: SteamState

        public var inletPhase: FluidPhase { FluidPhase(inlet) }
        public var outletPhase: FluidPhase { FluidPhase(outlet) }

        /// 阀后干度，仅饱和线或两相区有定义；单相时为 nil。
        public var outletQuality: Double? {
            switch outlet.region {
            case .region4Liquid, .region4Mixture, .region4Vapor: outlet.quality
            default: nil
            }
        }

        /// 阀前干度，仅 P-x 或饱和状态有定义。
        public var inletQuality: Double? {
            switch inlet.region {
            case .region4Liquid, .region4Mixture, .region4Vapor: inlet.quality
            default: nil
            }
        }

        /// 有符号 T1 − T2；正值为节流温降，负值为节流温升。
        public var temperatureDropC: Double { inlet.temperatureC - outlet.temperatureC }
        /// P1 − P2，绝压差，MPa。
        public var pressureDropMPa: Double { inlet.pressureMPa - outlet.pressureMPa }
        /// (P1 − P2)/P1，以阀前绝压为分母，比例而非百分数。
        public var relativePressureDrop: Double { pressureDropMPa / inlet.pressureMPa }
        /// s2 − s1，kJ/(kg·K)。
        public var entropyIncreaseKJPerKgK: Double { outlet.entropy - inlet.entropy }
    }

    /// 阀后两相平衡的汽液质量分配；仅 0 < x2 < 1 且提供流量时存在。
    public struct PhaseDistribution: Codable, Sendable, Equatable {
        public let totalFlowTH: Double
        public let quality: Double
        /// G·x2，t/h。
        public let vaporFlowTH: Double
        /// G·(1 − x2)，t/h。
        public let liquidFlowTH: Double
        /// 阀前为液态水（压缩水或饱和水）：汽相全部为节流闪蒸产生。
        /// 阀前已含汽时为 false，汽相流量不等于新增闪蒸汽量。
        public let isFlashFromLiquid: Bool
    }

    /// 节流㶲损（单位质量）：e = T0(s2 − s1)，T0 为参考环境温度（K）。
    public struct ExergyDestruction: Codable, Sendable, Equatable {
        public let referenceTemperatureC: Double
        public let entropyIncreaseKJPerKgK: Double
        public let specificKJPerKg: Double

        public var referenceTemperatureK: Double { referenceTemperatureC + 273.15 }
    }

    /// 默认参考环境温度 25 ℃（298.15 K）。
    public static let defaultReferenceTemperatureC = 25.0

    // MARK: - State

    /// 由 P-T 或 P-x 求阀前状态；饱和线上的 P-T 不会被静默归为饱和水或饱和蒸汽。
    public static func inletState(_ spec: InletSpecification) throws(CalculationError) -> SteamState {
        switch spec {
        case .pressureTemperature(let p, let t):
            try checkPressure(p, field: .inletPressure, name: "阀前压力")
            guard t.isFinite else {
                throw CalculationError(.nonFiniteInput, fields: [.inletTemperature], message: "阀前温度必须为有限数值。")
            }
            do {
                return try SteamTable.fromPT(pressureMPa: p, temperatureC: t)
            } catch SteamError.atSaturationLine {
                throw CalculationError(.saturationAmbiguity, fields: [.inletTemperature],
                                       message: "阀前状态位于饱和线上，请切换至 P-x 输入干度。")
            } catch {
                throw CalculationError(.outsideSupportedRange, fields: [.inletPressure, .inletTemperature],
                                       message: "阀前温度或压力超出 IF97 计算范围（0–2000 ℃；800 ℃ 以上压力 ≤ 50 MPa）。")
            }
        case .pressureQuality(let p, let x):
            try checkPressure(p, field: .inletPressure, name: "阀前压力")
            guard x.isFinite, x >= 0, x <= 1 else {
                throw CalculationError(.qualityOutOfRange, fields: [.inletQuality],
                                       message: "阀前干度必须在 0–1 之间（0 为饱和水，1 为饱和蒸汽）。")
            }
            guard p < SteamTable.criticalPressureMPa else {
                throw CalculationError(.outsideSupportedRange, fields: [.inletPressure],
                                       message: "P-x 输入的阀前绝压必须低于临界压力 22.064 MPa。")
            }
            do {
                return try SteamTable.fromPx(pressureMPa: p, quality: x)
            } catch {
                throw CalculationError(.solverFailure, fields: [.inletPressure, .inletQuality],
                                       message: "临界点附近的饱和物性无法稳定求解。")
            }
        }
    }

    /// 已确定的阀前状态等焓节流至阀后绝压；P-T 与 P-x 共用此路径，也与 `throttlingLoss` 共用核心。
    public static func throttle(_ inlet: SteamState, toPressureMPa p2: Double) throws(CalculationError) -> StateCalculation {
        try checkPressure(p2, field: .outletPressure, name: "阀后压力")
        guard p2 < inlet.pressureMPa else {
            throw CalculationError(.pressureNotDecreasing, fields: [.inletPressure, .outletPressure],
                                   message: "阀后绝对压力必须低于阀前绝对压力。")
        }
        let outlet: SteamState
        do {
            outlet = try ExergyAnalyzer.isenthalpicOutlet(of: inlet, pressureMPa: p2)
        } catch SteamError.solverDidNotConverge {
            throw CalculationError(.solverFailure, fields: [.outletPressure], message: "阀后状态未满足等焓或熵增校验。")
        } catch {
            throw CalculationError(.outsideSupportedRange, fields: [.outletPressure],
                                   message: "阀后状态超出 IF97 计算范围。")
        }
        let result = StateCalculation(inlet: inlet, outlet: outlet)
        guard [outlet.temperatureC, outlet.specificVolume, result.temperatureDropC, result.relativePressureDrop,
               result.entropyIncreaseKJPerKgK].allSatisfy(\.isFinite) else {
            throw CalculationError(.nonFiniteResult, fields: [.outletPressure], message: "节流计算结果溢出。")
        }
        return result
    }

    public static func calculateState(inlet spec: InletSpecification,
                                      outletPressureMPa p2: Double) throws(CalculationError) -> StateCalculation {
        try throttle(inletState(spec), toPressureMPa: p2)
    }

    // MARK: - Flow and exergy (arithmetic on a resolved state)

    /// 可选流量：nil 表示未提供（不等于 0）。0 合法，负值、非有限值拒绝。
    public static func validatedMassFlowTH(_ flowTH: Double) throws(CalculationError) -> Double {
        guard flowTH.isFinite else {
            throw CalculationError(.nonFiniteInput, fields: [.massFlow], message: "介质流量必须为有限数值。")
        }
        guard flowTH >= 0 else {
            throw CalculationError(.negativeMassFlow, fields: [.massFlow], message: "介质流量不能为负数。")
        }
        return flowTH
    }

    /// 阀后为真实两相（0 < x2 < 1）时的平衡汽液分配；单相或饱和端点返回 nil。
    public static func phaseDistribution(of state: StateCalculation,
                                         massFlowTH flowTH: Double) throws(CalculationError) -> PhaseDistribution? {
        let g = try validatedMassFlowTH(flowTH)
        guard state.outlet.region == .region4Mixture, let x = state.outletQuality, x > 0, x < 1 else { return nil }
        let vapor = g * x
        let liquid = g * (1 - x)
        guard vapor.isFinite, liquid.isFinite else {
            throw CalculationError(.nonFiniteResult, fields: [.massFlow], message: "汽液分配结果溢出。")
        }
        return PhaseDistribution(totalFlowTH: g, quality: x, vaporFlowTH: vapor, liquidFlowTH: liquid,
                                 isFlashFromLiquid: state.inletPhase.isLiquid)
    }

    /// 单位质量㶲损 T0(s2 − s1)；参考温度只影响此结果，不影响物性状态。
    public static func exergyDestruction(of state: StateCalculation,
                                         referenceTemperatureC t0: Double) throws(CalculationError) -> ExergyDestruction {
        guard t0.isFinite, t0 + 273.15 > 0 else {
            throw CalculationError(.invalidReferenceTemperature, fields: [.referenceTemperature],
                                   message: "参考环境温度必须高于绝对零度。")
        }
        let ds = state.entropyIncreaseKJPerKgK
        let specific = (t0 + 273.15) * ds
        guard specific.isFinite else {
            throw CalculationError(.nonFiniteResult, fields: [.referenceTemperature], message: "㶲损计算结果溢出。")
        }
        return ExergyDestruction(referenceTemperatureC: t0, entropyIncreaseKJPerKgK: ds, specificKJPerKg: specific)
    }

    /// 㶲损功率 kW = (G / 3.6) × e；G 为 t/h。不是发电功率或燃料损失。
    public static func exergyDestructionRateKW(_ exergy: ExergyDestruction,
                                               massFlowTH flowTH: Double) throws(CalculationError) -> Double {
        let g = try validatedMassFlowTH(flowTH)
        let rate = g / 3.6 * exergy.specificKJPerKg
        guard rate.isFinite else {
            throw CalculationError(.nonFiniteResult, fields: [.massFlow], message: "㶲损功率计算结果溢出。")
        }
        return rate
    }

    private static func checkPressure(_ p: Double, field: CalculationError.Field,
                                      name: String) throws(CalculationError) {
        guard p.isFinite else {
            throw CalculationError(.nonFiniteInput, fields: [field], message: "\(name)必须为有限数值。")
        }
        guard p > 0 else {
            throw CalculationError(.nonPositivePressure, fields: [field], message: "\(name)换算后的绝对压力必须大于 0。")
        }
        guard p >= SteamTable.minPressureMPa, p <= SteamTable.maxPressureMPa else {
            throw CalculationError(.outsideSupportedRange, fields: [field],
                                   message: "\(name)（绝压）需在 0.000611–100 MPa 之间。")
        }
    }
}
