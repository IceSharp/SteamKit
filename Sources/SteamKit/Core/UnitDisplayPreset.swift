//
//  UnitDisplayPreset.swift
//  SteamKit
//
//  Curated, ordered unit subsets for quick-converter displays. Pure data: no conversion math.
//

import Foundation

/// Which units a converter shows, and in what order. `.all` is every case in natural order.
public enum UnitDisplayPreset: String, CaseIterable, Identifiable, Sendable, Codable {
    /// Chinese thermal power plant reporting units (default).
    case plantReport
    case metric
    /// Imperial units, with MPa / kPa / °C / kg/s kept as metric bridges.
    case imperial
    case all

    public var id: Self { self }

    public var title: String {
        switch self {
        case .plantReport: "火电报表"
        case .metric: "常规公制"
        case .imperial: "英制"
        case .all: "全部"
        }
    }

    public var pressureUnits: [PressureUnit] {
        switch self {
        case .plantReport: [.mpa, .kpa, .bar, .mmH2O, .kgfCm2]
        case .metric: [.mpa, .kpa, .pa, .bar, .atm]
        case .imperial: [.psi, .atm, .mmHg, .mpa, .kpa]
        case .all: PressureUnit.allCases
        }
    }

    public var temperatureUnits: [TemperatureUnit] {
        switch self {
        case .plantReport, .metric: [.celsius, .kelvin]
        case .imperial: [.fahrenheit, .rankine, .celsius]
        case .all: TemperatureUnit.allCases
        }
    }

    public var thermalPowerUnits: [ThermalPowerUnit] {
        switch self {
        case .plantReport: [.mw, .gjPerHour, .gcalPerHour]
        case .metric: [.mw, .kw, .w, .gjPerHour, .mjPerHour]
        case .imperial: [.btuPerHour, .mw, .kw]
        case .all: ThermalPowerUnit.allCases
        }
    }

    /// `EnergyUnit` has no BTU case, so the imperial set bridges through kWh / GJ / tce.
    public var energyUnits: [EnergyUnit] {
        switch self {
        case .plantReport: [.gj, .gcal, .kwh, .mwh, .kgce, .tce]
        case .metric: [.kj, .mj, .gj, .kwh, .mwh]
        case .imperial: [.kwh, .mwh, .gj, .tce]
        case .all: EnergyUnit.allCases
        }
    }

    public var heatRateUnits: [HeatRateUnit] {
        switch self {
        case .plantReport: [.gcePerKWh, .kjPerKWh, .kcalPerKWh, .efficiencyPercent]
        case .metric: [.kjPerKWh, .mjPerKWh, .efficiencyPercent]
        case .imperial: [.btuPerKWh, .kjPerKWh, .efficiencyPercent]
        case .all: HeatRateUnit.allCases
        }
    }

    public var enthalpyUnits: [EnthalpyUnit] {
        switch self {
        case .plantReport: [.kjPerKg, .kcalPerKg]
        case .metric: [.kjPerKg, .mjPerKg]
        case .imperial: [.btuPerLb, .kjPerKg]
        case .all: EnthalpyUnit.allCases
        }
    }

    public var massFlowUnits: [MassFlowUnit] {
        switch self {
        case .plantReport: [.tPerHour, .kgPerSecond, .tPerDay]
        case .metric: [.kgPerSecond, .kgPerHour, .tPerHour]
        case .imperial: [.lbPerHour, .kgPerSecond, .tPerHour]
        case .all: MassFlowUnit.allCases
        }
    }
}
