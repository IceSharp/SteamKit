//
//  TurbineAnalyzer.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// 汽轮机缸效率、热耗率与发电标准煤耗分析模块
/// 完全无状态、纯值类型设计，符合 Swift 6.4 严格并发安全（Sendable）
public enum TurbineAnalyzer {

    /// 标准煤低位发热量 (kJ/kg)，国标值 29307.6 kJ/kg (7000 kcal/kg)
    public static let standardCoalLHV: Double = 29307.6

    // MARK: - 1. 结果数据模型（全员遵守 Sendable & Codable）

    /// 汽缸相对内效率分析结果
    public struct CylinderEfficiencyResult: Codable, Sendable, Equatable {
        public let inlet: SteamState              // 进汽状态
        public let exhaustActual: SteamState      // 实际排汽状态
        public let exhaustIdeal: SteamState       // 理想等熵排汽状态
        public let actualEnthalpyDrop: Double     // 实际焓降 Δh (kJ/kg)
        public let idealEnthalpyDrop: Double      // 理想等熵焓降 Δhs (kJ/kg)
        public let relativeInternalEfficiency: Double // 相对内效率 (0~1)

        /// 百分比形式（例如 86.42）
        public var efficiencyPercent: Double {
            relativeInternalEfficiency * 100.0
        }
    }

    /// 机组热耗率与发电煤耗估算结果
    public struct HeatRateResult: Codable, Sendable, Equatable {
        public let heatRateKJPerKWh: Double       // 热耗率 HR (kJ/(kW·h))
        public let coalConsumptionGPerKWh: Double // 发电标准煤耗率 b (g/(kW·h))
        public let thermalEfficiency: Double      // 汽轮机热效率 (0~1)
        public let boilerEfficiency: Double       // 锅炉效率 (0~1)
        public let pipeEfficiency: Double         // 管道效率 (0~1)
    }

    // MARK: - 2. 汽缸相对内效率计算（适用于高压缸 / 中压缸 / 低压缸）

    /// 计算单个汽缸的相对内效率（过热区参数）
    /// - Parameters:
    ///   - inletP: 进汽绝压 (MPa)
    ///   - inletT: 进汽温度 (℃)
    ///   - exhaustP: 排汽绝压 (MPa)
    ///   - exhaustT: 实际排汽温度 (℃)
    public static func cylinderEfficiency(
        inletPressureMPa inletP: Double,
        inletTempC inletT: Double,
        exhaustPressureMPa exhaustP: Double,
        exhaustTempC exhaustT: Double
    ) throws -> CylinderEfficiencyResult {
        guard exhaustP < inletP else {
            throw SteamError.outOfRange("排汽压力 (\(exhaustP) MPa) 必须低于进汽压力 (\(inletP) MPa)")
        }

        let inlet = try SteamTable.fromPT(pressureMPa: inletP, temperatureC: inletT)
        let exhaustActual = try SteamTable.fromPT(pressureMPa: exhaustP, temperatureC: exhaustT)
        return try computeEfficiency(inlet: inlet, exhaustActual: exhaustActual)
    }

    /// 计算包含湿蒸汽排汽（如低压缸末级）的相对内效率
    /// - Parameters:
    ///   - inletP: 进汽绝压 (MPa)
    ///   - inletT: 进汽温度 (℃)
    ///   - exhaustP: 排汽绝压 (MPa)
    ///   - exhaustQuality: 实际排汽干度 x (0~1)
    public static func lpCylinderEfficiency(
        inletPressureMPa inletP: Double,
        inletTempC inletT: Double,
        exhaustPressureMPa exhaustP: Double,
        exhaustQuality x: Double
    ) throws -> CylinderEfficiencyResult {
        guard exhaustP < inletP else {
            throw SteamError.outOfRange("排汽压力 (\(exhaustP) MPa) 必须低于进汽压力 (\(inletP) MPa)")
        }

        let inlet = try SteamTable.fromPT(pressureMPa: inletP, temperatureC: inletT)
        let exhaustActual = try SteamTable.fromPx(pressureMPa: exhaustP, quality: x)
        return try computeEfficiency(inlet: inlet, exhaustActual: exhaustActual)
    }

    /// 核心等熵效率计算逻辑
    private static func computeEfficiency(
        inlet: SteamState,
        exhaustActual: SteamState
    ) throws -> CylinderEfficiencyResult {
        let exhaustIdeal = try SteamTable.fromPS(
            pressureMPa: exhaustActual.pressureMPa,
            entropy: inlet.entropy
        )

        let actualDrop = inlet.enthalpy - exhaustActual.enthalpy
        let idealDrop = inlet.enthalpy - exhaustIdeal.enthalpy

        guard idealDrop > 1e-6 else {
            throw SteamError.outOfRange("理想等熵焓降过小或为负值，无法计算相对内效率")
        }

        let efficiency = actualDrop / idealDrop
        return CylinderEfficiencyResult(
            inlet: inlet,
            exhaustActual: exhaustActual,
            exhaustIdeal: exhaustIdeal,
            actualEnthalpyDrop: actualDrop,
            idealEnthalpyDrop: idealDrop,
            relativeInternalEfficiency: efficiency
        )
    }

    // MARK: - 3. 热耗率与发电标准煤耗率估算

    /// 根据已知输入总热量与发电功率计算热耗率与标准煤耗
    /// - Parameters:
    ///   - powerMW: 发电机端输出电功率 (MW)
    ///   - mainSteamFlowTH: 主蒸汽流量 (t/h)
    ///   - mainSteamEnthalpy: 主蒸汽比焓 (kJ/kg)
    ///   - feedwaterEnthalpy: 给水比焓 (kJ/kg)
    ///   - reheatSteamFlowTH: 再热蒸汽流量 (t/h)，非再热机组传 0
    ///   - hotReheatEnthalpy: 再热热段比焓 (kJ/kg)，非再热机组传 0
    ///   - coldReheatEnthalpy: 再热冷段比焓 (kJ/kg)，非再热机组传 0
    ///   - boilerEfficiency: 锅炉效率 (0~1)，默认 0.93
    ///   - pipeEfficiency: 管道效率 (0~1)，默认 0.99
    public static func estimateHeatRateAndCoal(
        powerMW: Double,
        mainSteamFlowTH: Double,
        mainSteamEnthalpy: Double,
        feedwaterEnthalpy: Double,
        reheatSteamFlowTH: Double = 0.0,
        hotReheatEnthalpy: Double = 0.0,
        coldReheatEnthalpy: Double = 0.0,
        boilerEfficiency: Double = 0.93,
        pipeEfficiency: Double = 0.99
    ) throws -> HeatRateResult {
        guard powerMW > 0 else {
            throw SteamError.outOfRange("发电功率必须大于 0 MW")
        }
        guard boilerEfficiency > 0 && boilerEfficiency <= 1.0,
              pipeEfficiency > 0 && pipeEfficiency <= 1.0 else {
            throw SteamError.outOfRange("锅炉效率与管道效率必须在 (0, 1] 区间内")
        }

        // 流量单位换算：1 t/h = 1000 kg/h
        // 热量单位：kJ/h
        let qMain = mainSteamFlowTH * 1000.0 * (mainSteamEnthalpy - feedwaterEnthalpy)
        let qReheat = reheatSteamFlowTH * 1000.0 * (hotReheatEnthalpy - coldReheatEnthalpy)
        let totalHeatKJPerH = qMain + qReheat

        guard totalHeatKJPerH > 0 else {
            throw SteamError.outOfRange("机组总吸热量必须大于 0 kJ/h")
        }

        // 热耗率 HR = 总吸热量 (kJ/h) / 电功率 (kW)
        let heatRate = totalHeatKJPerH / (powerMW * 1000.0)
        // 汽轮机绝对热效率 = 3600 / HR
        let thermalEfficiency = 3600.0 / heatRate
        // 发电标准煤耗率 b (g/(kW·h)) = HR / (Q_net,ar * η_b * η_p) * 1000
        let coalRate = (heatRate / (standardCoalLHV * boilerEfficiency * pipeEfficiency)) * 1000.0

        return HeatRateResult(
            heatRateKJPerKWh: heatRate,
            coalConsumptionGPerKWh: coalRate,
            thermalEfficiency: thermalEfficiency,
            boilerEfficiency: boilerEfficiency,
            pipeEfficiency: pipeEfficiency
        )
    }

    /// 快捷方法：直接由热耗率 (kJ/(kW·h)) 折算发电标准煤耗率 (g/(kW·h))
    public static func coalConsumptionGPerKWh(
        fromHeatRateKJPerKWh heatRate: Double,
        boilerEfficiency: Double = 0.93,
        pipeEfficiency: Double = 0.99
    ) throws -> Double {
        guard heatRate > 0 else {
            throw SteamError.outOfRange("热耗率必须大于 0")
        }
        guard boilerEfficiency > 0 && boilerEfficiency <= 1.0,
              pipeEfficiency > 0 && pipeEfficiency <= 1.0 else {
            throw SteamError.outOfRange("锅炉效率与管道效率必须在 (0, 1] 区间内")
        }
        return (heatRate / (standardCoalLHV * boilerEfficiency * pipeEfficiency)) * 1000.0
    }
}
