//
//  UnitConverter.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// 发电与热力计算常用工程单位枚举及无损双向换算工具
/// 完全无状态、纯值类型设计，符合 Swift 6.4 严格并发安全（Sendable）
public enum SteamUnitConverter {
    /// 标准大气压 (MPa)
    public static let standardAtmosphereMPa: Double = 0.101325
    /// 1 bar 对应的 MPa
    public static let barToMPa: Double = 0.1
    /// 1 psi 对应的 MPa (国际标准精确换算)
    public static let psiToMPa: Double = 0.006894757293168
    /// 1 kcal (热化学卡) 对应的 kJ
    public static let kcalToKJ: Double = 4.184
    /// 1 kcal(IT) 对应的 kJ；与历史比焓接口使用的热化学卡分开。
    public static let kcalITToKJ: Double = 4.1868

    // MARK: - 能量 / 热量 / 电量（纯数值，不含设备效率）
    public enum EnergyUnit: String, CaseIterable, Identifiable, Codable, Sendable {
        case gj = "GJ"
        case mj = "MJ"
        case kcal = "kcal(IT)"
        case gcal = "Gcal(IT)"
        case kwh = "kWh"
        case mwh = "MWh"

        public var id: String { rawValue }
        public var symbol: String { rawValue }

        fileprivate var megajoules: Double {
            switch self {
            case .gj: return 1000
            case .mj: return 1
            case .kcal: return SteamUnitConverter.kcalITToKJ / 1000
            case .gcal: return SteamUnitConverter.kcalITToKJ * 1000
            case .kwh: return 3.6
            case .mwh: return 3600
            }
        }
    }

    public static func toMJ(_ value: Double, from unit: EnergyUnit) -> Double {
        value * unit.megajoules
    }

    public static func fromMJ(_ value: Double, to unit: EnergyUnit) -> Double {
        value / unit.megajoules
    }

    public static func convertEnergy(_ value: Double, from source: EnergyUnit, to target: EnergyUnit) -> Double {
        if source == target { return value }
        return value * (source.megajoules / target.megajoules)
    }

    // MARK: - 1. 压力单位
    public enum PressureUnit: String, CaseIterable, Identifiable, Codable, Sendable {
        case mpaAbs = "MPa(a)"
        case mpaGauge = "MPa(g)"
        case bar = "bar"
        case psi = "psi"

        public var id: String { rawValue }
        public var symbol: String { rawValue }
    }

    /// 将任意压力单位换算为 SteamTable 底层所需的绝压 MPa(a)
    /// - Parameters:
    ///   - value: 输入压力值
    ///   - unit: 输入单位
    ///   - atmMPa: 当地大气压 (MPa)，默认标准大气压 0.101325
    public static func toMPaAbs(
        _ value: Double,
        from unit: PressureUnit,
        atmMPa: Double = standardAtmosphereMPa
    ) -> Double {
        switch unit {
        case .mpaAbs:
            return value
        case .mpaGauge:
            return value + atmMPa
        case .bar:
            return value * barToMPa
        case .psi:
            return value * psiToMPa
        }
    }

    /// 将绝压 MPa(a) 换算为指定目标压力单位
    public static func fromMPaAbs(
        _ mpaAbs: Double,
        to unit: PressureUnit,
        atmMPa: Double = standardAtmosphereMPa
    ) -> Double {
        switch unit {
        case .mpaAbs:
            return mpaAbs
        case .mpaGauge:
            return mpaAbs - atmMPa
        case .bar:
            return mpaAbs / barToMPa
        case .psi:
            return mpaAbs / psiToMPa
        }
    }

    /// 任意两个压力单位之间直接双向换算
    public static func convertPressure(
        _ value: Double,
        from source: PressureUnit,
        to target: PressureUnit,
        atmMPa: Double = standardAtmosphereMPa
    ) -> Double {
        if source == target { return value }
        let mpaAbs = toMPaAbs(value, from: source, atmMPa: atmMPa)
        return fromMPaAbs(mpaAbs, to: target, atmMPa: atmMPa)
    }

    // MARK: - 2. 温度单位
    public enum TemperatureUnit: String, CaseIterable, Identifiable, Codable, Sendable {
        case celsius = "℃"
        case kelvin = "K"

        public var id: String { rawValue }
        public var symbol: String { rawValue }
    }

    /// 将温度换算为 SteamTable 对外接口所需的摄氏度 (℃)
    public static func toCelsius(_ value: Double, from unit: TemperatureUnit) -> Double {
        switch unit {
        case .celsius:
            return value
        case .kelvin:
            return value - 273.15
        }
    }

    /// 将摄氏度 (℃) 换算为指定温度单位
    public static func fromCelsius(_ celsius: Double, to unit: TemperatureUnit) -> Double {
        switch unit {
        case .celsius:
            return celsius
        case .kelvin:
            return celsius + 273.15
        }
    }

    /// 任意两个温度单位之间直接双向换算
    public static func convertTemperature(
        _ value: Double,
        from source: TemperatureUnit,
        to target: TemperatureUnit
    ) -> Double {
        if source == target { return value }
        let celsius = toCelsius(value, from: source)
        return fromCelsius(celsius, to: target)
    }

    // MARK: - 3. 比焓 / 比能单位
    public enum SpecificEnergyUnit: String, CaseIterable, Identifiable, Codable, Sendable {
        case kjPerKg = "kJ/kg"
        case kcalPerKg = "kcal/kg"

        public var id: String { rawValue }
        public var symbol: String { rawValue }
    }

    /// 将比焓/比能换算为国际标准 kJ/kg
    public static func toKJPerKg(_ value: Double, from unit: SpecificEnergyUnit) -> Double {
        switch unit {
        case .kjPerKg:
            return value
        case .kcalPerKg:
            return value * kcalToKJ
        }
    }

    /// 将 kJ/kg 换算为指定比焓/比能单位
    public static func fromKJPerKg(_ kjPerKg: Double, to unit: SpecificEnergyUnit) -> Double {
        switch unit {
        case .kjPerKg:
            return kjPerKg
        case .kcalPerKg:
            return kjPerKg / kcalToKJ
        }
    }

    /// 任意两个比焓/比能单位之间直接双向换算
    public static func convertSpecificEnergy(
        _ value: Double,
        from source: SpecificEnergyUnit,
        to target: SpecificEnergyUnit
    ) -> Double {
        if source == target { return value }
        let kjPerKg = toKJPerKg(value, from: source)
        return fromKJPerKg(kjPerKg, to: target)
    }
}
