//
//  PipeFlowAnalyzer.swift
//  SteamKit
//
//  Pipe velocity / flow / inner-diameter sizing with optional Darcy–Weisbach pressure drop.
//
//  Model summary
//  • Continuity: ṁ = ρ·w·A, A = π dᵢ²/4 (inlet state).
//  • Friction: Darcy factor λ — laminar 64/Re (Re < 2300), Colebrook–White (Re ≥ 4000, Newton
//    iteration seeded by Swamee–Jain), linear blend in 2300 ≤ Re < 4000.
//  • Incompressible media (water, custom): single-pass ΔP = (λ L/dᵢ + Σζ) ρw²/2.
//  • Compressible media (steam, dry air): first-pass ΔP with inlet properties; if ΔP/P_in ≤ 5%
//    the outlet state is re-looked-up at P_out, otherwise the pipe is marched axially with
//    a trapezoidal predictor–corrector (constant mass flux G, Σζ distributed proportionally
//    along the length). Steam follows h = h_in (adiabatic, isenthalpic) or a linear temperature
//    drop when `temperatureDropC` is given; dry air is isothermal or follows the linear drop.
//    The momentum (acceleration) term is neglected — adequate for screening at low Mach number;
//    when pressure is exhausted the flow would in reality choke and the result is flagged.
//

import Foundation

// MARK: - Modes & presets

/// 求解目标。
public enum PipeSolveMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 已知流量 + 管道几何 → 求流速 w
    case velocity
    /// 已知流速 + 管道几何 → 求质量流量 ṁ 与体积流量 Q
    case flowRate
    /// 已知流量 + 目标流速 → 求内径 dᵢ 及相邻标准规格
    case innerDiameter

    public var id: Self { self }

    public var name: String {
        switch self {
        case .velocity: "求流速"
        case .flowRate: "求流量"
        case .innerDiameter: "求管径"
        }
    }
}

/// 介质预设及其经验流速筛查带。
///
/// 流速带为工程**初筛经验值**（参考 DL/T 5054《火力发电厂汽水管道设计规范》等常见推荐范围整理），
/// 仅用于提示，不是强制限值；实际设计须结合压降、噪声、冲刷、经济流速等综合判断。
public enum PipeMediumPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 主蒸汽/过热蒸汽：典型 30–60 m/s，注意 > 70 或 < 20
    case superheatedSteam
    /// 饱和/供热母管：典型 20–40 m/s，注意 > 45 或 < 15
    case saturatedSteam
    /// 高压给水/压力水：典型 1.5–3.5 m/s，注意 > 4.5 或 < 0.8
    case feedwater
    /// 凝结水/泵吸入：典型 0.5–1.5 m/s，注意 > 2.0 或 < 0.4
    case condensateSuction
    /// 送引风/空气管：典型 8–18 m/s，注意 > 22 或 < 5
    case airDuct
    /// 自定义介质：无默认流速带，可由请求提供
    case customFluid

    public var id: Self { self }

    public var name: String {
        switch self {
        case .superheatedSteam: "主蒸汽/过热蒸汽"
        case .saturatedSteam: "饱和/供热母管"
        case .feedwater: "高压给水/压力水"
        case .condensateSuction: "凝结水/泵吸入"
        case .airDuct: "送引风/空气管"
        case .customFluid: "自定义介质"
        }
    }

    /// 典型推荐流速带 (m/s)。
    public var typicalVelocityBandMPerS: ClosedRange<Double>? {
        switch self {
        case .superheatedSteam: 30...60
        case .saturatedSteam: 20...40
        case .feedwater: 1.5...3.5
        case .condensateSuction: 0.5...1.5
        case .airDuct: 8...18
        case .customFluid: nil
        }
    }

    /// 注意限 (m/s)：超出上限时流速告警升级为严重。
    public var cautionVelocityLimitsMPerS: ClosedRange<Double>? {
        switch self {
        case .superheatedSteam: 20...70
        case .saturatedSteam: 15...45
        case .feedwater: 0.8...4.5
        case .condensateSuction: 0.4...2.0
        case .airDuct: 5...22
        case .customFluid: nil
        }
    }

    /// 求管径模式的默认设计流速：典型带中点 (m/s)。
    public var designVelocityMPerS: Double? {
        typicalVelocityBandMPerS.map { ($0.lowerBound + $0.upperBound) / 2 }
    }

    /// 预设是否与介质状态描述一致。自定义预设/自定义介质与任意组合兼容。
    public func accepts(_ medium: PipeMediumSpec) -> Bool {
        switch (self, medium) {
        case (.customFluid, _), (_, .custom): true
        case (.superheatedSteam, .superheatedSteam), (.superheatedSteam, .saturatedSteam),
             (.saturatedSteam, .superheatedSteam), (.saturatedSteam, .saturatedSteam): true
        case (.feedwater, .water), (.condensateSuction, .water): true
        case (.airDuct, .dryAir): true
        default: false
        }
    }
}

/// 介质入口状态。压力按 `basis`（绝压/表压）给出，表压结合当地大气压换算。
public enum PipeMediumSpec: Codable, Sendable, Equatable {
    case superheatedSteam(pressureMPa: Double, temperatureC: Double,
                          basis: PressureBasis = .absolute,
                          atmosphericPressurePa: Double = SteamUnitConverter.standardAtmospherePa)
    /// 饱和/湿蒸汽，均相模型；quality = 1 为干饱和蒸汽。
    case saturatedSteam(pressureMPa: Double, quality: Double = 1.0,
                        basis: PressureBasis = .absolute,
                        atmosphericPressurePa: Double = SteamUnitConverter.standardAtmospherePa)
    case water(pressureMPa: Double, temperatureC: Double,
               basis: PressureBasis = .absolute,
               atmosphericPressurePa: Double = SteamUnitConverter.standardAtmospherePa)
    case dryAir(pressureKPa: Double, temperatureC: Double,
                basis: PressureBasis = .absolute,
                atmosphericPressurePa: Double = SteamUnitConverter.standardAtmospherePa)
    /// 自定义介质，按不可压缩处理；求压降时须提供动力黏度。
    case custom(densityKgPerM3: Double, dynamicViscosityPaS: Double?)

    /// 是否按可压缩介质处理压降。
    public var isCompressible: Bool {
        switch self {
        case .superheatedSteam, .saturatedSteam, .dryAir: true
        case .water, .custom: false
        }
    }

    var kindName: String {
        switch self {
        case .superheatedSteam: "过热蒸汽"
        case .saturatedSteam: "饱和蒸汽"
        case .water: "水"
        case .dryAir: "干空气"
        case .custom: "自定义介质"
        }
    }
}

/// 管道几何输入。
public enum PipeGeometryInput: Codable, Sendable, Equatable {
    case innerDiameterMM(Double)
    case outerDiameterAndWall(outerDiameterMM: Double, wallThicknessMM: Double)

    /// 校验后的内径 (mm)。
    public func resolvedInnerDiameterMM() throws -> Double {
        switch self {
        case let .innerDiameterMM(d):
            try PipeFlowAnalyzer.requirePositive(d, .innerDiameter)
            return d
        case let .outerDiameterAndWall(od, wall):
            try PipeFlowAnalyzer.requirePositive(od, .outerDiameter)
            try PipeFlowAnalyzer.requirePositive(wall, .wallThickness)
            guard od > 2 * wall else {
                throw PipeFlowError.wallTooThick(outerDiameterMM: od, wallThicknessMM: wall)
            }
            return od - 2 * wall
        }
    }
}

/// 流量输入（求流速、求管径模式）。
public enum PipeFlowInputSpec: Codable, Sendable, Equatable {
    case massFlowTPerHour(Double)
    /// 入口工况下的实际体积流量
    case volumetricFlowM3PerHour(Double)
    /// 标况体积流量（0 ℃、101.325 kPa 干气体），仅适用于干空气
    case normalVolumetricFlowNm3PerHour(Double)
}

/// 求解问题描述，携带对应模式所需的全部输入。
public enum PipeFlowProblem: Codable, Sendable, Equatable {
    case velocity(geometry: PipeGeometryInput, flow: PipeFlowInputSpec)
    case flowRate(geometry: PipeGeometryInput, velocityMPerS: Double)
    case innerDiameter(flow: PipeFlowInputSpec, targetVelocityMPerS: Double)

    public var mode: PipeSolveMode {
        switch self {
        case .velocity: .velocity
        case .flowRate: .flowRate
        case .innerDiameter: .innerDiameter
        }
    }
}

/// 可选沿程/局部压降计算参数。
public struct PressureDropOptions: Codable, Sendable, Equatable {
    /// 常用绝对粗糙度预设。
    public enum RoughnessPreset: String, CaseIterable, Identifiable, Codable, Sendable {
        case newSeamless
        case inService
        case oldScaled

        public var id: Self { self }

        public var roughnessMM: Double {
            switch self {
            case .newSeamless: 0.05
            case .inService: 0.15
            case .oldScaled: 0.40
            }
        }

        public var name: String {
            switch self {
            case .newSeamless: "新无缝钢管"
            case .inService: "运行中钢管"
            case .oldScaled: "旧管/结垢"
            }
        }
    }

    /// 管长 L (m)，> 0
    public var lengthM: Double
    /// 绝对粗糙度 ε (mm)，默认 0.05（新无缝钢管）
    public var roughnessMM: Double
    /// 局部阻力系数之和 Σζ，默认 0（无中间阀门/管件的直管段）
    public var localLossCoeffSum: Double
    /// 可压缩介质轴向推进的名义分段数
    public var segmentCount: Int
    /// 全长温降 (℃，≥ 0)。nil 时蒸汽按等焓 h_out = h_in、干空气/水按等温处理；
    /// 对饱和蒸汽忽略（两相温度由压力决定）。
    public var temperatureDropC: Double?

    public init(
        lengthM: Double,
        roughnessMM: Double = RoughnessPreset.newSeamless.roughnessMM,
        localLossCoeffSum: Double = 0,
        segmentCount: Int = 10,
        temperatureDropC: Double? = nil
    ) {
        self.lengthM = lengthM
        self.roughnessMM = roughnessMM
        self.localLossCoeffSum = localLossCoeffSum
        self.segmentCount = segmentCount
        self.temperatureDropC = temperatureDropC
    }
}

/// 完整计算请求。
public struct PipeFlowRequest: Codable, Sendable, Equatable {
    public var medium: PipeMediumSpec
    public var preset: PipeMediumPreset
    public var problem: PipeFlowProblem
    public var pressureDrop: PressureDropOptions?
    /// 覆盖预设的流速筛查带 (m/s)；提供时不再使用预设注意限。
    public var screeningBandMPerS: ClosedRange<Double>?

    public init(
        medium: PipeMediumSpec,
        preset: PipeMediumPreset,
        problem: PipeFlowProblem,
        pressureDrop: PressureDropOptions? = nil,
        screeningBandMPerS: ClosedRange<Double>? = nil
    ) {
        self.medium = medium
        self.preset = preset
        self.problem = problem
        self.pressureDrop = pressureDrop
        self.screeningBandMPerS = screeningBandMPerS
    }
}

// MARK: - Results

public enum PipeFlowRegime: String, CaseIterable, Codable, Sendable {
    case laminar
    case transitional
    case turbulent

    public var name: String {
        switch self {
        case .laminar: "层流"
        case .transitional: "过渡流"
        case .turbulent: "湍流"
        }
    }
}

public struct PressureDropResult: Codable, Sendable, Equatable {
    /// 入口雷诺数 Re = ρ w dᵢ / μ
    public let reynoldsNumber: Double
    public let flowRegime: PipeFlowRegime
    /// 相对粗糙度 ε/dᵢ
    public let relativeRoughness: Double
    /// 入口达西摩擦系数 λ
    public let frictionFactor: Double
    /// 平均比摩阻 R = ΔP_f / L (Pa/m)
    public let specificFrictionLossPaPerM: Double
    public let frictionDropKPa: Double
    public let localDropKPa: Double
    public let totalDropKPa: Double
    /// 出口绝压 (MPa)；压力耗尽或无压力信息（自定义介质）时为 nil
    public let outletPressureMPaAbs: Double?
    public let outletTemperatureC: Double?
    public let outletDensityKgPerM3: Double
    public let outletVelocityMPerS: Double
    public let outletPhaseSummary: String?
    /// ΔP / P_in (%)，已知入口压力时提供
    public let pressureDropRatioPercent: Double?
    public let isCompressible: Bool
    public let usedSegmentedMarching: Bool
    /// 实际推进步数（单次计算为 1）
    public let marchingStepCount: Int
    public let lengthM: Double
    /// 实际完成的管长 (m)；压力耗尽或物性越界时小于 `lengthM`，出口量为截断处的值
    public let completedLengthM: Double

    public var isTruncated: Bool { completedLengthM < lengthM * (1 - 1e-9) }
}

public struct PipeFlowResult: Codable, Sendable, Equatable {
    public let mode: PipeSolveMode
    public let preset: PipeMediumPreset

    public let innerDiameterMM: Double
    public let crossSectionAreaM2: Double

    public let massFlowTPerHour: Double
    public let massFlowKgPerSecond: Double
    /// 入口工况体积流量 (m³/h)
    public let volumetricFlowM3PerHour: Double
    /// 标况体积流量 (Nm³/h)，仅干空气
    public let normalVolumetricFlowNm3PerHour: Double?

    public let velocityMPerS: Double
    public let densityKgPerM3: Double
    public let dynamicViscosityPaS: Double?
    public let phaseSummary: String

    public let inletPressureMPaAbs: Double?
    public let inletTemperatureC: Double?
    public let inletEnthalpyKJPerKg: Double?

    public let recommendedSmallerPipe: SteelPipeSpec?
    public let recommendedLargerPipe: SteelPipeSpec?
    /// 同流量下在较小规格中的流速 (m/s)
    public let smallerPipeVelocityMPerS: Double?
    /// 同流量下在较大规格中的流速 (m/s)
    public let largerPipeVelocityMPerS: Double?

    public let screeningBandMPerS: ClosedRange<Double>?
    public let cautionLimitsMPerS: ClosedRange<Double>?

    public let pressureDrop: PressureDropResult?
    /// 按严重程度降序排列
    public let findings: [DiagnosticFinding]

    public var worstSeverity: DiagnosticSeverity { findings.worstSeverity }
}

// MARK: - Errors

public enum PipeFlowError: Error, LocalizedError, Sendable, Equatable {
    public enum Quantity: String, Codable, Sendable {
        case innerDiameter = "内径"
        case outerDiameter = "外径"
        case wallThickness = "壁厚"
        case massFlow = "质量流量"
        case volumetricFlow = "工况体积流量"
        case normalFlow = "标况体积流量"
        case velocity = "流速"
        case length = "管长"
        case density = "密度"
        case viscosity = "动力黏度"
        case pressure = "压力"
        case temperature = "温度"
        case quality = "干度"
        case roughness = "绝对粗糙度"
        case localLossCoefficient = "局部阻力系数"
        case temperatureDrop = "温降"
        case reynolds = "雷诺数"
        case relativeRoughness = "相对粗糙度"
        case screeningBand = "流速筛查带"
    }

    case nonFinite(Quantity, value: Double)
    case nonPositive(Quantity, value: Double)
    case negative(Quantity, value: Double)
    case wallTooThick(outerDiameterMM: Double, wallThicknessMM: Double)
    case qualityOutOfRange(Double)
    case invalidSegmentCount(Int)
    case relativeRoughnessOutOfRange(Double)
    case invalidScreeningBand(lower: Double, upper: Double)
    case normalFlowRequiresGas
    case viscosityRequiredForPressureDrop
    case presetMediumMismatch(preset: PipeMediumPreset, medium: String)
    case steamNotSuperheated(temperatureC: Double, saturationTempC: Double?)
    case waterNotLiquid(temperatureC: Double, saturationTempC: Double?)
    case temperatureDropTooLarge(inletC: Double, dropC: Double, minimumC: Double)
    case mediumStateOutOfRange(String)

    public var errorDescription: String? {
        switch self {
        case let .nonFinite(q, v):
            return "\(q.rawValue)数值无效（\(v)）"
        case let .nonPositive(q, v):
            return "\(q.rawValue)必须大于 0（当前 \(Self.g(v))）"
        case let .negative(q, v):
            return "\(q.rawValue)不能为负（当前 \(Self.g(v))）"
        case let .wallTooThick(od, wall):
            return "外径 \(Self.g(od)) mm 必须大于 2 倍壁厚（\(Self.g(wall)) mm）"
        case let .qualityOutOfRange(x):
            return "干度 x 必须在 0 ~ 1 之间（当前 \(Self.g(x))）"
        case let .invalidSegmentCount(n):
            return "分段数必须在 1 ~ \(PipeFlowAnalyzer.maxSegmentCount) 之间（当前 \(n)）"
        case let .relativeRoughnessOutOfRange(r):
            return "相对粗糙度 ε/d = \(Self.g(r)) 超出 Colebrook 适用范围 0 ~ \(Self.g(PipeFlowAnalyzer.maxRelativeRoughness))"
        case let .invalidScreeningBand(lo, hi):
            return "流速筛查带无效（\(Self.g(lo)) ~ \(Self.g(hi)) m/s），需满足 0 < 下限 < 上限"
        case .normalFlowRequiresGas:
            return "标况体积流量 (Nm³/h) 仅适用于干空气/气体介质"
        case .viscosityRequiredForPressureDrop:
            return "计算压降需要动力黏度，请为自定义介质填写 μ"
        case let .presetMediumMismatch(preset, medium):
            return "介质预设「\(preset.name)」与介质状态「\(medium)」不匹配"
        case let .steamNotSuperheated(t, tSat):
            return tSat.map { String(format: "%.2f ℃ 不高于饱和温度 %.2f ℃，不是过热蒸汽", t, $0) }
                ?? String(format: "%.2f ℃ 下状态为液相，不是过热蒸汽", t)
        case let .waterNotLiquid(t, tSat):
            return tSat.map { String(format: "%.2f ℃ 高于饱和温度 %.2f ℃，已汽化，不是液态水", t, $0) }
                ?? String(format: "%.2f ℃ 下状态为汽相，不是液态水", t)
        case let .temperatureDropTooLarge(t, drop, minimum):
            return String(format: "入口 %.1f ℃ 减去温降 %.1f ℃ 低于物性下限 %.1f ℃", t, drop, minimum)
        case let .mediumStateOutOfRange(message):
            return "介质状态超出物性计算范围：\(message)"
        }
    }

    private static func g(_ v: Double) -> String { String(format: "%g", v) }
}

// MARK: - Analyzer

public enum PipeFlowAnalyzer {
    /// 层流上限雷诺数
    public static let laminarReynoldsLimit: Double = 2300
    /// 完全湍流下限雷诺数（Colebrook 起用点）
    public static let turbulentReynoldsLimit: Double = 4000
    /// 可压缩介质单次计算（入口物性）允许的最大 ΔP/P_in
    public static let singlePassPressureRatioLimit: Double = 0.05
    /// 可压缩介质 ΔP/P_in 告警阈值
    public static let highPressureDropRatioLimit: Double = 0.10
    /// 过热蒸汽接近饱和的过热度告警阈值 (℃)
    public static let saturationApproachMarginC: Double = 5.0
    /// 标况参比：0 ℃、101.325 kPa 干空气
    public static let normalReferenceTemperatureC: Double = 0
    public static let normalReferencePressureKPa: Double = AirProperties.standardPressureKPa
    public static let maxSegmentCount = 10_000
    public static let maxRelativeRoughness: Double = 0.1

    /// 推进时单步压降不超过当地压力的比例，保证强膨胀时的步长自适应。
    static let maxStepPressureFraction: Double = 0.02
    static let maxMarchingSteps = 50_000

    // MARK: Friction factor

    public static func flowRegime(reynolds re: Double) -> PipeFlowRegime {
        if re < laminarReynoldsLimit { return .laminar }
        if re < turbulentReynoldsLimit { return .transitional }
        return .turbulent
    }

    /// 达西摩擦系数 λ。
    /// - 层流 Re < 2300：64/Re
    /// - 湍流 Re ≥ 4000：Colebrook–White，Swamee–Jain 初值 + 牛顿迭代（≤ 15 步，容差 1e-10）
    /// - 过渡 2300 ≤ Re < 4000：λ(2300) 与 λ_turb(4000) 线性插值，两端连续
    public static func darcyFrictionFactor(reynolds re: Double, relativeRoughness rr: Double) throws -> Double {
        guard re.isFinite else { throw PipeFlowError.nonFinite(.reynolds, value: re) }
        guard rr.isFinite else { throw PipeFlowError.nonFinite(.relativeRoughness, value: rr) }
        guard re > 0 else { throw PipeFlowError.nonPositive(.reynolds, value: re) }
        guard rr >= 0, rr <= maxRelativeRoughness else {
            throw PipeFlowError.relativeRoughnessOutOfRange(rr)
        }
        switch flowRegime(reynolds: re) {
        case .laminar:
            return 64.0 / re
        case .turbulent:
            return colebrook(reynolds: re, relativeRoughness: rr)
        case .transitional:
            let lower = 64.0 / laminarReynoldsLimit
            let upper = colebrook(reynolds: turbulentReynoldsLimit, relativeRoughness: rr)
            let s = (re - laminarReynoldsLimit) / (turbulentReynoldsLimit - laminarReynoldsLimit)
            return lower + s * (upper - lower)
        }
    }

    /// Colebrook–White：1/√λ = −2 log₁₀(ε/(3.7 d) + 2.51/(Re √λ))，以 y = 1/√λ 做牛顿迭代。
    private static func colebrook(reynolds re: Double, relativeRoughness rr: Double) -> Double {
        // Swamee–Jain (1976) 显式初值
        let sj = 0.25 / pow(log10(rr / 3.7 + 5.74 / pow(re, 0.9)), 2)
        var y = 1 / sj.squareRoot()
        let a = rr / 3.7
        let b = 2.51 / re
        let ln10 = log(10.0)
        for _ in 0..<15 {
            let arg = a + b * y
            let f = y + 2 * log10(arg)
            let df = 1 + 2 * b / (arg * ln10)
            let next = y - f / df
            let converged = abs(next - y) <= 1e-10 * abs(next)
            y = next
            if converged { break }
        }
        return 1 / (y * y)
    }

    // MARK: Entry points

    public static func analyze(
        medium: PipeMediumSpec,
        preset: PipeMediumPreset,
        problem: PipeFlowProblem,
        pressureDrop: PressureDropOptions? = nil,
        screeningBandMPerS: ClosedRange<Double>? = nil
    ) throws -> PipeFlowResult {
        try analyze(PipeFlowRequest(medium: medium, preset: preset, problem: problem,
                                    pressureDrop: pressureDrop, screeningBandMPerS: screeningBandMPerS))
    }

    public static func analyze(_ request: PipeFlowRequest) throws -> PipeFlowResult {
        let medium = request.medium
        guard request.preset.accepts(medium) else {
            throw PipeFlowError.presetMediumMismatch(preset: request.preset, medium: medium.kindName)
        }
        if let band = request.screeningBandMPerS {
            guard band.lowerBound.isFinite, band.upperBound.isFinite,
                  band.lowerBound > 0, band.lowerBound < band.upperBound else {
                throw PipeFlowError.invalidScreeningBand(lower: band.lowerBound, upper: band.upperBound)
            }
        }
        let band = request.screeningBandMPerS ?? request.preset.typicalVelocityBandMPerS
        let caution = request.screeningBandMPerS == nil ? request.preset.cautionVelocityLimitsMPerS : nil

        let inlet = try inletPoint(medium)
        let rho = inlet.density

        // 1. Continuity
        let dM: Double
        let massKgS: Double
        switch request.problem {
        case let .velocity(geometry, flow):
            dM = try geometry.resolvedInnerDiameterMM() / 1000
            massKgS = try massFlowKgPerSecond(flow, medium: medium, density: rho)
        case let .flowRate(geometry, w):
            try requirePositive(w, .velocity)
            dM = try geometry.resolvedInnerDiameterMM() / 1000
            massKgS = rho * w * area(dM)
        case let .innerDiameter(flow, w):
            try requirePositive(w, .velocity)
            massKgS = try massFlowKgPerSecond(flow, medium: medium, density: rho)
            dM = (4 * massKgS / (Double.pi * rho * w)).squareRoot()
        }
        let a = area(dM)
        let velocity = massKgS / (rho * a)
        let dMM = dM * 1000

        // 2. Nearest catalog sizes
        let sizes = SteelPipeSpec.nearestSizes(forInnerDiameterMM: dMM)
        let pipeVelocity: (SteelPipeSpec?) -> Double? = { spec in
            spec.map { massKgS / (rho * $0.flowAreaM2) }
        }

        // 3. Optional pressure drop
        var march: MarchOutcome?
        if let options = request.pressureDrop {
            march = try pressureDrop(options: options, medium: medium, inlet: inlet,
                                     diameterM: dM, massKgS: massKgS)
        }

        let normalFlow: Double?
        if case .dryAir = medium {
            let rhoN = try airDensity(temperatureC: normalReferenceTemperatureC,
                                      pressureKPa: normalReferencePressureKPa)
            normalFlow = massKgS * 3600 / rhoN
        } else {
            normalFlow = nil
        }

        let findings = diagnose(medium: medium, preset: request.preset, inlet: inlet,
                                velocity: velocity, band: band, caution: caution, march: march)

        return PipeFlowResult(
            mode: request.problem.mode,
            preset: request.preset,
            innerDiameterMM: dMM,
            crossSectionAreaM2: a,
            massFlowTPerHour: MassFlowUnit.convert(massKgS, from: .kgPerSecond, to: .tPerHour),
            massFlowKgPerSecond: massKgS,
            volumetricFlowM3PerHour: massKgS / rho * 3600,
            normalVolumetricFlowNm3PerHour: normalFlow,
            velocityMPerS: velocity,
            densityKgPerM3: rho,
            dynamicViscosityPaS: inlet.viscosity,
            phaseSummary: inlet.phaseSummary,
            inletPressureMPaAbs: inlet.pressurePa.map { $0 / 1e6 },
            inletTemperatureC: inlet.temperatureC,
            inletEnthalpyKJPerKg: inlet.enthalpy,
            recommendedSmallerPipe: sizes.smaller,
            recommendedLargerPipe: sizes.larger,
            smallerPipeVelocityMPerS: pipeVelocity(sizes.smaller),
            largerPipeVelocityMPerS: pipeVelocity(sizes.larger),
            screeningBandMPerS: band,
            cautionLimitsMPerS: caution,
            pressureDrop: march?.result,
            findings: findings
        )
    }

    // MARK: - Fluid state

    /// 管内某点的流体状态。
    struct FluidPoint {
        var pressurePa: Double?
        var temperatureC: Double?
        var enthalpy: Double?
        var density: Double
        var viscosity: Double?
        var phaseSummary: String
        var steam: SteamState?
    }

    private static func inletPoint(_ medium: PipeMediumSpec) throws -> FluidPoint {
        switch medium {
        case let .superheatedSteam(p, t, basis, atm):
            let pa = try absolutePressurePa(p, unit: .mpa, basis: basis, atmosphericPressurePa: atm)
            try requireFinite(t, .temperature)
            let state = try steamLookup { try SteamTable.fromPT(pressureMPa: pa / 1e6, temperatureC: t) }
            guard isVaporLike(state) else {
                throw PipeFlowError.steamNotSuperheated(temperatureC: t, saturationTempC: state.saturationTempC)
            }
            return try steamPoint(state)
        case let .saturatedSteam(p, x, basis, atm):
            let pa = try absolutePressurePa(p, unit: .mpa, basis: basis, atmosphericPressurePa: atm)
            try requireFinite(x, .quality)
            guard (0...1).contains(x) else { throw PipeFlowError.qualityOutOfRange(x) }
            let state = try steamLookup { try SteamTable.fromPx(pressureMPa: pa / 1e6, quality: x) }
            return try steamPoint(state)
        case let .water(p, t, basis, atm):
            let pa = try absolutePressurePa(p, unit: .mpa, basis: basis, atmosphericPressurePa: atm)
            try requireFinite(t, .temperature)
            let state = try steamLookup { try SteamTable.fromPT(pressureMPa: pa / 1e6, temperatureC: t) }
            guard !isVaporLike(state) else {
                throw PipeFlowError.waterNotLiquid(temperatureC: t, saturationTempC: state.saturationTempC)
            }
            return try steamPoint(state)
        case let .dryAir(p, t, basis, atm):
            let pa = try absolutePressurePa(p, unit: .kpa, basis: basis, atmosphericPressurePa: atm)
            try requireFinite(t, .temperature)
            return try airPoint(pressurePa: pa, temperatureC: t)
        case let .custom(rho, mu):
            try requirePositive(rho, .density)
            if let mu { try requirePositive(mu, .viscosity) }
            return FluidPoint(pressurePa: nil, temperatureC: nil, enthalpy: nil, density: rho,
                              viscosity: mu, phaseSummary: "自定义介质（不可压缩）", steam: nil)
        }
    }

    /// 管长相对位置 `fraction`（0…1）处、压力 `pressurePa` 下的状态（仅可压缩介质）。
    private static func point(
        medium: PipeMediumSpec,
        inlet: FluidPoint,
        pressurePa: Double,
        fraction: Double,
        temperatureDropC: Double?
    ) throws -> FluidPoint {
        let pMPa = pressurePa / 1e6
        switch medium {
        case .superheatedSteam:
            if let drop = temperatureDropC, let tIn = inlet.temperatureC {
                let t = tIn - drop * fraction
                // 散热使温度低于当地饱和温度时，按干饱和蒸汽截止并由诊断提示凝结风险。
                if let tSat = try? SteamTable.saturationTempC(pressureMPa: pMPa), t <= tSat + 1e-6 {
                    return try steamPoint(steamLookup { try SteamTable.fromPx(pressureMPa: pMPa, quality: 1) })
                }
                return try steamPoint(steamLookup { try SteamTable.fromPT(pressureMPa: pMPa, temperatureC: t) })
            }
            fallthrough
        case .saturatedSteam:
            let h = inlet.enthalpy ?? 0
            return try steamPoint(steamLookup { try SteamTable.fromPH(pressureMPa: pMPa, enthalpy: h) })
        case .dryAir:
            let t = (inlet.temperatureC ?? 0) - (temperatureDropC ?? 0) * fraction
            return try airPoint(pressurePa: pressurePa, temperatureC: t)
        case .water, .custom:
            return inlet
        }
    }

    private static func minimumPressurePa(_ medium: PipeMediumSpec) -> Double {
        switch medium {
        case .superheatedSteam, .saturatedSteam, .water: SteamTable.minPressureMPa * 1e6
        case .dryAir: AirProperties.pressureRangeKPa.lowerBound * 1000
        case .custom: 0
        }
    }

    private static func steamPoint(_ state: SteamState) throws -> FluidPoint {
        let mu: Double
        do {
            mu = try FluidViscosity.steamViscosityPaS(state: state)
        } catch {
            throw PipeFlowError.mediumStateOutOfRange(error.localizedDescription)
        }
        return FluidPoint(pressurePa: state.pressureMPa * 1e6, temperatureC: state.temperatureC,
                          enthalpy: state.enthalpy, density: state.density, viscosity: mu,
                          phaseSummary: phaseSummary(state), steam: state)
    }

    private static func airPoint(pressurePa: Double, temperatureC t: Double) throws -> FluidPoint {
        let rho = try airDensity(temperatureC: t, pressureKPa: pressurePa / 1000)
        let mu: Double
        do {
            mu = try FluidViscosity.dryAirViscosityPaS(temperatureC: t)
        } catch {
            throw PipeFlowError.mediumStateOutOfRange(error.localizedDescription)
        }
        return FluidPoint(pressurePa: pressurePa, temperatureC: t, enthalpy: nil, density: rho,
                          viscosity: mu, phaseSummary: "干空气（理想气体）", steam: nil)
    }

    private static func airDensity(temperatureC t: Double, pressureKPa p: Double) throws -> Double {
        do {
            return try AirProperties.dryAirDensity(temperatureC: t, pressureKPa: p)
        } catch {
            throw PipeFlowError.mediumStateOutOfRange(error.localizedDescription)
        }
    }

    private static func steamLookup(_ body: () throws -> SteamState) throws -> SteamState {
        do {
            return try body()
        } catch {
            throw PipeFlowError.mediumStateOutOfRange(error.localizedDescription)
        }
    }

    /// 汽相（含超临界低密度流体）判定。
    private static func isVaporLike(_ state: SteamState) -> Bool {
        switch state.region {
        case .region2, .region5, .region4Vapor: true
        case .region3: state.density < 322
        case .region1, .region4Liquid, .region4Mixture: false
        }
    }

    private static func phaseSummary(_ s: SteamState) -> String {
        switch s.region {
        case .region1:
            if let tSat = s.saturationTempC {
                return String(format: "压缩水（过冷度 %.1f ℃）", tSat - s.temperatureC)
            }
            return "压缩水（超临界压力）"
        case .region2, .region5:
            if let sh = s.superheatDegreeC {
                return String(format: "过热蒸汽（过热度 %.1f ℃）", sh)
            }
            return "过热蒸汽（超临界压力）"
        case .region3:
            return "超临界/近临界流体"
        case .region4Liquid:
            return "饱和水"
        case .region4Vapor:
            return "干饱和蒸汽"
        case .region4Mixture:
            return String(format: "湿蒸汽（x = %.3f）", s.quality ?? 0)
        }
    }

    // MARK: - Flow conversion

    private static func massFlowKgPerSecond(
        _ flow: PipeFlowInputSpec, medium: PipeMediumSpec, density rho: Double
    ) throws -> Double {
        switch flow {
        case let .massFlowTPerHour(m):
            try requirePositive(m, .massFlow)
            return MassFlowUnit.convert(m, from: .tPerHour, to: .kgPerSecond)
        case let .volumetricFlowM3PerHour(q):
            try requirePositive(q, .volumetricFlow)
            return q * rho / 3600
        case let .normalVolumetricFlowNm3PerHour(qN):
            guard case .dryAir = medium else { throw PipeFlowError.normalFlowRequiresGas }
            try requirePositive(qN, .normalFlow)
            let rhoN = try airDensity(temperatureC: normalReferenceTemperatureC,
                                      pressureKPa: normalReferencePressureKPa)
            return qN * rhoN / 3600
        }
    }

    private static func area(_ dM: Double) -> Double { Double.pi * dM * dM / 4 }

    // MARK: - Pressure drop

    struct MarchOutcome {
        var result: PressureDropResult
        var outlet: FluidPoint
        /// 压力耗尽（总压降 ≥ 入口绝压或低于物性模型下限）
        var pressureExhausted: Bool
        /// 推进中物性查询失败信息
        var stateFailure: String?
        /// 首次（入口物性）估算总压降 (Pa)
        var firstPassDropPa: Double
    }

    private static func pressureDrop(
        options: PressureDropOptions,
        medium: PipeMediumSpec,
        inlet: FluidPoint,
        diameterM d: Double,
        massKgS: Double
    ) throws -> MarchOutcome {
        let length = options.lengthM
        try requirePositive(length, .length)
        try requireFinite(options.roughnessMM, .roughness)
        guard options.roughnessMM >= 0 else { throw PipeFlowError.negative(.roughness, value: options.roughnessMM) }
        try requireFinite(options.localLossCoeffSum, .localLossCoefficient)
        guard options.localLossCoeffSum >= 0 else {
            throw PipeFlowError.negative(.localLossCoefficient, value: options.localLossCoeffSum)
        }
        guard (1...maxSegmentCount).contains(options.segmentCount) else {
            throw PipeFlowError.invalidSegmentCount(options.segmentCount)
        }
        var temperatureDrop = options.temperatureDropC
        if let drop = temperatureDrop {
            try requireFinite(drop, .temperatureDrop)
            guard drop >= 0 else { throw PipeFlowError.negative(.temperatureDrop, value: drop) }
            if case .saturatedSteam = medium { temperatureDrop = nil }
        }
        if let drop = temperatureDrop, let tIn = inlet.temperatureC {
            let minimumC: Double = if case .dryAir = medium {
                FluidViscosity.dryAirTemperatureRangeC.lowerBound
            } else {
                0
            }
            guard tIn - drop >= minimumC else {
                throw PipeFlowError.temperatureDropTooLarge(inletC: tIn, dropC: drop, minimumC: minimumC)
            }
        }
        guard let mu0 = inlet.viscosity else { throw PipeFlowError.viscosityRequiredForPressureDrop }

        let rr = options.roughnessMM / 1000 / d
        let zeta = options.localLossCoeffSum
        let g = massKgS / area(d)                         // 质量流速 G (kg/(m²·s))
        let re = g * d / mu0
        let lambda = try darcyFrictionFactor(reynolds: re, relativeRoughness: rr)
        let regime = flowRegime(reynolds: re)

        let dynamic: (Double) -> Double = { rho in g * g / (2 * rho) }
        let frictionGradient: (Double, Double) throws -> Double = { rho, mu in
            try darcyFrictionFactor(reynolds: g * d / mu, relativeRoughness: rr) / d * dynamic(rho)
        }
        let localGradient: (Double) -> Double = { rho in zeta / length * dynamic(rho) }

        let firstFriction = lambda * length / d * dynamic(inlet.density)
        let firstLocal = zeta * dynamic(inlet.density)
        let firstTotal = firstFriction + firstLocal
        let pIn = inlet.pressurePa
        let pMin = minimumPressurePa(medium)

        var friction = firstFriction
        var local = firstLocal
        var outlet = inlet
        var outletPressure: Double? = pIn.map { $0 - firstTotal }
        var exhausted = false
        var failure: String?
        var segmented = false
        var steps = 1
        var completed = length

        if !medium.isCompressible {
            if let p = outletPressure, p <= 0 {
                exhausted = true
                outletPressure = nil
            }
            if let tIn = inlet.temperatureC {
                outlet.temperatureC = tIn - (temperatureDrop ?? 0)
            }
            outlet.pressurePa = outletPressure
        } else if let pIn, firstTotal / pIn <= singlePassPressureRatioLimit, pIn - firstTotal > pMin {
            // 小压降：入口物性单次计算 + 出口状态重查
            do {
                outlet = try point(medium: medium, inlet: inlet, pressurePa: pIn - firstTotal,
                                   fraction: 1, temperatureDropC: temperatureDrop)
            } catch {
                failure = error.localizedDescription
                outletPressure = nil
            }
        } else if let pIn {
            // 大压降：轴向推进，梯形预估–校正，步长受单步压降比例约束
            segmented = true
            friction = 0
            local = 0
            steps = 0
            var p = pIn
            var x = 0.0
            var current = inlet
            let nominal = length / Double(options.segmentCount)
            outletPressure = nil
            while x < length * (1 - 1e-12) {
                guard steps < maxMarchingSteps else {
                    failure = "轴向推进步数超过 \(maxMarchingSteps)"
                    break
                }
                let gradF0 = try frictionGradient(current.density, current.viscosity ?? mu0)
                let gradL0 = localGradient(current.density)
                let grad0 = gradF0 + gradL0
                var dx = min(nominal, length - x)
                if grad0 * dx > maxStepPressureFraction * p {
                    dx = maxStepPressureFraction * p / grad0
                }
                let pPredicted = p - grad0 * dx
                guard pPredicted > pMin else { exhausted = true; break }
                let fraction = min((x + dx) / length, 1)
                let predicted: FluidPoint
                do {
                    predicted = try point(medium: medium, inlet: inlet, pressurePa: pPredicted,
                                          fraction: fraction, temperatureDropC: temperatureDrop)
                } catch {
                    failure = error.localizedDescription
                    break
                }
                let gradF1 = try frictionGradient(predicted.density, predicted.viscosity ?? mu0)
                let gradL1 = localGradient(predicted.density)
                let dpF = 0.5 * (gradF0 + gradF1) * dx
                let dpL = 0.5 * (gradL0 + gradL1) * dx
                let pNext = p - dpF - dpL
                guard pNext > pMin else { exhausted = true; break }
                let next: FluidPoint
                do {
                    next = try point(medium: medium, inlet: inlet, pressurePa: pNext,
                                     fraction: fraction, temperatureDropC: temperatureDrop)
                } catch {
                    failure = error.localizedDescription
                    break
                }
                friction += dpF
                local += dpL
                p = pNext
                current = next
                x += dx
                steps += 1
            }
            outlet = current
            completed = (exhausted || failure != nil) ? x : length
            if !exhausted, failure == nil { outletPressure = p }
        }

        let total = friction + local
        let result = PressureDropResult(
            reynoldsNumber: re,
            flowRegime: regime,
            relativeRoughness: rr,
            frictionFactor: lambda,
            specificFrictionLossPaPerM: completed > 0 ? friction / completed : lambda / d * dynamic(inlet.density),
            frictionDropKPa: friction / 1000,
            localDropKPa: local / 1000,
            totalDropKPa: total / 1000,
            outletPressureMPaAbs: outletPressure.map { $0 / 1e6 },
            outletTemperatureC: outlet.temperatureC,
            outletDensityKgPerM3: outlet.density,
            outletVelocityMPerS: g / outlet.density,
            outletPhaseSummary: medium.isCompressible || inlet.pressurePa != nil ? outlet.phaseSummary : nil,
            pressureDropRatioPercent: pIn.map { total / $0 * 100 },
            isCompressible: medium.isCompressible,
            usedSegmentedMarching: segmented,
            marchingStepCount: steps,
            lengthM: length,
            completedLengthM: completed
        )
        return MarchOutcome(result: result, outlet: outlet, pressureExhausted: exhausted,
                            stateFailure: failure, firstPassDropPa: firstTotal)
    }

    // MARK: - Diagnostics

    private static func diagnose(
        medium: PipeMediumSpec,
        preset: PipeMediumPreset,
        inlet: FluidPoint,
        velocity w: Double,
        band: ClosedRange<Double>?,
        caution: ClosedRange<Double>?,
        march: MarchOutcome?
    ) -> [DiagnosticFinding] {
        var findings: [DiagnosticFinding] = []
        let bandText = band.map { "\(g($0.lowerBound))–\(g($0.upperBound)) m/s" } ?? ""

        if let band {
            if w > band.upperBound {
                let critical = caution.map { w > $0.upperBound } ?? false
                var detail = String(format: "入口流速 %.2f m/s 高于典型范围 %@", w, bandText)
                if critical, let caution { detail += "，并超过注意上限 \(g(caution.upperBound)) m/s" }
                detail += "。关注冲刷、噪声、振动与压降，建议放大管径复核。"
                findings.append(.init(code: "VELOCITY_HIGH", severity: critical ? .critical : .warning,
                                      title: "流速偏高", detail: detail))
            } else if w < band.lowerBound {
                var detail = String(format: "入口流速 %.2f m/s 低于典型范围 %@", w, bandText)
                if let caution, w < caution.lowerBound {
                    detail += "，并低于注意下限 \(g(caution.lowerBound)) m/s"
                }
                detail += "。" + lowVelocityRisk(preset)
                findings.append(.init(code: "VELOCITY_LOW", severity: .warning, title: "流速偏低", detail: detail))
            }
        }

        if let march {
            let r = march.result
            if let band, w <= band.upperBound, r.outletVelocityMPerS > band.upperBound {
                let critical = caution.map { r.outletVelocityMPerS > $0.upperBound } ?? false
                findings.append(.init(
                    code: "OUTLET_VELOCITY_HIGH", severity: critical ? .critical : .warning,
                    title: "出口膨胀后流速偏高",
                    detail: String(format: "入口流速 %.2f m/s 在范围内，但沿程降压膨胀后%@流速升至 %.2f m/s，超过 %@ 上限。",
                                   w, r.isTruncated ? "截断处" : "出口", r.outletVelocityMPerS, bandText)
                        + "建议按出口工况复核管径。"))
            }
            if march.pressureExhausted {
                let estimate = march.firstPassDropPa / 1000
                findings.append(.init(
                    code: "OUTLET_PRESSURE_NONPOSITIVE", severity: .critical, title: "压力耗尽",
                    detail: (r.isCompressible
                        ? String(format: "推进至 %.0f m（总长 %.0f m）处压力已耗尽（低于物性模型下限），入口物性估算总压降 %.1f kPa。实际流动将在出口壅塞，",
                                 r.completedLengthM, r.lengthM, estimate)
                        : String(format: "总压降 %.1f kPa 超过入口绝压，", r.totalDropKPa))
                        + "须放大管径、缩短管线或提高入口压力。"))
            } else if r.isCompressible, let ratio = r.pressureDropRatioPercent,
                      ratio > highPressureDropRatioLimit * 100 {
                findings.append(.init(
                    code: "HIGH_PRESSURE_DROP_RATIO", severity: .warning, title: "相对压降偏大",
                    detail: String(format: "ΔP/P_in = %.1f%%（> %.0f%%），可压缩效应显著，注意噪声并复核管径与出口参数。",
                                   ratio, highPressureDropRatioLimit * 100)))
            }
            if let failure = march.stateFailure {
                findings.append(.init(
                    code: "OUTLET_STATE_OUT_OF_RANGE", severity: .critical, title: "沿程物性越界",
                    detail: String(format: "推进至 %.0f m 处物性查询失败：", r.completedLengthM) + failure))
            }
            if r.flowRegime != .turbulent {
                let transitional = r.flowRegime == .transitional
                findings.append(.init(
                    code: "FLOW_REGIME_NOTE", severity: transitional ? .warning : .normal,
                    title: transitional ? "过渡流" : "层流",
                    detail: String(format: "Re = %.0f，", r.reynoldsNumber)
                        + (transitional ? "处于 2300–4000 过渡区，摩擦系数按插值估算，不确定度较大。"
                                        : "按层流 λ = 64/Re 计算。")))
            }
        }

        if case .superheatedSteam = medium {
            var states: [SteamState] = []
            if let s = inlet.steam { states.append(s) }
            if let s = march?.outlet.steam { states.append(s) }
            if states.contains(where: { $0.region == .region4Mixture || $0.region == .region4Liquid }) {
                findings.append(.init(code: "STEAM_PHASE_TRANSITION", severity: .warning, title: "蒸汽带水",
                                      detail: "沿程散热后蒸汽已进入湿蒸汽区，注意疏水、水击与汽轮机/用户进汽品质。"))
            } else if let minSH = states.compactMap({ $0.region == .region4Vapor ? 0 : $0.superheatDegreeC }).min(),
                      minSH < saturationApproachMarginC {
                findings.append(.init(code: "STEAM_PHASE_TRANSITION", severity: .warning, title: "接近饱和",
                                      detail: String(format: "最小过热度 %.1f ℃（< %.0f ℃），散热后易凝结，注意疏水与保温。",
                                                     minSH, saturationApproachMarginC)))
            }
        }

        let checkCodes: Set<String> = ["VELOCITY_HIGH", "VELOCITY_LOW", "OUTLET_VELOCITY_HIGH",
                                       "HIGH_PRESSURE_DROP_RATIO", "OUTLET_PRESSURE_NONPOSITIVE",
                                       "OUTLET_STATE_OUT_OF_RANGE"]
        if band != nil, !findings.contains(where: { checkCodes.contains($0.code) && $0.severity >= .warning }) {
            var detail = String(format: "流速 %.2f m/s 处于典型范围 %@", w, bandText)
            if let ratio = march?.result.pressureDropRatioPercent {
                detail += String(format: "，相对压降 %.1f%%", ratio)
            }
            findings.append(.init(code: "WITHIN_TYPICAL_BAND", severity: .normal, title: "参数合理",
                                  detail: detail + "。"))
        }

        // 稳定排序：严重 → 注意 → 正常
        return findings.enumerated()
            .sorted { ($0.element.severity, -$0.offset) > ($1.element.severity, -$1.offset) }
            .map(\.element)
    }

    private static func lowVelocityRisk(_ preset: PipeMediumPreset) -> String {
        switch preset {
        case .superheatedSteam, .saturatedSteam: "管径偏大，散热损失与凝结、疏水风险增加，投资偏高。"
        case .feedwater, .condensateSuction: "管径偏大，投资偏高，低流速下易沉积。"
        case .airDuct: "风道偏大，易积灰。"
        case .customFluid: "管径可能偏大，注意沉积与经济性。"
        }
    }

    private static func g(_ v: Double) -> String { String(format: "%g", v) }

    // MARK: - Validation helpers

    static func requireFinite(_ v: Double, _ q: PipeFlowError.Quantity) throws {
        guard v.isFinite else { throw PipeFlowError.nonFinite(q, value: v) }
    }

    static func requirePositive(_ v: Double, _ q: PipeFlowError.Quantity) throws {
        try requireFinite(v, q)
        guard v > 0 else { throw PipeFlowError.nonPositive(q, value: v) }
    }

    private static func absolutePressurePa(
        _ value: Double, unit: PressureUnit, basis: PressureBasis, atmosphericPressurePa: Double
    ) throws -> Double {
        try requireFinite(value, .pressure)
        let pa: Double
        do {
            pa = try SteamUnitConverter.absolutePressurePa(value, unit: unit, basis: basis,
                                                           atmosphericPressurePa: atmosphericPressurePa)
        } catch {
            throw PipeFlowError.mediumStateOutOfRange(error.localizedDescription)
        }
        guard pa > 0 else { throw PipeFlowError.nonPositive(.pressure, value: pa) }
        return pa
    }
}
