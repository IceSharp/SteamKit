//
//  CHPAnalyzer.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// 热电联产（CHP）能耗分摊与标准煤耗分析模块（热量法）
/// 完全无状态、纯值类型设计，符合 Swift 6.4 严格并发安全（Sendable）
public enum CHPAnalyzer {

    /// 标准煤低位发热量 (kJ/kg)，国标值 29307.6 kJ/kg (7000 kcal/kg)
    public static let standardCoalLHV: Double = 29307.6

    // MARK: - 1. 输入与结果数据模型（全员遵守 Sendable & Codable）

    /// 供热抽汽（或减温减压后供热蒸汽）参数
    public struct HeatExtractionInput: Codable, Sendable, Equatable {
        public let flowTH: Double            // 供热蒸汽流量 (t/h)
        public let enthalpyKJPerKg: Double   // 供热蒸汽比焓 (kJ/kg)
        public let returnWaterEnthalpyKJPerKg: Double // 疏水/补水比焓 (kJ/kg)

        public init(
            flowTH: Double,
            enthalpyKJPerKg: Double,
            returnWaterEnthalpyKJPerKg: Double
        ) {
            self.flowTH = flowTH
            self.enthalpyKJPerKg = enthalpyKJPerKg
            self.returnWaterEnthalpyKJPerKg = returnWaterEnthalpyKJPerKg
        }

        /// 单项对外供热量 (GJ/h)
        public var heatLoadGJH: Double {
            flowTH * 1000.0 * (enthalpyKJPerKg - returnWaterEnthalpyKJPerKg) / 1_000_000.0
        }
    }

    /// 热量法分摊计算结果
    public struct AllocationResult: Codable, Sendable, Equatable {
        public let totalCoalTon: Double              // 耗用标准煤总量 (t)
        public let generationKWh: Double             // 供电量 (kW·h)
        public let heatSupplyGJ: Double              // 对外供热量 (GJ)
        public let heatAsPowerEquivalentKWh: Double  // 供热量折算等价电功 (GJ * 277.778)
        public let heatRatio: Double                 // 供热比 α (0~1)
        public let powerCoalTon: Double              // 分摊至供电的标准煤量 (t)
        public let heatCoalTon: Double               // 分摊至供热的标准煤量 (t)
        public let powerCoalGPerKWh: Double          // 供电标准煤耗率 b_e (g/(kW·h))
        public let heatCoalKgPerGJ: Double           // 供热标准煤耗率 b_h (kg/GJ)
        public let boilerEfficiency: Double          // 锅炉效率 η_b (0~1)
        public let pipeEfficiency: Double            // 管道效率 η_p (0~1)
    }

    // MARK: - 2. 核心方法：热量法分摊计算（按周期总量）

    /// 按统计周期（如班/日/月）的总耗煤量、供电量与对外供热量执行热量法分摊
    ///
    /// 兼容旧接口，行为不变：供热比按终端能量比例 α = Q_h / (Q_h + 3.6 W) 计算，不是按热耗量的
    /// 热量法；该式使 b_e(g/kWh) = 3.6 × b_h(kg/GJ) 恒成立。`boilerEfficiency`、`pipeEfficiency`
    /// 仅校验并原样返回，不参与分摊。R6 分摊请用 `allocate(_:)`（见 CHPCalculation.swift）。
    /// - Parameters:
    ///   - totalCoalTon: 周期内总标准煤耗量 (t)
    ///   - powerSupplyMWh: 周期内供电量 (MW·h，注意 1 MW·h = 1000 kW·h)
    ///   - heatSupplyGJ: 周期内对外供热量 (GJ)
    ///   - boilerEfficiency: 锅炉平均效率 (0~1)，默认 0.93
    ///   - pipeEfficiency: 管道平均效率 (0~1)，默认 0.99
    public static func allocateByHeatMethod(
        totalCoalTon: Double,
        powerSupplyMWh: Double,
        heatSupplyGJ: Double,
        boilerEfficiency: Double = 0.93,
        pipeEfficiency: Double = 0.99
    ) throws -> AllocationResult {
        guard totalCoalTon > 0 else {
            throw SteamError.outOfRange("总标准煤耗量必须大于 0 t")
        }
        guard powerSupplyMWh > 0 else {
            throw SteamError.outOfRange("供电量必须大于 0 MW·h")
        }
        guard heatSupplyGJ >= 0 else {
            throw SteamError.outOfRange("对外供热量不能为负数")
        }
        guard boilerEfficiency > 0 && boilerEfficiency <= 1.0,
              pipeEfficiency > 0 && pipeEfficiency <= 1.0 else {
            throw SteamError.outOfRange("锅炉效率与管道效率必须在 (0, 1] 区间内")
        }

        // 1 MW·h = 3.6 GJ，1 GJ = 1000/3.6 kW·h
        let generationKWh = powerSupplyMWh * 1000.0
        let powerEnergyGJ = powerSupplyMWh * 3.6
        let totalOutputGJ = powerEnergyGJ + heatSupplyGJ

        // 供热比 α = Q_h / (Q_h + 3.6 * W_e)
        let heatRatio = heatSupplyGJ / totalOutputGJ
        let heatCoalTon = totalCoalTon * heatRatio
        let powerCoalTon = totalCoalTon - heatCoalTon

        // 供电标准煤耗率 b_e (g/(kW·h)) = (分摊煤量 t * 1e6 g/t) / 供电量 kW·h
        let powerCoalGPerKWh = (powerCoalTon * 1_000_000.0) / generationKWh

        // 供热标准煤耗率 b_h (kg/GJ) = (分摊煤量 t * 1000 kg/t) / 供热量 GJ
        // 若供热量为 0（纯凝工况），供热煤耗率记为 0
        let heatCoalKgPerGJ = heatSupplyGJ > 0
            ? (heatCoalTon * 1000.0) / heatSupplyGJ
            : 0.0

        return AllocationResult(
            totalCoalTon: totalCoalTon,
            generationKWh: generationKWh,
            heatSupplyGJ: heatSupplyGJ,
            heatAsPowerEquivalentKWh: heatSupplyGJ * (1000.0 / 3.6),
            heatRatio: heatRatio,
            powerCoalTon: powerCoalTon,
            heatCoalTon: heatCoalTon,
            powerCoalGPerKWh: powerCoalGPerKWh,
            heatCoalKgPerGJ: heatCoalKgPerGJ,
            boilerEfficiency: boilerEfficiency,
            pipeEfficiency: pipeEfficiency
        )
    }

    // MARK: - 3. 便捷方法：直接由抽汽压力/温度/流量计算瞬时供热量 (GJ/h)

    /// 调用 SteamTable 自动计算单路供热蒸汽的对外供热量 (GJ/h)
    /// 兼容旧接口：回水温度默认 20 ℃ 且按 0.101325 MPa 取焓，不适用于一般情况；
    /// R6 请用 `steamSupplyStates` + `steamHeatSupply`（显式回水 / 补水边界）。
    /// - Parameters:
    ///   - flowTH: 供热抽汽流量 (t/h)
    ///   - steamPressureMPa: 供热蒸汽绝压 (MPa)
    ///   - steamTempC: 供热蒸汽温度 (℃)
    ///   - returnWaterTempC: 回水/补水温度 (℃)，默认为常规除氧/疏水温度 20 ℃
    public static func heatLoadGJH(
        flowTH: Double,
        steamPressureMPa: Double,
        steamTempC: Double,
        returnWaterTempC: Double = 20.0
    ) throws -> Double {
        guard flowTH >= 0 else {
            throw SteamError.outOfRange("供热流量不能为负数")
        }
        let steam = try SteamTable.fromPT(pressureMPa: steamPressureMPa, temperatureC: steamTempC)
        // 回水按 0.101325 MPa 过冷水近似取值
        let water = try SteamTable.fromPT(pressureMPa: SteamUnitConverter.standardAtmosphereMPa, temperatureC: returnWaterTempC)
        let input = HeatExtractionInput(
            flowTH: flowTH,
            enthalpyKJPerKg: steam.enthalpy,
            returnWaterEnthalpyKJPerKg: water.enthalpy
        )
        return input.heatLoadGJH
    }

    /// 快捷公式：已知锅炉效率和管道效率时，理论供热标准煤耗率 (kg/GJ)
    /// 兼容旧接口：效率默认值为历史取值，未经核验；R6 的效率反算不使用默认效率。
    /// b_h = 10^6 / (Q_net,ar * η_b * η_p)
    public static func theoreticalHeatCoalKgPerGJ(
        boilerEfficiency: Double = 0.93,
        pipeEfficiency: Double = 0.99
    ) throws -> Double {
        guard boilerEfficiency > 0 && boilerEfficiency <= 1.0,
              pipeEfficiency > 0 && pipeEfficiency <= 1.0 else {
            throw SteamError.outOfRange("锅炉效率与管道效率必须在 (0, 1] 区间内")
        }
        return 1_000_000.0 / (standardCoalLHV * boilerEfficiency * pipeEfficiency)
    }
}
