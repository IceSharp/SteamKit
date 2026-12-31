//
//  BoilerAnalyzer.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// 锅炉反平衡热效率（各项热损失 q2~q6）与排烟温度经济性分析模块
/// 完全无状态、纯值类型设计，符合 Swift 6.4 严格并发安全（Sendable）
///
/// 本文件为既有公共接口，保持原行为以兼容旧调用方；其中的默认参数（q3~q6 默认值、Siegert 系数、
/// 基准效率与煤耗等）为历史经验取值，未经核验，R5 锅炉效率页面不使用。
/// R5 的分项热损失、物料平衡与缺项处理见 `BoilerHeatLoss.swift`（`reverseBalance` 等）。
public enum BoilerAnalyzer {

    // MARK: - 1. 数据模型（全员遵守 Sendable & Codable）

    /// 锅炉反平衡热损失输入参数（各项损失均以百分比 % 输入，例如 5.2 表示 5.2%）
    /// 兼容旧接口：q3~q6 的默认值为历史经验值，不代表任何实际锅炉；新代码应显式给出各项，
    /// 或使用 `reverseBalance(_:)`（缺项不补默认值）。
    public struct HeatLossInput: Codable, Sendable, Equatable {
        public let q2FlueGasLossPercent: Double          // q2: 排烟热损失 (%)
        public let q3ChemicalLossPercent: Double         // q3: 化学未完全燃烧热损失 (%)
        public let q4MechanicalLossPercent: Double       // q4: 机械未完全燃烧热损失 (%)
        public let q5RadiationLossPercent: Double        // q5: 锅炉散热损失 (%)
        public let q6AshPhysicalLossPercent: Double      // q6: 灰渣物理热损失 (%)

        public init(
            q2FlueGasLossPercent: Double,
            q3ChemicalLossPercent: Double = 0.05,
            q4MechanicalLossPercent: Double = 0.80,
            q5RadiationLossPercent: Double = 0.35,
            q6AshPhysicalLossPercent: Double = 0.15
        ) {
            self.q2FlueGasLossPercent = q2FlueGasLossPercent
            self.q3ChemicalLossPercent = q3ChemicalLossPercent
            self.q4MechanicalLossPercent = q4MechanicalLossPercent
            self.q5RadiationLossPercent = q5RadiationLossPercent
            self.q6AshPhysicalLossPercent = q6AshPhysicalLossPercent
        }
    }

    /// 锅炉反平衡热效率分析结果
    public struct EfficiencyResult: Codable, Sendable, Equatable {
        public let losses: HeatLossInput
        public let totalLossPercent: Double              // 总热损失 Σq (%)
        public let efficiencyPercent: Double             // 锅炉热效率 η_b (%)
        public let efficiency: Double                    // 锅炉热效率 η_b (0~1)，可直接传给 TurbineAnalyzer / CHPAnalyzer
    }

    /// 排烟温度偏差对锅炉效率与煤耗的影响结果
    public struct FlueGasImpactResult: Codable, Sendable, Equatable {
        public let flueGasTempDeltaC: Double             // 排烟温度偏差 Δt = 实际 - 设计 (℃)
        public let q2LossDeltaPercent: Double            // 排烟热损失变化 Δq2 (%)
        public let efficiencyDeltaPercent: Double        // 锅炉效率变化 Δη_b (%)
        public let coalRateDeltaGPerKWh: Double          // 折算供电标准煤耗变化 Δb (g/(kW·h))
    }

    // MARK: - 2. 核心方法：反平衡法计算锅炉热效率

    /// 由各项热损失 q2~q6 计算反平衡锅炉热效率
    public static func calculateEfficiency(from input: HeatLossInput) throws -> EfficiencyResult {
        let allLosses = [
            input.q2FlueGasLossPercent,
            input.q3ChemicalLossPercent,
            input.q4MechanicalLossPercent,
            input.q5RadiationLossPercent,
            input.q6AshPhysicalLossPercent
        ]
        guard allLosses.allSatisfy({ $0 >= 0.0 }) else {
            throw SteamError.outOfRange("锅炉各项热损失 q2~q6 均不能为负数")
        }

        let totalLoss = allLosses.reduce(0.0, +)
        guard totalLoss < 100.0 else {
            throw SteamError.outOfRange("锅炉总热损失 (\(totalLoss)%) 必须小于 100%")
        }

        let effPercent = 100.0 - totalLoss
        return EfficiencyResult(
            losses: input,
            totalLossPercent: totalLoss,
            efficiencyPercent: effPercent,
            efficiency: effPercent / 100.0
        )
    }

    // MARK: - 3. 便捷方法：按排烟温度与含氧量估算排烟热损失 q2 (Siegert 公式)

    /// 使用工程常用的 Siegert（西格特）经验公式快速估算排烟热损失 q2 (%)
    /// 兼容旧接口：经验估算，系数默认值未经核验；R5 的 q2 分项计算见 `flueGasHeatLoss`。
    /// q2 = k * (T_flue - T_ambient) / CO2_dry%
    /// 其中烟煤/混煤典型系数 k ≈ 0.65，dryO2% 折算过量空气系数 α = 21 / (21 - O2%)
    /// - Parameters:
    ///   - flueGasTempC: 排烟温度 (℃)
    ///   - ambientAirTempC: 送风/环境基准温度 (℃)，默认 20.0 ℃
    ///   - flueGasO2Percent: 排烟干烟气氧量 O2 (%)，典型值 3.0~5.5%
    ///   - siegertFactor: 煤种 Siegert 系数，烟煤典型值约 0.65~0.68，默认 0.65
    ///   - co2MaxPercent: 理论最大 CO2 容积百分比 (%)，烟煤典型值约 18.5%
    public static func estimateQ2FlueGasLossPercent(
        flueGasTempC: Double,
        ambientAirTempC: Double = 20.0,
        flueGasO2Percent: Double,
        siegertFactor: Double = 0.65,
        co2MaxPercent: Double = 18.5
    ) throws -> Double {
        guard flueGasTempC >= ambientAirTempC else {
            throw SteamError.outOfRange("排烟温度 (\(flueGasTempC) ℃) 不能低于送风基准温度 (\(ambientAirTempC) ℃)")
        }
        guard flueGasO2Percent >= 0.0 && flueGasO2Percent < 20.5 else {
            throw SteamError.outOfRange("排烟氧量 O2 必须在 [0, 20.5)% 区间内")
        }
        guard siegertFactor > 0.0, co2MaxPercent > 0.0 else {
            throw SteamError.outOfRange("Siegert 系数与理论最大 CO2 比例必须大于 0")
        }

        // 过量空气系数 α ≈ 21 / (21 - O2%)
        let excessAir = 21.0 / (21.0 - flueGasO2Percent)
        let co2Percent = co2MaxPercent / excessAir
        return siegertFactor * (flueGasTempC - ambientAirTempC) / co2Percent
    }

    // MARK: - 4. 排烟温度偏差对锅炉效率与供电煤耗影响估算

    /// 评估排烟温度偏离设计值时对锅炉效率与供电标准煤耗的影响
    /// 兼容旧接口：基于默认敏感系数与基准效率/煤耗的经验估算，R5 页面不使用。
    /// - Parameters:
    ///   - actualFlueGasTempC: 实际排烟温度 (℃)
    ///   - designFlueGasTempC: 设计排烟温度 (℃)
    ///   - baseBoilerEfficiency: 基准锅炉效率 (0~1)，默认 0.93
    ///   - baseCoalRateGPerKWh: 基准供电标准煤耗 (g/(kW·h))，默认 300.0
    ///   - q2SensitivityPer10C: 排烟温度每升高 10 ℃ 引起的 q2 损失增量 (%)，典型值约 0.5%~0.8%，默认 0.6%
    public static func estimateFlueGasTempImpact(
        actualFlueGasTempC: Double,
        designFlueGasTempC: Double,
        baseBoilerEfficiency: Double = 0.93,
        baseCoalRateGPerKWh: Double = 300.0,
        q2SensitivityPer10C: Double = 0.6
    ) throws -> FlueGasImpactResult {
        guard baseBoilerEfficiency > 0.0 && baseBoilerEfficiency <= 1.0 else {
            throw SteamError.outOfRange("基准锅炉效率必须在 (0, 1] 区间内")
        }
        guard baseCoalRateGPerKWh > 0.0 else {
            throw SteamError.outOfRange("基准供电煤耗必须大于 0")
        }
        guard q2SensitivityPer10C >= 0.0 else {
            throw SteamError.outOfRange("排烟温度敏感系数不能为负数")
        }

        let deltaT = actualFlueGasTempC - designFlueGasTempC
        let deltaQ2 = (deltaT / 10.0) * q2SensitivityPer10C
        let deltaEffPercent = -deltaQ2
        let newEff = baseBoilerEfficiency + deltaEffPercent / 100.0

        guard newEff > 0.0 else {
            throw SteamError.outOfRange("修正后的锅炉效率必须大于 0")
        }

        // 保持热耗率不变时：b_new = b_base * (η_base / η_new)
        let coalDelta = baseCoalRateGPerKWh * (baseBoilerEfficiency / newEff - 1.0)

        return FlueGasImpactResult(
            flueGasTempDeltaC: deltaT,
            q2LossDeltaPercent: deltaQ2,
            efficiencyDeltaPercent: deltaEffPercent,
            coalRateDeltaGPerKWh: coalDelta
        )
    }
}
