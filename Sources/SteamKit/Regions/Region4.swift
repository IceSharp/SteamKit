//
//  Region4.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// IAPWS-IF97 Region 4（饱和线方程）
/// 适用范围：273.15 K <= T <= 647.096 K，0.000611213 MPa <= P <= 22.064 MPa
enum Region4 {
    // 官方 Table 34 饱和线方程 10 项系数
    private static let n: [Double] = [
         0.11670521452767e4,
        -0.72421316703206e6,
        -0.17073846940092e2,
         0.12020824702470e5,
        -0.32325550322333e7,
         0.14915108613530e2,
        -0.48232657361591e4,
         0.40511340542057e6,
        -0.23855557567849e0,
         0.65017534844798e3
    ]

    /// 给定温度 T (K)，计算饱和压力 Psat (MPa)
    static func saturationPressureMPa(temperatureK t: Double) -> Double {
        let theta = t + n[8] / (t - n[9])
        let a = theta * theta + n[0] * theta + n[1]
        let b = n[2] * theta * theta + n[3] * theta + n[4]
        let c = n[5] * theta * theta + n[6] * theta + n[7]
        let x = (2.0 * c) / (-b + sqrt(b * b - 4.0 * a * c))
        return pow(x, 4.0)
    }

    /// 给定压力 P (MPa)，计算饱和温度 Tsat (K)
    static func saturationTemperatureK(pressureMPa p: Double) -> Double {
        let beta = pow(p, 0.25)
        let e = beta * beta + n[2] * beta + n[5]
        let f = n[0] * beta * beta + n[3] * beta + n[6]
        let g = n[1] * beta * beta + n[4] * beta + n[7]
        let d = (2.0 * g) / (-f - sqrt(f * f - 4.0 * e * g))
        return (n[9] + d - sqrt(pow(n[9] + d, 2.0) - 4.0 * (n[8] + n[9] * d))) / 2.0
    }
}
