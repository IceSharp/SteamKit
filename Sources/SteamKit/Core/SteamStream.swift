import Foundation

// Reusable flowing-stream values for chained calculations (R7). A stream pairs an already
// resolved state with a canonical mass flow in kg/s; derived flows (enthalpy, entropy, exergy)
// are computed from the state on demand and never stored. No formatted or rounded values.

/// A water/steam stream: a fully resolved IF97 `SteamState` plus a mass flow (kg/s).
/// An explicit zero flow is a valid stream; an unknown flow is not a stream.
public struct SteamStream: Codable, Sendable, Equatable {
    public let state: SteamState
    /// Canonical mass flow, kg/s, finite and ≥ 0.
    public let massFlowKgPerS: Double

    public init(state: SteamState, massFlowKgPerS: Double) throws(SteamError) {
        guard massFlowKgPerS.isFinite, massFlowKgPerS >= 0 else {
            throw .outOfRange("流股质量流量必须为非负有限值")
        }
        self.state = state
        self.massFlowKgPerS = massFlowKgPerS
    }

    /// Normalizes a mass flow given in any `MassFlowUnit` to kg/s.
    public init(state: SteamState, massFlow: Double, unit: MassFlowUnit) throws(SteamError) {
        try self.init(state: state, massFlowKgPerS: MassFlowUnit.convert(massFlow, from: unit, to: .kgPerSecond))
    }

    public func massFlow(in unit: MassFlowUnit) -> Double {
        MassFlowUnit.convert(massFlowKgPerS, from: .kgPerSecond, to: unit)
    }

    /// Ḣ = ṁ h, kW (relative to the IF97 enthalpy reference).
    public var enthalpyFlowKW: Double {
        ThermalBalance.enthalpyFlowKW(massFlowKgPerS: massFlowKgPerS, specificEnthalpyKJPerKg: state.enthalpy)
    }

    /// Ṡ = ṁ s, kW/K (relative to the IF97 entropy reference).
    public var entropyFlowKWPerK: Double { massFlowKgPerS * state.entropy }

    /// Physical exergy flow ṁ e relative to an explicitly supplied environment (`ExergyAnalyzer`).
    /// The environment is a calculation choice, never a property of the stream.
    public func exergyFlowKW(environment: ExergyAnalyzer.EnvironmentState) throws -> Double {
        massFlowKgPerS * (try ExergyAnalyzer.specificExergy(of: state, environment: environment))
    }
}

/// A sensible-heat stream with a user-supplied mean specific heat. Deliberately not a `SteamState`:
/// no pressure, entropy or phase is implied.
public struct ConstantCpStream: Codable, Sendable, Equatable {
    public let temperatureC: Double
    /// Mean specific heat over the relevant temperature interval, kJ/(kg·K), > 0.
    public let specificHeatKJPerKgK: Double
    /// kg/s, finite and ≥ 0.
    public let massFlowKgPerS: Double

    public init(temperatureC: Double, specificHeatKJPerKgK: Double, massFlowKgPerS: Double) throws(SteamError) {
        guard temperatureC.isFinite, temperatureC + 273.15 > 0 else {
            throw .outOfRange("温度必须为高于绝对零度的有限值")
        }
        guard specificHeatKJPerKgK.isFinite, specificHeatKJPerKgK > 0 else {
            throw .outOfRange("比热容必须为大于 0 的有限值")
        }
        guard massFlowKgPerS.isFinite, massFlowKgPerS >= 0 else {
            throw .outOfRange("流股质量流量必须为非负有限值")
        }
        self.temperatureC = temperatureC
        self.specificHeatKJPerKgK = specificHeatKJPerKgK
        self.massFlowKgPerS = massFlowKgPerS
    }

    /// C = ṁ cp, kW/K.
    public var heatCapacityRateKWPerK: Double {
        ThermalBalance.heatCapacityRateKWPerK(massFlowKgPerS: massFlowKgPerS, specificHeatKJPerKgK: specificHeatKJPerKgK)
    }
}

/// Shared steady-flow energy and entropy arithmetic (kg/s, kJ/kg, kJ/(kg·K), K → kW, kW/K).
public enum ThermalBalance {
    /// Ḣ = ṁ h, kW.
    public static func enthalpyFlowKW(massFlowKgPerS: Double, specificEnthalpyKJPerKg: Double) -> Double {
        massFlowKgPerS * specificEnthalpyKJPerKg
    }

    /// Heat released by a stream going `from` → `to` at constant mass flow: Q = ṁ (h_from − h_to), kW.
    /// Signed: negative when the stream's enthalpy rises.
    public static func heatReleasedKW(massFlowKgPerS: Double, from: SteamState, to: SteamState) -> Double {
        massFlowKgPerS * (from.enthalpy - to.enthalpy)
    }

    /// C = ṁ cp, kW/K.
    public static func heatCapacityRateKWPerK(massFlowKgPerS: Double, specificHeatKJPerKgK: Double) -> Double {
        massFlowKgPerS * specificHeatKJPerKgK
    }

    /// Entropy flow change ṁ (s_to − s_from), kW/K.
    public static func entropyChangeKWPerK(massFlowKgPerS: Double, from: SteamState, to: SteamState) -> Double {
        massFlowKgPerS * (to.entropy - from.entropy)
    }
}
