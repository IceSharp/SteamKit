//
//  DesuperheaterAnalyzer.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// 减温减压器（及过热/再热喷水减温）热力平衡与火用损分析模块
/// 完全无状态、纯值类型设计，符合 Swift 6.4 严格并发安全（Sendable）
public enum DesuperheaterAnalyzer {

    /// 标准煤低位发热量 (kJ/kg)，国标值 29307.6 kJ/kg (7000 kcal/kg)
    public static let standardCoalLHV: Double = 29307.6

    // MARK: - 1. 结果数据模型（全员遵守 Sendable & Codable）

    /// 减温减压计算与火用损分析结果
    public struct DesuperheatingResult: Codable, Sendable, Equatable {
        public let inletSteam: SteamState            // 进口蒸汽状态
        public let sprayWater: SteamState            // 减温水状态
        public let outletSteam: SteamState           // 出口目标蒸汽状态
        public let inletFlowTH: Double               // 进口蒸汽流量 (t/h)
        public let sprayWaterFlowTH: Double          // 所需喷水流量 (t/h)
        public let outletFlowTH: Double              // 出口总蒸汽流量 (t/h)
        public let sprayRatio: Double                // 喷水比例 m_w / m_in
        public let totalExergyLossKW: Double         // 总不可逆火用损 (kW)
        public let exergyEfficiency: Double          // 火用效率 e_out_total / e_in_total (0~1)
        public let entropyGenerationKWPerK: Double   // 熵产率 S_gen (kW/K)
        public let coalLossKgPerH: Double            // 折算等效标准煤损 (kg/h)
    }

    // MARK: - 2. 已知进口蒸汽流量，反算所需喷水量与出口总流量

    /// 给定进口蒸汽、减温水、目标出口参数及进口蒸汽流量，计算所需喷水量、出口总流量与火用损
    /// - Parameters:
    ///   - inletP: 进口蒸汽绝压 (MPa)
    ///   - inletT: 进口蒸汽温度 (℃)
    ///   - sprayP: 减温水绝压 (MPa)
    ///   - sprayT: 减温水温度 (℃)
    ///   - outletP: 目标出口蒸汽绝压 (MPa)
    ///   - outletT: 目标出口蒸汽温度 (℃)
    ///   - inletFlowTH: 进口蒸汽流量 (t/h)
    ///   - environment: 环境死态基准，默认 25 ℃ / 0.101325 MPa
    ///   - plantEfficiency: 机组参考净效率（用于折算等效煤损），默认 0.40
    public static func analyzeFromInletFlow(
        inletPressureMPa inletP: Double,
        inletTempC inletT: Double,
        sprayPressureMPa sprayP: Double,
        sprayTempC sprayT: Double,
        outletPressureMPa outletP: Double,
        outletTempC outletT: Double,
        inletFlowTH: Double,
        environment: ExergyAnalyzer.EnvironmentState = .standard,
        plantEfficiency: Double = 0.40
    ) throws -> DesuperheatingResult {
        guard inletFlowTH >= 0 else {
            throw SteamError.outOfRange("进口蒸汽流量不能为负数")
        }
        guard plantEfficiency > 0 && plantEfficiency <= 1.0 else {
            throw SteamError.outOfRange("机组参考效率必须在 (0, 1] 区间内")
        }

        let inlet = try SteamTable.fromPT(pressureMPa: inletP, temperatureC: inletT)
        let water = try SteamTable.fromPT(pressureMPa: sprayP, temperatureC: sprayT)
        let outlet = try SteamTable.fromPT(pressureMPa: outletP, temperatureC: outletT)

        let denom = outlet.enthalpy - water.enthalpy
        guard denom > 1e-6 else {
            throw SteamError.outOfRange("出口蒸汽比焓必须高于减温水比焓")
        }
        guard inlet.enthalpy >= outlet.enthalpy else {
            throw SteamError.outOfRange("进口蒸汽比焓低于目标出口比焓，无需喷水减温")
        }

        // m_w = m_in * (h_in - h_out) / (h_out - h_w)
        let sprayRatio = (inlet.enthalpy - outlet.enthalpy) / denom
        let sprayFlowTH = inletFlowTH * sprayRatio
        let outletFlowTH = inletFlowTH + sprayFlowTH

        return try buildResult(
            inlet: inlet,
            water: water,
            outlet: outlet,
            inletFlowTH: inletFlowTH,
            sprayFlowTH: sprayFlowTH,
            outletFlowTH: outletFlowTH,
            environment: environment,
            plantEfficiency: plantEfficiency
        )
    }

    // MARK: - 3. 已知目标出口总流量，反算进口蒸汽流量与喷水量

    /// 适用于对外供热工况：已知热用户所需的出口总流量，反算母管取汽量与减温喷水量
    public static func analyzeFromOutletFlow(
        inletPressureMPa inletP: Double,
        inletTempC inletT: Double,
        sprayPressureMPa sprayP: Double,
        sprayTempC sprayT: Double,
        outletPressureMPa outletP: Double,
        outletTempC outletT: Double,
        outletFlowTH: Double,
        environment: ExergyAnalyzer.EnvironmentState = .standard,
        plantEfficiency: Double = 0.40
    ) throws -> DesuperheatingResult {
        guard outletFlowTH >= 0 else {
            throw SteamError.outOfRange("出口蒸汽流量不能为负数")
        }
        guard plantEfficiency > 0 && plantEfficiency <= 1.0 else {
            throw SteamError.outOfRange("机组参考效率必须在 (0, 1] 区间内")
        }

        let inlet = try SteamTable.fromPT(pressureMPa: inletP, temperatureC: inletT)
        let water = try SteamTable.fromPT(pressureMPa: sprayP, temperatureC: sprayT)
        let outlet = try SteamTable.fromPT(pressureMPa: outletP, temperatureC: outletT)

        let denom = inlet.enthalpy - water.enthalpy
        guard denom > 1e-6 else {
            throw SteamError.outOfRange("进口蒸汽比焓必须高于减温水比焓")
        }
        guard inlet.enthalpy >= outlet.enthalpy else {
            throw SteamError.outOfRange("进口蒸汽比焓低于目标出口比焓，无需喷水减温")
        }

        // m_in = m_out * (h_out - h_w) / (h_in - h_w)
        let inletFlowTH = outletFlowTH * (outlet.enthalpy - water.enthalpy) / denom
        let sprayFlowTH = outletFlowTH - inletFlowTH

        return try buildResult(
            inlet: inlet,
            water: water,
            outlet: outlet,
            inletFlowTH: inletFlowTH,
            sprayFlowTH: sprayFlowTH,
            outletFlowTH: outletFlowTH,
            environment: environment,
            plantEfficiency: plantEfficiency
        )
    }

    // MARK: - 4. 统一构建结果与火用损联动

    private static func buildResult(
        inlet: SteamState,
        water: SteamState,
        outlet: SteamState,
        inletFlowTH: Double,
        sprayFlowTH: Double,
        outletFlowTH: Double,
        environment: ExergyAnalyzer.EnvironmentState,
        plantEfficiency: Double
    ) throws -> DesuperheatingResult {
        let mIn = inletFlowTH * 1000.0 / 3600.0    // kg/s
        let mW = sprayFlowTH * 1000.0 / 3600.0     // kg/s
        let mOut = outletFlowTH * 1000.0 / 3600.0  // kg/s

        let eIn = try ExergyAnalyzer.specificExergy(of: inlet, environment: environment)
        let eW = try ExergyAnalyzer.specificExergy(of: water, environment: environment)
        let eOut = try ExergyAnalyzer.specificExergy(of: outlet, environment: environment)

        let exergyInKW = mIn * eIn + mW * eW
        let exergyOutKW = mOut * eOut
        let totalLossKW = exergyInKW - exergyOutKW
        let exergyEff = exergyInKW > 1e-6 ? exergyOutKW / exergyInKW : 0.0
        let entropyGenKWPerK = mOut * outlet.entropy - (mIn * inlet.entropy + mW * water.entropy)
        let coalLossKgPerH = (totalLossKW * 3600.0) / (standardCoalLHV * plantEfficiency)

        return DesuperheatingResult(
            inletSteam: inlet,
            sprayWater: water,
            outletSteam: outlet,
            inletFlowTH: inletFlowTH,
            sprayWaterFlowTH: sprayFlowTH,
            outletFlowTH: outletFlowTH,
            sprayRatio: inletFlowTH > 1e-9 ? sprayFlowTH / inletFlowTH : 0.0,
            totalExergyLossKW: totalLossKW,
            exergyEfficiency: exergyEff,
            entropyGenerationKWPerK: entropyGenKWPerK,
            coalLossKgPerH: coalLossKgPerH
        )
    }
}

// MARK: - 5. 减温减压诊断（输入结构体 + 结构化异常诊断）

/// 流量基准：已知进口汽量或已知出口目标汽量。
public enum DesuperheaterFlowBasis: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 已知进口汽量 m₁：m_w = m₁ (h₁ − h₂) / (h₂ − h_w)，m₂ = m₁ + m_w
    case givenInletSteam
    /// 已知出口目标汽量 m₂：m_w = m₂ (h₁ − h₂) / (h₁ − h_w)，m₁ = m₂ − m_w
    case givenOutletSteam

    public var id: Self { self }

    public var name: String {
        switch self {
        case .givenInletSteam: "已知进口汽量 m₁"
        case .givenOutletSteam: "已知出口目标汽量 m₂"
        }
    }
}

/// 减温减压器诊断输入。压力数值按 `pressureBasis` 解释，单位 MPa；流量 t/h。
public struct DesuperheaterInput: Sendable, Codable, Equatable {
    public var inletPressureMPa: Double
    public var inletTemperatureC: Double
    public var outletPressureMPa: Double
    public var outletTemperatureC: Double
    public var sprayWaterPressureMPa: Double
    public var sprayWaterTemperatureC: Double
    public var flowBasis: DesuperheaterFlowBasis
    /// `flowBasis` 为 `.givenInletSteam` 时为 m₁，否则为 m₂ (t/h)。
    public var flowTPerHour: Double
    /// 可选：现场实测减温水流量 (t/h)，用于审计比对。
    public var measuredSprayWaterFlowTPerHour: Double?
    public var pressureBasis: PressureBasis
    public var atmosphericPressurePa: Double
    /// 火用损（T₀·S_gen）参考环境温度 (℃)。
    public var referenceAmbientTempC: Double

    public init(
        inletPressureMPa: Double,
        inletTemperatureC: Double,
        outletPressureMPa: Double,
        outletTemperatureC: Double,
        sprayWaterPressureMPa: Double,
        sprayWaterTemperatureC: Double,
        flowBasis: DesuperheaterFlowBasis,
        flowTPerHour: Double,
        measuredSprayWaterFlowTPerHour: Double? = nil,
        pressureBasis: PressureBasis = .absolute,
        atmosphericPressurePa: Double = SteamUnitConverter.standardAtmospherePa,
        referenceAmbientTempC: Double = 25.0
    ) {
        self.inletPressureMPa = inletPressureMPa
        self.inletTemperatureC = inletTemperatureC
        self.outletPressureMPa = outletPressureMPa
        self.outletTemperatureC = outletTemperatureC
        self.sprayWaterPressureMPa = sprayWaterPressureMPa
        self.sprayWaterTemperatureC = sprayWaterTemperatureC
        self.flowBasis = flowBasis
        self.flowTPerHour = flowTPerHour
        self.measuredSprayWaterFlowTPerHour = measuredSprayWaterFlowTPerHour
        self.pressureBasis = pressureBasis
        self.atmosphericPressurePa = atmosphericPressurePa
        self.referenceAmbientTempC = referenceAmbientTempC
    }
}

/// 仅在输入无法求解时抛出；物理异常（升温、喷水压力不足、汽化等）以 `DiagnosticFinding` 返回。
public enum DesuperheaterDiagnosticError: Error, LocalizedError, Sendable, Equatable {
    case nonFiniteInput(field: String)
    case nonPositiveAbsolutePressure(field: String, absoluteMPa: Double)
    case nonPositiveFlow(Double)
    case negativeMeasuredSprayFlow(Double)
    case ambientBelowAbsoluteZero(Double)
    /// 减温水比焓不低于进/出口蒸汽比焓，热平衡无解。
    case sprayWaterEnthalpyTooHigh(sprayKJPerKg: Double, inletKJPerKg: Double, outletKJPerKg: Double)
    case unitConversion(UnitConversionError)
    case propertyLookup(SteamError)

    public var code: String {
        switch self {
        case .nonFiniteInput: "NON_FINITE_INPUT"
        case .nonPositiveAbsolutePressure: "NON_POSITIVE_ABSOLUTE_PRESSURE"
        case .nonPositiveFlow: "NON_POSITIVE_FLOW"
        case .negativeMeasuredSprayFlow: "NEGATIVE_MEASURED_SPRAY_FLOW"
        case .ambientBelowAbsoluteZero: "AMBIENT_BELOW_ABSOLUTE_ZERO"
        case .sprayWaterEnthalpyTooHigh: "SPRAY_WATER_ENTHALPY_TOO_HIGH"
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
        case let .nonPositiveFlow(m):
            return String(format: "蒸汽流量 %.4g t/h 必须大于 0", m)
        case let .negativeMeasuredSprayFlow(m):
            return String(format: "实测减温水流量 %.4g t/h 不能为负", m)
        case let .ambientBelowAbsoluteZero(t):
            return String(format: "参考环境温度 %.2f ℃ 低于绝对零度", t)
        case let .sprayWaterEnthalpyTooHigh(hw, h1, h2):
            return String(format: "减温水比焓 %.1f kJ/kg 必须低于进口 %.1f 与出口 %.1f kJ/kg 蒸汽比焓，热平衡无解", hw, h1, h2)
        case let .unitConversion(error):
            return error.errorDescription
        case let .propertyLookup(error):
            return error.errorDescription
        }
    }
}

/// 减温减压器诊断结果。
public struct DesuperheaterResult: Sendable, Codable, Equatable {
    public let input: DesuperheaterInput
    public let inletAbsolutePressureMPa: Double
    public let outletAbsolutePressureMPa: Double
    public let sprayWaterAbsolutePressureMPa: Double

    public let inletState: SteamState
    public let outletState: SteamState
    public let sprayWaterState: SteamState

    /// 出口压力下饱和温度 (℃)；超临界为 nil。
    public let tSatOutletC: Double?
    /// 出口过热度 T₂ − Tsat(P₂) (℃)。
    public let outletSuperheatC: Double?
    /// 减温水压力下饱和温度 (℃)；超临界为 nil。
    public let tSatSprayWaterC: Double?

    public let inletFlowTPerHour: Double
    public let sprayWaterFlowTPerHour: Double
    public let outletFlowTPerHour: Double

    /// m_w / m₁
    public let waterToInletRatio: Double
    /// m_w / m₂
    public let waterToOutletRatio: Double
    /// m₂ · h₂ / 1000 (GJ/h)
    public let outletHeatDutyGJPerHour: Double
    /// P_w − P₂ (MPa)
    public let sprayWaterDeltaPMPa: Double
    /// S_gen = (m₂s₂ − m₁s₁ − m_w s_w) / 3.6 (kW/K)
    public let entropyGenerationKWPerK: Double
    /// 火用损 I = T₀ · S_gen (kW)
    public let exergyDestructionKW: Double
    /// (m₁h₁ + m_w h_w − m₂h₂) / 3.6 (kJ/s)，代数上应为 ~0，透明展示。
    public let energyBalanceResidualKJPerS: Double

    /// m_w,meas − m_w,calc (t/h)
    public let sprayFlowDeviationTPerHour: Double?
    /// (m_w,meas − m_w,calc) / m_w,calc × 100 (%)
    public let sprayFlowDeviationPercent: Double?

    public let findings: [DiagnosticFinding]

    public var h1: Double { inletState.enthalpy }
    public var s1: Double { inletState.entropy }
    public var h2: Double { outletState.enthalpy }
    public var s2: Double { outletState.entropy }
    public var hw: Double { sprayWaterState.enthalpy }
    public var sw: Double { sprayWaterState.entropy }
    public var waterToInletPercent: Double { waterToInletRatio * 100.0 }
    public var waterToOutletPercent: Double { waterToOutletRatio * 100.0 }
    public var overallSeverity: DiagnosticSeverity { findings.overallSeverity }
}

extension DesuperheaterAnalyzer {

    /// 出口/减温水接近饱和判定裕量 (℃)。
    public static let saturationMarginC: Double = 0.5
    /// 出口过热度低于该值给出 `LOW_SUPERHEAT_MARGIN` (℃)。
    public static let minimumSuperheatMarginC: Double = 15
    /// 喷水压差低于该值给出雾化裕量不足警告 (MPa)。
    public static let minimumSprayDeltaPMPa: Double = 0.3
    /// 喷水比例 m_w / m₁ 高于该值给出 `HIGH_SPRAY_RATIO`。
    public static let highSprayRatio: Double = 0.30
    /// 喷水流量审计偏差阈值 (%)：注意 / 严重。
    public static let auditWarningPercent: Double = 5
    public static let auditCriticalPercent: Double = 12

    /// 减温减压器质量/能量平衡与异常诊断。
    public static func analyze(_ input: DesuperheaterInput) throws -> DesuperheaterResult {
        let fields: [(Double, String)] = [
            (input.inletPressureMPa, "进口压力"), (input.inletTemperatureC, "进口温度"),
            (input.outletPressureMPa, "出口压力"), (input.outletTemperatureC, "出口温度"),
            (input.sprayWaterPressureMPa, "减温水压力"), (input.sprayWaterTemperatureC, "减温水温度"),
            (input.flowTPerHour, "蒸汽流量"), (input.atmosphericPressurePa, "当地大气压"),
            (input.referenceAmbientTempC, "参考环境温度"),
        ]
        for (value, field) in fields where !value.isFinite {
            throw DesuperheaterDiagnosticError.nonFiniteInput(field: field)
        }
        if let measured = input.measuredSprayWaterFlowTPerHour {
            guard measured.isFinite else { throw DesuperheaterDiagnosticError.nonFiniteInput(field: "实测减温水流量") }
            guard measured >= 0 else { throw DesuperheaterDiagnosticError.negativeMeasuredSprayFlow(measured) }
        }
        guard input.flowTPerHour > 0 else { throw DesuperheaterDiagnosticError.nonPositiveFlow(input.flowTPerHour) }
        let t0K = input.referenceAmbientTempC + 273.15
        guard t0K > 0 else { throw DesuperheaterDiagnosticError.ambientBelowAbsoluteZero(input.referenceAmbientTempC) }

        let p1 = try absoluteMPa(input.inletPressureMPa, "进口压力", input)
        let p2 = try absoluteMPa(input.outletPressureMPa, "出口压力", input)
        let pw = try absoluteMPa(input.sprayWaterPressureMPa, "减温水压力", input)

        let inlet = try lookup { try SteamTable.fromPT(pressureMPa: p1, temperatureC: input.inletTemperatureC) }
        let outlet = try lookup { try SteamTable.fromPT(pressureMPa: p2, temperatureC: input.outletTemperatureC) }
        let water = try lookup { try SteamTable.fromPT(pressureMPa: pw, temperatureC: input.sprayWaterTemperatureC) }
        let h1 = inlet.enthalpy, h2 = outlet.enthalpy, hw = water.enthalpy

        guard h1 - hw > 1e-9, h2 - hw > 1e-9 else {
            throw DesuperheaterDiagnosticError.sprayWaterEnthalpyTooHigh(
                sprayKJPerKg: hw, inletKJPerKg: h1, outletKJPerKg: h2)
        }

        let m1: Double, mw: Double, m2: Double
        switch input.flowBasis {
        case .givenInletSteam:
            m1 = input.flowTPerHour
            mw = m1 * (h1 - h2) / (h2 - hw)
            m2 = m1 + mw
        case .givenOutletSteam:
            m2 = input.flowTPerHour
            mw = m2 * (h1 - h2) / (h1 - hw)
            m1 = m2 - mw
        }

        let tSatOutlet = saturationTemperature(p2)
        let tSatSpray = saturationTemperature(pw)
        let outletSuperheat = tSatOutlet.map { input.outletTemperatureC - $0 }
        let entropyGeneration = (m2 * outlet.entropy - m1 * inlet.entropy - mw * water.entropy) / 3.6

        var deviation: Double?
        var deviationPercent: Double?
        if let measured = input.measuredSprayWaterFlowTPerHour {
            deviation = measured - mw
            deviationPercent = mw > 0 ? (measured - mw) / mw * 100.0 : nil
        }

        let findings = diagnose(
            input: input, p1: p1, p2: p2, pw: pw, h1: h1, h2: h2,
            tSatOutlet: tSatOutlet, outletSuperheat: outletSuperheat, tSatSpray: tSatSpray,
            m1: m1, mw: mw, deviation: deviation, deviationPercent: deviationPercent
        )

        return DesuperheaterResult(
            input: input,
            inletAbsolutePressureMPa: p1,
            outletAbsolutePressureMPa: p2,
            sprayWaterAbsolutePressureMPa: pw,
            inletState: inlet,
            outletState: outlet,
            sprayWaterState: water,
            tSatOutletC: tSatOutlet,
            outletSuperheatC: outletSuperheat,
            tSatSprayWaterC: tSatSpray,
            inletFlowTPerHour: m1,
            sprayWaterFlowTPerHour: mw,
            outletFlowTPerHour: m2,
            waterToInletRatio: mw / m1,
            waterToOutletRatio: mw / m2,
            outletHeatDutyGJPerHour: m2 * h2 / 1000.0,
            sprayWaterDeltaPMPa: pw - p2,
            entropyGenerationKWPerK: entropyGeneration,
            exergyDestructionKW: t0K * entropyGeneration,
            energyBalanceResidualKJPerS: (m1 * h1 + mw * hw - m2 * h2) / 3.6,
            sprayFlowDeviationTPerHour: deviation,
            sprayFlowDeviationPercent: deviationPercent,
            findings: findings
        )
    }

    // MARK: Diagnostics

    private static func diagnose(
        input: DesuperheaterInput,
        p1: Double, p2: Double, pw: Double,
        h1: Double, h2: Double,
        tSatOutlet: Double?, outletSuperheat: Double?, tSatSpray: Double?,
        m1: Double, mw: Double,
        deviation: Double?, deviationPercent: Double?
    ) -> [DiagnosticFinding] {
        var findings: [DiagnosticFinding] = []

        if p2 > p1 {
            findings.append(.init(
                id: "NO_PRESSURE_DROP", severity: .critical,
                title: "出口压力高于进口",
                detail: "出口 \(fmt(p2, 4)) MPa(a) > 进口 \(fmt(p1, 4)) MPa(a)，减温减压器无法升压。",
                likelyCause: "进/出口压力填反，或进口/出口使用了不同的表压/绝压基准。"
            ))
        } else if abs(p2 - p1) <= 1e-9 * max(p1, 1) {
            findings.append(.init(
                id: "NO_PRESSURE_DROP", severity: .warning,
                title: "无减压（纯减温工况）",
                detail: "进出口压力均为 \(fmt(p1, 4)) MPa(a)。若为纯喷水减温器可忽略；若为减温减压器，请核对压力测点。"
            ))
        }

        if let tSat = tSatOutlet, let sh = outletSuperheat {
            if sh <= saturationMarginC {
                findings.append(.init(
                    id: "OUTLET_WET_OR_SATURATED", severity: .critical,
                    title: "出口已饱和或带水",
                    detail: "出口温度 \(fmt(input.outletTemperatureC, 2)) ℃ 不高于饱和温度 \(fmt(tSat, 2)) ℃ + \(fmt(saturationMarginC, 1)) ℃，P-T 无法表示湿蒸汽，平衡结果不可信。",
                    likelyCause: "出口温度设定过低（喷水过量），或温度测点受喷水直接冲刷。"
                ))
            } else if sh < minimumSuperheatMarginC {
                findings.append(.init(
                    id: "LOW_SUPERHEAT_MARGIN", severity: .warning,
                    title: "出口过热度裕量不足",
                    detail: "出口过热度仅 \(fmt(sh, 1)) ℃（< \(fmt(minimumSuperheatMarginC, 0)) ℃，典型最低裕量约 15–20 ℃），存在带水与管道热冲击风险。",
                    likelyCause: "减温目标温度过低，或减温水雾化/混合距离不足。"
                ))
            }
        }

        if h2 >= h1 {
            findings.append(.init(
                id: "HEATING_NOT_COOLING", severity: .critical,
                title: "出口比焓不低于进口",
                detail: "出口 h₂ = \(fmt(h2, 1)) kJ/kg ≥ 进口 h₁ = \(fmt(h1, 1)) kJ/kg，喷水只能降低蒸汽比焓；计算喷水量为 \(fmt(mw, 3)) t/h。",
                likelyCause: "出口温度设定过高或进口温度测点偏低，或进出口参数填反。"
            ))
        }

        let deltaP = pw - p2
        if deltaP <= 0 {
            findings.append(.init(
                id: "SPRAY_PRESSURE_LOW", severity: .critical,
                title: "减温水压力不足",
                detail: "减温水 \(fmt(pw, 4)) MPa(a) 不高于出口母管 \(fmt(p2, 4)) MPa(a)（ΔP = \(fmt(deltaP, 3)) MPa），无法喷入。",
                likelyCause: "减温水泵出力不足、取水点错误或压力基准混用。"
            ))
        } else if deltaP < minimumSprayDeltaPMPa {
            findings.append(.init(
                id: "SPRAY_PRESSURE_LOW", severity: .warning,
                title: "喷水压差裕量偏小",
                detail: "喷水压差仅 \(fmt(deltaP, 3)) MPa（< \(fmt(minimumSprayDeltaPMPa, 1)) MPa），雾化效果可能不足。",
                likelyCause: "减温水压力偏低或调节阀前后压损过大。"
            ))
        }

        if let tSat = tSatSpray, input.sprayWaterTemperatureC >= tSat - saturationMarginC {
            findings.append(.init(
                id: "SPRAY_WATER_FLASHING", severity: .critical,
                title: "减温水可能汽化",
                detail: "减温水温度 \(fmt(input.sprayWaterTemperatureC, 2)) ℃ 接近或高于其压力下饱和温度 \(fmt(tSat, 2)) ℃，喷嘴前可能闪蒸。",
                likelyCause: "减温水压力测点/基准错误，或减温水取自过高温度的汽源。"
            ))
        }

        let ratio = mw / m1
        if ratio > highSprayRatio {
            findings.append(.init(
                id: "HIGH_SPRAY_RATIO", severity: .warning,
                title: "喷水比例偏高",
                detail: "喷水量占进口汽量 \(fmt(ratio * 100, 1))%（> \(fmt(highSprayRatio * 100, 0))%），请核对进出口参数与喷嘴/调节阀容量。"
            ))
        }

        if let deviation, let percent = deviationPercent, abs(percent) > auditWarningPercent {
            let critical = abs(percent) > auditCriticalPercent
            findings.append(.init(
                id: "SPRAY_FLOW_AUDIT_MISMATCH", severity: critical ? .critical : .warning,
                title: "实测喷水量与热平衡不符",
                detail: "实测 \(fmt(mw + deviation, 3)) t/h，热平衡计算 \(fmt(mw, 3)) t/h，偏差 \(deviation >= 0 ? "+" : "")\(fmt(deviation, 3)) t/h（\(percent >= 0 ? "+" : "")\(fmt(percent, 1))%）。",
                likelyCause: "减温水调节阀内漏、流量计漂移，或进出口温度热电偶误差。"
            ))
        }

        if !findings.contains(where: { $0.severity != .normal }) {
            findings.append(.init(
                id: "NORMAL", severity: .normal,
                title: "工况正常",
                detail: "喷水比例 \(fmt(ratio * 100, 2))%，出口过热度 \(outletSuperheat.map { fmt($0, 1) } ?? "—") ℃，喷水压差 \(fmt(deltaP, 3)) MPa。"
            ))
        }
        return findings
    }

    // MARK: Helpers

    private static func absoluteMPa(_ value: Double, _ field: String, _ input: DesuperheaterInput) throws -> Double {
        let p: Double
        do {
            p = try SteamUnitConverter.convertPressure(
                value, from: .mpa, fromBasis: input.pressureBasis,
                to: .mpa, toBasis: .absolute,
                atmosphericPressurePa: input.atmosphericPressurePa
            )
        } catch let error as UnitConversionError {
            throw DesuperheaterDiagnosticError.unitConversion(error)
        }
        guard p > 0 else { throw DesuperheaterDiagnosticError.nonPositiveAbsolutePressure(field: field, absoluteMPa: p) }
        return p
    }

    private static func lookup(_ body: () throws -> SteamState) throws -> SteamState {
        do {
            return try body()
        } catch let error as SteamError {
            throw DesuperheaterDiagnosticError.propertyLookup(error)
        }
    }

    private static func saturationTemperature(_ pMPa: Double) -> Double? {
        pMPa < SteamTable.criticalPressureMPa ? try? SteamTable.saturationTempC(pressureMPa: pMPa) : nil
    }

    private static func fmt(_ value: Double, _ digits: Int) -> String {
        String(format: "%.\(digits)f", value)
    }
}
