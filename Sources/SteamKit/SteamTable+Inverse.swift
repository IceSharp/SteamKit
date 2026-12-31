//
//  SteamTable+Inverse.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

extension SteamTable {

    // MARK: - 1. 已知压力 P (MPa) 和比焓 h (kJ/kg) 反算状态
    /// 自动判断 Region 1 / 2 / 3 / 4 并求解温度 T (℃) 及全套热力状态
    public static func fromPH(
        pressureMPa p: Double,
        enthalpy hTarget: Double
    ) throws -> SteamState {
        guard p >= minPressureMPa && p <= maxPressureMPa else {
            throw SteamError.outOfRange("压力需在 \(minPressureMPa) ~ \(maxPressureMPa) MPa 之间")
        }

        // 1. 亚临界压力 (P < 22.064 MPa)：先用饱和线区分过冷水、湿蒸汽、过热蒸汽
        if p < criticalPressureMPa {
            let tSatK = Region4.saturationTemperatureK(pressureMPa: p)
            let satLiquid = Region1.compute(p: p, t: tSatK)
            let satVapor = Region2.compute(p: p, t: tSatK)

            // 1a. 落在两相湿蒸汽区 (Region 4)
            if hTarget >= satLiquid.h && hTarget <= satVapor.h {
                let x = (hTarget - satLiquid.h) / (satVapor.h - satLiquid.h)
                return try fromPx(pressureMPa: p, quality: x)
            }

            // 1b. 过冷水区 (Region 1)：温度范围 [273.15 K, Tsat]
            if hTarget < satLiquid.h {
                let tK = try solveTemperature(
                    p: p,
                    target: hTarget,
                    lowK: minTempK,
                    highK: tSatK,
                    region: .region1,
                    property: \.h
                )
                return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
            }

            // 1c. 过热蒸汽区 (Region 2)：温度范围 [Tsat, 1073.15 K]
            let tK = try solveTemperature(
                p: p,
                target: hTarget,
                lowK: tSatK,
                highK: maxTempK,
                region: .region2,
                property: \.h
            )
            return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
        }

        // 2. 超临界压力 (P >= 22.064 MPa)：先算 350℃ 与 B23 边界焓值区分 Region 1 / 3 / 2
        let t13 = 623.15 // 350 ℃
        let h13 = Region1.compute(p: p, t: t13).h

        if hTarget <= h13 {
            let tK = try solveTemperature(
                p: p,
                target: hTarget,
                lowK: minTempK,
                highK: t13,
                region: .region1,
                property: \.h
            )
            return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
        }

        let tB23 = Region3.b23Temperature(pressureMPa: p)
        let hB23 = Region2.compute(p: p, t: tB23).h

        if hTarget >= hB23 {
            let tK = try solveTemperature(
                p: p,
                target: hTarget,
                lowK: tB23,
                highK: maxTempK,
                region: .region2,
                property: \.h
            )
            return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
        }

        // Region 3（超临界流体区）：[623.15 K, T_B23]
        let tK = try solveTemperature(
            p: p,
            target: hTarget,
            lowK: t13,
            highK: tB23,
            region: .region3,
            property: \.h
        )
        return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
    }

    // MARK: - 2. 已知压力 P (MPa) 和比熵 s (kJ/(kg·K)) 反算状态
    /// 特别适合汽轮机理想等熵膨胀终点（如 h2s = SteamTable.fromPS(p2, s1).enthalpy）计算
    public static func fromPS(
        pressureMPa p: Double,
        entropy sTarget: Double
    ) throws -> SteamState {
        guard p >= minPressureMPa && p <= maxPressureMPa else {
            throw SteamError.outOfRange("压力需在 \(minPressureMPa) ~ \(maxPressureMPa) MPa 之间")
        }

        // 1. 亚临界压力 (P < 22.064 MPa)
        if p < criticalPressureMPa {
            let tSatK = Region4.saturationTemperatureK(pressureMPa: p)
            let satLiquid = Region1.compute(p: p, t: tSatK)
            let satVapor = Region2.compute(p: p, t: tSatK)

            // 1a. 两相湿蒸汽区 (Region 4)
            if sTarget >= satLiquid.s && sTarget <= satVapor.s {
                let x = (sTarget - satLiquid.s) / (satVapor.s - satLiquid.s)
                return try fromPx(pressureMPa: p, quality: x)
            }

            // 1b. 过冷水区 (Region 1)
            if sTarget < satLiquid.s {
                let tK = try solveTemperature(
                    p: p,
                    target: sTarget,
                    lowK: minTempK,
                    highK: tSatK,
                    region: .region1,
                    property: \.s
                )
                return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
            }

            // 1c. 过热蒸汽区 (Region 2)
            let tK = try solveTemperature(
                p: p,
                target: sTarget,
                lowK: tSatK,
                highK: maxTempK,
                region: .region2,
                property: \.s
            )
            return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
        }

        // 2. 超临界压力 (P >= 22.064 MPa)
        let t13 = 623.15
        let s13 = Region1.compute(p: p, t: t13).s

        if sTarget <= s13 {
            let tK = try solveTemperature(
                p: p,
                target: sTarget,
                lowK: minTempK,
                highK: t13,
                region: .region1,
                property: \.s
            )
            return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
        }

        let tB23 = Region3.b23Temperature(pressureMPa: p)
        let sB23 = Region2.compute(p: p, t: tB23).s

        if sTarget >= sB23 {
            let tK = try solveTemperature(
                p: p,
                target: sTarget,
                lowK: tB23,
                highK: maxTempK,
                region: .region2,
                property: \.s
            )
            return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
        }

        let tK = try solveTemperature(
            p: p,
            target: sTarget,
            lowK: t13,
            highK: tB23,
            region: .region3,
            property: \.s
        )
        return try fromPT(pressureMPa: p, temperatureC: tK - 273.15)
    }

    // MARK: - 3. 通用单调温度反算求解器（牛顿-二分混合法）
    private enum TargetRegion: Sendable {
        case region1, region2, region3
    }

    private struct ThermoProps: Sendable {
        let h: Double
        let s: Double
    }

    private static func evaluate(
        p: Double,
        tK: Double,
        region: TargetRegion
    ) throws -> ThermoProps {
        switch region {
        case .region1:
            let r = Region1.compute(p: p, t: tK)
            return ThermoProps(h: r.h, s: r.s)
        case .region2:
            let r = Region2.compute(p: p, t: tK)
            return ThermoProps(h: r.h, s: r.s)
        case .region3:
            let r = try Region3.computeFromPT(pMPa: p, t: tK)
            return ThermoProps(h: r.h, s: r.s)
        }
    }

    private static func solveTemperature(
        p: Double,
        target: Double,
        lowK: Double,
        highK: Double,
        region: TargetRegion,
        property: KeyPath<ThermoProps, Double>,
        tolerance: Double = 1e-6,
        maxIterations: Int = 80
    ) throws -> Double {
        var lo = lowK
        var hi = highK
        var t = 0.5 * (lo + hi)
        let dT = 1e-3

        for _ in 0..<maxIterations {
            let fT = try evaluate(p: p, tK: t, region: region)[keyPath: property] - target
            if abs(fT) <= tolerance {
                return t
            }

            // 收缩区间（单调递增性质：h(T) 与 s(T) 在等压下均随 T 严格递增）
            if fT < 0 {
                lo = t
            } else {
                hi = t
            }

            // 尝试牛顿步，若越界或斜率过小则自动回退到二分步
            let tPlus = min(t + dT, hi)
            let tMinus = max(t - dT, lo)
            let dfdT: Double
            if tPlus > tMinus {
                let fPlus = try evaluate(p: p, tK: tPlus, region: region)[keyPath: property]
                let fMinus = try evaluate(p: p, tK: tMinus, region: region)[keyPath: property]
                dfdT = (fPlus - fMinus) / (tPlus - tMinus)
            } else {
                dfdT = 0
            }

            if abs(dfdT) > 1e-9 {
                let tNewton = t - fT / dfdT
                if tNewton > lo && tNewton < hi {
                    t = tNewton
                } else {
                    t = 0.5 * (lo + hi)
                }
            } else {
                t = 0.5 * (lo + hi)
            }

            if abs(hi - lo) < 1e-7 {
                return t
            }
        }

        throw SteamError.solverDidNotConverge(
            "温度反算未收敛 (P=\(p) MPa, target=\(target))"
        )
    }
}
