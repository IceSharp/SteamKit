//
//  ExergyAnalyzer.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// 工程热力学火用（Exergy）分析与火用损评估模块
/// 完全无状态、纯值类型设计，符合 Swift 6.4 严格并发安全（Sendable）
public enum ExergyAnalyzer {

    /// 标准煤低位发热量 (kJ/kg)，国标值 29307.6 kJ/kg (7000 kcal/kg)
    public static let standardCoalLHV: Double = 29307.6

    // MARK: - 1. 数据模型（全员遵守 Sendable & Codable）

    /// 环境死态（Dead State）参考基准
    public struct EnvironmentState: Codable, Sendable, Equatable {
        public let temperatureC: Double      // 环境温度 t0 (℃)
        public let pressureMPa: Double       // 环境大气压 p0 (MPa)

        /// 默认标准环境死态：25 ℃，0.101325 MPa
        public static let standard = EnvironmentState(
            temperatureC: 25.0,
            pressureMPa: SteamUnitConverter.standardAtmosphereMPa
        )

        public init(temperatureC: Double = 25.0, pressureMPa: Double = 0.101325) {
            self.temperatureC = temperatureC
            self.pressureMPa = pressureMPa
        }

        public var temperatureK: Double {
            temperatureC + 273.15
        }
    }

    /// 节流过程火用损分析结果
    public struct ThrottlingLossResult: Codable, Sendable, Equatable {
        public let inlet: SteamState              // 节流前状态
        public let outlet: SteamState             // 节流后状态（等焓）
        public let inletExergyKJPerKg: Double     // 节流前比火用 e1 (kJ/kg)
        public let outletExergyKJPerKg: Double    // 节流后比火用 e2 (kJ/kg)
        public let exergyLossKJPerKg: Double      // 单位质量火用损 Δe = T0*(s2-s1) (kJ/kg)
        public let exergyEfficiency: Double       // 火用效率 e2 / e1 (0~1)
        public let totalLossKW: Double            // 总火用损功率 (kW)
        public let entropyGenerationKWPerK: Double // 熵产率 S_gen (kW/K)
        public let coalLossKgPerH: Double         // 折算等效标准煤损 (kg/h)

        /// 节流熵增，kJ/(kg·K)。
        public var entropyIncreaseKJPerKgK: Double { outlet.entropy - inlet.entropy }
        /// 有符号的有限节流温降 T1−T2；负数表示升温，不是局部 μJT。
        public var temperatureDropC: Double { inlet.temperatureC - outlet.temperatureC }
        /// 相对压损率 (P1−P2)/P1，非百分数。
        public var relativePressureLoss: Double {
            (inlet.pressureMPa - outlet.pressureMPa) / inlet.pressureMPa
        }
    }

    /// 换热器火用损分析结果
    public struct HeatExchangerLossResult: Codable, Sendable, Equatable {
        public let hotExergyDropKW: Double        // 热侧放出的火用功率 (kW)
        public let coldExergyGainKW: Double       // 冷侧获得的火用功率 (kW)
        public let exergyLossKW: Double           // 换热不可逆火用损 (kW)
        public let exergyEfficiency: Double       // 换热器火用效率 (0~1)
        public let entropyGenerationKWPerK: Double // 熵产率 S_gen (kW/K)
        public let heatDutyKW: Double             // 换热负荷 Q (kW)
    }

    // MARK: - 2. 单点比火用计算

    /// 计算给定热力状态在指定环境死态下的物理比火用 (kJ/kg)
    /// 公式：e = (h - h0) - T0 * (s - s0)
    public static func specificExergy(
        of state: SteamState,
        environment: EnvironmentState = .standard
    ) throws -> Double {
        let deadState = try SteamTable.fromPT(
            pressureMPa: environment.pressureMPa,
            temperatureC: environment.temperatureC
        )
        let t0K = environment.temperatureK
        return (state.enthalpy - deadState.enthalpy) - t0K * (state.entropy - deadState.entropy)
    }

    /// 快捷方法：直接由压力 (MPa) 和温度 (℃) 计算物理比火用 (kJ/kg)
    public static func specificExergy(
        pressureMPa: Double,
        temperatureC: Double,
        environment: EnvironmentState = .standard
    ) throws -> Double {
        let state = try SteamTable.fromPT(pressureMPa: pressureMPa, temperatureC: temperatureC)
        return try specificExergy(of: state, environment: environment)
    }

    // MARK: - 3. 绝热节流火用损分析（减压阀 / 调门）

    /// 分析等焓绝热节流过程的火用损与等效煤耗损失
    /// - Parameters:
    ///   - inletP: 节流前绝压 (MPa)
    ///   - inletT: 节流前温度 (℃)
    ///   - outletP: 节流后绝压 (MPa)，必须低于 inletP
    ///   - flowTH: 蒸汽质量流量 (t/h)
    ///   - environment: 环境死态基准，默认 25 ℃ / 0.101325 MPa
    ///   - plantEfficiency: 机组参考净效率（用于折算等效煤损），默认 0.40
    public static func throttlingLoss(
        inletPressureMPa inletP: Double,
        inletTempC inletT: Double,
        outletPressureMPa outletP: Double,
        flowTH: Double,
        environment: EnvironmentState = .standard,
        plantEfficiency: Double = 0.40
    ) throws -> ThrottlingLossResult {
        guard outletP < inletP else {
            throw SteamError.outOfRange("节流后压力 (\(outletP) MPa) 必须低于节流前压力 (\(inletP) MPa)")
        }
        guard flowTH.isFinite, flowTH >= 0 else {
            throw SteamError.outOfRange("蒸汽流量必须为非负有限值")
        }
        guard plantEfficiency > 0 && plantEfficiency <= 1.0 else {
            throw SteamError.outOfRange("机组参考效率必须在 (0, 1] 区间内")
        }

        let inlet = try SteamTable.fromPT(pressureMPa: inletP, temperatureC: inletT)
        let outlet = try isenthalpicOutlet(of: inlet, pressureMPa: outletP)

        let e1 = try specificExergy(of: inlet, environment: environment)
        let e2 = try specificExergy(of: outlet, environment: environment)

        let t0K = environment.temperatureK
        let specificLoss = t0K * (outlet.entropy - inlet.entropy)
        let massFlowKgPerS = flowTH * 1000.0 / 3600.0
        let totalLossKW = massFlowKgPerS * specificLoss
        let entropyGenKWPerK = massFlowKgPerS * (outlet.entropy - inlet.entropy)
        let exergyEff = e1 > 1e-6 ? e2 / e1 : 0.0

        // 折算等效标准煤损 (kg/h) = (totalLossKW * 3600 kJ/h) / (Q_net,ar * η_plant)
        let coalLossKgPerH = (totalLossKW * 3600.0) / (standardCoalLHV * plantEfficiency)
        guard [e1, e2, specificLoss, totalLossKW, entropyGenKWPerK, exergyEff, coalLossKgPerH].allSatisfy(\.isFinite) else {
            throw SteamError.outOfRange("节流损失计算溢出")
        }

        return ThrottlingLossResult(
            inlet: inlet,
            outlet: outlet,
            inletExergyKJPerKg: e1,
            outletExergyKJPerKg: e2,
            exergyLossKJPerKg: specificLoss,
            exergyEfficiency: exergyEff,
            totalLossKW: totalLossKW,
            entropyGenerationKWPerK: entropyGenKWPerK,
            coalLossKgPerH: coalLossKgPerH
        )
    }

    /// 绝热节流共用核心：h2 = h1，state2 = fromPH(P2, h1)，并校验等焓与熵增。
    /// `throttlingLoss` 与 `ValveThrottlingAnalyzer.throttle` 共用，入口状态由调用方确定。
    static func isenthalpicOutlet(of inlet: SteamState, pressureMPa outletP: Double) throws -> SteamState {
        let outlet = try SteamTable.fromPH(pressureMPa: outletP, enthalpy: inlet.enthalpy)
        guard outlet.enthalpy.isFinite, outlet.entropy.isFinite,
              abs(outlet.enthalpy - inlet.enthalpy) <= 1e-4,
              outlet.entropy >= inlet.entropy else {
            throw SteamError.solverDidNotConverge("节流反算未满足等焓或熵增条件")
        }
        return outlet
    }

    /// 同一股流从 `from` 到 `to` 的比物理㶲减少量：(h_from − h_to) − T0 (s_from − s_to)，kJ/kg。
    /// 死态焓、熵相互抵消，只需环境温度（K），不需要环境压力。
    public static func specificExergyDecrease(from: SteamState, to: SteamState,
                                              environmentTemperatureK t0K: Double) -> Double {
        (from.enthalpy - to.enthalpy) - t0K * (from.entropy - to.entropy)
    }

    // MARK: - 4. 换热器火用损分析（加热器 / 凝汽器 / 热网加热器）

    /// 分析稳态绝热双股流换热器的火用损与火用效率
    ///
    /// 兼容旧接口，行为不变。前提是输入状态已满足绝热热平衡：本函数不独立核算两侧热量，
    /// 熵产按 (㶲降 − 㶲增)/T0 反推而非由两股熵流独立计算，因此实测热量不闭合时会把热量差计入㶲损，
    /// 并可能给出负㶲损或大于 1 的㶲效率。R7 换热器计算使用 `HeatExchangerAnalyzer`（独立熵产与热平衡前提）。
    /// - Parameters:
    ///   - hotInlet: 热侧进口状态
    ///   - hotOutlet: 热侧出口状态
    ///   - hotFlowTH: 热侧流量 (t/h)
    ///   - coldInlet: 冷侧进口状态
    ///   - coldOutlet: 冷侧出口状态
    ///   - coldFlowTH: 冷侧流量 (t/h)
    ///   - environment: 环境死态基准，默认 25 ℃ / 0.101325 MPa
    public static func heatExchangerLoss(
        hotInlet: SteamState,
        hotOutlet: SteamState,
        hotFlowTH: Double,
        coldInlet: SteamState,
        coldOutlet: SteamState,
        coldFlowTH: Double,
        environment: EnvironmentState = .standard
    ) throws -> HeatExchangerLossResult {
        guard hotFlowTH >= 0 && coldFlowTH >= 0 else {
            throw SteamError.outOfRange("冷热侧流量均不能为负数")
        }

        let mHot = hotFlowTH * 1000.0 / 3600.0   // kg/s
        let mCold = coldFlowTH * 1000.0 / 3600.0 // kg/s

        let eHotIn = try specificExergy(of: hotInlet, environment: environment)
        let eHotOut = try specificExergy(of: hotOutlet, environment: environment)
        let eColdIn = try specificExergy(of: coldInlet, environment: environment)
        let eColdOut = try specificExergy(of: coldOutlet, environment: environment)

        let hotExergyDropKW = mHot * (eHotIn - eHotOut)
        let coldExergyGainKW = mCold * (eColdOut - eColdIn)
        let exergyLossKW = hotExergyDropKW - coldExergyGainKW

        guard hotExergyDropKW > 1e-6 else {
            throw SteamError.outOfRange("热侧火用降必须大于 0 kW")
        }

        let t0K = environment.temperatureK
        let entropyGenKWPerK = exergyLossKW / t0K
        let exergyEfficiency = coldExergyGainKW / hotExergyDropKW
        let heatDutyKW = mHot * (hotInlet.enthalpy - hotOutlet.enthalpy)

        return HeatExchangerLossResult(
            hotExergyDropKW: hotExergyDropKW,
            coldExergyGainKW: coldExergyGainKW,
            exergyLossKW: exergyLossKW,
            exergyEfficiency: exergyEfficiency,
            entropyGenerationKWPerK: entropyGenKWPerK,
            heatDutyKW: heatDutyKW
        )
    }
}
