//
//  CondenserAnalyzer.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// 凝汽器运行指标（端差、过冷度、循环水温升）与冷端背压煤耗影响分析模块
/// 完全无状态、纯值类型设计，符合 Swift 6.4 严格并发安全（Sendable）
public enum CondenserAnalyzer {

    // MARK: - 1. 数据模型（全员遵守 Sendable & Codable）

    /// 凝汽器运行指标分析结果
    public struct PerformanceResult: Codable, Sendable, Equatable {
        public let backPressureMPa: Double            // 凝汽器背压 (MPa abs)
        public let backPressureKPa: Double            // 凝汽器背压 (kPa abs)
        public let saturationTempC: Double            // 排汽饱和温度 Tsat (℃)
        public let coolingWaterInletTempC: Double     // 循环水进口温度 Tw1 (℃)
        public let coolingWaterOutletTempC: Double    // 循环水出口温度 Tw2 (℃)
        public let condensateTempC: Double            // 热井凝结水温度 Tcond (℃)
        public let terminalTempDifferenceC: Double    // 端差 TTD = Tsat - Tw2 (℃)
        public let subcoolingC: Double                // 过冷度 Δts = Tsat - Tcond (℃)
        public let coolingWaterTempRiseC: Double      // 循环水温升 Δtw = Tw2 - Tw1 (℃)
    }

    /// 背压偏差对机组出力与标准煤耗的影响评估结果
    public struct BackPressureImpactResult: Codable, Sendable, Equatable {
        public let actualBackPressureKPa: Double      // 实际背压 (kPa abs)
        public let designBackPressureKPa: Double      // 设计/目标背压 (kPa abs)
        public let pressureDeltaKPa: Double           // 背压偏差 ΔP = 实际 - 设计 (kPa)，正值表示真空恶化
        public let coalRateDeltaGPerKWh: Double       // 煤耗变化 Δb (g/(kW·h))，正值表示煤耗升高
        public let powerLossMW: Double                // 发电功率损失 ΔP_e (MW)，正值表示少发电
        public let extraCoalKgPerH: Double            // 每小时多耗标准煤 (kg/h)
    }

    // MARK: - 2. 凝汽器常规运行指标计算（端差 / 过冷度 / 温升）

    /// 计算凝汽器端差、过冷度与循环水温升
    /// - Parameters:
    ///   - backPressureMPa: 凝汽器排汽背压绝压 (MPa)，例如 0.005 MPa (5 kPa)
    ///   - coolingWaterInletTempC: 循环水进口温度 Tw1 (℃)
    ///   - coolingWaterOutletTempC: 循环水出口温度 Tw2 (℃)
    ///   - condensateTempC: 热井凝结水温度 Tcond (℃)
    public static func analyzePerformance(
        backPressureMPa: Double,
        coolingWaterInletTempC: Double,
        coolingWaterOutletTempC: Double,
        condensateTempC: Double
    ) throws -> PerformanceResult {
        guard backPressureMPa > 0 && backPressureMPa < SteamTable.criticalPressureMPa else {
            throw SteamError.outOfRange("凝汽器背压必须在 (0, \(SteamTable.criticalPressureMPa)) MPa 区间内")
        }
        guard coolingWaterOutletTempC >= coolingWaterInletTempC else {
            throw SteamError.outOfRange("循环水出口温度 (\(coolingWaterOutletTempC) ℃) 不能低于进口温度 (\(coolingWaterInletTempC) ℃)")
        }

        let tSatC = try SteamTable.saturationTempC(pressureMPa: backPressureMPa)
        let ttd = tSatC - coolingWaterOutletTempC
        let subcooling = tSatC - condensateTempC
        let tempRise = coolingWaterOutletTempC - coolingWaterInletTempC

        return PerformanceResult(
            backPressureMPa: backPressureMPa,
            backPressureKPa: backPressureMPa * 1000.0,
            saturationTempC: tSatC,
            coolingWaterInletTempC: coolingWaterInletTempC,
            coolingWaterOutletTempC: coolingWaterOutletTempC,
            condensateTempC: condensateTempC,
            terminalTempDifferenceC: ttd,
            subcoolingC: subcooling,
            coolingWaterTempRiseC: tempRise
        )
    }

    // MARK: - 3. 背压偏差对发电功率与煤耗影响估算

    /// 估算实际背压偏离设计/基准背压时对供电煤耗和出力的影响
    /// - Parameters:
    ///   - actualBackPressureMPa: 实际背压绝压 (MPa)
    ///   - designBackPressureMPa: 设计/目标背压绝压 (MPa)
    ///   - ratedPowerMW: 机组当前负荷或额定功率 (MW)
    ///   - coalSensitivityGPerKWhPerKPa: 背压每升高 1 kPa 引起的煤耗增加量 (g/(kW·h)/kPa)，通常在 1.5~2.5 之间，默认 2.0
    ///   - powerSensitivityRatioPerKPa: 背压每升高 1 kPa 引起的出力相对下降比例，通常约 0.006~0.01，默认 0.008 (0.8%/kPa)
    public static func estimateBackPressureImpact(
        actualBackPressureMPa: Double,
        designBackPressureMPa: Double,
        ratedPowerMW: Double,
        coalSensitivityGPerKWhPerKPa: Double = 2.0,
        powerSensitivityRatioPerKPa: Double = 0.008
    ) throws -> BackPressureImpactResult {
        guard actualBackPressureMPa > 0, designBackPressureMPa > 0 else {
            throw SteamError.outOfRange("背压必须大于 0 MPa")
        }
        guard ratedPowerMW > 0 else {
            throw SteamError.outOfRange("机组功率必须大于 0 MW")
        }
        guard coalSensitivityGPerKWhPerKPa >= 0, powerSensitivityRatioPerKPa >= 0 else {
            throw SteamError.outOfRange("修正敏感系数不能为负数")
        }

        let actualKPa = actualBackPressureMPa * 1000.0
        let designKPa = designBackPressureMPa * 1000.0
        let deltaKPa = actualKPa - designKPa

        // 背压升高（deltaKPa > 0）导致煤耗上升、出力下降
        let coalRateDelta = deltaKPa * coalSensitivityGPerKWhPerKPa
        let powerLossMW = ratedPowerMW * (deltaKPa * powerSensitivityRatioPerKPa)
        // 每小时多耗标准煤 (kg/h) = 煤耗增量 (g/kWh) * 功率 (kW) / 1000
        let extraCoalKgPerH = coalRateDelta * (ratedPowerMW * 1000.0) / 1000.0

        return BackPressureImpactResult(
            actualBackPressureKPa: actualKPa,
            designBackPressureKPa: designKPa,
            pressureDeltaKPa: deltaKPa,
            coalRateDeltaGPerKWh: coalRateDelta,
            powerLossMW: powerLossMW,
            extraCoalKgPerH: extraCoalKgPerH
        )
    }
}
