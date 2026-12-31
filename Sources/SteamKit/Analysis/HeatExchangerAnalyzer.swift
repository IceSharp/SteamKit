import Foundation

// R7 general two-stream sensible heat exchanger (steady, indirect, single-phase, no mixing,
// equal inlet/outlet mass per side, one pressure per side). Two stages:
//
// 1. `resolve(hot:cold:target:)` — fluid states (IF97 Region 1 liquid water or a user-supplied
//    constant cp), per-side duties, the optional single-unknown solve, and the per-side limiting
//    duties. Independent of flow arrangement, area and environment, so callers can cache it.
// 2. `evaluate(_:arrangement:areaM2:environmentTemperatureK:)` — temperature ratios, LMTD,
//    effectiveness, heat balance, UA / U and conditional exergy: arithmetic only, no IF97 calls.
//
// Standalone input (temperatures, pressure, cp, flow) and chained input (`SteamStream` /
// `ConstantCpStream` from another calculation) enter through the same `StreamSide`.
// See Validation/heat-exchanger.md.

public struct HeatExchangerCalculationError: Error, Codable, Sendable, Equatable, LocalizedError {
    public enum Code: String, Codable, Sendable {
        case nonFiniteInput = "NON_FINITE_INPUT"
        case belowAbsoluteZero = "BELOW_ABSOLUTE_ZERO"
        case nonPositivePressure = "NON_POSITIVE_PRESSURE"
        case nonPositiveSpecificHeat = "NON_POSITIVE_SPECIFIC_HEAT"
        case negativeMassFlow = "NEGATIVE_MASS_FLOW"
        case nonPositiveArea = "NON_POSITIVE_AREA"
        case nonPositiveEnvironmentTemperature = "NON_POSITIVE_ENVIRONMENT_TEMPERATURE"
        /// Not single-phase liquid water (two-phase, vapor, saturation line or outside Region 1).
        case unsupportedPhase = "UNSUPPORTED_PHASE"
        case outsideSupportedRange = "OUTSIDE_SUPPORTED_RANGE"
        /// A resolved state endpoint does not belong to the side's fluid or pressure.
        case inconsistentState = "INCONSISTENT_STATE"
        /// T_hi ≤ T_ci: no hot-to-cold driving difference (sides are never swapped).
        case nonPositiveInletDifference = "NON_POSITIVE_INLET_DIFFERENCE"
        /// The selected solve has a zero, negative or non-finite denominator or source duty.
        case singularSolve = "SINGULAR_SOLVE"
        /// The solved outlet violates the inlet temperature limit of a passive exchanger.
        case solvedOutletOutsideLimits = "SOLVED_OUTLET_OUTSIDE_LIMITS"
        case nonFiniteResult = "NON_FINITE_RESULT"
    }

    public enum Field: String, Codable, Sendable, CaseIterable {
        case hotInletTemperature, hotOutletTemperature, hotPressure, hotSpecificHeat, hotMassFlow
        case coldInletTemperature, coldOutletTemperature, coldPressure, coldSpecificHeat, coldMassFlow
        case area, environmentTemperature
    }

    public enum Category: String, Codable, Sendable {
        case invalidInput
        case unsupportedState
        /// Inputs are individually valid but violate the approved two-stream model.
        case inconsistentModel
        case calculationFailure
    }

    public let code: Code
    public let fields: [Field]
    public let message: String

    public init(_ code: Code, fields: [Field], message: String) {
        self.code = code
        self.fields = fields
        self.message = message
    }

    public var category: Category {
        switch code {
        case .unsupportedPhase, .outsideSupportedRange: .unsupportedState
        case .inconsistentState, .nonPositiveInletDifference, .singularSolve, .solvedOutletOutsideLimits:
            .inconsistentModel
        case .nonFiniteResult: .calculationFailure
        default: .invalidInput
        }
    }

    public var errorDescription: String? { message }
}

/// Neutral explanation of an unavailable or qualified result; never an input error or a verdict.
public struct HeatExchangerNote: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// More input is needed for an optional result.
        case pending
        /// A model limitation explains why a result is omitted or qualified.
        case limitation
    }

    public let kind: Kind
    public let message: String

    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
}

public enum HeatExchangerAnalyzer {
    public typealias Field = HeatExchangerCalculationError.Field
    typealias CalcError = HeatExchangerCalculationError

    /// Relative numerical closure tolerance for |Qh − Qc| (and the exergy identity). This is a
    /// floating-point consistency tolerance, not a measurement acceptance threshold.
    public static let balanceClosureRelativeTolerance = 1e-9

    public enum Side: String, Codable, Sendable, CaseIterable {
        case hot, cold
    }

    public enum FlowArrangement: String, Codable, Sendable, CaseIterable {
        case counterflow, parallelFlow
    }

    /// At most one unknown, solved from the adiabatic balance Qh = Qc.
    public enum SolveTarget: String, Codable, Sendable, CaseIterable {
        case none, hotMassFlow, coldMassFlow, hotOutletTemperature, coldOutletTemperature
    }

    public enum Fluid: Codable, Sendable, Equatable {
        /// IF97 liquid water at one absolute pressure for both ends (negligible pressure drop).
        case water(pressureMPa: Double)
        /// Mean specific heat over the relevant interval, kJ/(kg·K); no other property implied.
        case constantCp(specificHeatKJPerKgK: Double)
    }

    public enum Endpoint: Codable, Sendable, Equatable {
        case temperature(celsius: Double)
        /// An already resolved water state (for example another calculation's outlet).
        case state(SteamState)

        var temperatureC: Double {
            switch self {
            case let .temperature(t): t
            case let .state(s): s.temperatureC
            }
        }
    }

    /// One side's inputs. Every value is optional: nil is "not supplied", zero flow is a measurement.
    public struct StreamSide: Codable, Sendable, Equatable {
        public var fluid: Fluid?
        public var inlet: Endpoint?
        public var outlet: Endpoint?
        /// kg/s.
        public var massFlowKgPerS: Double?

        public init(fluid: Fluid?, inlet: Endpoint?, outlet: Endpoint?, massFlowKgPerS: Double?) {
            self.fluid = fluid
            self.inlet = inlet
            self.outlet = outlet
            self.massFlowKgPerS = massFlowKgPerS
        }

        /// Standalone engineering input.
        public init(fluid: Fluid?, inletTemperatureC: Double?, outletTemperatureC: Double?, massFlowKgPerS: Double?) {
            self.init(fluid: fluid, inlet: inletTemperatureC.map { .temperature(celsius: $0) },
                      outlet: outletTemperatureC.map { .temperature(celsius: $0) }, massFlowKgPerS: massFlowKgPerS)
        }

        /// Chained input: the inlet is the stream's resolved state, its pressure and its mass flow.
        public init(inlet stream: SteamStream, outletTemperatureC: Double? = nil) {
            self.init(fluid: .water(pressureMPa: stream.state.pressureMPa), inlet: .state(stream.state),
                      outlet: outletTemperatureC.map { .temperature(celsius: $0) },
                      massFlowKgPerS: stream.massFlowKgPerS)
        }

        public init(inlet stream: ConstantCpStream, outletTemperatureC: Double? = nil) {
            self.init(fluid: .constantCp(specificHeatKJPerKgK: stream.specificHeatKJPerKgK),
                      inletTemperatureC: stream.temperatureC, outletTemperatureC: outletTemperatureC,
                      massFlowKgPerS: stream.massFlowKgPerS)
        }
    }

    public enum Source: String, Codable, Sendable {
        case measured, solved
    }

    /// A side after property evaluation and solving. Water states are complete `SteamState`s.
    public struct ResolvedSide: Codable, Sendable, Equatable {
        public let side: Side
        /// nil when the property data was missing or invalid.
        public let fluid: Fluid?
        public let inletTemperatureC: Double?
        public let outletTemperatureC: Double?
        public let inletState: SteamState?
        public let outletState: SteamState?
        /// kg/s.
        public let massFlowKgPerS: Double?
        public let massFlowSource: Source?
        public let outletSource: Source?
        /// Passive-direction specific change, kJ/kg: hot h_in − h_out, cold h_out − h_in (signed).
        public let specificHeatTransferKJPerKg: Double?
        /// Hot: heat released; cold: heat absorbed; kW, signed. For a solved side it equals the
        /// other side's duty by construction (imposed balance).
        public let heatDutyKW: Double?
        /// ṁ cp for a constant-cp side with a known flow, kW/K.
        public let heatCapacityRateKWPerK: Double?
        /// Limiting duty between the two inlet temperatures at this side's pressure, kW.
        public let limitingDutyKW: Double?

        public var inletStream: SteamStream? { stream(inletState) }
        public var outletStream: SteamStream? { stream(outletState) }

        public var outletConstantCpStream: ConstantCpStream? {
            guard case let .constantCp(cp)? = fluid, let t = outletTemperatureC, let m = massFlowKgPerS else { return nil }
            return try? ConstantCpStream(temperatureC: t, specificHeatKJPerKgK: cp, massFlowKgPerS: m)
        }

        private func stream(_ state: SteamState?) -> SteamStream? {
            guard let state, let m = massFlowKgPerS else { return nil }
            return try? SteamStream(state: state, massFlowKgPerS: m)
        }
    }

    public struct Resolution: Codable, Sendable, Equatable {
        public let target: SolveTarget
        public let hot: ResolvedSide
        public let cold: ResolvedSide
        /// True when the selected unknown was solved: Qh = Qc is a model condition, not a measurement.
        public let balanceImposed: Bool
        public let issues: [HeatExchangerCalculationError]
        public let notes: [HeatExchangerNote]

        public func side(_ side: Side) -> ResolvedSide { side == .hot ? hot : cold }
    }

    // MARK: - Stage 1: properties, duties, solve, limits

    public static func resolve(hot: StreamSide, cold: StreamSide, target: SolveTarget) -> Resolution {
        var issues: [CalcError] = []
        var notes: [HeatExchangerNote] = []
        var h = Working(.hot, hot, target: target, &issues)
        var c = Working(.cold, cold, target: target, &issues)

        var imposed = false
        switch target {
        case .none:
            break
        case .coldMassFlow:
            imposed = solveMassFlow(&c, from: h, &issues, &notes)
        case .hotMassFlow:
            imposed = solveMassFlow(&h, from: c, &issues, &notes)
        case .coldOutletTemperature:
            imposed = solveOutlet(&c, from: h, limit: h.inletT, &issues, &notes)
        case .hotOutletTemperature:
            imposed = solveOutlet(&h, from: c, limit: c.inletT, &issues, &notes)
        }

        if let thi = h.inletT, let tci = c.inletT {
            if thi > tci {
                h.limit = limitingDuty(h, low: tci, high: thi, &notes)
                c.limit = limitingDuty(c, low: tci, high: thi, &notes)
            } else {
                issues.append(.init(.nonPositiveInletDifference, fields: [.hotInletTemperature, .coldInletTemperature],
                                    message: "热侧进口温度须高于冷侧进口温度（不自动交换冷热侧）"))
            }
        }

        return Resolution(target: target, hot: h.resolved, cold: c.resolved, balanceImposed: imposed,
                          issues: issues, notes: notes)
    }

    /// One side being resolved. Invalid values are recorded once and dropped.
    private struct Working {
        let side: Side
        var fluid: Fluid?
        var inletT: Double?
        var outletT: Double?
        var inletState: SteamState?
        var outletState: SteamState?
        var mass: Double?
        var massSource: Source?
        var outletSource: Source?
        var limit: Double?
        var imposedDuty: Double?

        init(_ side: Side, _ input: StreamSide, target: SolveTarget, _ issues: inout [CalcError]) {
            self.side = side
            let name = side == .hot ? "热侧" : "冷侧"
            let solvesMass = target == (side == .hot ? .hotMassFlow : .coldMassFlow)
            let solvesOutlet = target == (side == .hot ? .hotOutletTemperature : .coldOutletTemperature)

            switch input.fluid {
            case let .water(p)?:
                if !p.isFinite {
                    issues.append(.init(.nonFiniteInput, fields: [field(side, .pressure)], message: "\(name)压力必须为有限数值"))
                } else if p <= 0 {
                    issues.append(.init(.nonPositivePressure, fields: [field(side, .pressure)], message: "\(name)绝对压力必须大于 0"))
                } else {
                    fluid = .water(pressureMPa: p)
                }
            case let .constantCp(cp)?:
                if !cp.isFinite {
                    issues.append(.init(.nonFiniteInput, fields: [field(side, .specificHeat)], message: "\(name)比热容必须为有限数值"))
                } else if cp <= 0 {
                    issues.append(.init(.nonPositiveSpecificHeat, fields: [field(side, .specificHeat)],
                                        message: "\(name)比热容必须大于 0"))
                } else {
                    fluid = .constantCp(specificHeatKJPerKgK: cp)
                }
            case nil:
                break
            }

            if let m = input.massFlowKgPerS, !solvesMass {
                if !m.isFinite {
                    issues.append(.init(.nonFiniteInput, fields: [field(side, .massFlow)], message: "\(name)流量必须为有限数值"))
                } else if m < 0 {
                    issues.append(.init(.negativeMassFlow, fields: [field(side, .massFlow)], message: "\(name)流量不能为负数"))
                } else {
                    mass = m
                    massSource = .measured
                }
            }

            (inletT, inletState) = Self.endpoint(input.inlet, side, .inlet, fluid, &issues)
            if !solvesOutlet {
                (outletT, outletState) = Self.endpoint(input.outlet, side, .outlet, fluid, &issues)
                if outletT != nil { outletSource = .measured }
            }
        }

        private static func endpoint(_ e: Endpoint?, _ side: Side, _ end: End, _ fluid: Fluid?,
                                     _ issues: inout [CalcError]) -> (Double?, SteamState?) {
            guard let e else { return (nil, nil) }
            let f = field(side, end == .inlet ? .inletTemperature : .outletTemperature)
            let name = "\(side == .hot ? "热侧" : "冷侧")\(end == .inlet ? "进口" : "出口")"
            switch e {
            case let .temperature(t):
                guard t.isFinite else {
                    issues.append(.init(.nonFiniteInput, fields: [f], message: "\(name)温度必须为有限数值"))
                    return (nil, nil)
                }
                guard t + 273.15 > 0 else {
                    issues.append(.init(.belowAbsoluteZero, fields: [f], message: "\(name)温度必须高于绝对零度"))
                    return (nil, nil)
                }
                guard case let .water(p)? = fluid else { return (t, nil) }
                // The temperature stays usable for temperature-only results even if the state fails.
                return (t, liquidState(p, t, side: side, temperatureField: f, name: name, &issues))
            case let .state(s):
                guard case let .water(p)? = fluid, abs(s.pressureMPa - p) <= p * 1e-12 else {
                    issues.append(.init(.inconsistentState, fields: [f, field(side, .pressure)],
                                        message: "\(name)状态与该侧介质或压力不一致"))
                    return (nil, nil)
                }
                guard s.region == .region1 else {
                    issues.append(.init(.unsupportedPhase, fields: [f],
                                        message: "\(name)状态不是单相液态水，当前模型不支持"))
                    return (s.temperatureC, nil)
                }
                return (s.temperatureC, s)
            }
        }

        /// Passive-direction specific transfer, kJ/kg (signed).
        var specificTransfer: Double? {
            switch fluid {
            case .water?:
                guard let i = inletState, let o = outletState else { return nil }
                return side == .hot ? i.enthalpy - o.enthalpy : o.enthalpy - i.enthalpy
            case let .constantCp(cp)?:
                guard let i = inletT, let o = outletT else { return nil }
                return cp * (side == .hot ? i - o : o - i)
            case nil:
                return nil
            }
        }

        var duty: Double? {
            if let imposedDuty { return imposedDuty }
            guard let m = mass, let q = specificTransfer else { return nil }
            return m * q
        }

        var resolved: ResolvedSide {
            var capacity: Double?
            if case let .constantCp(cp)? = fluid, let m = mass {
                capacity = ThermalBalance.heatCapacityRateKWPerK(massFlowKgPerS: m, specificHeatKJPerKgK: cp)
            }
            return ResolvedSide(side: side, fluid: fluid, inletTemperatureC: inletT, outletTemperatureC: outletT,
                                inletState: inletState, outletState: outletState, massFlowKgPerS: mass,
                                massFlowSource: massSource, outletSource: outletSource,
                                specificHeatTransferKJPerKg: specificTransfer, heatDutyKW: duty,
                                heatCapacityRateKWPerK: capacity, limitingDutyKW: limit)
        }
    }

    private enum End { case inlet, outlet }
    private enum Quantity { case inletTemperature, outletTemperature, pressure, specificHeat, massFlow }

    private static func field(_ side: Side, _ q: Quantity) -> Field {
        switch (side, q) {
        case (.hot, .inletTemperature): .hotInletTemperature
        case (.hot, .outletTemperature): .hotOutletTemperature
        case (.hot, .pressure): .hotPressure
        case (.hot, .specificHeat): .hotSpecificHeat
        case (.hot, .massFlow): .hotMassFlow
        case (.cold, .inletTemperature): .coldInletTemperature
        case (.cold, .outletTemperature): .coldOutletTemperature
        case (.cold, .pressure): .coldPressure
        case (.cold, .specificHeat): .coldSpecificHeat
        case (.cold, .massFlow): .coldMassFlow
        }
    }

    private static func sideName(_ side: Side) -> String { side == .hot ? "热侧" : "冷侧" }

    /// IF97 Region 1 liquid water at (p, t); records an issue otherwise.
    private static func liquidState(_ p: Double, _ t: Double, side: Side, temperatureField: Field, name: String,
                                    _ issues: inout [CalcError]) -> SteamState? {
        do {
            let s = try SteamTable.fromPT(pressureMPa: p, temperatureC: t)
            guard s.region == .region1 else {
                let sat = s.saturationTempC.map { "（该压力饱和温度 \(String(format: "%.2f", $0)) ℃）" } ?? ""
                issues.append(.init(.unsupportedPhase, fields: [temperatureField, field(side, .pressure)],
                                    message: "\(name)在所填压力下不是单相液态水\(sat)，当前模型不支持两相或汽相"))
                return nil
            }
            return s
        } catch SteamError.atSaturationLine {
            issues.append(.init(.unsupportedPhase, fields: [temperatureField, field(side, .pressure)],
                                message: "\(name)温度恰为该压力下的饱和温度，不是确定的单相液态水状态"))
            return nil
        } catch {
            issues.append(.init(.outsideSupportedRange, fields: [temperatureField, field(side, .pressure)],
                                message: "\(name)状态超出 IF97 范围：\(error.localizedDescription)"))
            return nil
        }
    }

    /// ṁ_target = Q_source / Δ_target, with Q_source > 0 and Δ_target > 0.
    private static func solveMassFlow(_ t: inout Working, from s: Working, _ issues: inout [CalcError],
                                      _ notes: inout [HeatExchangerNote]) -> Bool {
        let tn = sideName(t.side), sn = sideName(s.side)
        guard let q = s.duty, let dh = t.specificTransfer else {
            notes.append(.init(.pending, "反算\(tn)流量需要\(sn)流量、物性及进出口温度，以及\(tn)物性及进出口温度"))
            return false
        }
        guard q > 0 else {
            issues.append(.init(.singularSolve, fields: [field(s.side, .massFlow)],
                                message: "\(sn)\(s.side == .hot ? "放热" : "吸热")功率须大于 0 才能反算\(tn)流量"))
            return false
        }
        guard dh > 0 else {
            issues.append(.init(.singularSolve, fields: [field(t.side, .inletTemperature), field(t.side, .outletTemperature)],
                                message: "\(tn)\(t.side == .hot ? "比焓降" : "比焓升")须大于 0 才能反算流量"))
            return false
        }
        let m = q / dh
        guard m.isFinite else {
            issues.append(.init(.nonFiniteResult, fields: [field(t.side, .massFlow)], message: "反算流量超出数值范围"))
            return false
        }
        t.mass = m
        t.massSource = .solved
        t.imposedDuty = q
        return true
    }

    /// Outlet from the balance; water via `SteamTable.fromPH` at the side's pressure.
    private static func solveOutlet(_ t: inout Working, from s: Working, limit: Double?, _ issues: inout [CalcError],
                                    _ notes: inout [HeatExchangerNote]) -> Bool {
        let tn = sideName(t.side), sn = sideName(s.side)
        let outletField = field(t.side, .outletTemperature)
        guard let q = s.duty, let m = t.mass, let fluid = t.fluid, let tin = t.inletT else {
            notes.append(.init(.pending, "反算\(tn)出口温度需要\(sn)流量、物性及进出口温度，以及\(tn)流量、物性及进口温度"))
            return false
        }
        guard q >= 0 else {
            issues.append(.init(.singularSolve, fields: [field(s.side, .inletTemperature), field(s.side, .outletTemperature)],
                                message: "\(sn)换热功率为负，不符合被动换热方向，无法反算\(tn)出口温度"))
            return false
        }
        guard m > 0 else {
            issues.append(.init(.singularSolve, fields: [field(t.side, .massFlow)], message: "反算出口温度需要\(tn)流量大于 0"))
            return false
        }
        let sign: Double = t.side == .cold ? 1 : -1
        var outT: Double
        var outState: SteamState?
        switch fluid {
        case let .water(p):
            guard let inlet = t.inletState else { return false }
            let target = inlet.enthalpy + sign * q / m
            guard target.isFinite else {
                issues.append(.init(.nonFiniteResult, fields: [outletField], message: "反算出口比焓超出数值范围"))
                return false
            }
            do {
                let state = try SteamTable.fromPH(pressureMPa: p, enthalpy: target)
                guard state.region == .region1 else {
                    issues.append(.init(.unsupportedPhase, fields: [outletField, field(t.side, .pressure)],
                                        message: "反算的\(tn)出口不是单相液态水，超出当前模型范围"))
                    return false
                }
                outState = state
                outT = state.temperatureC
            } catch {
                issues.append(.init(.outsideSupportedRange, fields: [outletField, field(t.side, .pressure)],
                                    message: "反算的\(tn)出口状态超出 IF97 范围：\(error.localizedDescription)"))
                return false
            }
        case let .constantCp(cp):
            outT = tin + sign * q / (m * cp)
            guard outT.isFinite, outT + 273.15 > 0 else {
                issues.append(.init(.nonFiniteResult, fields: [outletField], message: "反算出口温度超出有效范围"))
                return false
            }
        }
        if let limit, t.side == .cold ? outT > limit : outT < limit {
            issues.append(.init(.solvedOutletOutsideLimits, fields: [outletField],
                                message: t.side == .cold
                                    ? "反算的冷侧出口温度 \(String(format: "%.3f", outT)) ℃ 高于热侧进口温度，超出被动换热的温度上限"
                                    : "反算的热侧出口温度 \(String(format: "%.3f", outT)) ℃ 低于冷侧进口温度，超出被动换热的温度下限"))
            return false
        }
        t.outletT = outT
        t.outletState = outState
        t.outletSource = .solved
        t.imposedDuty = q
        return true
    }

    /// Q_max,side = ṁ [h(p, T_hi) − h(p, T_ci)] (water) or ṁ cp (T_hi − T_ci).
    private static func limitingDuty(_ w: Working, low: Double, high: Double,
                                     _ notes: inout [HeatExchangerNote]) -> Double? {
        guard let m = w.mass else { return nil }
        switch w.fluid {
        case let .constantCp(cp)?:
            return m * cp * (high - low)
        case let .water(p)?:
            // The side's own inlet state is one end of its limiting interval.
            guard let known = w.inletState else { return nil }
            let otherT = w.side == .hot ? low : high
            guard let other = try? SteamTable.fromPT(pressureMPa: p, temperatureC: otherT), other.region == .region1 else {
                notes.append(.init(.limitation,
                                   "\(sideName(w.side))在 \(String(format: "%.2f", otherT)) ℃ 下不是单相液态水，"
                                   + "无法确定最大换热量，未给出换热有效度"))
                return nil
            }
            return w.side == .hot ? m * (known.enthalpy - other.enthalpy) : m * (other.enthalpy - known.enthalpy)
        case nil:
            return nil
        }
    }

    // MARK: - Stage 2: arithmetic results

    public enum DutyBasis: String, Codable, Sendable {
        /// The solved unknown made Qh = Qc by construction.
        case imposedBalance
        /// Both sides measured and equal within the numerical closure tolerance.
        case closedBalance
        /// Hot-side heat release only (or side-specific value when the sides disagree).
        case hotSide
        case coldSide
    }

    public struct BasedValue: Codable, Sendable, Equatable {
        public let basis: DutyBasis
        public let value: Double
    }

    public struct Temperatures: Codable, Sendable, Equatable {
        /// ΔTh = T_hi − T_ho, K.
        public let hotDropK: Double?
        /// ΔTc = T_co − T_ci, K.
        public let coldRiseK: Double?
        /// ΔTmax = T_hi − T_ci, K.
        public let inletDifferenceK: Double?
        /// εh = ΔTh / ΔTmax (fraction, signed, not clamped).
        public let hotEffectiveness: Double?
        /// εc = ΔTc / ΔTmax.
        public let coldEffectiveness: Double?
        /// max(εh, εc) under adiabatic, constant-capacity-rate conditions; a qualified estimate.
        public let estimatedEffectiveness: Double?
    }

    public struct LogMeanTemperatureDifference: Codable, Sendable, Equatable {
        public let arrangement: FlowArrangement
        /// Counterflow: T_hi − T_co; parallel: T_hi − T_ci. K.
        public let terminalDifference1K: Double?
        /// Counterflow: T_ho − T_ci; parallel: T_ho − T_co. K.
        public let terminalDifference2K: Double?
        /// Only for two positive terminal differences.
        public let valueK: Double?
    }

    public struct HeatBalance: Codable, Sendable, Equatable {
        /// ΔQ = Qh − Qc, kW (signed).
        public let residualKW: Double
        /// δQ = (Qh − Qc) / Qh; requires Qh > 0.
        public let relativeDeviation: Double?
        /// ηQ = Qc / Qh; requires Qh > 0. Not the exchanger effectiveness.
        public let utilizationRatio: Double?
        public let isClosed: Bool
    }

    public struct Exergy: Codable, Sendable, Equatable {
        public let environmentTemperatureK: Double
        /// ΔEh = ṁh [(h_hi − h_ho) − T0 (s_hi − s_ho)], kW.
        public let hotDecreaseKW: Double
        /// ΔEc = ṁc [(h_co − h_ci) − T0 (s_co − s_ci)], kW.
        public let coldIncreaseKW: Double
        /// ΔEh − ΔEc, kW; equals (Qh − Qc) + T0 Sgen for any states.
        public let exergyFlowDifferenceKW: Double
        /// Sgen = ṁh (s_ho − s_hi) + ṁc (s_co − s_ci), kW/K, from independent entropy flows.
        public let entropyGenerationKWPerK: Double
        /// Whether Qh = Qc holds (imposed by the solve or closed within tolerance).
        public let balanceEstablished: Bool
        /// ED = T0 Sgen, only with an established balance and Sgen ≥ 0.
        public let destructionKW: Double?
        /// ηex = ΔEc / ΔEh, only when applicable.
        public let efficiency: Double?
    }

    public struct Result: Codable, Sendable, Equatable {
        public let resolution: Resolution
        public let arrangement: FlowArrangement
        public let temperatures: Temperatures
        public let lmtd: LogMeanTemperatureDifference
        /// Duty values with their basis: one value, or separate hot / cold values when the sides disagree.
        public let duties: [BasedValue]
        public let heatBalance: HeatBalance?
        /// min(Q_max,h, Q_max,c), kW.
        public let maximumDutyKW: Double?
        /// Side with the smaller limiting duty (the Cmin side for constant cp).
        public let limitingSide: Side?
        /// ε = Q / Q_max per duty basis (fraction); out-of-model values are omitted with a note.
        public let effectiveness: [BasedValue]
        /// UA = Q / ΔTlm, kW/K.
        public let conductanceKWPerK: [BasedValue]
        public let areaM2: Double?
        /// K = 1000 Q / (A ΔTlm), W/(m²·K).
        public let coefficientWPerM2K: [BasedValue]
        public let exergy: Exergy?
        public let issues: [HeatExchangerCalculationError]
        public let notes: [HeatExchangerNote]

        public var hot: ResolvedSide { resolution.hot }
        public var cold: ResolvedSide { resolution.cold }
        /// The single effectiveness value, when one basis applies.
        public var singleEffectiveness: BasedValue? { effectiveness.count == 1 ? effectiveness[0] : nil }
    }

    public struct Input: Codable, Sendable, Equatable {
        public var hot: StreamSide
        public var cold: StreamSide
        public var arrangement: FlowArrangement
        public var target: SolveTarget
        public var areaM2: Double?
        public var environmentTemperatureK: Double?

        public init(hot: StreamSide, cold: StreamSide, arrangement: FlowArrangement, target: SolveTarget = .none,
                    areaM2: Double? = nil, environmentTemperatureK: Double? = nil) {
            self.hot = hot
            self.cold = cold
            self.arrangement = arrangement
            self.target = target
            self.areaM2 = areaM2
            self.environmentTemperatureK = environmentTemperatureK
        }
    }

    public static func evaluate(_ input: Input) -> Result {
        evaluate(resolve(hot: input.hot, cold: input.cold, target: input.target), arrangement: input.arrangement,
                 areaM2: input.areaM2, environmentTemperatureK: input.environmentTemperatureK)
    }

    public static func evaluate(_ r: Resolution, arrangement: FlowArrangement, areaM2: Double?,
                                environmentTemperatureK: Double?) -> Result {
        var issues = r.issues
        var notes = r.notes
        let h = r.hot, c = r.cold

        var area: Double?
        if let a = areaM2 {
            if !a.isFinite {
                issues.append(.init(.nonFiniteInput, fields: [.area], message: "换热面积必须为有限数值"))
            } else if a <= 0 {
                issues.append(.init(.nonPositiveArea, fields: [.area], message: "换热面积必须大于 0"))
            } else {
                area = a
            }
        }
        var t0: Double?
        if let t = environmentTemperatureK {
            if !t.isFinite {
                issues.append(.init(.nonFiniteInput, fields: [.environmentTemperature], message: "环境基准温度必须为有限数值"))
            } else if t <= 0 {
                issues.append(.init(.nonPositiveEnvironmentTemperature, fields: [.environmentTemperature],
                                    message: "环境基准温度必须高于绝对零度"))
            } else {
                t0 = t
            }
        }

        // Temperatures
        let thi = h.inletTemperatureC, tho = h.outletTemperatureC, tci = c.inletTemperatureC, tco = c.outletTemperatureC
        let drop = zip(thi, tho).map { $0 - $1 }
        let rise = zip(tco, tci).map { $0 - $1 }
        let dtMax = zip(thi, tci).map { $0 - $1 }
        let positiveMax = dtMax.flatMap { $0 > 0 ? $0 : nil }
        let eh = zip(drop, positiveMax).map { $0 / $1 }
        let ec = zip(rise, positiveMax).map { $0 / $1 }

        // LMTD
        let (d1, d2): (Double?, Double?) = switch arrangement {
        case .counterflow: (zip(thi, tco).map { $0 - $1 }, zip(tho, tci).map { $0 - $1 })
        case .parallelFlow: (zip(thi, tci).map { $0 - $1 }, zip(tho, tco).map { $0 - $1 })
        }
        var lmtd: Double?
        if let d1, let d2 {
            if d1 > 0, d2 > 0 {
                lmtd = logMean(d1, d2)
            } else if d1 < 0 || d2 < 0 {
                notes.append(.init(.limitation, "所选流动方式下端差为 ΔT₁ = \(fmt(d1)) K、ΔT₂ = \(fmt(d2)) K，"
                                   + "出现温度交叉，对数平均温差不适用"))
            } else {
                notes.append(.init(.limitation, "端差为 0：对数平均温差的数学极限为 0，对应无限换热面积，不用于传热能力计算"))
            }
        }

        // Duties
        let qh = h.heatDutyKW, qc = c.heatDutyKW
        var duties: [BasedValue] = []
        var balance: HeatBalance?
        var closed = false
        if r.balanceImposed, let q = r.target == .hotMassFlow || r.target == .hotOutletTemperature ? qc : qh {
            duties = [.init(basis: .imposedBalance, value: q)]
        } else if let qh, let qc {
            closed = abs(qh - qc) <= balanceClosureRelativeTolerance * max(abs(qh), abs(qc))
            duties = closed ? [.init(basis: .closedBalance, value: qh)]
                : [.init(basis: .hotSide, value: qh), .init(basis: .coldSide, value: qc)]
            let positive = qh > 0
            balance = HeatBalance(residualKW: qh - qc, relativeDeviation: positive ? (qh - qc) / qh : nil,
                                  utilizationRatio: positive ? qc / qh : nil, isClosed: closed)
            if !positive { notes.append(.init(.limitation, "热侧放热功率不大于 0，未计算相对热量偏差与冷热侧热量比")) }
        } else if let qh {
            duties = [.init(basis: .hotSide, value: qh)]
        } else if let qc {
            duties = [.init(basis: .coldSide, value: qc)]
        }
        let established = r.balanceImposed || closed

        // Temperature-only estimate: both ratios in (0, 1], no crossing, and no measured disagreement.
        var estimate: Double?
        if let eh, let ec, eh > 0, ec > 0, eh <= 1, ec <= 1, (d1 ?? 0) >= 0, (d2 ?? 0) >= 0,
           !(balance != nil && !closed) {
            estimate = max(eh, ec)
        }

        // Effectiveness
        var qmax: Double?
        var limitingSide: Side?
        if let lh = h.limitingDutyKW, let lc = c.limitingDutyKW {
            if min(lh, lc) > 0 {
                qmax = min(lh, lc)
                limitingSide = lh <= lc ? .hot : .cold
            } else {
                notes.append(.init(.limitation, "最大换热量为 0（流量为 0），未计算换热有效度"))
            }
        }
        var effectiveness: [BasedValue] = []
        if let qmax {
            for d in duties {
                let e = d.value / qmax
                if e >= 0, e <= 1 + 1e-12 {
                    effectiveness.append(.init(basis: d.basis, value: e))
                } else {
                    notes.append(.init(.limitation, "按\(basisName(d.basis))计算的 Q/Qmax = \(fmt(e * 100))%，"
                                       + "超出被动换热模型 [0, 100%]，不作为换热有效度"))
                }
            }
        }

        // UA and K
        var ua: [BasedValue] = []
        var k: [BasedValue] = []
        if let lmtd {
            for d in duties {
                guard d.value > 0 else {
                    notes.append(.init(.limitation, "按\(basisName(d.basis))的换热功率不大于 0，未计算传热能力"))
                    continue
                }
                ua.append(.init(basis: d.basis, value: d.value / lmtd))
                if let area { k.append(.init(basis: d.basis, value: 1_000 * d.value / (area * lmtd))) }
            }
        }

        // Exergy (IF97 water only)
        var exergy: Exergy?
        if let t0 {
            exergy = exergyResult(h, c, t0: t0, established: established, residual: balance?.residualKW, &notes)
        }

        var numbers: [Double?] = [drop, rise, dtMax, eh, ec, estimate, d1, d2, lmtd, qmax, balance?.residualKW,
                                  balance?.relativeDeviation, balance?.utilizationRatio, exergy?.hotDecreaseKW,
                                  exergy?.coldIncreaseKW, exergy?.entropyGenerationKWPerK]
        numbers += (duties + effectiveness + ua + k).map { Optional($0.value) }
        guard numbers.allSatisfy({ $0?.isFinite ?? true }) else {
            issues.append(.init(.nonFiniteResult, fields: [], message: "计算结果超出数值范围"))
            let empty = Temperatures(hotDropK: nil, coldRiseK: nil, inletDifferenceK: nil, hotEffectiveness: nil,
                                     coldEffectiveness: nil, estimatedEffectiveness: nil)
            return Result(resolution: r, arrangement: arrangement, temperatures: empty,
                          lmtd: .init(arrangement: arrangement, terminalDifference1K: nil, terminalDifference2K: nil, valueK: nil),
                          duties: [], heatBalance: nil, maximumDutyKW: nil, limitingSide: nil, effectiveness: [],
                          conductanceKWPerK: [], areaM2: area, coefficientWPerM2K: [], exergy: nil,
                          issues: issues, notes: notes)
        }

        return Result(
            resolution: r, arrangement: arrangement,
            temperatures: Temperatures(hotDropK: drop, coldRiseK: rise, inletDifferenceK: dtMax, hotEffectiveness: eh,
                                       coldEffectiveness: ec, estimatedEffectiveness: estimate),
            lmtd: LogMeanTemperatureDifference(arrangement: arrangement, terminalDifference1K: d1,
                                               terminalDifference2K: d2, valueK: lmtd),
            duties: duties, heatBalance: balance, maximumDutyKW: qmax, limitingSide: limitingSide,
            effectiveness: effectiveness, conductanceKWPerK: ua, areaM2: area, coefficientWPerM2K: k,
            exergy: exergy, issues: issues, notes: notes)
    }

    /// Stable log mean of two positive differences: b·x / log1p(x) with x = (a − b)/b; equal → a.
    public static func logMean(_ a: Double, _ b: Double) -> Double {
        if a == b { return a }
        let x = (a - b) / b
        return b * x / log1p(x)
    }

    private static func exergyResult(_ h: ResolvedSide, _ c: ResolvedSide, t0: Double, established: Bool,
                                     residual: Double?, _ notes: inout [HeatExchangerNote]) -> Exergy? {
        guard case .water? = h.fluid, case .water? = c.fluid else {
            if h.fluid != nil, c.fluid != nil {
                notes.append(.init(.limitation, "自定义比热介质未建立熵模型，未计算㶲"))
            }
            return nil
        }
        guard let hi = h.inletState, let ho = h.outletState, let mh = h.massFlowKgPerS,
              let ci = c.inletState, let co = c.outletState, let mc = c.massFlowKgPerS else {
            notes.append(.init(.pending, "㶲分析需要两侧完整的液态水进出口状态与流量"))
            return nil
        }
        let dEh = mh * ExergyAnalyzer.specificExergyDecrease(from: hi, to: ho, environmentTemperatureK: t0)
        let dEc = -mc * ExergyAnalyzer.specificExergyDecrease(from: ci, to: co, environmentTemperatureK: t0)
        let sh = ThermalBalance.entropyChangeKWPerK(massFlowKgPerS: mh, from: hi, to: ho)
        let sc = ThermalBalance.entropyChangeKWPerK(massFlowKgPerS: mc, from: ci, to: co)
        let sgen = sh + sc
        var destruction: Double?
        var efficiency: Double?
        if !established {
            notes.append(.init(.limitation, "两侧热量未闭合（ΔQ = \(fmt(residual ?? 0)) kW），"
                               + "㶲流差包含热量差，不作为换热不可逆㶲损"))
        } else if sgen < -balanceClosureRelativeTolerance * (abs(sh) + abs(sc)) {
            notes.append(.init(.limitation, "熵产为负，与绝热换热模型不符，未给出㶲损"))
        } else {
            destruction = t0 * sgen
            let minT = min(hi.temperatureC, ho.temperatureC, ci.temperatureC, co.temperatureC) + 273.15
            if dEh > 0, dEc > 0, minT >= t0 {
                efficiency = dEc / dEh
            } else {
                notes.append(.init(.limitation, "流股温度跨越环境基准温度或㶲变化非正，㶲效率定义不适用"))
            }
        }
        return Exergy(environmentTemperatureK: t0, hotDecreaseKW: dEh, coldIncreaseKW: dEc,
                      exergyFlowDifferenceKW: dEh - dEc, entropyGenerationKWPerK: sgen,
                      balanceEstablished: established, destructionKW: destruction, efficiency: efficiency)
    }

    private static func basisName(_ b: DutyBasis) -> String {
        switch b {
        case .imposedBalance: "热平衡反算功率"
        case .closedBalance: "换热功率"
        case .hotSide: "热侧放热功率"
        case .coldSide: "冷侧吸热功率"
        }
    }

    private static func fmt(_ v: Double) -> String { String(format: "%.3f", v) }
}

private func zip(_ a: Double?, _ b: Double?) -> (Double, Double)? {
    guard let a, let b else { return nil }
    return (a, b)
}
