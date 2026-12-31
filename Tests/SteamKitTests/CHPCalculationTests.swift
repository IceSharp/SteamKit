import Testing
import Foundation
@testable import SteamKit

/// R6 热电联产：供热量（蒸汽 / 热水）与热电分摊（供热比 / 总耗热量 / 效率反算）。
/// 物性期望值为 iapws 1.5.5 独立计算的字面量 `IAPWS97(P=…, T=…+273.15).h` / `IAPWS97(P=…, x=…).h`；
/// 分摊期望值为手算字面量（规格示例 26.1–26.3，29.3076 GJ/tce）。
@Suite("R6 热电联产计算", .tags(.chp, .analysis, .regression))
struct CHPCalculationTests {
    typealias CHP = CHPAnalyzer

    private enum IAPWS {
        static let steam1_0MPa250C = 2943.2221652336634
        static let steam0_8MPaX095 = 2665.9382338515434
        static let water0_5MPa90C = 377.3010167206191
        static let water0_6MPa20C = 84.48226223927342
        static let water1_6MPa180C = 763.4890746776568
        static let water1_6MPa120C = 504.7698526325964
        static let water0_4MPa60C = 251.47356122725358
    }

    private func close(_ actual: Double?, _ expected: Double, relative: Double = 1e-9,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        guard let actual else {
            Issue.record("actual=nil, expected=\(expected)", sourceLocation: sourceLocation)
            return
        }
        #expect(actual.isFinite && abs(actual - expected) <= max(1e-12, abs(expected) * relative),
                "actual=\(actual), expected=\(expected)", sourceLocation: sourceLocation)
    }

    private func expectError(_ code: CHPCalculationError.Code, _ fields: [CHPCalculationError.Field]? = nil,
                             sourceLocation: SourceLocation = #_sourceLocation,
                             _ body: () throws -> Void) {
        do {
            try body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch let error as CHPCalculationError {
            #expect(error.code == code, "got \(error.code)", sourceLocation: sourceLocation)
            if let fields { #expect(error.fields == fields, "got \(error.fields)", sourceLocation: sourceLocation) }
        } catch {
            Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
        }
    }

    // MARK: Allocation (spec examples 26.1–26.3)

    private func allocate(_ basis: CHP.AllocationBasis, coal: Double? = 3200, heat: Double? = 10_800,
                          gross: Double? = 7_800, net: Double? = 7_200) -> CHP.HeatAllocationResult {
        CHP.allocate(.init(totalStandardCoalTce: coal, heatSupplyGJ: heat, grossGenerationMWh: gross,
                           netSupplyMWh: net, basis: basis))
    }

    /// CHP-01, CHP-02, CHP-03, CHP-07, CHP-08
    @Test(arguments: [CHP.AllocationBasis.heatRatio(0.125), .referenceHeat(totalReferenceGJ: 86_400)])
    func ratioAndReferenceHeatAllocation(basis: CHPAnalyzer.AllocationBasis) {
        let r = allocate(basis)
        #expect(r.errors.isEmpty)
        close(r.heatRatio, 0.125)
        close(r.heatCoalTce, 400)
        close(r.electricityCoalTce, 2800)
        close((r.heatCoalTce ?? 0) + (r.electricityCoalTce ?? 0), 3200, relative: 1e-15)
        close(r.heatCoalRate.value, 37.037037037037037)
        close(r.grossGenerationCoalRate.value, 358.97435897435897)
        close(r.netSupplyCoalRate.value, 388.88888888888889)
    }

    /// CHP-04, CHP-07
    @Test func efficiencyReverseAllocation() {
        let r = allocate(.efficiency(boiler: 0.932, pipeline: 0.99, heatExchanger: nil), gross: nil)
        #expect(r.errors.isEmpty)
        close(r.heatCoalTce, 399.3855915960581)
        close(r.electricityCoalTce, 2800.614408403942)
        close(r.heatRatio, 0.12480799737376815)
        close(r.heatCoalRate.value, 36.98014737000538)
        close(r.efficiencyHeatCoalKgPerGJ, 36.98014737000538)
        close(r.netSupplyCoalRate.value, 388.97422338943636)
        #expect(r.grossGenerationCoalRate == .unavailable)
        close((r.heatCoalTce ?? 0) + (r.electricityCoalTce ?? 0), 3200, relative: 1e-15)
    }

    /// CHP-05, CHP-06: efficiencies participate; the exchanger factor is applied exactly once.
    @Test func efficiencyValuesChangeTheAllocation() {
        let base = allocate(.efficiency(boiler: 0.932, pipeline: 0.99, heatExchanger: nil))
        let boiler = allocate(.efficiency(boiler: 0.90, pipeline: 0.99, heatExchanger: nil))
        let pipe = allocate(.efficiency(boiler: 0.932, pipeline: 0.95, heatExchanger: nil))
        #expect(boiler.heatCoalTce != base.heatCoalTce && pipe.heatCoalTce != base.heatCoalTce)
        close(boiler.heatCoalTce, 10_800 / (29.3076 * 0.90 * 0.99))
        let hx = allocate(.efficiency(boiler: 0.932, pipeline: 0.99, heatExchanger: 0.95))
        close(hx.heatCoalTce, 420.4058858905875)
        close(hx.efficiencyHeatCoalKgPerGJ, 38.926470915795136)
        close(hx.deliveryEfficiency, 0.932 * 0.99 * 0.95)
    }

    /// CHP-09
    @Test func rawCoalConversion() throws {
        // 4500 t × 20934 kJ/kg / 29307.6 kJ/kgce
        close(try CHP.standardCoalTce(rawCoalTonnes: 4_500, lowerHeatingValueKJPerKg: 20_934), 3214.285714285714)
        close(try CHP.standardCoalTce(rawCoalTonnes: 1, lowerHeatingValueKJPerKg: 29_307.6), 1, relative: 1e-15)
        close(CHP.standardCoalGJPerTce, 29.3076, relative: 1e-15)
        expectError(.nonPositiveQuantity, [.lowerHeatingValue]) {
            _ = try CHP.standardCoalTce(rawCoalTonnes: 100, lowerHeatingValueKJPerKg: 0)
        }
    }

    /// CHP-10: pure condensing — zero heat, zero heat coal, heat-specific rate not applicable.
    @Test(arguments: [CHP.AllocationBasis.heatRatio(0), .referenceHeat(totalReferenceGJ: 80_000),
                      .efficiency(boiler: 0.93, pipeline: 0.99, heatExchanger: nil)])
    func zeroHeatSupply(basis: CHPAnalyzer.AllocationBasis) {
        let r = allocate(basis, heat: 0)
        #expect(r.errors.isEmpty)
        #expect(r.heatRatio == 0 && r.heatCoalTce == 0 && r.electricityCoalTce == 3200)
        #expect(r.heatCoalRate == .notApplicable)
        close(r.grossGenerationCoalRate.value, 3200.0 * 1000 / 7800)
    }

    /// Heat-only allocation (α = 1) with zero electricity: electrical rates are not applicable.
    @Test func heatOnlyAllocation() {
        let r = allocate(.heatRatio(1), gross: 0, net: 0)
        #expect(r.errors.isEmpty && r.electricityCoalTce == 0)
        #expect(r.grossGenerationCoalRate == .notApplicable && r.netSupplyCoalRate == .notApplicable)
        close(r.heatCoalRate.value, 3200.0 * 1000 / 10_800)
        let inconsistent = allocate(.heatRatio(1))
        #expect(inconsistent.errors.contains { $0.code == .inconsistentAllocation })
        #expect(inconsistent.grossGenerationCoalRate == .unavailable)
    }

    /// CHP-08, CHP-11: missing quantities never block independent results.
    @Test func independentPartialResults() {
        let noElectricity = allocate(.heatRatio(0.125), gross: nil, net: nil)
        close(noElectricity.heatCoalTce, 400)
        #expect(noElectricity.grossGenerationCoalRate == .unavailable && noElectricity.netSupplyCoalRate == .unavailable)
        let grossOnly = allocate(.heatRatio(0.125), net: nil)
        close(grossOnly.grossGenerationCoalRate.value, 358.97435897435897)
        #expect(grossOnly.netSupplyCoalRate == .unavailable)
        let netOnly = allocate(.heatRatio(0.125), gross: nil)
        close(netOnly.netSupplyCoalRate.value, 388.88888888888889)
        #expect(netOnly.grossGenerationCoalRate == .unavailable)
        // Efficiency rate without coal or heat; heat coal without total coal.
        let rateOnly = allocate(.efficiency(boiler: 0.932, pipeline: 0.99, heatExchanger: nil), coal: nil, heat: nil)
        close(rateOnly.efficiencyHeatCoalKgPerGJ, 36.98014737000538)
        #expect(rateOnly.heatCoalTce == nil && rateOnly.heatRatio == nil && rateOnly.errors.isEmpty)
        let noCoal = allocate(.efficiency(boiler: 0.932, pipeline: 0.99, heatExchanger: nil), coal: nil)
        close(noCoal.heatCoalTce, 399.3855915960581)
        #expect(noCoal.electricityCoalTce == nil && noCoal.heatRatio == nil)
        close(noCoal.heatCoalRate.value, 36.98014737000538)
        // Ratio without total coal: α only.
        let ratioOnly = allocate(.heatRatio(0.125), coal: nil)
        #expect(ratioOnly.heatRatio == 0.125 && ratioOnly.heatCoalTce == nil)
    }

    /// CHP-12, CHP-18: inconsistent boundaries and invalid inputs.
    @Test func inconsistentAndInvalidAllocations() {
        let over = allocate(.efficiency(boiler: 0.5, pipeline: 0.5, heatExchanger: nil), coal: 1000)
        #expect(over.errors.map(\.code) == [.heatCoalExceedsTotal])
        #expect(over.heatCoalTce == nil && over.electricityCoalTce == nil && over.heatRatio == nil)
        close(over.efficiencyHeatCoalKgPerGJ, 1000 / (29.3076 * 0.25))

        #expect(allocate(.referenceHeat(totalReferenceGJ: 10_000)).errors.map(\.code) == [.heatExceedsReference])
        #expect(allocate(.heatRatio(1.25)).errors.map(\.code) == [.fractionOutOfRange])
        #expect(allocate(.heatRatio(0.1), heat: 0).errors.map(\.code) == [.inconsistentAllocation])
        #expect(allocate(.heatRatio(0), heat: 100).errors.map(\.code) == [.inconsistentAllocation])
        #expect(allocate(.efficiency(boiler: 1.02, pipeline: 0.99, heatExchanger: nil)).errors.map(\.code) == [.efficiencyOutOfRange])
        #expect(allocate(.efficiency(boiler: 0.93, pipeline: 0, heatExchanger: nil)).errors.map(\.code) == [.efficiencyOutOfRange])
        let netOver = allocate(.heatRatio(0.125), gross: 7_000, net: 7_200)
        #expect(netOver.errors.map(\.code) == [.netExceedsGross])
        #expect(netOver.grossGenerationCoalRate == .unavailable && netOver.netSupplyCoalRate == .unavailable)
        close(netOver.heatCoalTce, 400)

        let invalid = allocate(.heatRatio(0.125), coal: .nan, heat: -1, gross: .infinity)
        #expect(Set(invalid.errors.map(\.code)) == [.nonFiniteInput, .negativeQuantity])
        #expect(invalid.heatCoalTce == nil && invalid.heatRatio == 0.125)
        let overflow = allocate(.heatRatio(0.5), coal: 1e308, heat: 1, gross: 1e-300, net: nil)
        #expect(overflow.errors.contains { $0.code == .nonFiniteResult })
        #expect(overflow.heatCoalTce == nil)
    }

    // MARK: Steam heat supply (iapws references)

    private let steam = CHP.SteamSpecification.pressureTemperature(pressureMPa: 1.0, temperatureC: 250)
    private let returnWater = CHP.WaterCondition(pressureMPa: 0.5, temperatureC: 90)
    private let makeup = CHP.WaterCondition(pressureMPa: 0.6, temperatureC: 20)

    /// CHP-13, CHP-14, CHP-17
    @Test func steamReturnBoundaries() throws {
        let full = CHP.CondensateReturn.full(returnWater: returnWater)
        let fullStates = try CHP.steamSupplyStates(steam: steam, condensate: full)
        close(fullStates.steam.enthalpy, IAPWS.steam1_0MPa250C, relative: 1e-8)
        close(fullStates.returnWater?.enthalpy, IAPWS.water0_5MPa90C, relative: 1e-8)
        #expect(fullStates.makeupWater == nil)
        let fullRate = try CHP.steamHeatSupply(states: fullStates, condensate: full, steamQuantity: 50, basis: .flowRate)
        close(fullRate.heat.rateGJPerHour, 128.29605742565224, relative: 1e-8)
        close(fullRate.heat.thermalPowerMW, 35.63779372934784, relative: 1e-8)
        #expect(fullRate.heat.energyGJ == nil && fullRate.makeupQuantity == 0 && fullRate.returnQuantity == 50)

        let partial = CHP.CondensateReturn.partial(returnQuantity: 30, returnWater: returnWater, makeupWater: makeup)
        let partialStates = try CHP.steamSupplyStates(steam: steam, condensate: partial)
        close(partialStates.makeupWater?.enthalpy, IAPWS.water0_6MPa20C, relative: 1e-8)
        #expect(partialStates.specificNetHeatKJPerKg == nil)
        let partialEnergy = try CHP.steamHeatSupply(states: partialStates, condensate: partial, steamQuantity: 50,
                                                    basis: .accumulated)
        #expect(partialEnergy.makeupQuantity == 20 && partialEnergy.returnQuantity == 30)
        close(partialEnergy.heat.energyGJ, 134.15243251527912, relative: 1e-8)
        #expect(partialEnergy.heat.thermalPowerMW == nil)

        let none = CHP.CondensateReturn.none(makeupWater: makeup)
        let noneStates = try CHP.steamSupplyStates(steam: steam, condensate: none)
        #expect(noneStates.returnWater == nil)
        let noneEnergy = try CHP.steamHeatSupply(states: noneStates, condensate: none, steamQuantity: 50, basis: .accumulated)
        close(noneEnergy.heat.energyGJ, 142.9369951497195, relative: 1e-8)
        close(noneStates.specificNetHeatKJPerKg, IAPWS.steam1_0MPa250C - IAPWS.water0_6MPa20C, relative: 1e-8)

        // Partial-return limits reproduce the full and no-return results.
        let allBack = CHP.CondensateReturn.partial(returnQuantity: 50, returnWater: returnWater, makeupWater: makeup)
        close(try CHP.steamHeatSupply(states: partialStates, condensate: allBack, steamQuantity: 50, basis: .flowRate)
                .heat.amountGJ, 128.29605742565224, relative: 1e-8)
        let noneBack = CHP.CondensateReturn.partial(returnQuantity: 0, returnWater: returnWater, makeupWater: makeup)
        close(try CHP.steamHeatSupply(states: partialStates, condensate: noneBack, steamQuantity: 50, basis: .flowRate)
                .heat.amountGJ, 142.9369951497195, relative: 1e-8)
    }

    @Test func steamQualityInputAndPhaseRules() throws {
        let px = try CHP.supplySteamState(.pressureQuality(pressureMPa: 0.8, quality: 0.95))
        close(px.enthalpy, IAPWS.steam0_8MPaX095, relative: 1e-8)
        let tsat = try SteamTable.saturationTempC(pressureMPa: 1.0)
        expectError(.saturationAmbiguity, [.steamTemperature]) {
            _ = try CHP.supplySteamState(.pressureTemperature(pressureMPa: SteamTable.saturationPressureMPa(temperatureC: 180),
                                                              temperatureC: 180))
        }
        expectError(.unexpectedPhase, [.steamTemperature]) {
            _ = try CHP.supplySteamState(.pressureTemperature(pressureMPa: 1.0, temperatureC: tsat - 20))
        }
        expectError(.fractionOutOfRange, [.steamQuality]) {
            _ = try CHP.supplySteamState(.pressureQuality(pressureMPa: 0.8, quality: 1.2))
        }
    }

    /// CHP-15: pressurized condensate is evaluated at its own pressure, not at 0.101325 MPa.
    @Test func pressurizedLiquidWater() throws {
        let w = try CHP.liquidWaterState(.init(pressureMPa: 1.6, temperatureC: 180), pressureField: .returnPressure,
                                         temperatureField: .returnTemperature, name: "回水")
        close(w.enthalpy, IAPWS.water1_6MPa180C, relative: 1e-8)
        expectError(.unexpectedPhase, [.returnPressure, .returnTemperature]) {
            _ = try CHP.liquidWaterState(.init(pressureMPa: 0.101325, temperatureC: 180), pressureField: .returnPressure,
                                         temperatureField: .returnTemperature, name: "回水")
        }
    }

    @Test func steamQuantityValidation() throws {
        let partial = CHP.CondensateReturn.partial(returnQuantity: 60, returnWater: returnWater, makeupWater: makeup)
        let states = try CHP.steamSupplyStates(steam: steam, condensate: partial)
        expectError(.returnExceedsSupply, [.returnQuantity, .steamQuantity]) {
            _ = try CHP.steamHeatSupply(states: states, condensate: partial, steamQuantity: 50, basis: .flowRate)
        }
        expectError(.negativeQuantity, [.steamQuantity]) {
            _ = try CHP.steamHeatSupply(states: states, condensate: partial, steamQuantity: -1, basis: .flowRate)
        }
        expectError(.nonFiniteInput, [.steamQuantity]) {
            _ = try CHP.steamHeatSupply(states: states, condensate: partial, steamQuantity: .nan, basis: .flowRate)
        }
    }

    // MARK: Hot water heat supply

    /// CHP-16, CHP-17: enthalpy difference at each side's own pressure; signed differences.
    @Test func hotWaterEnthalpyDifference() throws {
        let states = try CHP.hotWaterStates(supply: .init(pressureMPa: 1.6, temperatureC: 120),
                                            returnWater: .init(pressureMPa: 0.4, temperatureC: 60))
        close(states.supply.enthalpy, IAPWS.water1_6MPa120C, relative: 1e-8)
        close(states.returnWater.enthalpy, IAPWS.water0_4MPa60C, relative: 1e-8)
        #expect(states.temperatureDifferenceC == 60)
        let energy = try CHP.hotWaterHeatSupply(states: states, waterQuantity: 1000, basis: .accumulated)
        close(energy.energyGJ, 253.2962914053428, relative: 1e-8)
        let rate = try CHP.hotWaterHeatSupply(states: states, waterQuantity: 2000, basis: .flowRate)
        close(rate.thermalPowerMW, 140.72016189185712, relative: 1e-8)
        close(rate.rateGJPerHour, 2000 * (IAPWS.water1_6MPa120C - IAPWS.water0_4MPa60C) / 1000, relative: 1e-8)
        // Not a fixed cp: 60 K × 4.1868 kJ/(kg·K) would give 251.208 GJ per 1000 t.
        #expect(abs((energy.energyGJ ?? 0) - 251.208) > 1)

        let reversed = try CHP.hotWaterStates(supply: .init(pressureMPa: 0.4, temperatureC: 60),
                                              returnWater: .init(pressureMPa: 1.6, temperatureC: 120))
        #expect(reversed.temperatureDifferenceC == -60 && reversed.enthalpyDifferenceKJPerKg < 0)
        #expect(try CHP.hotWaterHeatSupply(states: reversed, waterQuantity: 10, basis: .accumulated).amountGJ < 0)
    }

    // MARK: Legacy API

    /// CHP-19: the legacy final-energy proportional method keeps its numbers.
    @Test func legacyAllocationUnchanged() throws {
        let r = try CHP.allocateByHeatMethod(totalCoalTon: 3200, powerSupplyMWh: 7200, heatSupplyGJ: 10_800,
                                             boilerEfficiency: 0.5, pipeEfficiency: 0.5)
        // α = 10800 / (10800 + 3.6 × 7200) = 10800 / 36720; efficiencies do not participate.
        close(r.heatRatio, 10_800.0 / 36_720.0)
        close(r.powerCoalGPerKWh, 3.6 * r.heatCoalKgPerGJ, relative: 1e-12)
        #expect(r.boilerEfficiency == 0.5)
        let defaultEff = try CHP.allocateByHeatMethod(totalCoalTon: 3200, powerSupplyMWh: 7200, heatSupplyGJ: 10_800)
        #expect(defaultEff.heatCoalTon == r.heatCoalTon)
    }
}
