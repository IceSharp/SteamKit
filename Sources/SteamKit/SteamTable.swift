//
//  SteamTable.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// SteamKit 唯一对外暴露的统一热力计算入口（IAPWS-IF97）
/// 完全无状态、纯函数设计，天然符合 Swift 6.4 严格并发安全（Sendable）
public enum SteamTable {
    public static let criticalTempK: Double = 647.096
    public static let criticalTempC: Double = 373.946
    public static let criticalPressureMPa: Double = 22.064
    public static let minPressureMPa: Double = 0.000611212677444
    public static let maxPressureMPa: Double = 100.0
    public static let minTempK: Double = 273.15
    public static let maxTempK: Double = 2273.15

    // MARK: - 1. 已知压力 (MPa 绝压) 和温度 (℃) 计算完整状态
    /// 自动路由至 Region 1、2、3 或 5；T > 1073.15 K 时压力上限为 50 MPa。
    public static func fromPT(pressureMPa p: Double, temperatureC tC: Double) throws -> SteamState {
        let t = tC + 273.15
        guard p >= minPressureMPa && p <= maxPressureMPa else {
            throw SteamError.outOfRange("压力需在 \(minPressureMPa) ~ \(maxPressureMPa) MPa 之间")
        }
        guard t >= minTempK && t <= maxTempK else {
            throw SteamError.outOfRange("温度需在 0 ~ 2000 ℃ 之间")
        }
        if t > 1073.15 {
            guard p <= 50.0 else {
                throw SteamError.outOfRange("Region 5 (T > 800 ℃) 压力不得超过 50 MPa")
            }
            let r = Region5.compute(p: p, t: t)
            let tSatC = p <= criticalPressureMPa
                ? Region4.saturationTemperatureK(pressureMPa: p) - 273.15 : nil
            return SteamState(
                pressureMPa: p, temperatureC: tC, region: .region5,
                enthalpy: r.h, entropy: r.s, specificVolume: r.v,
                saturationTempC: tSatC, superheatDegreeC: tSatC.map { tC - $0 }
            )
        }

        // 1. T <= 350 ℃ (623.15 K)：由饱和线 Psat(T) 区分 Region 1 与 Region 2
        if t <= 623.15 {
            let pSat = Region4.saturationPressureMPa(temperatureK: t)
            let tSatC = (p <= criticalPressureMPa)
                ? Region4.saturationTemperatureK(pressureMPa: p) - 273.15
                : nil

            if abs(p - pSat) <= 1e-10 * pSat {
                throw SteamError.atSaturationLine(tSatC: tC)
            } else if p > pSat {
                let r = Region1.compute(p: p, t: t)
                return SteamState(
                    pressureMPa: p,
                    temperatureC: tC,
                    region: .region1,
                    enthalpy: r.h,
                    entropy: r.s,
                    specificVolume: r.v,
                    saturationTempC: tSatC
                )
            } else {
                let r = Region2.compute(p: p, t: t)
                return SteamState(
                    pressureMPa: p,
                    temperatureC: tC,
                    region: .region2,
                    enthalpy: r.h,
                    entropy: r.s,
                    specificVolume: r.v,
                    saturationTempC: tSatC,
                    superheatDegreeC: tSatC.map { tC - $0 }
                )
            }
        }

        // 2. 350 ℃ < T <= 590 ℃ (863.15 K)：由 B23 边界方程区分 Region 2 与 Region 3
        if t < Region3.routingBoundaryTemperature(pressureMPa: 100.0) {
            // 与 iapws 1.5.5 的 _Bound_TP 相同，使用反函数决定 B23 归属。
            if p > Region4.saturationPressureMPa(temperatureK: 623.15),
               t < Region3.routingBoundaryTemperature(pressureMPa: p) {
                let r = try Region3.computeFromPT(pMPa: p, t: t)
                return SteamState(
                    pressureMPa: p,
                    temperatureC: tC,
                    region: .region3,
                    enthalpy: r.h,
                    entropy: r.s,
                    specificVolume: r.v
                )
            } else {
                let r = Region2.compute(p: p, t: t)
                let tSatC = (p <= criticalPressureMPa)
                    ? Region4.saturationTemperatureK(pressureMPa: p) - 273.15
                    : nil
                return SteamState(
                    pressureMPa: p,
                    temperatureC: tC,
                    region: .region2,
                    enthalpy: r.h,
                    entropy: r.s,
                    specificVolume: r.v,
                    saturationTempC: tSatC,
                    superheatDegreeC: tSatC.map { tC - $0 }
                )
            }
        }

        // 3. 863.15 K < T <= 1073.15 K：Region 2。
        let r = Region2.compute(p: p, t: t)
        let tSatC = (p <= criticalPressureMPa)
            ? Region4.saturationTemperatureK(pressureMPa: p) - 273.15
            : nil
        return SteamState(
            pressureMPa: p,
            temperatureC: tC,
            region: .region2,
            enthalpy: r.h,
            entropy: r.s,
            specificVolume: r.v,
            saturationTempC: tSatC,
            superheatDegreeC: tSatC.map { tC - $0 }
        )
    }

    // MARK: - 2. 已知压力 (MPa 绝压) 和干度 x (0~1) 计算饱和/湿蒸汽状态
    /// x = 0 为饱和水，x = 1 为饱和蒸汽，0 < x < 1 为两相湿蒸汽
    /// 极近临界处若 Region 3/4 的有限精度一致性误差导致无稳定根，则抛出 solverDidNotConverge。
    public static func fromPx(pressureMPa p: Double, quality x: Double) throws -> SteamState {
        guard p >= minPressureMPa && p < criticalPressureMPa else {
            throw SteamError.outOfRange("饱和区压力需在 \(minPressureMPa) ~ \(criticalPressureMPa) MPa 之间")
        }
        guard x >= 0.0 && x <= 1.0 else {
            throw SteamError.outOfRange("干度 x 必须在 0.0 ~ 1.0 之间")
        }

        let tSatK = Region4.saturationTemperatureK(pressureMPa: p)
        let tSatC = tSatK - 273.15
        let f: (h: Double, s: Double, v: Double)
        let g: (h: Double, s: Double, v: Double)
        if p > Region4.saturationPressureMPa(temperatureK: 623.15) {
            // 端点输入只求所需分支，避免另一端点的临界一致性误差影响结果。
            if x == 0.0 {
                let liquid = try Region3.saturationProperties(pMPa: p, t: tSatK, liquid: true)
                f = (liquid.h, liquid.s, liquid.v)
                g = f
            } else if x == 1.0 {
                let vapor = try Region3.saturationProperties(pMPa: p, t: tSatK, liquid: false)
                g = (vapor.h, vapor.s, vapor.v)
                f = g
            } else {
                let liquid = try Region3.saturationProperties(pMPa: p, t: tSatK, liquid: true)
                let vapor = try Region3.saturationProperties(pMPa: p, t: tSatK, liquid: false)
                f = (liquid.h, liquid.s, liquid.v)
                g = (vapor.h, vapor.s, vapor.v)
            }
        } else {
            f = Region1.compute(p: p, t: tSatK)
            g = Region2.compute(p: p, t: tSatK)
        }

        let region: IF97Region
        if x == 0.0 {
            region = .region4Liquid
        } else if x == 1.0 {
            region = .region4Vapor
        } else {
            region = .region4Mixture
        }

        return SteamState(
            pressureMPa: p,
            temperatureC: tSatC,
            region: region,
            enthalpy: f.h + x * (g.h - f.h),
            entropy: f.s + x * (g.s - f.s),
            specificVolume: f.v + x * (g.v - f.v),
            quality: x,
            saturationTempC: tSatC,
            superheatDegreeC: 0.0
        )
    }

    // MARK: - 3. 饱和线双向查询快捷接口
    /// 已知压力 (MPa) 计算饱和温度 (℃)
    public static func saturationTempC(pressureMPa p: Double) throws -> Double {
        guard p >= minPressureMPa && p <= criticalPressureMPa else {
            throw SteamError.outOfRange("压力需在 \(minPressureMPa) ~ \(criticalPressureMPa) MPa 之间")
        }
        return Region4.saturationTemperatureK(pressureMPa: p) - 273.15
    }

    /// 已知温度 (℃) 计算饱和压力 (MPa)
    public static func saturationPressureMPa(temperatureC tC: Double) throws -> Double {
        let t = tC + 273.15
        guard t >= minTempK && t <= criticalTempK else {
            throw SteamError.outOfRange("温度需在 0 ~ \(criticalTempC) ℃ 之间")
        }
        return Region4.saturationPressureMPa(temperatureK: t)
    }
}
