import Foundation
import Testing
@testable import SteamKit

@Suite("闭式回热加热器、抽汽转移与旁路漏流", .tags(.analysis, .regression))
struct HeaterAnalyzerTests {
    typealias Heater = HeaterAnalyzer

    private func close(_ actual: Double, _ expected: Double, relative: Double = 1e-8,
                       absolute: Double = 1e-6,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(actual.isFinite && abs(actual - expected) <= max(absolute, abs(expected) * relative),
                "actual=\(actual), expected=\(expected)", sourceLocation: sourceLocation)
    }

    private func performance(flow: Double = 1000, inlet: Double = 100, outlet: Double = 135,
                             drain: Double = 110, pressure: Double = 10,
                             extraction: Heater.ExtractionSteam = .pressureTemperature(pressureMPa: 0.5, temperatureC: 220),
                             incoming: [Heater.IncomingDrain] = [], loss: Double = 0) -> Heater.PerformanceInput {
        .init(extraction: extraction, feedwaterPressureMPa: pressure,
              feedwaterInletTempC: inlet, feedwaterOutletTempC: outlet, drainOutletTempC: drain,
              feedwaterFlowTH: flow, incomingDrains: incoming, heatLossKW: loss)
    }

    private func checkBalance(_ result: Heater.PerformanceResult,
                              sourceLocation: SourceLocation = #_sourceLocation) {
        let i = result.input
        let incoming = i.incomingDrains.reduce(0.0) { $0 + $1.flowTH * $1.enthalpyKJPerKg }
        let inletEnergy = i.feedwaterFlowTH * result.feedwaterInlet.enthalpy
            + result.extractionFlowTH * result.extraction.enthalpy + incoming
        let outletEnergy = i.feedwaterFlowTH * result.feedwaterOutlet.enthalpy
            + result.totalDrainFlowTH * result.drainOutlet.enthalpy + i.heatLossKW * 3.6
        close(inletEnergy, outletEnergy, sourceLocation: sourceLocation)
        close(result.totalDrainFlowTH,
              result.extractionFlowTH + i.incomingDrains.reduce(0) { $0 + $1.flowTH }, sourceLocation: sourceLocation)
    }

    private func deterioration(outlet: Double = 135, drain: Double = 110,
                               routing: Heater.DrainRouting = .independentDrains,
                               economics: Heater.EconomicInput? = nil,
                               mainFlow: Double = 1000,
                               expansion: Heater.ExpansionInput = .init(exhaustPressureMPa: 0.005,
                                   isentropicEfficiency: 0.85, netConversionEfficiency: 0.95)) throws -> Heater.DeteriorationResult {
        let ts = try SteamTable.saturationTempC(pressureMPa: 0.5)
        return try Heater.estimateDeteriorationImpact(
            actualLower: performance(outlet: outlet, drain: drain), designTTDC: ts - 145, designDCAC: 5,
            higherHeater: .init(extraction: .pressureTemperature(pressureMPa: 2, temperatureC: 300),
                feedwaterOutletTempC: 200, drainCoolerApproachC: 5), drainRouting: routing,
            mainSteamFlowTH: mainFlow, expansion: expansion, economics: economics)
    }

    private func mixedTemperature(pressure: Double = 10, cold: Double = 100,
                                  hot: Double = 200, fraction: Double) throws -> Double {
        if fraction == 0 { return hot }
        if fraction == 1 { return cold }
        let hc = try SteamTable.fromPT(pressureMPa: pressure, temperatureC: cold).enthalpy
        let hh = try SteamTable.fromPT(pressureMPa: pressure, temperatureC: hot).enthalpy
        return try SteamTable.fromPH(pressureMPa: pressure,
            enthalpy: (1 - fraction) * hh + fraction * hc).temperatureC
    }

    private func bypass(fraction: Double = 0.1, flow: Double = 1000,
                        economics: Heater.BypassEconomicInput? = nil) throws -> Heater.BypassLeakageResult {
        try Heater.bypassLeakage(feedwaterPressureMPa: 10, bypassInletTempC: 100,
            mixedOutletTempC: mixedTemperature(fraction: fraction), totalFeedwaterFlowTH: flow,
            heaterOutlet: .measured(temperatureC: 200), economics: economics)
    }

    @Test("TTD/DCA/温升、壳管两侧能量与疏水质量守恒")
    func performanceBalance() throws {
        let r = try Heater.analyzePerformance(performance(loss: 25))
        checkBalance(r)
        close(r.terminalTempDifferenceC, try SteamTable.saturationTempC(pressureMPa: 0.5) - 135)
        close(r.drainCoolerApproachC, 10)
        close(r.feedwaterTempRiseC, 35)
        close(r.feedwaterHeatKW, 1000 / 3.6 * (r.feedwaterOutlet.enthalpy - r.feedwaterInlet.enthalpy))
        close(try #require(r.extractionToFeedwaterRatio), r.extractionFlowTH / 1000)
        #expect(r.extractionFlowTH > 0)
        let zero = try Heater.analyzePerformance(performance(flow: 0))
        #expect(zero.feedwaterHeatKW == 0 && zero.extractionFlowTH == 0 && zero.totalDrainFlowTH == 0)
        #expect(zero.extractionToFeedwaterRatio == nil)
    }

    @Test("负TTD、饱和与湿抽汽、饱和液态疏水")
    func steamAndDrainPhases() throws {
        let negative = try Heater.analyzePerformance(performance(outlet: 153))
        #expect(negative.terminalTempDifferenceC < 0)
        checkBalance(negative)
        let saturated = try Heater.analyzePerformance(performance(
            extraction: .pressureQuality(pressureMPa: 0.5, quality: 1)))
        let wet = try Heater.analyzePerformance(performance(
            extraction: .pressureQuality(pressureMPa: 0.5, quality: 0.8)))
        #expect(wet.extractionFlowTH > saturated.extractionFlowTH)
        #expect(wet.extraction.quality == 0.8)
        checkBalance(saturated)
        checkBalance(wet)
        let ts = try SteamTable.saturationTempC(pressureMPa: 0.5)
        let drainSat = try Heater.analyzePerformance(performance(drain: ts))
        #expect(drainSat.drainOutlet.quality == 0)
        checkBalance(drainSat)
    }

    @Test("外来疏水放热减少本级抽汽，级联质量不遗漏")
    func incomingDrainBalance() throws {
        let base = try Heater.analyzePerformance(performance())
        let drains: [Heater.IncomingDrain] = [.init(flowTH: 20, enthalpyKJPerKg: 700),
                                              .init(flowTH: 10, enthalpyKJPerKg: 650)]
        let r = try Heater.analyzePerformance(performance(incoming: drains))
        #expect(r.extractionFlowTH < base.extractionFlowTH)
        close(r.incomingDrainHeatKW,
              (20 * (700 - r.drainOutlet.enthalpy) + 10 * (650 - r.drainOutlet.enthalpy)) / 3.6)
        close((base.extractionFlowTH - r.extractionFlowTH) / 3.6
            * (r.extraction.enthalpy - r.drainOutlet.enthalpy), r.incomingDrainHeatKW)
        checkBalance(r)
    }

    @Test("两级端差恶化使低级抽汽减少、高级补热并增加净功损", arguments: [Heater.DrainRouting.independentDrains, .higherDrainsCascadeToLower])
    func extractionTransfer(_ routing: Heater.DrainRouting) throws {
        let r = try deterioration(routing: routing,
            economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4))
        for heater in [r.baselineLower, r.actualLower, r.baselineHigher, r.actualHigher] { checkBalance(heater) }
        #expect(r.lowerExtractionChangeTH < 0 && r.higherExtractionChangeTH > 0)
        #expect(r.netPowerLossKW > 0)
        close(r.lowerExtractionFractionChange, r.lowerExtractionChangeTH / 1000)
        close(r.higherExtractionFractionChange, r.higherExtractionChangeTH / 1000)
        close(r.actualLowerExtractionFraction - r.baselineLowerExtractionFraction, r.lowerExtractionFractionChange)
        close(r.actualHigherExtractionFraction - r.baselineHigherExtractionFraction, r.higherExtractionFractionChange)
        #expect(r.actualLowerExtractionFraction + r.actualHigherExtractionFraction <= 1)
        #expect(r.baselineLowerExtractionFraction + r.baselineHigherExtractionFraction <= 1)
        close(r.baselineHigher.feedwaterOutlet.enthalpy, r.actualHigher.feedwaterOutlet.enthalpy)
        close(r.baselineHigher.drainOutlet.temperatureC, 150)
        close(r.actualHigher.drainOutlet.temperatureC, 140)
        close(r.netPowerLossKW,
              (r.lowerExtractionChangeTH * r.lowerRemainingNetWorkKJPerKg
               + r.higherExtractionChangeTH * r.higherRemainingNetWorkKJPerKg) / 3.6)
        let coal = try #require(r.coalImpact)
        close(coal.standardCoalChangeKgPerH * ExergyAnalyzer.standardCoalLHV * 0.4 / 3600,
              r.netPowerLossKW)
        close(coal.coalRateChangeGPerKWh * 300, coal.standardCoalChangeKgPerH)
        #expect(r.warnings.contains(.twoHeaterCycleApproximation))
        if routing == .higherDrainsCascadeToLower {
            close(r.actualLower.incomingDrainHeatKW,
                  r.actualHigher.totalDrainFlowTH / 3.6
                    * (r.actualHigher.drainOutlet.enthalpy - r.actualLower.drainOutlet.enthalpy))
            close(r.baselineLower.incomingDrainHeatKW,
                  r.baselineHigher.totalDrainFlowTH / 3.6
                    * (r.baselineHigher.drainOutlet.enthalpy - r.baselineLower.drainOutlet.enthalpy))
        } else {
            #expect(r.actualLower.incomingDrainHeatKW == 0 && r.baselineLower.incomingDrainHeatKW == 0)
        }
    }

    @Test("基准不变为零、改善有符号、主汽份额分母独立", arguments: [Heater.DrainRouting.independentDrains, .higherDrainsCascadeToLower])
    func baselineAndImprovement(_ routing: Heater.DrainRouting) throws {
        let unchanged = try deterioration(outlet: 145, drain: 105, routing: routing)
        close(unchanged.lowerExtractionChangeTH, 0)
        close(unchanged.higherExtractionChangeTH, 0)
        close(unchanged.netPowerLossKW, 0)
        #expect(unchanged.coalImpact == nil)
        let better = try deterioration(outlet: 150, drain: 105, routing: routing,
            economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4))
        #expect(better.lowerExtractionChangeTH > 0 && better.higherExtractionChangeTH < 0)
        #expect(better.netPowerLossKW < 0)
        #expect(try #require(better.coalImpact).coalRateChangeGPerKWh < 0)
        let one = try deterioration(routing: routing, mainFlow: 1000)
        let two = try deterioration(routing: routing, mainFlow: 2000)
        close(two.netPowerLossKW, one.netPowerLossKW)
        close(two.lowerExtractionFractionChange, one.lowerExtractionFractionChange / 2)
        close(two.higherExtractionFractionChange, one.higherExtractionFractionChange / 2)
    }

    @Test("基于焓的已知混合比例闭环，包含零及全旁路", arguments: [0.0, 0.1, 0.25, 0.75, 1])
    func bypassMassAndEnergy(_ fraction: Double) throws {
        for (pressure, cold, hot) in [(0.5, 40.0, 100.0), (10.0, 100.0, 200.0), (20.0, 160.0, 300.0)] {
            let tm = try mixedTemperature(pressure: pressure, cold: cold, hot: hot, fraction: fraction)
            let r = try Heater.bypassLeakage(feedwaterPressureMPa: pressure, bypassInletTempC: cold,
                mixedOutletTempC: tm, totalFeedwaterFlowTH: 1000, heaterOutlet: .measured(temperatureC: hot))
            close(r.bypassFraction, fraction, absolute: 1e-7)
            close(r.bypassFlowTH, 1000 * fraction, absolute: 1e-4)
            close(r.effectiveHeaterFlowTH, 1000 * (1 - fraction), absolute: 1e-4)
            close(r.bypassFlowTH + r.effectiveHeaterFlowTH, 1000)
            close(r.mixedOutlet.enthalpy * 1000,
                  r.bypassInlet.enthalpy * r.bypassFlowTH + r.heaterOutlet.enthalpy * r.effectiveHeaterFlowTH)
            close(r.feedwaterHeatShortfallKW,
                  r.bypassFlowTH / 3.6 * (r.heaterOutlet.enthalpy - r.bypassInlet.enthalpy))
            close(r.mixingTempDropC, hot - tm)
            #expect(r.heaterOutletSource == .measured && r.warnings.isEmpty && r.coalImpact == nil)
        }
    }

    @Test("温差比例不替代焓比例；测点缺失使用设计TTD且明确标记")
    func fallbackAndNonlinearEnthalpy() throws {
        let r = try bypass(fraction: 0.25)
        let temperatureRatio = (200 - r.mixedOutlet.temperatureC) / 100
        #expect(abs(temperatureRatio - r.bypassFraction) > 1e-4)
        let ts = try SteamTable.saturationTempC(pressureMPa: 2)
        let estimate = try Heater.bypassLeakage(feedwaterPressureMPa: 10, bypassInletTempC: 100,
            mixedOutletTempC: r.mixedOutlet.temperatureC, totalFeedwaterFlowTH: 1000,
            heaterOutlet: .estimatedFromDesignTTD(highestExtractionPressureMPa: 2, designTTDC: ts - 200))
        close(estimate.bypassFraction, r.bypassFraction)
        #expect(estimate.heaterOutletSource == .estimatedFromDesignTTD)
        #expect(estimate.warnings.contains(.estimatedOutletFromDesignTTD))
        #expect(estimate.warnings.contains(.estimateUncertaintyNotQuantified))
        #expect(estimate.warnings.map(\.message).allSatisfy { !$0.isEmpty })
        #expect(estimate.coalImpact == nil)
    }

    @Test("旁路煤耗无默认敏感系数，净效率和时长缩放")
    func bypassEconomics() throws {
        let a = try bypass(economics: .init(netPowerLossPerHeatKW: 0.2,
            economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4, durationHours: 1)))
        let b = try bypass(economics: .init(netPowerLossPerHeatKW: 0.2,
            economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.2, durationHours: 8)))
        let ca = try #require(a.coalImpact)
        let cb = try #require(b.coalImpact)
        close(ca.netPowerLossKW, a.feedwaterHeatShortfallKW * 0.2)
        close(cb.standardCoalChangeKgPerH, 2 * ca.standardCoalChangeKgPerH)
        close(cb.coalRateChangeGPerKWh, 2 * ca.coalRateChangeGPerKWh)
        close(cb.standardCoalChangeKg, 16 * ca.standardCoalChangeKg)
        #expect(a.warnings.contains(.calibratedCycleSensitivityRequired))
        let zero = try bypass(flow: 0, economics: .init(netPowerLossPerHeatKW: 0.2,
            economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4, durationHours: 0)))
        close(zero.bypassFraction, 0.1, absolute: 1e-7)
        #expect(zero.bypassFlowTH == 0 && zero.effectiveHeaterFlowTH == 0 && zero.feedwaterHeatShortfallKW == 0)
        #expect(try #require(zero.coalImpact).standardCoalChangeKg == 0)
        let durationZero = try bypass(economics: .init(netPowerLossPerHeatKW: 0.2,
            economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4, durationHours: 0)))
        #expect(try #require(durationZero.coalImpact).standardCoalChangeKg == 0)
        #expect(try #require(durationZero.coalImpact).standardCoalChangeKgPerH > 0)
    }

    @Test("液水相态、非法测量与外来疏水超供热拒绝")
    func invalidPerformance() throws {
        for flow in [-1.0, Double.nan, .infinity, .greatestFiniteMagnitude] {
            #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(flow: flow)) }
        }
        for p in [0.0, -1, 0.1, 101, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(pressure: p)) }
        }
        for t in [-1.0, 374, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(inlet: t)) }
            #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(outlet: t)) }
            #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(drain: t)) }
        }
        #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(outlet: 90)) }
        #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(outlet: 230)) }
        // 虽低于抽汽220℃，但给水升至160℃所需去过热段热量已超过抽汽可供过热焓。
        #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(outlet: 160)) }
        #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(drain: 90)) }
        for x in [0.0, -0.1, 1.1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try Heater.analyzePerformance(performance(extraction: .pressureQuality(pressureMPa: 0.5, quality: x)))
            }
        }
        let ts = try SteamTable.saturationTempC(pressureMPa: 0.5)
        #expect(throws: SteamError.self) {
            try Heater.analyzePerformance(performance(extraction: .pressureTemperature(pressureMPa: 0.5, temperatureC: ts)))
        }
        for drain in [Heater.IncomingDrain(flowTH: -1, enthalpyKJPerKg: 700),
                      .init(flowTH: .infinity, enthalpyKJPerKg: 700),
                      .init(flowTH: 1, enthalpyKJPerKg: .nan),
                      .init(flowTH: 1000, enthalpyKJPerKg: 3000)] {
            #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(incoming: [drain])) }
        }
        for loss in [-1.0, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try Heater.analyzePerformance(performance(loss: loss)) }
        }
        // The returned optional extraction/feedwater ratio must never become +infinity.
        #expect(throws: SteamError.self) {
            try Heater.analyzePerformance(performance(flow: .leastNonzeroMagnitude, loss: 1))
        }
    }

    @Test("旁路域外焓、病态温差、错误估算基准与溢出拒绝")
    func invalidBypass() {
        for t in [90.0, 210, Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try Heater.bypassLeakage(feedwaterPressureMPa: 10, bypassInletTempC: 100,
                    mixedOutletTempC: t, totalFeedwaterFlowTH: 1000, heaterOutlet: .measured(temperatureC: 200))
            }
        }
        for hot in [90.0, 100, 100.0000001, Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try Heater.bypassLeakage(feedwaterPressureMPa: 10, bypassInletTempC: 100,
                    mixedOutletTempC: 100, totalFeedwaterFlowTH: 1000, heaterOutlet: .measured(temperatureC: hot))
            }
        }
        for p in [0.0, 0.1, 101, Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try Heater.bypassLeakage(feedwaterPressureMPa: p, bypassInletTempC: 100,
                    mixedOutletTempC: 180, totalFeedwaterFlowTH: 1000, heaterOutlet: .measured(temperatureC: 200))
            }
        }
        for p in [0.0, 23, Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try Heater.bypassLeakage(feedwaterPressureMPa: 10, bypassInletTempC: 100,
                    mixedOutletTempC: 180, totalFeedwaterFlowTH: 1000,
                    heaterOutlet: .estimatedFromDesignTTD(highestExtractionPressureMPa: p, designTTDC: 5))
            }
        }
        // 给水30MPa、估算出口约369℃仍是合法液水，必须由抽汽临界压力约束拒绝。
        #expect(throws: SteamError.self) {
            try Heater.bypassLeakage(feedwaterPressureMPa: 30, bypassInletTempC: 100,
                mixedOutletTempC: 180, totalFeedwaterFlowTH: 1000,
                heaterOutlet: .estimatedFromDesignTTD(highestExtractionPressureMPa: SteamTable.criticalPressureMPa,
                    designTTDC: 5))
        }
        for ttd in [Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try Heater.bypassLeakage(feedwaterPressureMPa: 10, bypassInletTempC: 100,
                    mixedOutletTempC: 180, totalFeedwaterFlowTH: 1000,
                    heaterOutlet: .estimatedFromDesignTTD(highestExtractionPressureMPa: 2, designTTDC: ttd))
            }
        }
        for flow in [-1.0, Double.nan, .infinity, .greatestFiniteMagnitude] {
            #expect(throws: SteamError.self) { try bypass(flow: flow) }
        }
    }

    @Test("端差影响非法基准、膨胀和经济参数拒绝")
    func invalidDeteriorationAndEconomics() {
        for mainFlow in [0.0, -1, 1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) { try deterioration(mainFlow: mainFlow) }
        }
        for pe in [-1.0, 0, 0.5, Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try deterioration(expansion: .init(exhaustPressureMPa: pe, isentropicEfficiency: 0.85))
            }
        }
        for eta in [0.0, -1, 1.1, Double.nan, .infinity] {
            #expect(throws: SteamError.self) {
                try deterioration(expansion: .init(exhaustPressureMPa: 0.005, isentropicEfficiency: eta))
            }
            #expect(throws: SteamError.self) {
                try deterioration(expansion: .init(exhaustPressureMPa: 0.005, isentropicEfficiency: 0.85,
                    netConversionEfficiency: eta))
            }
            #expect(throws: SteamError.self) {
                try bypass(economics: .init(netPowerLossPerHeatKW: 0.2,
                    economics: .init(netPowerMW: 300, marginalNetEfficiency: eta)))
            }
        }
        for sensitivity in [-1.0, Double.nan, .infinity, .greatestFiniteMagnitude] {
            #expect(throws: SteamError.self) {
                try bypass(economics: .init(netPowerLossPerHeatKW: sensitivity,
                    economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4)))
            }
        }
        for duration in [-1.0, Double.nan, .infinity, .greatestFiniteMagnitude] {
            #expect(throws: SteamError.self) {
                try deterioration(economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4, durationHours: duration))
            }
        }
        for netPower in [0.0, -1, Double.nan, .infinity, .leastNonzeroMagnitude] {
            #expect(throws: SteamError.self) {
                try deterioration(economics: .init(netPowerMW: netPower, marginalNetEfficiency: 0.4))
            }
        }
        #expect(throws: SteamError.self) {
            try deterioration(economics: .init(netPowerMW: 300, marginalNetEfficiency: .leastNonzeroMagnitude))
        }
    }

    @Test("结果 Codable 与并发纯函数一致性")
    func codableAndConcurrency() async throws {
        let pResult = try Heater.analyzePerformance(performance(incoming: [.init(flowTH: 20, enthalpyKJPerKg: 700)]))
        #expect(try JSONDecoder().decode(Heater.PerformanceResult.self, from: JSONEncoder().encode(pResult)) == pResult)
        let transfer = try deterioration(routing: .higherDrainsCascadeToLower,
            economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4))
        #expect(try JSONDecoder().decode(Heater.DeteriorationResult.self, from: JSONEncoder().encode(transfer)) == transfer)
        let leakage = try bypass()
        #expect(try JSONDecoder().decode(Heater.BypassLeakageResult.self, from: JSONEncoder().encode(leakage)) == leakage)
        try await withThrowingTaskGroup(of: Heater.BypassLeakageResult.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try Heater.bypassLeakage(feedwaterPressureMPa: 10, bypassInletTempC: 100,
                        mixedOutletTempC: leakage.mixedOutlet.temperatureC, totalFeedwaterFlowTH: 1000,
                        heaterOutlet: .measured(temperatureC: 200))
                }
            }
            for try await r in group { #expect(r == leakage) }
        }
    }
}
