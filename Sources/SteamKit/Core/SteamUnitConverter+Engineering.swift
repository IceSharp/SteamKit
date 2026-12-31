//
//  SteamUnitConverter+Engineering.swift
//  SteamKit
//
//  Thermal power engineering units: pressure (with gauge/absolute basis), temperature,
//  thermal power, energy & standard coal, heat rate / coal rate / efficiency,
//  specific enthalpy and mass flow.
//
//  The seven unit enums are top-level `SteamKit` types. The original nested
//  `SteamUnitConverter.PressureUnit` / `.TemperatureUnit` / `.EnergyUnit` / `.SpecificEnergyUnit`
//  (used by the IF97 steam-table UI) are kept unchanged alongside them.
//

import Foundation

// MARK: - Canonical constants

extension SteamUnitConverter {
    /// International Steam Table calorie: 1 kcal(IT) = 4.1868 kJ (exact by definition, 5th ICPS 1956).
    /// The legacy `kcalToKJ` (4.184, thermochemical) is kept only for `SpecificEnergyUnit`.
    public static let caloriesToKJ: Double = 4.1868
    /// 1 kgce (kg standard coal equivalent) = 7,000 kcal(IT) × 4.1868 kJ/kcal = 29,307.6 kJ.
    /// GB/T 2589 rounds this to 29,307 kJ/kgce (≈ 0.002% lower); the unrounded value is used here.
    public static let kgceToKJ: Double = 29_307.6
    /// 1 kWh = 3.6 MJ = 3,600 kJ (so 1 MWh = 3.6 GJ).
    public static let kWhToKJ: Double = 3_600.0
    /// Standard atmosphere, 101,325 Pa = 0.101325 MPa (exact by definition).
    public static let standardAtmospherePa: Double = 101_325.0
    /// Conventional millimetre of water: 1 kgf/m² = 9.80665 Pa (standard gravity, water at 4 ℃ ≈ 1000 kg/m³).
    public static let mmH2OToPa: Double = 9.80665
    /// Conventional millimetre of mercury: 133.322387415 Pa (13,595.1 kg/m³ × 9.80665 m/s² × 1 mm).
    public static let mmHgToPa: Double = 133.322387415
    /// Technical atmosphere (at): 1 kgf/cm² = 98,066.5 Pa (exact); common on plant pressure gauges.
    public static let kgfPerCm2ToPa: Double = 98_066.5
    /// International Table BTU: 1 BTU(IT) = 1.05505585262 kJ (exact by definition).
    public static let btuITToKJ: Double = 1.05505585262
    /// 1 BTU(IT)/lb = 2.326 kJ/kg (exact: 1.05505585262 kJ / 0.45359237 kg).
    public static let btuPerLbToKJPerKg: Double = 2.326
    /// 1 psi = 6,894.757293168 Pa (lbf/in², international pound and inch).
    public static let psiToPa: Double = 6_894.757293168
    /// International avoirdupois pound: 1 lb = 0.45359237 kg (exact).
    public static let poundToKg: Double = 0.45359237
}

// MARK: - Errors

public enum UnitConversionError: Error, LocalizedError, Sendable, Equatable {
    case nonFinite(value: Double)
    case belowAbsoluteZero(value: Double, unit: TemperatureUnit)
    /// Heat rate, coal rate and efficiency must be > 0.
    case nonPositiveValue(value: Double, unit: HeatRateUnit)
    case nonPositiveAtmosphericPressure(pa: Double)
    /// Only thrown when strict pressure validation is requested.
    case negativeAbsolutePressure(pa: Double)

    public var errorDescription: String? {
        switch self {
        case let .nonFinite(value):
            return "数值无效（\(value)）"
        case let .belowAbsoluteZero(value, unit):
            return "\(Self.format(value)) \(unit.symbol) 低于绝对零度"
        case let .nonPositiveValue(value, unit):
            return "\(unit.name)必须大于 0（当前 \(Self.format(value)) \(unit.symbol)）"
        case let .nonPositiveAtmosphericPressure(pa):
            return "当地大气压必须为正值（当前 \(Self.format(pa)) Pa）"
        case let .negativeAbsolutePressure(pa):
            return "绝对压力为负（\(Self.format(pa)) Pa），不符合物理意义"
        }
    }

    private static func format(_ value: Double) -> String {
        value.isFinite ? String(format: "%g", value) : "\(value)"
    }
}

// MARK: - Shared behaviour for linear (pure scale-factor) units

/// A unit whose conversion is a pure scale factor to the category's base unit.
public protocol LinearEngineeringUnit: CaseIterable, Identifiable, Hashable, Sendable, Codable
where AllCases == [Self] {
    /// Display symbol, e.g. "Gcal/h".
    var symbol: String { get }
    /// Chinese display name.
    var name: String { get }
    /// Size of one of this unit in the category's base unit.
    var baseFactor: Double { get }
}

extension LinearEngineeringUnit {
    /// Pure scale conversion. Non-finite input propagates (NaN in, NaN out); no validation.
    public static func convert(_ value: Double, from source: Self, to target: Self) -> Double {
        if source == target { return value }
        return value * source.baseFactor / target.baseFactor
    }
}

// MARK: - 1. Pressure

public enum PressureBasis: String, CaseIterable, Identifiable, Sendable, Codable {
    case absolute
    case gauge

    public var id: Self { self }
    /// Suffix used on plant drawings, e.g. "MPa(a)" / "MPa(g)".
    public var suffix: String { self == .absolute ? "(a)" : "(g)" }
    public var name: String { self == .absolute ? "绝压" : "表压" }
}

/// Pressure units; base unit Pa. Basis (absolute / gauge) is handled separately by
/// `SteamUnitConverter.convertPressure(_:from:fromBasis:to:toBasis:atmosphericPressurePa:strict:)`.
public enum PressureUnit: String, LinearEngineeringUnit {
    case mpa, kpa, pa, bar, atm, kgfCm2, psi, mmH2O, mmHg

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .mpa: "MPa"
        case .kpa: "kPa"
        case .pa: "Pa"
        case .bar: "bar"
        case .atm: "atm"
        case .kgfCm2: "kgf/cm²"
        case .psi: "psi"
        case .mmH2O: "mmH₂O"
        case .mmHg: "mmHg"
        }
    }

    public var name: String {
        switch self {
        case .mpa: "兆帕"
        case .kpa: "千帕"
        case .pa: "帕"
        case .bar: "巴"
        case .atm: "标准大气压"
        case .kgfCm2: "工程大气压"
        case .psi: "磅力每平方英寸"
        case .mmH2O: "毫米水柱"
        case .mmHg: "毫米汞柱"
        }
    }

    public var baseFactor: Double {
        switch self {
        case .mpa: 1_000_000
        case .kpa: 1_000
        case .pa: 1
        case .bar: 100_000
        case .atm: SteamUnitConverter.standardAtmospherePa
        case .kgfCm2: SteamUnitConverter.kgfPerCm2ToPa
        case .psi: SteamUnitConverter.psiToPa
        case .mmH2O: SteamUnitConverter.mmH2OToPa
        case .mmHg: SteamUnitConverter.mmHgToPa
        }
    }
}

extension SteamUnitConverter {
    /// Converts between pressure units and absolute / gauge bases.
    /// Negative gauge pressure (vacuum) is allowed. With `strict: true`, a negative absolute
    /// pressure throws `negativeAbsolutePressure`; otherwise use `isNonPhysicalPressure` to flag it.
    public static func convertPressure(
        _ value: Double,
        from source: SteamKit.PressureUnit,
        fromBasis: PressureBasis,
        to target: SteamKit.PressureUnit,
        toBasis: PressureBasis,
        atmosphericPressurePa: Double = standardAtmospherePa,
        strict: Bool = false
    ) throws -> Double {
        let absolutePa = try absolutePressurePa(value, unit: source, basis: fromBasis,
                                                atmosphericPressurePa: atmosphericPressurePa)
        if strict, absolutePa < 0 {
            throw UnitConversionError.negativeAbsolutePressure(pa: absolutePa)
        }
        let targetPa = toBasis == .gauge ? absolutePa - atmosphericPressurePa : absolutePa
        return targetPa / target.baseFactor
    }

    /// Absolute pressure in Pa for a value in any unit and basis.
    public static func absolutePressurePa(
        _ value: Double,
        unit: SteamKit.PressureUnit,
        basis: PressureBasis,
        atmosphericPressurePa: Double = standardAtmospherePa
    ) throws -> Double {
        guard value.isFinite else { throw UnitConversionError.nonFinite(value: value) }
        guard atmosphericPressurePa.isFinite else {
            throw UnitConversionError.nonFinite(value: atmosphericPressurePa)
        }
        guard atmosphericPressurePa > 0 else {
            throw UnitConversionError.nonPositiveAtmosphericPressure(pa: atmosphericPressurePa)
        }
        let pa = value * unit.baseFactor
        return basis == .gauge ? pa + atmosphericPressurePa : pa
    }

    /// True when the value corresponds to a negative absolute pressure (e.g. a vacuum reading
    /// deeper than the local atmosphere). Invalid inputs return false; convert to see the error.
    public static func isNonPhysicalPressure(
        _ value: Double,
        unit: SteamKit.PressureUnit,
        basis: PressureBasis,
        atmosphericPressurePa: Double = standardAtmospherePa
    ) -> Bool {
        guard let pa = try? absolutePressurePa(value, unit: unit, basis: basis,
                                               atmosphericPressurePa: atmosphericPressurePa) else { return false }
        return pa < 0
    }
}

// MARK: - 2. Temperature

/// Temperature units; conversions go through kelvin and reject results below absolute zero.
public enum TemperatureUnit: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    case celsius, kelvin, fahrenheit, rankine

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .celsius: "°C"
        case .kelvin: "K"
        case .fahrenheit: "°F"
        case .rankine: "°R"
        }
    }

    public var name: String {
        switch self {
        case .celsius: "摄氏度"
        case .kelvin: "开尔文"
        case .fahrenheit: "华氏度"
        case .rankine: "兰氏度"
        }
    }

    fileprivate func kelvin(_ value: Double) -> Double {
        switch self {
        case .celsius: value + 273.15
        case .kelvin: value
        case .fahrenheit: (value + 459.67) * 5 / 9
        case .rankine: value * 5 / 9
        }
    }

    fileprivate func value(fromKelvin k: Double) -> Double {
        switch self {
        case .celsius: k - 273.15
        case .kelvin: k
        case .fahrenheit: k * 9 / 5 - 459.67
        case .rankine: k * 9 / 5
        }
    }

    /// Throws `nonFinite` or `belowAbsoluteZero` (input below 0 K).
    public static func convert(_ value: Double, from source: Self, to target: Self) throws -> Double {
        guard value.isFinite else { throw UnitConversionError.nonFinite(value: value) }
        let k = source.kelvin(value)
        guard k >= 0 else { throw UnitConversionError.belowAbsoluteZero(value: value, unit: source) }
        return source == target ? value : target.value(fromKelvin: k)
    }
}

// MARK: - 3. Thermal power / heat duty

/// Thermal power units; base unit kW.
public enum ThermalPowerUnit: String, LinearEngineeringUnit {
    case mw, kw, w, gjPerHour, mjPerHour, gcalPerHour, kcalPerHour, btuPerHour

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .mw: "MW"
        case .kw: "kW"
        case .w: "W"
        case .gjPerHour: "GJ/h"
        case .mjPerHour: "MJ/h"
        case .gcalPerHour: "Gcal/h"
        case .kcalPerHour: "kcal/h"
        case .btuPerHour: "BTU/h"
        }
    }

    public var name: String {
        switch self {
        case .mw: "兆瓦"
        case .kw: "千瓦"
        case .w: "瓦"
        case .gjPerHour: "吉焦每小时"
        case .mjPerHour: "兆焦每小时"
        case .gcalPerHour: "百万大卡每小时"
        case .kcalPerHour: "大卡每小时"
        case .btuPerHour: "英热单位每小时"
        }
    }

    public var baseFactor: Double {
        switch self {
        case .mw: 1_000
        case .kw: 1
        case .w: 0.001
        case .gjPerHour: 1_000_000 / 3_600
        case .mjPerHour: 1_000 / 3_600
        case .gcalPerHour: SteamUnitConverter.caloriesToKJ * 1_000_000 / 3_600
        case .kcalPerHour: SteamUnitConverter.caloriesToKJ / 3_600
        case .btuPerHour: SteamUnitConverter.btuITToKJ / 3_600
        }
    }
}

// MARK: - 4. Energy / electricity / standard coal

/// Energy units; base unit kJ. 1 tce = 1,000 kgce = 29.3076 GJ = 7.0 Gcal = 8.141 MWh.
public enum EnergyUnit: String, LinearEngineeringUnit {
    case kj, mj, gj, kcal, gcal, kwh, mwh, kgce, tce

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .kj: "kJ"
        case .mj: "MJ"
        case .gj: "GJ"
        case .kcal: "kcal"
        case .gcal: "Gcal"
        case .kwh: "kWh"
        case .mwh: "MWh"
        case .kgce: "kgce"
        case .tce: "tce"
        }
    }

    public var name: String {
        switch self {
        case .kj: "千焦"
        case .mj: "兆焦"
        case .gj: "吉焦"
        case .kcal: "千卡"
        case .gcal: "百万千卡"
        case .kwh: "千瓦时"
        case .mwh: "兆瓦时"
        case .kgce: "千克标准煤"
        case .tce: "吨标准煤"
        }
    }

    public var baseFactor: Double {
        switch self {
        case .kj: 1
        case .mj: 1_000
        case .gj: 1_000_000
        case .kcal: SteamUnitConverter.caloriesToKJ
        case .gcal: SteamUnitConverter.caloriesToKJ * 1_000_000
        case .kwh: SteamUnitConverter.kWhToKJ
        case .mwh: SteamUnitConverter.kWhToKJ * 1_000
        case .kgce: SteamUnitConverter.kgceToKJ
        case .tce: SteamUnitConverter.kgceToKJ * 1_000
        }
    }
}

// MARK: - 5. Heat rate / coal rate / efficiency

/// Heat rate, standard-coal rate and generation efficiency, converted through the
/// canonical heat rate q (kJ/kWh). Efficiency is the inverse relation η% = 360,000 / q.
public enum HeatRateUnit: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    /// g standard coal per kWh (numerically equal to kgce/MWh).
    case gcePerKWh
    case kjPerKWh
    case mjPerKWh
    case kcalPerKWh
    case btuPerKWh
    case efficiencyPercent

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .gcePerKWh: "gce/kWh"
        case .kjPerKWh: "kJ/kWh"
        case .mjPerKWh: "MJ/kWh"
        case .kcalPerKWh: "kcal/kWh"
        case .btuPerKWh: "BTU/kWh"
        case .efficiencyPercent: "%"
        }
    }

    public var name: String {
        switch self {
        case .gcePerKWh: "标准煤耗"
        case .kjPerKWh, .mjPerKWh, .kcalPerKWh, .btuPerKWh: "热耗率"
        case .efficiencyPercent: "效率"
        }
    }

    /// kJ per gce: 29,307.6 kJ/kgce ÷ 1,000.
    private static let kJPerGce = SteamUnitConverter.kgceToKJ / 1_000
    /// q (kJ/kWh) at 100% efficiency, ×100 for percent: 3,600 × 100.
    private static let efficiencyNumerator = SteamUnitConverter.kWhToKJ * 100

    /// Canonical heat rate q (kJ/kWh) for a validated value.
    private func heatRateKJPerKWh(_ value: Double) -> Double {
        switch self {
        case .gcePerKWh: value * Self.kJPerGce
        case .kjPerKWh: value
        case .mjPerKWh: value * 1_000
        case .kcalPerKWh: value * SteamUnitConverter.caloriesToKJ
        case .btuPerKWh: value * SteamUnitConverter.btuITToKJ
        case .efficiencyPercent: Self.efficiencyNumerator / value
        }
    }

    private func value(fromHeatRate q: Double) -> Double {
        switch self {
        case .gcePerKWh: q / Self.kJPerGce
        case .kjPerKWh: q
        case .mjPerKWh: q / 1_000
        case .kcalPerKWh: q / SteamUnitConverter.caloriesToKJ
        case .btuPerKWh: q / SteamUnitConverter.btuITToKJ
        case .efficiencyPercent: Self.efficiencyNumerator / q
        }
    }

    /// Throws `nonFinite` or `nonPositiveValue`. Efficiency above 100% still converts;
    /// see `isEfficiencyWarning`.
    public static func convert(_ value: Double, from source: Self, to target: Self) throws -> Double {
        guard value.isFinite else { throw UnitConversionError.nonFinite(value: value) }
        guard value > 0 else { throw UnitConversionError.nonPositiveValue(value: value, unit: source) }
        return source == target ? value : target.value(fromHeatRate: source.heatRateKJPerKWh(value))
    }

    /// True when the value corresponds to an efficiency above 100% (a physically impossible
    /// heat rate below 3,600 kJ/kWh). Invalid values return false; `convert` reports those.
    public static func isEfficiencyWarning(_ value: Double, unit: Self) -> Bool {
        guard let efficiency = try? convert(value, from: unit, to: .efficiencyPercent) else { return false }
        return efficiency > 100
    }
}

// MARK: - 6. Specific enthalpy

/// Specific enthalpy units; base unit kJ/kg. kcal is the IT calorie (4.1868 kJ).
public enum EnthalpyUnit: String, LinearEngineeringUnit {
    case kjPerKg, mjPerKg, kcalPerKg, btuPerLb

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .kjPerKg: "kJ/kg"
        case .mjPerKg: "MJ/kg"
        case .kcalPerKg: "kcal/kg"
        case .btuPerLb: "BTU/lb"
        }
    }

    public var name: String {
        switch self {
        case .kjPerKg: "千焦每千克"
        case .mjPerKg: "兆焦每千克"
        case .kcalPerKg: "千卡每千克"
        case .btuPerLb: "英热单位每磅"
        }
    }

    public var baseFactor: Double {
        switch self {
        case .kjPerKg: 1
        case .mjPerKg: 1_000
        case .kcalPerKg: SteamUnitConverter.caloriesToKJ
        case .btuPerLb: SteamUnitConverter.btuPerLbToKJPerKg
        }
    }
}

// MARK: - 7. Mass / steam flow

/// Mass flow units; base unit kg/s.
public enum MassFlowUnit: String, LinearEngineeringUnit {
    case tPerHour, kgPerHour, kgPerSecond, tPerDay, lbPerHour

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .tPerHour: "t/h"
        case .kgPerHour: "kg/h"
        case .kgPerSecond: "kg/s"
        case .tPerDay: "t/d"
        case .lbPerHour: "lb/h"
        }
    }

    public var name: String {
        switch self {
        case .tPerHour: "吨每小时"
        case .kgPerHour: "千克每小时"
        case .kgPerSecond: "千克每秒"
        case .tPerDay: "吨每天"
        case .lbPerHour: "磅每小时"
        }
    }

    public var baseFactor: Double {
        switch self {
        case .tPerHour: 1_000 / 3_600
        case .kgPerHour: 1 / 3_600
        case .kgPerSecond: 1
        case .tPerDay: 1_000 / 86_400
        case .lbPerHour: SteamUnitConverter.poundToKg / 3_600
        }
    }
}
