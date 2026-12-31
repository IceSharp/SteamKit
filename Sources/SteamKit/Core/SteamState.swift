//
//  SteamState.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//
import Foundation

/// IAPWS-IF97 水与水蒸气热力区域枚举
public enum IF97Region: String, Codable, Sendable {
    case region1 = "Region 1 (过冷水/压缩水)"
    case region2 = "Region 2 (过热蒸汽)"
    case region3 = "Region 3 (超临界/近临界流体)"
    case region4Liquid = "Region 4 (饱和水)"
    case region4Vapor = "Region 4 (饱和蒸汽)"
    case region4Mixture = "Region 4 (湿蒸汽)"
    case region5 = "Region 5 (超高温蒸汽)"
}

/// 统一的热力状态输出结果模型
public struct SteamState: Codable, Sendable, Equatable {
    public let pressureMPa: Double        // 绝压 P (MPa)
    public let temperatureC: Double       // 温度 T (℃)
    public let region: IF97Region         // 所在区域
    public let enthalpy: Double           // 比焓 h (kJ/kg)
    public let entropy: Double            // 比熵 s (kJ/(kg·K))
    public let specificVolume: Double     // 比容 v (m³/kg)
    public let density: Double            // 密度 ρ (kg/m³)
    public let quality: Double?           // 干度 x (0~1，仅两相区/饱和线有值)
    public let saturationTempC: Double?   // 当前压力下的饱和温度 (℃)
    public let superheatDegreeC: Double?  // 过热度 (℃，仅过热蒸汽有值)

    public init(
        pressureMPa: Double,
        temperatureC: Double,
        region: IF97Region,
        enthalpy: Double,
        entropy: Double,
        specificVolume: Double,
        quality: Double? = nil,
        saturationTempC: Double? = nil,
        superheatDegreeC: Double? = nil
    ) {
        self.pressureMPa = pressureMPa
        self.temperatureC = temperatureC
        self.region = region
        self.enthalpy = enthalpy
        self.entropy = entropy
        self.specificVolume = specificVolume
        self.density = specificVolume > 0 ? 1.0 / specificVolume : 0.0
        self.quality = quality
        self.saturationTempC = saturationTempC
        self.superheatDegreeC = superheatDegreeC
    }
}

/// SteamKit 统一错误类型
public enum SteamError: LocalizedError, Sendable, Equatable {
    case outOfRange(String)
    case atSaturationLine(tSatC: Double)
    case solverDidNotConverge(String)

    public var errorDescription: String? {
        switch self {
        case .outOfRange(let msg):
            return "参数超出计算范围：\(msg)"
        case .atSaturationLine(let tSatC):
            return String(format: "当前处于两相饱和线上 (Tsat = %.2f ℃)，请使用饱和态接口并指定干度 x", tSatC)
        case .solverDidNotConverge(let msg):
            return "数值迭代未收敛：\(msg)"
        }
    }
}
