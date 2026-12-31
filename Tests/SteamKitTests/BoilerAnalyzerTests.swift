import Testing
import Foundation
@testable import SteamKit

// Tests for the production `SteamKit.BoilerAnalyzer`. This file declares no boiler types of its own:
// the duplicate implementation formerly here was removed (its q4 relation was reviewed and promoted
// to `BoilerHeatLoss.swift`; the rest is recorded in Validation/boiler-efficiency.md).
//
// Expected values are independent of the code under test:
// - legacy and q4 values: hand arithmetic written as literals;
// - combustion balance and q2/q3: a separate Python reference using a different solution method
//   (bisection on the air amount + fixed-point CO) and NIST-JANAF H − H°(298.15 K) table values at
//   400 K, not the NASA polynomials used in production;
// - gas enthalpies: NIST-JANAF tables C-095, C-093, O-034, N-023, Ar-001, O-029, H-064.
private typealias Boiler = SteamKit.BoilerAnalyzer

@Suite("R5 锅炉效率（反平衡法）", .tags(.analysis, .boiler, .regression))
struct BoilerAnalyzerTests {
    private func close(_ actual: Double?, _ expected: Double, relative: Double = 1e-10, absolute: Double = 1e-12,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        guard let actual else {
            Issue.record("actual=nil, expected=\(expected)", sourceLocation: sourceLocation)
            return
        }
        #expect(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * relative),
                "actual=\(actual), expected=\(expected)", sourceLocation: sourceLocation)
    }

    private func expectError(_ code: BoilerCalculationError.Code, _ fields: [BoilerCalculationError.Field]? = nil,
                             sourceLocation: SourceLocation = #_sourceLocation, _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch let error as BoilerCalculationError {
            #expect(error.code == code, "got \(error.code)", sourceLocation: sourceLocation)
            if let fields { #expect(error.fields == fields, "got \(error.fields)", sourceLocation: sourceLocation) }
        } catch {
            Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
        }
    }

    private func direct(_ q2: Double?, _ q3: Double?, _ q4: Double?, _ q5: Double?, _ q6: Double?)
        -> [Boiler.HeatLoss: Boiler.LossValue] {
        var values: [Boiler.HeatLoss: Boiler.LossValue] = [:]
        for (loss, value) in zip(Boiler.HeatLoss.allCases, [q2, q3, q4, q5, q6]) {
            if let value { values[loss] = .init(percent: value, source: .direct) }
        }
        return values
    }

    // MARK: Legacy API (unchanged behaviour)

    @Test func legacyFiveLossEfficiency() throws {
        let input = Boiler.HeatLossInput(q2FlueGasLossPercent: 5.20, q3ChemicalLossPercent: 0.05,
                                         q4MechanicalLossPercent: 0.80, q5RadiationLossPercent: 0.35,
                                         q6AshPhysicalLossPercent: 0.15)
        let result = try Boiler.calculateEfficiency(from: input)
        close(result.totalLossPercent, 6.55, relative: 1e-12)
        close(result.efficiencyPercent, 93.45, relative: 1e-12)
        close(result.efficiency, 0.9345, relative: 1e-12)
        #expect(result.losses == input)
    }

    @Test func legacyRejectsInvalidLosses() {
        let cases: [Boiler.HeatLossInput] = [
            .init(q2FlueGasLossPercent: -0.1, q3ChemicalLossPercent: 0, q4MechanicalLossPercent: 0,
                  q5RadiationLossPercent: 0, q6AshPhysicalLossPercent: 0),
            .init(q2FlueGasLossPercent: .nan, q3ChemicalLossPercent: 0, q4MechanicalLossPercent: 0,
                  q5RadiationLossPercent: 0, q6AshPhysicalLossPercent: 0),
            .init(q2FlueGasLossPercent: .infinity, q3ChemicalLossPercent: 0, q4MechanicalLossPercent: 0,
                  q5RadiationLossPercent: 0, q6AshPhysicalLossPercent: 0),
            .init(q2FlueGasLossPercent: 60, q3ChemicalLossPercent: 40, q4MechanicalLossPercent: 0,
                  q5RadiationLossPercent: 0, q6AshPhysicalLossPercent: 0),
        ]
        for input in cases {
            #expect(throws: SteamError.self) { try Boiler.calculateEfficiency(from: input) }
        }
    }

    @Test func legacyEstimatorsKeepTheirFormulas() throws {
        // 0.65 × (140 − 20) / (18.5 × (21 − 4) / 21) = 1638 / 314.5
        close(try Boiler.estimateQ2FlueGasLossPercent(flueGasTempC: 140, flueGasO2Percent: 4), 1638.0 / 314.5)
        // Δt = 10 ℃ → Δq2 = 0.6; η = 0.924; Δb = 300 × (0.93/0.924 − 1) = 300 × 0.006 / 0.924
        let impact = try Boiler.estimateFlueGasTempImpact(actualFlueGasTempC: 130, designFlueGasTempC: 120)
        close(impact.q2LossDeltaPercent, 0.6)
        close(impact.efficiencyDeltaPercent, -0.6)
        close(impact.coalRateDeltaGPerKWh, 300.0 * 0.006 / 0.924, relative: 1e-9)
    }

    // MARK: Reverse balance with explicit values

    @Test func knownFiveLossEfficiency() throws {
        let r = try Boiler.reverseBalance(direct(5.20, 0.05, 0.80, 0.35, 0.15))
        #expect(r.isComplete && r.missing.isEmpty)
        close(r.totalLossPercent, 6.55, relative: 1e-12)
        close(r.efficiencyPercent, 93.45, relative: 1e-12)
        close(r.efficiency, 0.9345, relative: 1e-12)
        #expect(r.values[.q2]?.source == .direct)
    }

    @Test func explicitZeroIsAValue() throws {
        let r = try Boiler.reverseBalance(direct(5.0, 0, 0, 0, 0))
        #expect(r.isComplete)
        close(r.efficiencyPercent, 95.0)
    }

    @Test func missingIsNotZero() throws {
        let missing = try Boiler.reverseBalance(direct(5.20, nil, 0.80, 0.35, 0.15))
        #expect(!missing.isComplete)
        #expect(missing.missing == [.q3])
        #expect(missing.totalLossPercent == nil && missing.efficiencyPercent == nil && missing.efficiency == nil)
        close(missing.knownLossSubtotalPercent, 6.50, relative: 1e-12)

        let zero = try Boiler.reverseBalance(direct(5.20, 0, 0.80, 0.35, 0.15))
        #expect(zero.isComplete)
        close(zero.efficiencyPercent, 93.50, relative: 1e-12)
    }

    @Test func partialResultWithSingleCalculatedLoss() throws {
        let r = try Boiler.reverseBalance([.q4: .init(percent: 1.2, source: .calculated)])
        #expect(r.missing == [.q2, .q3, .q5, .q6])
        close(r.knownLossSubtotalPercent, 1.2)
        #expect(r.efficiencyPercent == nil)
        #expect(try Boiler.reverseBalance([:]).knownLossSubtotalPercent == 0)
    }

    @Test func invalidLossesAreRejected() {
        expectError(.negativeHeatLoss, [.q3]) { _ = try Boiler.reverseBalance(direct(5, -0.01, 0, 0, 0)) }
        expectError(.nonFiniteInput, [.q5]) { _ = try Boiler.reverseBalance(direct(5, 0, 0, .nan, 0)) }
        expectError(.nonFiniteInput, [.q6]) { _ = try Boiler.reverseBalance(direct(5, 0, 0, 0, .infinity)) }
        expectError(.heatLossOutOfRange, [.q2]) { _ = try Boiler.reverseBalance(direct(100, 0, 0, 0, 0)) }
        expectError(.totalLossNotBelow100, [.q2, .q4]) { _ = try Boiler.reverseBalance(direct(60, nil, 40, nil, nil)) }
        expectError(.totalLossNotBelow100) { _ = try Boiler.reverseBalance(direct(50, 20, 20, 5, 5)) }
    }

    // MARK: q4

    @Test func q4ArithmeticReference() throws {
        // 33727 × 25 / 21000 × (0.9 × 2.5/97.5 + 0.1 × 5/95)
        let r = try Boiler.solidIncompleteCombustionLoss(.init(lowerHeatingValueKJPerKg: 21_000, ashPercent: 25,
                                                               flyAshSharePercent: 90, flyAshCarbonPercent: 2.5,
                                                               bottomAshCarbonPercent: 5))
        close(r.q4Percent, 1.1378879892037788)
        close(r.bottomAshSharePercent, 10, relative: 1e-12)
        close(r.flyAshContributionPercent + r.bottomAshContributionPercent, r.q4Percent, relative: 1e-15)
        close(r.flyAshContributionPercent, 33_727.0 * 25 / 21_000 * 0.9 * 2.5 / 97.5)
        close(r.unburnedCarbonPercentOfFuel, 25 * (0.9 * 2.5 / 97.5 + 0.1 * 5 / 95))
    }

    @Test func q4DemonstrationFuel() throws {
        let r = try Boiler.solidIncompleteCombustionLoss(.init(lowerHeatingValueKJPerKg: 21_500, ashPercent: 22,
                                                               flyAshSharePercent: 90, flyAshCarbonPercent: 2.5,
                                                               bottomAshCarbonPercent: 5))
        close(r.q4Percent, 0.9780544204877131)
        close(r.flyAshContributionPercent, 0.7964157423971377)
        close(r.bottomAshContributionPercent, 0.1816386780905752)
        close(r.unburnedCarbonPercentOfFuel, 0.6234817813765182)
        // Round trip used when q4 is supplied directly and q2/q3 need the unburned carbon.
        close(try Boiler.unburnedCarbonPercentOfFuel(q4Percent: 0.9780544204877131, lowerHeatingValueKJPerKg: 21_500),
              0.6234817813765182)
    }

    @Test func q4ZeroCarbonAndZeroShareStreams() throws {
        let zero = try Boiler.solidIncompleteCombustionLoss(.init(lowerHeatingValueKJPerKg: 20_000, ashPercent: 30,
                                                                  flyAshSharePercent: 85, flyAshCarbonPercent: 0,
                                                                  bottomAshCarbonPercent: 0))
        #expect(zero.q4Percent == 0)
        // 100 % fly ash: no bottom-ash carbon needed.
        let flyOnly = try Boiler.solidIncompleteCombustionLoss(.init(lowerHeatingValueKJPerKg: 20_000, ashPercent: 20,
                                                                     flyAshSharePercent: 100, flyAshCarbonPercent: 4,
                                                                     bottomAshCarbonPercent: nil))
        close(flyOnly.q4Percent, 33_727.0 * 20 / 20_000 * 4 / 96)
        #expect(flyOnly.bottomAshContributionPercent == 0)
        let bottomOnly = try Boiler.solidIncompleteCombustionLoss(.init(lowerHeatingValueKJPerKg: 20_000, ashPercent: 20,
                                                                        flyAshSharePercent: 0, flyAshCarbonPercent: nil,
                                                                        bottomAshCarbonPercent: 4))
        close(bottomOnly.q4Percent, flyOnly.q4Percent, relative: 1e-14)
    }

    @Test func q4Validation() {
        func q4(_ q: Double = 21_000, ash: Double = 25, share: Double = 90, fly: Double? = 2.5, bottom: Double? = 5) throws {
            _ = try Boiler.solidIncompleteCombustionLoss(.init(lowerHeatingValueKJPerKg: q, ashPercent: ash,
                                                               flyAshSharePercent: share, flyAshCarbonPercent: fly,
                                                               bottomAshCarbonPercent: bottom))
        }
        expectError(.missingAshCarbon, [.bottomAshCarbon]) { try q4(bottom: nil) }
        expectError(.missingAshCarbon, [.flyAshCarbon]) { try q4(fly: nil) }
        expectError(.carbonContentOutOfRange, [.flyAshCarbon]) { try q4(fly: 100) }
        expectError(.carbonContentOutOfRange, [.bottomAshCarbon]) { try q4(bottom: -1) }
        expectError(.nonPositiveHeatingValue, [.lowerHeatingValue]) { try q4(0) }
        expectError(.nonFiniteInput, [.lowerHeatingValue]) { try q4(.nan) }
        expectError(.ashShareOutOfRange, [.flyAshShare]) { try q4(share: 100.5) }
        expectError(.ashShareOutOfRange, [.flyAshShare]) { try q4(share: -1) }
        expectError(.nonFiniteInput, [.flyAshShare]) { try q4(share: .nan) }
        expectError(.componentOutOfRange, [.ash]) { try q4(ash: 100) }
    }

    // MARK: Fuel analysis

    private static let demoFuel = Boiler.UltimateAnalysis(carbonPercent: 55, hydrogenPercent: 3.5, nitrogenPercent: 1,
                                                          sulfurPercent: 0.8, ashPercent: 22, moisturePercent: 9.7)

    @Test func oxygenByDifferenceAndClosure() throws {
        close(Self.demoFuel.oxygenByDifferencePercent, 8.0, relative: 1e-12)
        // 100.03 % before oxygen: within the 0.05-point rounding tolerance, used unmodified.
        let rounded = Boiler.UltimateAnalysis(carbonPercent: 61.03, hydrogenPercent: 4, nitrogenPercent: 1,
                                              sulfurPercent: 0, ashPercent: 24, moisturePercent: 10)
        try Boiler.validate(rounded)
        let over = Boiler.UltimateAnalysis(carbonPercent: 61.2, hydrogenPercent: 4, nitrogenPercent: 1,
                                           sulfurPercent: 0, ashPercent: 24, moisturePercent: 10)
        expectError(.compositionExceeds100) { try Boiler.validate(over) }
        let negative = Boiler.UltimateAnalysis(carbonPercent: 55, hydrogenPercent: -1, nitrogenPercent: 1,
                                               sulfurPercent: 1, ashPercent: 24, moisturePercent: 10)
        expectError(.componentOutOfRange, [.hydrogen]) { try Boiler.validate(negative) }
    }

    // MARK: Combustion material balance

    private static let demoUnburned = 0.6234817813765182

    private func demoBalance(co ppm: Double? = 100, humidity: Double? = 0.010) throws -> Boiler.CombustionBalance {
        try Boiler.combustionBalance(.init(fuel: Self.demoFuel, unburnedCarbonPercentOfFuel: Self.demoUnburned,
                                           flueGasO2DryPercent: 4, flueGasCODryPPM: ppm, airHumidityRatio: humidity))
    }

    @Test func pureCarbonStoichiometricLimit() throws {
        // C only (with inert ash/moisture), zero residual O₂: air = nC / x_O2, dry gas = nC / x_O2,
        // CO₂(dry) = x_O2 + x_CO2(air) — derived by hand.
        let fuel = Boiler.UltimateAnalysis(carbonPercent: 80, hydrogenPercent: 0, nitrogenPercent: 0,
                                           sulfurPercent: 0, ashPercent: 10, moisturePercent: 10)
        let b = try Boiler.combustionBalance(.init(fuel: fuel, unburnedCarbonPercentOfFuel: 0, flueGasO2DryPercent: 0,
                                                   flueGasCODryPPM: nil, airHumidityRatio: 0))
        let nC = 0.80 / 12.011
        close(b.theoreticalO2, nC)
        close(b.actualDryAir, nC / 0.209476)
        close(b.dryFlueGas.total, nC / 0.209476)
        close(b.excessAirRatio, 1)
        close(b.co2DryFraction, 0.209476 + 0.000314)
        close(b.waterVapor?.fromFuelMoisture, 0.10 / 18.015)
        #expect(b.waterVapor?.fromHydrogen == 0 && b.waterVapor?.fromCombustionAir == 0)
    }

    @Test func demoBalanceMatchesIndependentSolution() throws {
        let b = try demoBalance()
        close(b.burnedCarbonPercent, 55 - Self.demoUnburned)
        close(b.theoreticalO2, 0.05170219702843201, relative: 1e-9)
        close(b.theoreticalDryAir, 0.246816804924822, relative: 1e-9)
        close(b.actualDryAir, 0.3036121047270375, relative: 1e-9)
        close(b.excessAirRatio, 1.230111153977197, relative: 1e-9)
        close(b.dryFlueGas.total, 0.29780355998420277, relative: 1e-9)
        close(b.dryFlueGas.co2, 0.04533781945026718, relative: 1e-9)
        close(b.dryFlueGas.co, 2.9780355998420277e-05, relative: 1e-9)
        close(b.dryFlueGas.so2, 0.00024953212726138487, relative: 1e-9)
        close(b.dryFlueGas.n2, 0.23743854859315713, relative: 1e-9)
        close(b.dryFlueGas.ar, 0.00283573705815053, relative: 1e-9)
        close(b.dryFlueGas.o2, 0.011912142399368102, relative: 1e-9)
        close(b.waterVapor?.total, 0.027627168204708136, relative: 1e-9)
        // Measured dry-basis concentrations are reproduced: 4 % O₂ and 100 ppm = 1e-4 CO.
        close(b.dryFlueGas.o2 / b.dryFlueGas.total, 0.04, relative: 1e-12)
        close(b.dryFlueGas.co / b.dryFlueGas.total, 1e-4, relative: 1e-12)
        // Elemental balances close: carbon and oxygen atoms; hydrogen to water.
        let carbonIn = b.burnedCarbonPercent / 100 / 12.011 + 0.000314 * b.actualDryAir
        close(b.dryFlueGas.co2 + b.dryFlueGas.co, carbonIn, relative: 1e-12)
        close(b.waterVapor?.fromHydrogen, 0.035 / 2.016, relative: 1e-12)
        let oxygenIn = (0.209476 + 0.000314) * b.actualDryAir + 0.08 / 31.998
        let oxygenOut = b.dryFlueGas.co2 + b.dryFlueGas.co / 2 + b.dryFlueGas.so2 + b.dryFlueGas.o2
            + 0.035 / 2.016 / 2
        close(oxygenOut, oxygenIn, relative: 1e-12)
        close(b.dryFlueGasNm3PerKg, 0.29780355998420277 * 22.41396954, relative: 1e-9)
    }

    @Test func balanceWithoutCOAndWithoutHumidity() throws {
        let b = try demoBalance(co: nil, humidity: nil)
        #expect(!b.includesCO && b.dryFlueGas.co == 0 && b.waterVapor == nil)
        close(b.actualDryAir, 0.3036964504, relative: 1e-9)
        close(b.dryFlueGas.total, 0.2978730155, relative: 1e-9)
        expectError(.missingBalanceQuantity, [.flueGasCO]) {
            _ = try Boiler.carbonMonoxideLoss(balance: b, lowerHeatingValueKJPerKg: 21_500)
        }
        expectError(.missingBalanceQuantity, [.relativeHumidity]) {
            _ = try Boiler.flueGasHeatLoss(balance: b, flueGasTemperatureC: 126.85, referenceAirTemperatureC: 25,
                                           lowerHeatingValueKJPerKg: 21_500)
        }
    }

    @Test func balanceValidation() {
        func balance(_ cu: Double = Self.demoUnburned, o2: Double = 4, co: Double? = 100) throws {
            _ = try Boiler.combustionBalance(.init(fuel: Self.demoFuel, unburnedCarbonPercentOfFuel: cu,
                                                   flueGasO2DryPercent: o2, flueGasCODryPPM: co, airHumidityRatio: 0.01))
        }
        expectError(.unburnedCarbonExceedsFuelCarbon, [.carbon, .q4]) { try balance(55) }
        expectError(.oxygenOutOfRange, [.flueGasOxygen]) { try balance(o2: 20.9476) }
        expectError(.oxygenOutOfRange, [.flueGasOxygen]) { try balance(o2: -0.1) }
        expectError(.nonFiniteInput, [.flueGasOxygen]) { try balance(o2: .nan) }
        expectError(.carbonMonoxideOutOfRange, [.flueGasCO]) { try balance(co: -1) }
    }

    @Test func humidityRatioReusesAirProperties() throws {
        #expect(try Boiler.combustionAirHumidityRatio(airTemperatureC: 20, relativeHumidityPercent: 0, pressureKPa: 101.325) == 0)
        let w = try Boiler.combustionAirHumidityRatio(airTemperatureC: 20, relativeHumidityPercent: 60, pressureKPa: 101.325)
        let air = try AirProperties.humidAir(dryBulbC: 20, relativeHumidity: 60, pressureKPa: 101.325)
        #expect(w == air.humidityRatio)
        expectError(.humidityInvalid, [.relativeHumidity]) {
            _ = try Boiler.combustionAirHumidityRatio(airTemperatureC: 20, relativeHumidityPercent: 120, pressureKPa: 101.325)
        }
        expectError(.humidityInvalid, [.atmosphericPressure]) {
            _ = try Boiler.combustionAirHumidityRatio(airTemperatureC: 20, relativeHumidityPercent: 50, pressureKPa: 5)
        }
    }

    // MARK: Gas enthalpy vs NIST-JANAF

    @Test(arguments: [
        (GasSpecies.co2, 4.003, 8.305), (.co, 2.976, 5.931), (.so2, 4.250, 8.758), (.n2, 2.971, 5.911),
        (.ar, 2.117, 4.196), (.o2, 3.025, 6.084), (.h2o, 3.452, 6.925),
    ])
    func enthalpyMatchesJANAF(species: GasSpecies, h400: Double, h500: Double) {
        // JANAF H − H°(298.15 K), kJ/mol; polynomial-vs-table agreement better than 0.005 kJ/mol.
        #expect(abs(species.enthalpyChangeKJPerMol(from: 298.15, to: 400) - h400) < 0.005)
        #expect(abs(species.enthalpyChangeKJPerMol(from: 298.15, to: 500) - h500) < 0.005)
    }

    @Test func lowTemperatureExtrapolation() {
        // JANAF SO₂ H(200 K) − H(298.15 K) = −3.736 kJ/mol; the NASA SO₂ low range starts at 300 K.
        #expect(abs(GasSpecies.so2.enthalpyChangeKJPerMol(from: 298.15, to: 200) + 3.736) < 0.015)
        #expect(abs(GasSpecies.co2.enthalpyChangeKJPerMol(from: 298.15, to: 200) + 3.414) < 0.005)
    }

    // MARK: q2 and q3

    @Test func q2AgainstJANAFReference() throws {
        // t₀ = 25 ℃ (298.15 K), t_py = 126.85 ℃ (400 K): every enthalpy rise is a JANAF table value.
        let r = try Boiler.flueGasHeatLoss(balance: try demoBalance(), flueGasTemperatureC: 126.85,
                                           referenceAirTemperatureC: 25, lowerHeatingValueKJPerKg: 21_500)
        // Tolerance = polynomial-vs-table agreement (≤ 0.003 kJ/mol on 3–4 kJ/mol).
        close(r.dryGasHeatKJPerKg, 930.1038431201947, relative: 1e-3)
        close(r.waterVaporHeatKJPerKg, 95.36898464265249, relative: 1e-3)
        close(r.q2Percent, 4.76964105936208, relative: 1e-3)
        close(r.q2Percent, r.totalHeatKJPerKg / 21_500 * 100, relative: 1e-14)
    }

    @Test func q2Validation() throws {
        let b = try demoBalance()
        expectError(.flueGasNotAboveReference, [.flueGasTemperature, .referenceAirTemperature]) {
            _ = try Boiler.flueGasHeatLoss(balance: b, flueGasTemperatureC: 25, referenceAirTemperatureC: 25,
                                           lowerHeatingValueKJPerKg: 21_500)
        }
        expectError(.temperatureOutOfRange, [.flueGasTemperature]) {
            _ = try Boiler.flueGasHeatLoss(balance: b, flueGasTemperatureC: 800, referenceAirTemperatureC: 25,
                                           lowerHeatingValueKJPerKg: 21_500)
        }
        expectError(.nonPositiveHeatingValue, [.lowerHeatingValue]) {
            _ = try Boiler.flueGasHeatLoss(balance: b, flueGasTemperatureC: 130, referenceAirTemperatureC: 25,
                                           lowerHeatingValueKJPerKg: -1)
        }
    }

    @Test func q3COOnlyWithoutDoubleCountingUnburnedCarbon() throws {
        let r = try Boiler.carbonMonoxideLoss(balance: try demoBalance(), lowerHeatingValueKJPerKg: 21_500)
        // n_CO × (393.522 − 110.527) kJ/mol / Qnet; the balance already uses burned carbon,
        // so no extra (100 − q4)/100 factor.
        close(r.q3Percent, 0.03919856672452533, relative: 1e-9)
        close(r.heatKJPerKg, 2.9780355998420277e-05 * 1000 * 282.995, relative: 1e-9)
        let zero = try Boiler.carbonMonoxideLoss(balance: try demoBalance(co: 0), lowerHeatingValueKJPerKg: 21_500)
        #expect(zero.q3Percent == 0)
    }
}

extension Tag {
    @Tag static var boiler: Self
}
