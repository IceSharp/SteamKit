//
//  CondenserCalculation.swift
//  SteamKit
//
//  R3 凝汽器计算（计算优先）：压力口径与真空度换算，以及可独立计算的运行量（饱和温度 /
//  端差 / 过冷度 / 循环水温升）。没有设备状态判定。原有 `analyzePerformance` 与
//  `estimateBackPressureImpact` 保持不变。
//

import Foundation

// MARK: - Errors & notes

/// One input or model problem. Each blocks only the quantities that depend on its fields.
public struct CondenserCalculationError: Error, Codable, Sendable, Equatable, LocalizedError {
    public enum Code: String, Codable, Sendable {
        case nonFiniteInput
        case belowAbsoluteZero
        case nonPositiveAbsolutePressure
        case atmosphereRequired
        case invalidAtmosphere
        case vacuumPercentOutOfRange
        case outsideSaturationRange
        case nonFiniteResult
    }

    public enum Field: String, Codable, Sendable, CaseIterable {
        case backPressure
        case atmosphere
        case coolingWaterInlet
        case coolingWaterOutlet
        case condensate
    }

    /// 输入有误 / 超出物性范围。
    public enum Category: String, Codable, Sendable {
        case invalidInput
        case unsupportedState
    }

    public let code: Code
    public let fields: [Field]
    public let message: String

    public init(_ code: Code, _ fields: [Field], _ message: String) {
        self.code = code
        self.fields = fields
        self.message = message
    }

    public var category: Category {
        switch code {
        case .outsideSaturationRange: .unsupportedState
        default: .invalidInput
        }
    }

    public var errorDescription: String? { message }
}

/// Neutral measurement-consistency remark; never an equipment judgement.
public struct CondenserCalculationNote: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

extension CondenserAnalyzer {

    // MARK: - Pressure representations

    /// How a condenser pressure was read. Percentage vacuum is a representation, not a unit.
    public enum PressureRepresentation: String, CaseIterable, Codable, Sendable {
        case absolute
        case gauge
        case vacuumPercent
    }

    /// A reading as entered. `unit` applies to absolute and gauge readings; a vacuum reading is in %.
    public struct PressureReading: Codable, Sendable, Equatable {
        public let representation: PressureRepresentation
        public let value: Double
        public let unit: PressureUnit

        public init(_ representation: PressureRepresentation, _ value: Double, unit: PressureUnit = .kpa) {
            self.representation = representation
            self.value = value
            self.unit = unit
        }

        public static func absolute(_ value: Double, unit: PressureUnit = .kpa) -> Self { .init(.absolute, value, unit: unit) }
        public static func gauge(_ value: Double, unit: PressureUnit = .kpa) -> Self { .init(.gauge, value, unit: unit) }
        public static func vacuumPercent(_ percent: Double) -> Self { .init(.vacuumPercent, percent) }

        /// Whether interpreting the reading needs the local atmospheric pressure.
        public var needsAtmosphere: Bool { representation != .absolute }
    }

    /// The same physical pressure in every applicable representation.
    public struct PressureEquivalents: Codable, Sendable, Equatable {
        public let absoluteKPa: Double
        /// nil without a valid atmospheric pressure.
        public let gaugeKPa: Double?
        /// nil without a valid atmosphere, or when the absolute pressure exceeds it.
        public let vacuumPercent: Double?
        public let atmosphericPressureKPa: Double?

        /// Valid atmosphere, but the pressure is above it: a positive vacuum does not exist.
        public var vacuumNotApplicable: Bool { atmosphericPressureKPa != nil && vacuumPercent == nil }
    }

    /// Validates a local atmospheric pressure (kPa). nil means not supplied.
    public static func validatedAtmosphereKPa(_ kPa: Double?) throws(CondenserCalculationError) -> Double {
        guard let kPa else {
            throw .init(.atmosphereRequired, [.atmosphere], "表压或真空度读数需要当地大气压")
        }
        guard kPa.isFinite else { throw .init(.nonFiniteInput, [.atmosphere], "当地大气压必须为有限数值") }
        guard kPa > 0 else { throw .init(.invalidAtmosphere, [.atmosphere], "当地大气压必须大于 0") }
        return kPa
    }

    /// Absolute pressure (kPa) of a reading. `atmosphericPressureKPa` must already be valid when
    /// supplied; it is used only for gauge and vacuum readings.
    ///   gauge:  Pabs = Patm + Pg
    ///   vacuum: Pabs = Patm × (1 − V/100), 0 ≤ V < 100
    public static func absolutePressureKPa(_ reading: PressureReading, atmosphericPressureKPa: Double?,
                                           field: CondenserCalculationError.Field = .backPressure)
        throws(CondenserCalculationError) -> Double {
        guard reading.value.isFinite else { throw .init(.nonFiniteInput, [field], "压力读数必须为有限数值") }
        let absolute: Double
        switch reading.representation {
        case .absolute:
            absolute = kPa(reading.value, reading.unit)
        case .gauge:
            let atmosphere = try validatedAtmosphereKPa(atmosphericPressureKPa)
            absolute = atmosphere + kPa(reading.value, reading.unit)
        case .vacuumPercent:
            let atmosphere = try validatedAtmosphereKPa(atmosphericPressureKPa)
            guard reading.value >= 0, reading.value < 100 else {
                throw .init(.vacuumPercentOutOfRange, [field],
                            "真空度应在 0% 至 100%（不含）之间；100% 对应绝对压力为 0")
            }
            absolute = atmosphere * (1 - reading.value / 100)
        }
        guard absolute.isFinite else { throw .init(.nonFiniteInput, [field], "压力换算溢出") }
        guard absolute > 0 else {
            throw .init(.nonPositiveAbsolutePressure, [field],
                        reading.representation == .gauge ? "换算后的绝对压力不大于 0（表压低于 −大气压）"
                                                          : "绝对压力必须大于 0")
        }
        return absolute
    }

    /// Positive percentage vacuum of an absolute pressure; nil when the pressure is above the atmosphere.
    public static func vacuumPercent(absolutePressureKPa: Double, atmosphericPressureKPa: Double) -> Double? {
        guard absolutePressureKPa.isFinite, atmosphericPressureKPa.isFinite, atmosphericPressureKPa > 0,
              absolutePressureKPa <= atmosphericPressureKPa else { return nil }
        return (atmosphericPressureKPa - absolutePressureKPa) / atmosphericPressureKPa * 100
    }

    public static func pressureEquivalents(absoluteKPa: Double, atmosphericPressureKPa: Double?) -> PressureEquivalents {
        let atmosphere = atmosphericPressureKPa.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return PressureEquivalents(
            absoluteKPa: absoluteKPa,
            gaugeKPa: atmosphere.map { absoluteKPa - $0 },
            vacuumPercent: atmosphere.flatMap { vacuumPercent(absolutePressureKPa: absoluteKPa, atmosphericPressureKPa: $0) },
            atmosphericPressureKPa: atmosphere)
    }

    private static func kPa(_ value: Double, _ unit: PressureUnit) -> Double {
        PressureUnit.convert(value, from: unit, to: .kpa)
    }

    /// Resolves a reading against an atmosphere that was validated once. An atmosphere problem is
    /// reported by the caller a single time, so it is not repeated per reading.
    private static func resolve(_ reading: PressureReading?, atmosphere: Double?, atmosphereSupplied: Bool,
                                field: CondenserCalculationError.Field,
                                issues: inout [CondenserCalculationError]) -> Double? {
        guard let reading else { return nil }
        if reading.needsAtmosphere, atmosphere == nil {
            if !atmosphereSupplied {
                let missing = CondenserCalculationError(.atmosphereRequired, [.atmosphere], "表压或真空度读数需要当地大气压")
                if !issues.contains(missing) { issues.append(missing) }
            }
            return nil
        }
        do {
            return try absolutePressureKPa(reading, atmosphericPressureKPa: atmosphere, field: field)
        } catch {
            issues.append(error)
            return nil
        }
    }

    /// A supplied but invalid atmosphere is reported once; it blocks only what needs it.
    private static func atmosphere(_ kPa: Double?, issues: inout [CondenserCalculationError]) -> Double? {
        guard kPa != nil else { return nil }
        do { return try validatedAtmosphereKPa(kPa) } catch {
            issues.append(error)
            return nil
        }
    }

    // MARK: - Operating parameters (independent quantities)

    /// Any subset of measurements; blank is nil, never zero.
    public struct OperatingInput: Codable, Sendable, Equatable {
        public var backPressure: PressureReading?
        public var atmosphericPressureKPa: Double?
        public var coolingWaterInletTempC: Double?
        public var coolingWaterOutletTempC: Double?
        public var condensateTempC: Double?

        public init(backPressure: PressureReading? = nil, atmosphericPressureKPa: Double? = nil,
                    coolingWaterInletTempC: Double? = nil, coolingWaterOutletTempC: Double? = nil,
                    condensateTempC: Double? = nil) {
            self.backPressure = backPressure
            self.atmosphericPressureKPa = atmosphericPressureKPa
            self.coolingWaterInletTempC = coolingWaterInletTempC
            self.coolingWaterOutletTempC = coolingWaterOutletTempC
            self.condensateTempC = condensateTempC
        }
    }

    /// Each quantity is present exactly when its own inputs are valid. Signs are preserved.
    public struct OperatingCalculation: Sendable, Equatable {
        public let input: OperatingInput
        /// Equivalent representations of a valid back pressure.
        public let pressure: PressureEquivalents?
        /// Ts = Tsat(Pabs)，背压对应饱和温度（按测得总绝压，不区分不凝气分压）。
        public let saturationTempC: Double?
        /// TTD = Ts − Tw2
        public let terminalTempDifferenceC: Double?
        /// 过冷度 = Ts − Tc
        public let subcoolingC: Double?
        /// 温升 = Tw2 − Tw1
        public let coolingWaterTempRiseC: Double?
        public let issues: [CondenserCalculationError]
        public let notes: [CondenserCalculationNote]

        public var hasAnyResult: Bool {
            saturationTempC != nil || terminalTempDifferenceC != nil || subcoolingC != nil || coolingWaterTempRiseC != nil
        }

        public var isComplete: Bool {
            saturationTempC != nil && terminalTempDifferenceC != nil && subcoolingC != nil && coolingWaterTempRiseC != nil
        }
    }

    public static func calculateOperating(_ input: OperatingInput) -> OperatingCalculation {
        var issues: [CondenserCalculationError] = []
        let atmosphere = atmosphere(input.atmosphericPressureKPa, issues: &issues)
        let absolute = resolve(input.backPressure, atmosphere: atmosphere,
                               atmosphereSupplied: input.atmosphericPressureKPa != nil,
                               field: .backPressure, issues: &issues)
        let tw1 = temperature(input.coolingWaterInletTempC, .coolingWaterInlet, "循环水进口温度", &issues)
        let tw2 = temperature(input.coolingWaterOutletTempC, .coolingWaterOutlet, "循环水出口温度", &issues)
        let tc = temperature(input.condensateTempC, .condensate, "热井凝结水温度", &issues)

        var ts: Double?
        if let absolute {
            let mpa = absolute / 1000
            if mpa >= SteamTable.minPressureMPa, mpa <= SteamTable.criticalPressureMPa,
               let value = try? SteamTable.saturationTempC(pressureMPa: mpa) {
                ts = value
            } else {
                issues.append(.init(.outsideSaturationRange, [.backPressure],
                                    "绝对压力超出 IF97 饱和线范围（\(SteamTable.minPressureMPa * 1000) ~ \(SteamTable.criticalPressureMPa * 1000) kPa）"))
            }
        }

        func difference(_ a: Double?, _ b: Double?, _ fields: [CondenserCalculationError.Field]) -> Double? {
            guard let a, let b else { return nil }
            let value = a - b
            guard value.isFinite else {
                issues.append(.init(.nonFiniteResult, fields, "温差计算溢出"))
                return nil
            }
            return value
        }
        let ttd = difference(ts, tw2, [.backPressure, .coolingWaterOutlet])
        let subcooling = difference(ts, tc, [.backPressure, .condensate])
        let rise = difference(tw2, tw1, [.coolingWaterInlet, .coolingWaterOutlet])

        var notes: [CondenserCalculationNote] = []
        if let rise, rise < 0 {
            notes.append(.init(id: "COOLING_WATER_TEMPERATURE_DROP",
                               text: "循环水出口温度低于进口温度，温升为负值；请核对两处测点。"))
        }
        return OperatingCalculation(
            input: input,
            pressure: absolute.map { pressureEquivalents(absoluteKPa: $0, atmosphericPressureKPa: atmosphere) },
            saturationTempC: ts, terminalTempDifferenceC: ttd, subcoolingC: subcooling,
            coolingWaterTempRiseC: rise, issues: issues, notes: notes)
    }

    private static func temperature(_ value: Double?, _ field: CondenserCalculationError.Field, _ name: String,
                                    _ issues: inout [CondenserCalculationError]) -> Double? {
        guard let value else { return nil }
        guard value.isFinite else {
            issues.append(.init(.nonFiniteInput, [field], "\(name)必须为有限数值"))
            return nil
        }
        guard value >= -273.15 else {
            issues.append(.init(.belowAbsoluteZero, [field], "\(name)低于绝对零度"))
            return nil
        }
        return value
    }
}
