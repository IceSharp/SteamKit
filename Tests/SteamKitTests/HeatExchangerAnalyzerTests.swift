import Testing
import Foundation
@testable import SteamKit

extension Tag {
    @Tag static var heatExchanger: Self
}

/// R7 two-stream sensible heat exchanger. Constant-cp expectations are hand arithmetic (spec 22.1 / 22.2);
/// IF97 expectations are iapws 1.5.5 literals (`IAPWS97(P=…, T=…)`, `IAPWS97(P=…, h=…)`), not SteamKit output.
@Suite("R7 换热器计算", .tags(.heatExchanger, .analysis, .regression))
struct HeatExchangerAnalyzerTests {
    typealias HX = HeatExchangerAnalyzer

    /// iapws 1.5.5 references. Hot 1.0 MPa 150 → 90 ℃, cold 0.6 MPa 40 → 120 ℃, hot 100 t/h, T0 = 298.15 K.
    enum IAPWS {
        static let hhi = 632.574919593967, hho = 377.68793445016644
        static let hci = 168.06625116677463, hco = 504.06662132374146
        static let shi = 1.8413662890320088, sho = 1.1919866081209278
        static let sci = 0.5721996726656423, sco = 1.5274501839603891
        static let qh = 7080.194031772238
        static let mcKgPerS = 21.071982832830322
        static let effectiveness = 0.7237304623544418
        static let lmtd = 39.15230377942435
        static let ua = 180.83722663321493
        static let dEh = 1702.0675911156052, dEc = 1078.7260106495041
        static let sgen = 2.090697905303042, destruction = 623.3415804661018, etaEx = 0.6337738972765838
        /// Measured cold flow 80 t/h instead of the balanced flow.
        static let qc80 = 7466.67489237704, residual80 = -386.4808606048018, utilization80 = 1.0545861962074028
        /// Chain: HX1 cold 50 t/h → hot outlet; HX2 hot → 60 ℃, cold cp 3.5, 20 ℃, 80 t/h.
        static let chainQ1 = 4666.671807735651, chainHho1 = 464.57473451548356, chainTho1 = 110.61201007864389
        static let chainSho1 = 1.4246951037668643, chainQ2 = 5905.482082197768, chainTco2 = 95.92762677111416
    }

    private func close(_ a: Double?, _ e: Double, _ rel: Double = 1e-9, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let a else { Issue.record("nil, expected \(e)", sourceLocation: sourceLocation); return }
        #expect(abs(a - e) <= max(1e-12, abs(e) * rel), "actual=\(a), expected=\(e)", sourceLocation: sourceLocation)
    }

    private func cp(_ cp: Double?, _ tin: Double?, _ tout: Double?, _ th: Double?) -> HX.StreamSide {
        .init(fluid: cp.map { .constantCp(specificHeatKJPerKgK: $0) }, inletTemperatureC: tin, outletTemperatureC: tout,
              massFlowKgPerS: th.map { $0 / 3.6 })
    }

    private func water(_ p: Double?, _ tin: Double?, _ tout: Double?, _ th: Double?) -> HX.StreamSide {
        .init(fluid: p.map { .water(pressureMPa: $0) }, inletTemperatureC: tin, outletTemperatureC: tout,
              massFlowKgPerS: th.map { $0 / 3.6 })
    }

    private func run(_ hot: HX.StreamSide, _ cold: HX.StreamSide, _ arrangement: HX.FlowArrangement = .counterflow,
                     target: HX.SolveTarget = .none, area: Double? = nil, t0: Double? = nil) -> HX.Result {
        HX.evaluate(.init(hot: hot, cold: cold, arrangement: arrangement, target: target, areaM2: area,
                          environmentTemperatureK: t0))
    }

    // MARK: Temperatures and LMTD

    /// R7-01, R7-02
    @Test func fourTemperaturesOnly() {
        let r = run(cp(nil, 100, 60, nil), cp(nil, 30, 70, nil))
        #expect(r.issues.isEmpty)
        #expect(r.temperatures.hotDropK == 40 && r.temperatures.coldRiseK == 40 && r.temperatures.inletDifferenceK == 70)
        close(r.temperatures.hotEffectiveness, 40.0 / 70)
        close(r.temperatures.coldEffectiveness, 40.0 / 70)
        close(r.temperatures.estimatedEffectiveness, 40.0 / 70)
        #expect(r.lmtd.valueK == 30 && r.duties.isEmpty && r.effectiveness.isEmpty && r.exergy == nil)

        // Partial: one outlet only still gives that side's ratio.
        let partial = run(cp(nil, 120, nil, nil), cp(nil, 40, 100, nil))
        close(partial.temperatures.coldEffectiveness, 0.75)
        #expect(partial.temperatures.hotEffectiveness == nil && partial.lmtd.valueK == nil)
    }

    /// R7-03, R7-05, R7-16 (spec 22.1)
    @Test func balancedConstantCpCounterflow() {
        let r = run(cp(4.2, 100, 60, 100), cp(4.2, 30, 70, 100), area: 200)
        #expect(r.issues.isEmpty)
        close(r.hot.heatDutyKW, 4666.666666666667)
        close(r.cold.heatDutyKW, 4666.666666666667)
        #expect(r.duties.map(\.basis) == [.closedBalance])
        close(r.maximumDutyKW, 8166.666666666667)
        close(r.singleEffectiveness?.value, 0.5714285714285714)
        close(r.heatBalance?.utilizationRatio, 1)
        #expect(r.heatBalance?.isClosed == true)
        #expect(r.lmtd.terminalDifference1K == 30 && r.lmtd.terminalDifference2K == 30 && r.lmtd.valueK == 30)
        close(r.conductanceKWPerK.first?.value, 155.55555555555556)
        close(r.coefficientWPerM2K.first?.value, 777.7777777777778)
    }

    /// R7-04, R7-08 (spec 22.2): Cmin on the cold side; T_co > T_ho is valid in counterflow.
    @Test func unequalCapacityRates() {
        let r = run(cp(4.2, 120, 80, 150), cp(4.2, 40, 100, 100))
        #expect(r.issues.isEmpty)
        close(r.hot.heatCapacityRateKWPerK, 175)
        close(r.cold.heatCapacityRateKWPerK, 116.66666666666667)
        #expect(r.limitingSide == .cold)
        close(r.maximumDutyKW, 9333.333333333334)
        close(r.hot.heatDutyKW, 7000)
        close(r.cold.heatDutyKW, 7000)
        close(r.singleEffectiveness?.value, 0.75)
        close(r.temperatures.hotEffectiveness, 0.5)
        close(r.temperatures.coldEffectiveness, 0.75)
        #expect(r.lmtd.terminalDifference1K == 20 && r.lmtd.terminalDifference2K == 40)
        close(r.lmtd.valueK, 20 / log(2.0))
    }

    /// R7-06, R7-09
    @Test func arrangementsAndCrossing() {
        let parallel = run(cp(nil, 100, 60, nil), cp(nil, 30, 50, nil), .parallelFlow)
        #expect(parallel.lmtd.terminalDifference1K == 70 && parallel.lmtd.terminalDifference2K == 10)
        close(parallel.lmtd.valueK, 60 / log(7.0))

        // T_co > T_ho is a crossing in parallel flow: no LMTD, temperatures kept.
        let crossing = run(cp(nil, 120, 80, nil), cp(nil, 40, 100, nil), .parallelFlow)
        #expect(crossing.lmtd.terminalDifference2K == -20 && crossing.lmtd.valueK == nil)
        #expect(crossing.notes.contains { $0.message.contains("温度交叉") })
        #expect(crossing.temperatures.estimatedEffectiveness == nil)
        close(crossing.temperatures.coldEffectiveness, 0.75)

        let zero = run(cp(nil, 100, 60, nil), cp(nil, 60, 100, nil))
        #expect(zero.lmtd.valueK == nil && zero.notes.contains { $0.message.contains("端差为 0") })
    }

    /// R7-07
    @Test(arguments: [1e-15, 1e-12, 1e-9, 1e-6, 1e-3])
    func stableLogMean(epsilon: Double) {
        #expect(HX.logMean(30, 30) == 30)
        let b = 30 * (1 + epsilon)
        let mean = HX.logMean(30, b)
        // ΔTlm → arithmetic mean − (Δ²)/(12 mean) as the differences approach each other.
        let arithmetic = (30 + b) / 2
        #expect(abs(mean - arithmetic) <= arithmetic * max(epsilon * epsilon, 1e-15))
        close(HX.logMean(50, 30), 20 / log(50.0 / 30.0), 1e-14)
    }

    // MARK: Duties and balance

    /// R7-10, R7-11
    @Test func independentDutiesAndImbalance() throws {
        let hotOnly = run(water(1.0, 150, 90, 100), water(0.6, 40, 120, nil))
        close(hotOnly.hot.heatDutyKW, IAPWS.qh, 1e-8)
        #expect(hotOnly.cold.heatDutyKW == nil && hotOnly.duties.map(\.basis) == [.hotSide] && hotOnly.heatBalance == nil)

        let measured = run(water(1.0, 150, 90, 100), water(0.6, 40, 120, 80), t0: 298.15)
        close(measured.cold.heatDutyKW, IAPWS.qc80, 1e-8)
        close(measured.heatBalance?.residualKW, IAPWS.residual80, 1e-6)
        close(measured.heatBalance?.utilizationRatio, IAPWS.utilization80, 1e-8)
        #expect(measured.heatBalance?.isClosed == false)
        #expect(measured.duties.map(\.basis) == [.hotSide, .coldSide])
        #expect(measured.singleEffectiveness == nil)
        // R7-18: no unqualified destruction or efficiency from an unclosed balance.
        let exergy = measured.exergy
        #expect(exergy != nil && exergy?.balanceEstablished == false && exergy?.destructionKW == nil && exergy?.efficiency == nil)
        #expect(measured.notes.contains { $0.message.contains("热量未闭合") })
    }

    /// R7-12, R7-15, R7-19
    @Test func solveColdFlowIF97WithExergy() throws {
        let r = run(water(1.0, 150, 90, 100), water(0.6, 40, 120, 999), target: .coldMassFlow, t0: 298.15)
        #expect(r.issues.isEmpty)
        close(r.hot.inletState?.enthalpy, IAPWS.hhi, 1e-8)
        close(r.cold.outletState?.enthalpy, IAPWS.hco, 1e-8)
        close(r.cold.massFlowKgPerS, IAPWS.mcKgPerS, 1e-8)
        #expect(r.cold.massFlowSource == .solved && r.hot.massFlowSource == .measured)
        #expect(r.resolution.balanceImposed && r.heatBalance == nil)
        #expect(r.duties.map(\.basis) == [.imposedBalance])
        close(r.singleEffectiveness?.value, IAPWS.effectiveness, 1e-8)
        close(r.lmtd.valueK, IAPWS.lmtd, 1e-12)
        close(r.conductanceKWPerK.first?.value, IAPWS.ua, 1e-8)
        #expect(r.conductanceKWPerK.first?.basis == .imposedBalance)

        let e = try #require(r.exergy)
        close(e.hotDecreaseKW, IAPWS.dEh, 1e-7)
        close(e.coldIncreaseKW, IAPWS.dEc, 1e-7)
        close(e.entropyGenerationKWPerK, IAPWS.sgen, 1e-7)
        close(e.destructionKW, IAPWS.destruction, 1e-7)
        close(e.efficiency, IAPWS.etaEx, 1e-7)
        // Independent entropy balance agrees with the exergy-flow difference under Qh = Qc.
        close(e.destructionKW, e.exergyFlowDifferenceKW, 1e-9)
    }

    @Test func solveHotFlowConstantCp() {
        let r = run(cp(4.2, 100, 60, nil), cp(4.2, 30, 70, 100), target: .hotMassFlow)
        close(r.hot.massFlowKgPerS, 100 / 3.6)
        #expect(r.hot.massFlowSource == .solved && r.heatBalance == nil)
        // Spec 22.3: the cold flow is solved back to 100 t/h.
        let cold = run(cp(4.2, 100, 60, 100), cp(4.2, 30, 70, nil), target: .coldMassFlow)
        close(cold.cold.massFlowKgPerS.map { $0 * 3.6 }, 100)
    }

    /// R7-13, R7-14
    @Test func solveOutletTemperatures() throws {
        let r = run(water(1.0, 150, 90, 100), water(0.6, 40, nil, IAPWS.mcKgPerS * 3.6), target: .coldOutletTemperature)
        #expect(r.issues.isEmpty)
        let out = try #require(r.cold.outletState)
        #expect(out.region == .region1 && out.pressureMPa == 0.6 && r.cold.outletSource == .solved)
        close(out.temperatureC, 120, 1e-7)
        let requested = IAPWS.hci + IAPWS.qh / IAPWS.mcKgPerS
        close(out.enthalpy, requested, 1e-8)
        close(r.cold.massFlowKgPerS.map { $0 * (out.enthalpy - (r.cold.inletState?.enthalpy ?? 0)) }, IAPWS.qh, 1e-7)

        let hot = run(cp(4.2, 100, nil, 100), cp(4.2, 30, 70, 100), target: .hotOutletTemperature)
        close(hot.hot.outletTemperatureC, 60)
        #expect(hot.hot.outletSource == .solved)

        // The solved outlet must stay within the inlet limit.
        let tooHot = run(cp(4.2, 100, 20, 100), cp(4.2, 30, nil, 10), target: .coldOutletTemperature)
        #expect(tooHot.issues.map(\.code) == [.solvedOutletOutsideLimits] && tooHot.cold.outletTemperatureC == nil)
        // Into the two-phase region at the cold pressure: unsupported, not fabricated.
        let boiling = run(water(1.0, 150, 90, 100), water(0.1, 40, nil, 5), target: .coldOutletTemperature)
        #expect(boiling.issues.contains { $0.code == .unsupportedPhase } && boiling.cold.outletState == nil)
    }

    @Test func solverNeedsInputsAndValidDenominators() {
        let missing = run(cp(4.2, 100, 60, nil), cp(4.2, 30, 70, nil), target: .coldMassFlow)
        #expect(missing.issues.isEmpty && missing.notes.contains { $0.kind == .pending })
        #expect(missing.cold.massFlowKgPerS == nil && missing.temperatures.hotDropK == 40)
        let flat = run(cp(4.2, 100, 60, 100), cp(4.2, 30, 30, nil), target: .coldMassFlow)
        #expect(flat.issues.map(\.code) == [.singularSolve])
    }

    // MARK: Validation

    /// R7-17, R7-20
    @Test func optionalInputsStayIndependent() {
        let base = run(cp(4.2, 100, 60, 100), cp(4.2, 30, 70, 100), area: -5)
        #expect(base.issues.map(\.code) == [.nonPositiveArea])
        close(base.conductanceKWPerK.first?.value, 155.55555555555556)
        #expect(base.coefficientWPerM2K.isEmpty && base.singleEffectiveness != nil)

        let a = run(water(1.0, 150, 90, 100), water(0.6, 40, 120, nil), target: .coldMassFlow, area: 50, t0: 298.15)
        let b = run(water(1.0, 150, 90, 100), water(0.6, 40, 120, nil), target: .coldMassFlow, area: 50, t0: 310.15)
        #expect(a.resolution == b.resolution && a.duties == b.duties && a.effectiveness == b.effectiveness)
        #expect(a.lmtd == b.lmtd && a.conductanceKWPerK == b.conductanceKWPerK && a.coefficientWPerM2K == b.coefficientWPerM2K)
        #expect(a.exergy?.destructionKW != b.exergy?.destructionKW)
    }

    /// R7-21
    @Test func missingZeroInvalidAndOverflow() {
        let zero = run(cp(4.2, 100, 60, 100), cp(4.2, 30, 70, 0))
        #expect(zero.cold.heatDutyKW == 0 && zero.issues.isEmpty)
        #expect(zero.maximumDutyKW == nil && zero.notes.contains { $0.message.contains("最大换热量为 0") })

        let invalid = run(cp(-1, .nan, 60, -3), cp(4.2, 30, 70, 100))
        #expect(Set(invalid.issues.map(\.code)) == [.nonPositiveSpecificHeat, .nonFiniteInput, .negativeMassFlow])
        close(invalid.temperatures.coldRiseK, 40)
        #expect(invalid.temperatures.hotDropK == nil)

        let swapped = run(cp(nil, 30, 20, nil), cp(nil, 40, 50, nil))
        #expect(swapped.issues.map(\.code) == [.nonPositiveInletDifference])
        #expect(swapped.temperatures.hotEffectiveness == nil && swapped.temperatures.hotDropK == 10)

        let vapor = run(water(0.101325, 150, 90, 100), water(0.6, 40, 120, 50))
        #expect(vapor.issues.contains { $0.code == .unsupportedPhase && $0.fields.contains(.hotInletTemperature) })
        #expect(vapor.temperatures.hotDropK == 60, "temperature-only results survive a failed property state")

        let overflow = run(cp(1e300, 100, 60, 1e300), cp(4.2, 30, 70, 100))
        #expect(overflow.issues.contains { $0.code == .nonFiniteResult })
        #expect(overflow.duties.isEmpty)
    }

    // MARK: Chaining

    /// Spec 26.3: a resolved outlet stream feeds the next exchanger with no re-entry or rounding.
    @Test func outletStreamChainsIntoNextExchanger() throws {
        let source = try SteamStream(state: SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 150),
                                     massFlow: 100, unit: .tPerHour)
        let hx1 = HX.evaluate(.init(hot: .init(inlet: source), cold: water(0.6, 40, 120, 50), arrangement: .counterflow,
                                    target: .hotOutletTemperature))
        #expect(hx1.issues.isEmpty)
        let link = try #require(hx1.hot.outletStream)
        close(hx1.hot.heatDutyKW, IAPWS.chainQ1, 1e-8)
        close(link.state.enthalpy, IAPWS.chainHho1, 1e-8)
        close(link.state.temperatureC, IAPWS.chainTho1, 1e-7)
        close(link.state.entropy, IAPWS.chainSho1, 1e-7)
        #expect(link.massFlowKgPerS == source.massFlowKgPerS && link.state.pressureMPa == source.state.pressureMPa)
        close(source.enthalpyFlowKW - link.enthalpyFlowKW, hx1.cold.heatDutyKW ?? .nan, 1e-6)

        let coldStream = try ConstantCpStream(temperatureC: 20, specificHeatKJPerKgK: 3.5, massFlowKgPerS: 80 / 3.6)
        let hx2 = HX.evaluate(.init(hot: .init(inlet: link, outletTemperatureC: 60), cold: .init(inlet: coldStream),
                                    arrangement: .counterflow, target: .coldOutletTemperature))
        #expect(hx2.issues.isEmpty)
        // Boundary continuity: the second inlet is the first outlet, bit for bit.
        #expect(hx2.hot.inletState == link.state && hx2.hot.massFlowKgPerS == link.massFlowKgPerS)
        close(hx2.hot.heatDutyKW, IAPWS.chainQ2, 1e-7)
        close(hx2.cold.outletTemperatureC, IAPWS.chainTco2, 1e-7)
        let out = try #require(hx2.cold.outletConstantCpStream)
        close(out.heatCapacityRateKWPerK * (out.temperatureC - coldStream.temperatureC), hx2.hot.heatDutyKW ?? .nan, 1e-12)
    }

    @Test func mismatchedStateEndpointIsRejected() throws {
        let s = try SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 150)
        let side = HX.StreamSide(fluid: .water(pressureMPa: 2.0), inlet: .state(s), outlet: nil, massFlowKgPerS: 1)
        let r = HX.resolve(hot: side, cold: cp(4.2, 30, 70, 100), target: .none)
        #expect(r.issues.map(\.code) == [.inconsistentState] && r.hot.inletState == nil)
    }
}

@Suite("SteamStream 流股", .tags(.heatExchanger))
struct SteamStreamTests {
    @Test func normalizationAndDerivedFlows() throws {
        let state = try SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 150)
        let s = try SteamStream(state: state, massFlow: 36, unit: .tPerHour)
        #expect(s.massFlowKgPerS == 10 && s.state == state)
        #expect(abs(s.massFlow(in: .tPerHour) - 36) <= 1e-12)
        // iapws 1.5.5: h(1 MPa, 150 ℃) = 632.574919593967, s = 1.8413662890320088.
        #expect(abs(s.enthalpyFlowKW - 6325.74919593967) <= 1e-5)
        #expect(abs(s.entropyFlowKWPerK - 18.413662890320088) <= 1e-7)
        let ex = try s.exergyFlowKW(environment: .standard)
        #expect(abs(ex - 10 * (try ExergyAnalyzer.specificExergy(of: state, environment: .standard))) <= 1e-9)

        #expect(try SteamStream(state: state, massFlowKgPerS: 0).massFlowKgPerS == 0)
        #expect(throws: SteamError.self) { try SteamStream(state: state, massFlowKgPerS: -1) }
        #expect(throws: SteamError.self) { try SteamStream(state: state, massFlowKgPerS: .nan) }
        #expect(throws: SteamError.self) { try ConstantCpStream(temperatureC: 20, specificHeatKJPerKgK: 0, massFlowKgPerS: 1) }
    }

    @Test func exergyDecreaseCancelsDeadState() throws {
        let a = try SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 150)
        let b = try SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 90)
        let env = ExergyAnalyzer.EnvironmentState.standard
        let viaDeadState = try ExergyAnalyzer.specificExergy(of: a, environment: env)
            - ExergyAnalyzer.specificExergy(of: b, environment: env)
        let direct = ExergyAnalyzer.specificExergyDecrease(from: a, to: b, environmentTemperatureK: env.temperatureK)
        #expect(abs(direct - viaDeadState) <= 1e-10)
    }
}
