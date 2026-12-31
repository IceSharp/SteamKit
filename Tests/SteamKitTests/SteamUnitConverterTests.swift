import Foundation
import Testing
@testable import SteamKit

@Suite("热力工程单位换算：常数、往返、工程锚点与边界", .tags(.units, .regression))
struct EngineeringUnitConverterTests {
    private func close(_ actual: Double, _ expected: Double, relative: Double = 1e-12,
                       absolute: Double = 0, _ label: String = "",
                       sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * relative),
                "\(label): actual=\(actual), expected=\(expected)", sourceLocation: sourceLocation)
    }

    // MARK: Round trips (every ordered pair, ≤ 1e-10 relative)

    private func linearRoundTrip<U: LinearEngineeringUnit>(_: U.Type, values: [Double],
                                                          sourceLocation: SourceLocation = #_sourceLocation) {
        for a in U.allCases {
            for b in U.allCases {
                for v in values {
                    let back = U.convert(U.convert(v, from: a, to: b), from: b, to: a)
                    close(back, v, relative: 1e-10, "\(a.symbol)→\(b.symbol)→\(a.symbol) \(v)",
                          sourceLocation: sourceLocation)
                }
            }
        }
    }

    @Test("线性类别全单位对往返")
    func linearCategoriesRoundTrip() {
        let values = [-1_234.5678, 0.001234, 1, 16.7, 98_765.4321]
        linearRoundTrip(PressureUnit.self, values: values)
        linearRoundTrip(ThermalPowerUnit.self, values: values)
        linearRoundTrip(EnergyUnit.self, values: values)
        linearRoundTrip(EnthalpyUnit.self, values: values)
        linearRoundTrip(MassFlowUnit.self, values: values)
    }

    @Test("压力全单位 × 绝压/表压往返")
    func pressureBasisRoundTrip() throws {
        for a in PressureUnit.allCases {
            for b in PressureUnit.allCases {
                for fromBasis in PressureBasis.allCases {
                    for toBasis in PressureBasis.allCases {
                        let v = 2.5 * PressureUnit.mpa.baseFactor / a.baseFactor
                        let there = try SteamUnitConverter.convertPressure(v, from: a, fromBasis: fromBasis,
                                                                           to: b, toBasis: toBasis, atmosphericPressurePa: 95_460)
                        let back = try SteamUnitConverter.convertPressure(there, from: b, fromBasis: toBasis,
                                                                          to: a, toBasis: fromBasis, atmosphericPressurePa: 95_460)
                        close(back, v, relative: 1e-10, "\(a.symbol)\(fromBasis.suffix)→\(b.symbol)\(toBasis.suffix)")
                    }
                }
            }
        }
    }

    @Test("温度全单位对往返")
    func temperatureRoundTrip() throws {
        for a in TemperatureUnit.allCases {
            for b in TemperatureUnit.allCases {
                // Values valid in every unit (all above absolute zero).
                for v in [538.0, 1_000.0, 2_000.0] {
                    let back = try TemperatureUnit.convert(
                        TemperatureUnit.convert(v, from: a, to: b), from: b, to: a)
                    close(back, v, relative: 1e-10, "\(a.symbol)→\(b.symbol)→\(a.symbol)")
                }
            }
        }
    }

    @Test("热耗率 / 煤耗 / 效率全单位对往返")
    func heatRateRoundTrip() throws {
        for a in HeatRateUnit.allCases {
            for b in HeatRateUnit.allCases {
                let v = try HeatRateUnit.convert(8_500, from: .kjPerKWh, to: a)
                let back = try HeatRateUnit.convert(HeatRateUnit.convert(v, from: a, to: b), from: b, to: a)
                close(back, v, relative: 1e-10, "\(a.symbol)→\(b.symbol)→\(a.symbol)")
            }
        }
    }

    // MARK: Engineering anchors

    @Test("压力锚点：表压/绝压、水柱、工程大气压、凝汽器真空")
    func pressureAnchors() throws {
        let atm = 101_325.0
        close(try SteamUnitConverter.convertPressure(0, from: .mpa, fromBasis: .gauge, to: .mpa, toBasis: .absolute,
                                                     atmosphericPressurePa: atm), 0.101325, "0 MPa(g) → MPa(a)")
        close(try SteamUnitConverter.convertPressure(0, from: .mpa, fromBasis: .gauge, to: .bar, toBasis: .absolute,
                                                     atmosphericPressurePa: atm), 1.01325, "0 MPa(g) → bar(a)")
        close(PressureUnit.convert(100, from: .mmH2O, to: .kpa), 0.980665, "100 mmH2O → kPa")
        close(PressureUnit.convert(1, from: .kgfCm2, to: .kpa), 98.0665, "1 kgf/cm² → kPa")
        // Conventional mmHg (13.5951 g/cm³ × gₙ) is 1.4e-7 larger than the torr (101325/760 Pa).
        close(PressureUnit.convert(1, from: .atm, to: .mmHg), 760, relative: 2e-7, "1 atm → mmHg")
        close(PressureUnit.convert(1, from: .psi, to: .kpa), 6.894757293168, "1 psi → kPa")

        let vacuum = try SteamUnitConverter.convertPressure(-0.095, from: .mpa, fromBasis: .gauge,
                                                            to: .mpa, toBasis: .absolute)
        close(vacuum, 0.006325, relative: 1e-10, "-0.095 MPa(g) → MPa(a)")
        #expect(!SteamUnitConverter.isNonPhysicalPressure(-0.095, unit: .mpa, basis: .gauge))
    }

    @Test("热功率锚点：MW ↔ GJ/h ↔ Gcal/h")
    func thermalPowerAnchors() {
        close(ThermalPowerUnit.convert(1, from: .mw, to: .gjPerHour), 3.6, "1 MW → GJ/h")
        close(ThermalPowerUnit.convert(1, from: .mw, to: .gcalPerHour), 0.859845, relative: 1e-6, "1 MW → Gcal/h")
        close(ThermalPowerUnit.convert(1, from: .gcalPerHour, to: .mw), 1.163, "1 Gcal/h → MW")
        close(ThermalPowerUnit.convert(1, from: .gcalPerHour, to: .gjPerHour), 4.1868, "1 Gcal/h → GJ/h")
        close(ThermalPowerUnit.convert(1, from: .kw, to: .btuPerHour), 3_412.141633, relative: 1e-9, "1 kW → BTU/h")
    }

    @Test("能量与标准煤锚点")
    func energyAnchors() {
        close(EnergyUnit.convert(1, from: .tce, to: .kgce), 1_000, "1 tce → kgce")
        close(EnergyUnit.convert(1, from: .tce, to: .gj), 29.3076, "1 tce → GJ")
        close(EnergyUnit.convert(1, from: .tce, to: .gcal), 7.0, "1 tce → Gcal")
        close(EnergyUnit.convert(1, from: .tce, to: .mwh), 8.141, "1 tce → MWh")
        close(EnergyUnit.convert(1, from: .gj, to: .kwh), 277.7778, relative: 2e-7, "1 GJ → kWh")
        close(EnergyUnit.convert(1, from: .gj, to: .tce), 0.034121, relative: 2e-5, "1 GJ → tce")
        close(EnergyUnit.convert(1, from: .mwh, to: .gj), 3.6, "1 MWh → GJ")
    }

    @Test("热耗率 / 煤耗 / 效率锚点")
    func heatRateAnchors() throws {
        close(try HeatRateUnit.convert(300, from: .gcePerKWh, to: .kjPerKWh), 8_792.28, "300 gce/kWh → kJ/kWh")
        close(try HeatRateUnit.convert(300, from: .gcePerKWh, to: .kcalPerKWh), 2_100.0, "300 gce/kWh → kcal/kWh")
        close(try HeatRateUnit.convert(300, from: .gcePerKWh, to: .efficiencyPercent), 40.945, relative: 2e-5,
              "300 gce/kWh → %")
        close(try HeatRateUnit.convert(40, from: .efficiencyPercent, to: .kjPerKWh), 9_000.0, "40% → kJ/kWh")
        close(try HeatRateUnit.convert(40, from: .efficiencyPercent, to: .gcePerKWh), 307.0876, relative: 1e-7,
              "40% → gce/kWh")
        close(try HeatRateUnit.convert(40, from: .efficiencyPercent, to: .kcalPerKWh), 2_149.61, relative: 2e-6,
              "40% → kcal/kWh")
        close(try HeatRateUnit.convert(9, from: .mjPerKWh, to: .kjPerKWh), 9_000, "9 MJ/kWh → kJ/kWh")
    }

    @Test("比焓与流量锚点")
    func enthalpyAndFlowAnchors() {
        close(EnthalpyUnit.convert(100, from: .kcalPerKg, to: .kjPerKg), 418.68, "100 kcal/kg → kJ/kg")
        close(EnthalpyUnit.convert(1, from: .btuPerLb, to: .kjPerKg), 2.326, "1 BTU/lb → kJ/kg")
        close(EnthalpyUnit.convert(3.3978, from: .mjPerKg, to: .kjPerKg), 3_397.8, "MJ/kg → kJ/kg")
        close(MassFlowUnit.convert(100, from: .tPerHour, to: .kgPerSecond), 27.777778, relative: 1e-8, "100 t/h → kg/s")
        close(MassFlowUnit.convert(24, from: .tPerHour, to: .tPerDay), 576, "24 t/h → t/d")
        close(MassFlowUnit.convert(1, from: .kgPerHour, to: .lbPerHour), 1 / 0.45359237, "1 kg/h → lb/h")
    }

    @Test("温度锚点")
    func temperatureAnchors() throws {
        close(try TemperatureUnit.convert(100, from: .celsius, to: .fahrenheit), 212, "100 °C → °F")
        close(try TemperatureUnit.convert(0, from: .celsius, to: .rankine), 491.67, "0 °C → °R")
        close(try TemperatureUnit.convert(-40, from: .fahrenheit, to: .celsius), -40, "−40 °F → °C")
        close(try TemperatureUnit.convert(-273.15, from: .celsius, to: .kelvin), 0, absolute: 1e-12, "0 K")
    }

    @Test("常数与互推关系")
    func constants() {
        close(SteamUnitConverter.kgceToKJ, 7_000 * SteamUnitConverter.caloriesToKJ, "kgce = 7000 kcal")
        close(SteamUnitConverter.btuPerLbToKJPerKg,
              SteamUnitConverter.btuITToKJ / SteamUnitConverter.poundToKg, relative: 1e-11, "BTU/lb")
        close(SteamUnitConverter.standardAtmospherePa, SteamUnitConverter.standardAtmosphereMPa * 1e6, "atm Pa vs MPa")
        close(SteamUnitConverter.psiToPa, SteamUnitConverter.psiToMPa * 1e6, "psi Pa vs MPa")
        #expect(SteamUnitConverter.caloriesToKJ == SteamUnitConverter.kcalITToKJ)
    }

    // MARK: Errors and boundaries

    @Test("低于绝对零度、非有限值")
    func temperatureErrors() {
        #expect(throws: UnitConversionError.belowAbsoluteZero(value: -273.16, unit: .celsius)) {
            try TemperatureUnit.convert(-273.16, from: .celsius, to: .kelvin)
        }
        #expect(throws: UnitConversionError.belowAbsoluteZero(value: -1, unit: .rankine)) {
            try TemperatureUnit.convert(-1, from: .rankine, to: .celsius)
        }
        #expect(throws: UnitConversionError.belowAbsoluteZero(value: -500, unit: .fahrenheit)) {
            try TemperatureUnit.convert(-500, from: .fahrenheit, to: .fahrenheit)
        }
        #expect(throws: UnitConversionError.self) { try TemperatureUnit.convert(.nan, from: .celsius, to: .kelvin) }
        #expect(throws: UnitConversionError.self) { try TemperatureUnit.convert(.infinity, from: .kelvin, to: .celsius) }
    }

    @Test("热耗率 / 效率非正值与 >100% 警告", arguments: HeatRateUnit.allCases)
    func heatRateErrors(_ unit: HeatRateUnit) {
        for v in [0.0, -300] {
            #expect(throws: UnitConversionError.nonPositiveValue(value: v, unit: unit)) {
                try HeatRateUnit.convert(v, from: unit, to: .kjPerKWh)
            }
        }
        #expect(throws: UnitConversionError.self) { try HeatRateUnit.convert(.nan, from: unit, to: .gcePerKWh) }
        #expect(!HeatRateUnit.isEfficiencyWarning(0, unit: unit))
    }

    @Test("效率 >100% 只警告不抛错")
    func efficiencyWarning() throws {
        #expect(HeatRateUnit.isEfficiencyWarning(105, unit: .efficiencyPercent))
        #expect(!HeatRateUnit.isEfficiencyWarning(100, unit: .efficiencyPercent))
        #expect(!HeatRateUnit.isEfficiencyWarning(45, unit: .efficiencyPercent))
        #expect(HeatRateUnit.isEfficiencyWarning(3_000, unit: .kjPerKWh))   // q < 3600 kJ/kWh
        #expect(HeatRateUnit.isEfficiencyWarning(100, unit: .gcePerKWh))    // 100 gce/kWh ≈ 122.8%
        #expect(!HeatRateUnit.isEfficiencyWarning(300, unit: .gcePerKWh))
        close(try HeatRateUnit.convert(120, from: .efficiencyPercent, to: .kjPerKWh), 3_000, "120% still converts")
    }

    @Test("大气压非正、非有限，负表压与严格模式")
    func pressureErrors() throws {
        for atm in [0.0, -101_325] {
            #expect(throws: UnitConversionError.nonPositiveAtmosphericPressure(pa: atm)) {
                try SteamUnitConverter.convertPressure(1, from: .mpa, fromBasis: .gauge, to: .mpa, toBasis: .absolute,
                                                       atmosphericPressurePa: atm)
            }
        }
        #expect(throws: UnitConversionError.self) {
            try SteamUnitConverter.convertPressure(1, from: .mpa, fromBasis: .gauge, to: .mpa, toBasis: .absolute,
                                                   atmosphericPressurePa: .nan)
        }
        #expect(throws: UnitConversionError.self) {
            try SteamUnitConverter.convertPressure(.infinity, from: .kpa, fromBasis: .absolute, to: .bar, toBasis: .absolute)
        }

        // −0.2 MPa(g) is deeper than the atmosphere: non-physical, but only strict mode throws.
        #expect(SteamUnitConverter.isNonPhysicalPressure(-0.2, unit: .mpa, basis: .gauge))
        let lenient = try SteamUnitConverter.convertPressure(-0.2, from: .mpa, fromBasis: .gauge,
                                                             to: .kpa, toBasis: .absolute)
        close(lenient, -98.675, relative: 1e-10, "lenient negative absolute")
        #expect(throws: UnitConversionError.self) {
            try SteamUnitConverter.convertPressure(-0.2, from: .mpa, fromBasis: .gauge, to: .kpa, toBasis: .absolute,
                                                   strict: true)
        }
        #expect(!SteamUnitConverter.isNonPhysicalPressure(.nan, unit: .mpa, basis: .gauge))
    }

    @Test("Codable 与显示元数据")
    func metadata() throws {
        let encoded = try JSONEncoder().encode([PressureUnit.kgfCm2, .mmH2O])
        #expect(try JSONDecoder().decode([PressureUnit].self, from: encoded) == [.kgfCm2, .mmH2O])
        #expect(PressureUnit.kgfCm2.symbol == "kgf/cm²" && HeatRateUnit.gcePerKWh.symbol == "gce/kWh")
        #expect(PressureUnit.allCases.count == 9 && TemperatureUnit.allCases.count == 4)
        #expect(ThermalPowerUnit.allCases.count == 8 && EnergyUnit.allCases.count == 9)
        #expect(HeatRateUnit.allCases.count == 6 && EnthalpyUnit.allCases.count == 4 && MassFlowUnit.allCases.count == 5)
        for message in [UnitConversionError.nonPositiveAtmosphericPressure(pa: 0),
                        .belowAbsoluteZero(value: -300, unit: .celsius),
                        .nonPositiveValue(value: 0, unit: .efficiencyPercent)] {
            #expect(message.errorDescription?.isEmpty == false)
        }
    }
}

@Suite("快速显示预设 UnitDisplayPreset", .tags(.units))
struct UnitDisplayPresetTests {
    private func check<U: CaseIterable & Hashable>(_ lists: [UnitDisplayPreset: [U]], minimum: Int = 2,
                                                   sourceLocation: SourceLocation = #_sourceLocation)
    where U.AllCases == [U] {
        for (preset, units) in lists {
            #expect(units.count >= minimum, "\(preset) too short", sourceLocation: sourceLocation)
            #expect(Set(units).count == units.count, "\(preset) has duplicates", sourceLocation: sourceLocation)
            if preset == .all {
                #expect(units == U.allCases, "all must be every case in natural order", sourceLocation: sourceLocation)
            }
        }
    }

    private func lists<U>(_ keyPath: KeyPath<UnitDisplayPreset, [U]>) -> [UnitDisplayPreset: [U]] {
        Dictionary(uniqueKeysWithValues: UnitDisplayPreset.allCases.map { ($0, $0[keyPath: keyPath]) })
    }

    @Test("每个预设：非空、无重复、全部 = allCases")
    func listsAreWellFormed() {
        check(lists(\.pressureUnits))
        check(lists(\.temperatureUnits))
        check(lists(\.thermalPowerUnits))
        check(lists(\.energyUnits))
        check(lists(\.heatRateUnits))
        check(lists(\.enthalpyUnits))
        check(lists(\.massFlowUnits))
    }

    @Test("关键顺序与默认")
    func curatedOrder() throws {
        #expect(UnitDisplayPreset.plantReport.pressureUnits == [.mpa, .kpa, .bar, .mmH2O, .kgfCm2])
        #expect(UnitDisplayPreset.imperial.pressureUnits.first == .psi)
        #expect(UnitDisplayPreset.plantReport.heatRateUnits.first == .gcePerKWh)
        #expect(UnitDisplayPreset.imperial.temperatureUnits == [.fahrenheit, .rankine, .celsius])
        #expect(UnitDisplayPreset.allCases.first == .plantReport)
        #expect(UnitDisplayPreset.plantReport.title == "火电报表")
        let data = try JSONEncoder().encode(UnitDisplayPreset.imperial)
        #expect(try JSONDecoder().decode(UnitDisplayPreset.self, from: data) == .imperial)
    }
}
