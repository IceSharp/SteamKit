import Foundation

/// 闭式高/低压回热加热器。稳态、忽略动位能；各计算明确区分实测平衡与循环影响估算。
public enum HeaterAnalyzer {
    public enum ExtractionSteam: Codable, Sendable, Equatable {
        case pressureTemperature(pressureMPa: Double, temperatureC: Double)
        case pressureQuality(pressureMPa: Double, quality: Double)
    }

    /// 进入壳侧的外来疏水；焓为节流后进入本级边界的焓，节流通常等焓。
    public struct IncomingDrain: Codable, Sendable, Equatable {
        public let flowTH: Double
        public let enthalpyKJPerKg: Double
        public init(flowTH: Double, enthalpyKJPerKg: Double) {
            self.flowTH = flowTH
            self.enthalpyKJPerKg = enthalpyKJPerKg
        }
    }

    public struct PerformanceInput: Codable, Sendable, Equatable {
        public let extraction: ExtractionSteam
        /// 同一给水侧压力，忽略加热器内压降。
        public let feedwaterPressureMPa: Double
        public let feedwaterInletTempC: Double
        public let feedwaterOutletTempC: Double
        public let drainOutletTempC: Double
        /// 实际穿过管侧的流量；存在旁路时须使用 effectiveHeaterFlowTH，而非汇合总流量。
        public let feedwaterFlowTH: Double
        public let incomingDrains: [IncomingDrain]
        public let heatLossKW: Double

        public init(extraction: ExtractionSteam, feedwaterPressureMPa: Double,
                    feedwaterInletTempC: Double, feedwaterOutletTempC: Double,
                    drainOutletTempC: Double, feedwaterFlowTH: Double,
                    incomingDrains: [IncomingDrain] = [], heatLossKW: Double = 0) {
            self.extraction = extraction
            self.feedwaterPressureMPa = feedwaterPressureMPa
            self.feedwaterInletTempC = feedwaterInletTempC
            self.feedwaterOutletTempC = feedwaterOutletTempC
            self.drainOutletTempC = drainOutletTempC
            self.feedwaterFlowTH = feedwaterFlowTH
            self.incomingDrains = incomingDrains
            self.heatLossKW = heatLossKW
        }
    }

    public struct PerformanceResult: Codable, Sendable, Equatable {
        public let input: PerformanceInput
        public let extraction: SteamState
        public let feedwaterInlet: SteamState
        public let feedwaterOutlet: SteamState
        public let drainOutlet: SteamState
        public let saturationTempC: Double
        public let terminalTempDifferenceC: Double
        public let drainCoolerApproachC: Double
        public let feedwaterTempRiseC: Double
        public let feedwaterHeatKW: Double
        public let incomingDrainHeatKW: Double
        public let extractionFlowTH: Double
        public let totalDrainFlowTH: Double
        /// 相对于给水流量，不能称为主蒸汽抽汽份额；零给水流量时为 nil。
        public var extractionToFeedwaterRatio: Double? {
            input.feedwaterFlowTH > 0 ? extractionFlowTH / input.feedwaterFlowTH : nil
        }
    }

    /// 固定净出力下，以边际净效率补回净功率损失；正数为损失/补煤，负数为改善。
    public struct EconomicInput: Codable, Sendable, Equatable {
        public let netPowerMW: Double
        public let marginalNetEfficiency: Double
        public let durationHours: Double
        public init(netPowerMW: Double, marginalNetEfficiency: Double, durationHours: Double = 1) {
            self.netPowerMW = netPowerMW
            self.marginalNetEfficiency = marginalNetEfficiency
            self.durationHours = durationHours
        }
    }

    public struct CoalImpact: Codable, Sendable, Equatable {
        public let input: EconomicInput
        public let netPowerLossKW: Double
        public let standardCoalChangeKgPerH: Double
        public let standardCoalChangeKg: Double
        public let coalRateChangeGPerKWh: Double
    }

    public enum Warning: String, Codable, Sendable, Equatable {
        case estimatedOutletFromDesignTTD
        case estimateUncertaintyNotQuantified
        case twoHeaterCycleApproximation
        case calibratedCycleSensitivityRequired

        public var message: String {
            switch self {
            case .estimatedOutletFromDesignTTD:
                return "缺少汇合前出口实测温度，已使用最高级抽汽饱和温度减设计TTD估算。"
            case .estimateUncertaintyNotQuantified:
                return "负荷、结垢与抽汽管压损可能使设计端差失准；温度及漏流估算误差未量化。"
            case .twoHeaterCycleApproximation:
                return "抽汽转移按两级固定给水流量及抽汽状态比较，未重新平衡全循环或校核机组补偿容量。"
            case .calibratedCycleSensitivityRequired:
                return "旁路煤耗使用用户输入的净功损/缺热系数，需经本机组循环模型或试验校准。"
            }
        }
    }

    public static func analyzePerformance(_ input: PerformanceInput) throws -> PerformanceResult {
        do {
            return try classifiedPerformance(input)
        } catch {
            // Public contract unchanged: callers keep receiving SteamError.
            throw error.underlying ?? SteamError.outOfRange(error.message)
        }
    }

    /// `analyzePerformance` with every rejection classified (code + affected inputs) for
    /// `reviewHeatBalance`. Same checks, same order, same arithmetic.
    static func classifiedPerformance(_ input: PerformanceInput) throws(HeaterBalanceError) -> PerformanceResult {
        typealias E = HeaterBalanceError
        try E.tag(.invalidInput, [.feedwaterFlow]) { try nonnegative(input.feedwaterFlowTH, "给水流量") }
        try E.tag(.invalidInput, [.heatLoss]) { try nonnegative(input.heatLossKW, "散热功率") }
        let steam = try E.tag(.invalidSteamState, [.shellPressure, .steamCondition]) {
            try extractionState(input.extraction)
        }
        let waterIn = try E.tag(.liquidStateInvalid, [.feedwaterPressure, .feedwaterInlet]) {
            try liquid(pressure: input.feedwaterPressureMPa, temperature: input.feedwaterInletTempC)
        }
        let waterOut = try E.tag(.liquidStateInvalid, [.feedwaterPressure, .feedwaterOutlet]) {
            try liquid(pressure: input.feedwaterPressureMPa, temperature: input.feedwaterOutletTempC)
        }
        let drain = try E.tag(.drainNotLiquid, [.shellPressure, .drain]) {
            try liquid(pressure: steam.pressureMPa, temperature: input.drainOutletTempC)
        }
        guard waterOut.enthalpy >= waterIn.enthalpy else {
            throw E(.feedwaterNotHeated, [.feedwaterInlet, .feedwaterOutlet],
                    "给水出口焓低于进口焓：给水未被加热，不能做加热器热平衡")
        }
        guard input.drainOutletTempC >= input.feedwaterInletTempC else {
            throw E(.negativeDCA, [.drain, .feedwaterInlet], "疏水出口温度低于给水进口温度（DCA < 0），不能做热平衡")
        }
        guard input.feedwaterOutletTempC <= steam.temperatureC else {
            throw E(.outletAboveSteamTemperature, [.feedwaterOutlet, .steamCondition],
                    "给水出口温度高于进汽温度，壳侧蒸汽不能把给水加热到该温度")
        }
        let ts = try E.tag(.invalidSteamState, [.shellPressure]) {
            try SteamTable.saturationTempC(pressureMPa: steam.pressureMPa)
        }
        let heat = input.feedwaterFlowTH / 3.6 * (waterOut.enthalpy - waterIn.enthalpy)
        var drainHeat = 0.0
        var drainFlow = 0.0
        for incoming in input.incomingDrains {
            try E.tag(.invalidInput, [.incomingDrains]) { try nonnegative(incoming.flowTH, "外来疏水流量") }
            guard incoming.enthalpyKJPerKg.isFinite else {
                throw E(.invalidInput, [.incomingDrains], "外来疏水焓必须为有限值")
            }
            drainHeat += incoming.flowTH / 3.6 * (incoming.enthalpyKJPerKg - drain.enthalpy)
            drainFlow += incoming.flowTH
        }
        let release = steam.enthalpy - drain.enthalpy
        let required = heat + input.heatLossKW - drainHeat
        guard release > 1e-6 else {
            throw E(.nonPositiveSteamRelease, [.steamCondition, .drain],
                    "抽汽比焓不高于疏水出口比焓，单位抽汽放热不为正，无法反推抽汽量")
        }
        guard required >= 0 else {
            throw E(.negativeExtractionFlow, [.incomingDrains, .heatLoss],
                    "上级疏水放热已超过给水吸热与散热之和，反推抽汽量为负；不钳制为零")
        }
        let extractionFlow = required / release * 3.6
        let totalDrain = extractionFlow + drainFlow
        try E.tag(.nonFiniteResult, []) { try finite([heat, drainHeat, extractionFlow, totalDrain]) }
        if input.feedwaterFlowTH > 0 {
            try E.tag(.nonFiniteResult, [.feedwaterFlow]) { try finite([extractionFlow / input.feedwaterFlowTH]) }
        }
        // 负TTD不仅需要总热量平衡，还必须有足够过热焓加热Tsat以上的给水。
        // 这是必要条件，并不替代换热面积/局部夹点校核。
        if input.feedwaterOutletTempC > ts {
            let atSaturationTemperature = try E.tag(.liquidStateInvalid, [.feedwaterPressure]) {
                try liquid(pressure: input.feedwaterPressureMPa, temperature: ts)
            }
            let vapor = try E.tag(.invalidSteamState, [.shellPressure]) {
                try SteamTable.fromPx(pressureMPa: steam.pressureMPa, quality: 1)
            }
            let requiredSuperheat = input.feedwaterFlowTH / 3.6
                * (waterOut.enthalpy - atSaturationTemperature.enthalpy)
            let availableSuperheat = extractionFlow / 3.6 * max(0, steam.enthalpy - vapor.enthalpy)
                + input.incomingDrains.reduce(0.0) {
                    $0 + $1.flowTH / 3.6 * max(0, $1.enthalpyKJPerKg - vapor.enthalpy)
                }
            try E.tag(.nonFiniteResult, []) { try finite([requiredSuperheat, availableSuperheat]) }
            guard requiredSuperheat <= availableSuperheat + max(1e-6, availableSuperheat * 1e-8) else {
                throw E(.insufficientDesuperheat, [.steamCondition, .feedwaterOutlet],
                        "负TTD所需过热段热量超过抽汽和外来疏水可提供的过热焓")
            }
        }
        return PerformanceResult(input: input, extraction: steam, feedwaterInlet: waterIn,
            feedwaterOutlet: waterOut, drainOutlet: drain, saturationTempC: ts,
            terminalTempDifferenceC: ts - input.feedwaterOutletTempC,
            drainCoolerApproachC: input.drainOutletTempC - input.feedwaterInletTempC,
            feedwaterTempRiseC: input.feedwaterOutletTempC - input.feedwaterInletTempC,
            feedwaterHeatKW: heat, incomingDrainHeatKW: drainHeat,
            extractionFlowTH: extractionFlow, totalDrainFlowTH: totalDrain)
    }

    public struct HigherHeaterInput: Codable, Sendable, Equatable {
        public let extraction: ExtractionSteam
        public let feedwaterOutletTempC: Double
        /// 两工况保持本级DCA不变，疏水温度随本级给水进口温度重算。
        public let drainCoolerApproachC: Double
        public let heatLossKW: Double
        public init(extraction: ExtractionSteam, feedwaterOutletTempC: Double,
                    drainCoolerApproachC: Double, heatLossKW: Double = 0) {
            self.extraction = extraction
            self.feedwaterOutletTempC = feedwaterOutletTempC
            self.drainCoolerApproachC = drainCoolerApproachC
            self.heatLossKW = heatLossKW
        }
    }

    public enum DrainRouting: String, Codable, Sendable, Equatable {
        case independentDrains
        case higherDrainsCascadeToLower
    }

    /// 抽汽若留在汽轮机内，膨胀至共同背压的剩余做功；效率按两工况不变近似。
    public struct ExpansionInput: Codable, Sendable, Equatable {
        public let exhaustPressureMPa: Double
        public let isentropicEfficiency: Double
        /// 轴功到净供电的比例，已含机电及边际厂用电因素。
        public let netConversionEfficiency: Double
        public init(exhaustPressureMPa: Double, isentropicEfficiency: Double, netConversionEfficiency: Double = 1) {
            self.exhaustPressureMPa = exhaustPressureMPa
            self.isentropicEfficiency = isentropicEfficiency
            self.netConversionEfficiency = netConversionEfficiency
        }
    }

    public struct DeteriorationResult: Codable, Sendable, Equatable {
        public let baselineLower: PerformanceResult
        public let actualLower: PerformanceResult
        public let baselineHigher: PerformanceResult
        public let actualHigher: PerformanceResult
        public let drainRouting: DrainRouting
        public let expansion: ExpansionInput
        public let mainSteamFlowTH: Double
        public let lowerExtractionChangeTH: Double
        public let higherExtractionChangeTH: Double
        public let lowerExtractionFractionChange: Double
        public let higherExtractionFractionChange: Double
        public let lowerRemainingNetWorkKJPerKg: Double
        public let higherRemainingNetWorkKJPerKg: Double
        public let netPowerLossKW: Double
        public let coalImpact: CoalImpact?
        public let warnings: [Warning]
        public var baselineLowerExtractionFraction: Double { baselineLower.extractionFlowTH / mainSteamFlowTH }
        public var actualLowerExtractionFraction: Double { actualLower.extractionFlowTH / mainSteamFlowTH }
        public var baselineHigherExtractionFraction: Double { baselineHigher.extractionFlowTH / mainSteamFlowTH }
        public var actualHigherExtractionFraction: Double { actualHigher.extractionFlowTH / mainSteamFlowTH }
    }

    /// 比较串联两级；固定给水流量、进口状态、最终出口状态及抽汽状态。
    /// actualLower.incomingDrains 为其他外来疏水，不应重复包含本函数自动级联的高级疏水。
    public static func estimateDeteriorationImpact(
        actualLower: PerformanceInput, designTTDC: Double, designDCAC: Double,
        higherHeater: HigherHeaterInput, drainRouting: DrainRouting,
        mainSteamFlowTH: Double, expansion: ExpansionInput, economics: EconomicInput? = nil
    ) throws -> DeteriorationResult {
        guard designTTDC.isFinite, mainSteamFlowTH.isFinite, mainSteamFlowTH > 0 else {
            throw SteamError.outOfRange("设计TTD须有限，主蒸汽流量须为正有限值")
        }
        try nonnegative(designDCAC, "设计DCA")
        try nonnegative(higherHeater.drainCoolerApproachC, "高级DCA")
        let lowerSteam = try extractionState(actualLower.extraction)
        let higherSteam = try extractionState(higherHeater.extraction)
        guard higherSteam.pressureMPa > lowerSteam.pressureMPa else {
            throw SteamError.outOfRange("后续高级抽汽压力必须高于本级")
        }
        let baselineOutlet = try SteamTable.saturationTempC(pressureMPa: lowerSteam.pressureMPa) - designTTDC
        func higher(_ inlet: Double) throws -> PerformanceResult {
            try analyzePerformance(.init(extraction: higherHeater.extraction,
                feedwaterPressureMPa: actualLower.feedwaterPressureMPa,
                feedwaterInletTempC: inlet, feedwaterOutletTempC: higherHeater.feedwaterOutletTempC,
                drainOutletTempC: inlet + higherHeater.drainCoolerApproachC,
                feedwaterFlowTH: actualLower.feedwaterFlowTH, heatLossKW: higherHeater.heatLossKW))
        }
        let baselineHigher = try higher(baselineOutlet)
        let actualHigher = try higher(actualLower.feedwaterOutletTempC)
        func lower(outlet: Double, drain: Double, higher: PerformanceResult) throws -> PerformanceResult {
            var incoming = actualLower.incomingDrains
            if drainRouting == .higherDrainsCascadeToLower {
                incoming.append(.init(flowTH: higher.totalDrainFlowTH, enthalpyKJPerKg: higher.drainOutlet.enthalpy))
            }
            return try analyzePerformance(.init(extraction: actualLower.extraction,
                feedwaterPressureMPa: actualLower.feedwaterPressureMPa,
                feedwaterInletTempC: actualLower.feedwaterInletTempC, feedwaterOutletTempC: outlet,
                drainOutletTempC: drain, feedwaterFlowTH: actualLower.feedwaterFlowTH,
                incomingDrains: incoming, heatLossKW: actualLower.heatLossKW))
        }
        let baseLower = try lower(outlet: baselineOutlet,
            drain: actualLower.feedwaterInletTempC + designDCAC, higher: baselineHigher)
        let currentLower = try lower(outlet: actualLower.feedwaterOutletTempC,
            drain: actualLower.drainOutletTempC, higher: actualHigher)
        guard baseLower.extractionFlowTH + baselineHigher.extractionFlowTH <= mainSteamFlowTH,
              currentLower.extractionFlowTH + actualHigher.extractionFlowTH <= mainSteamFlowTH else {
            throw SteamError.outOfRange("两级抽汽总量不能超过作为份额分母的主蒸汽流量")
        }
        let dmLower = currentLower.extractionFlowTH - baseLower.extractionFlowTH
        let dmHigher = actualHigher.extractionFlowTH - baselineHigher.extractionFlowTH
        let wLower = try remainingNetWork(lowerSteam, expansion)
        let wHigher = try remainingNetWork(higherSteam, expansion)
        let loss = dmLower / 3.6 * wLower + dmHigher / 3.6 * wHigher
        let dfLower = dmLower / mainSteamFlowTH
        let dfHigher = dmHigher / mainSteamFlowTH
        try finite([dmLower, dmHigher, loss, dfLower, dfHigher])
        let coal = try economics.map { try coalImpact(loss: loss, input: $0) }
        return DeteriorationResult(baselineLower: baseLower, actualLower: currentLower,
            baselineHigher: baselineHigher, actualHigher: actualHigher, drainRouting: drainRouting, expansion: expansion,
            mainSteamFlowTH: mainSteamFlowTH, lowerExtractionChangeTH: dmLower, higherExtractionChangeTH: dmHigher,
            lowerExtractionFractionChange: dfLower, higherExtractionFractionChange: dfHigher,
            lowerRemainingNetWorkKJPerKg: wLower, higherRemainingNetWorkKJPerKg: wHigher,
            netPowerLossKW: loss, coalImpact: coal, warnings: [.twoHeaterCycleApproximation])
    }

    public enum HeaterOutletTemperature: Codable, Sendable, Equatable {
        case measured(temperatureC: Double)
        case estimatedFromDesignTTD(highestExtractionPressureMPa: Double, designTTDC: Double)
    }

    public enum OutletTemperatureSource: String, Codable, Sendable, Equatable {
        case measured
        case estimatedFromDesignTTD
    }

    public struct BypassEconomicInput: Codable, Sendable, Equatable {
        /// 经循环模型/试验校准的净功损/给水缺热系数（kW_e/kW_th）；无默认经验值。
        public let netPowerLossPerHeatKW: Double
        public let economics: EconomicInput
        public init(netPowerLossPerHeatKW: Double, economics: EconomicInput) {
            self.netPowerLossPerHeatKW = netPowerLossPerHeatKW
            self.economics = economics
        }
    }

    public struct BypassLeakageResult: Codable, Sendable, Equatable {
        public let heaterOutletTemperatureInput: HeaterOutletTemperature
        public let heaterOutletSource: OutletTemperatureSource
        public let heaterOutlet: SteamState
        public let bypassInlet: SteamState
        public let mixedOutlet: SteamState
        public let totalFeedwaterFlowTH: Double
        public let bypassFraction: Double
        public let bypassFlowTH: Double
        public let effectiveHeaterFlowTH: Double
        public let mixingTempDropC: Double
        public let hotColdEnthalpySpanKJPerKg: Double
        public let feedwaterHeatShortfallKW: Double
        public let economics: BypassEconomicInput?
        public let coalImpact: CoalImpact?
        public let warnings: [Warning]
    }

    /// 绝热双股液水在同一汇合压力下：λ=(h热−h混)/(h热−h冷)，不是温差比例。
    /// 测温点需对应汇合压力；不模拟散热、其他支路混入或压降热效应。
    public static func bypassLeakage(
        feedwaterPressureMPa: Double, bypassInletTempC: Double, mixedOutletTempC: Double,
        totalFeedwaterFlowTH: Double, heaterOutlet: HeaterOutletTemperature,
        economics: BypassEconomicInput? = nil
    ) throws -> BypassLeakageResult {
        try nonnegative(totalFeedwaterFlowTH, "总给水流量")
        let hotTemperature: Double
        let source: OutletTemperatureSource
        var warnings: [Warning] = []
        switch heaterOutlet {
        case .measured(let t):
            hotTemperature = t
            source = .measured
        case .estimatedFromDesignTTD(let pressure, let ttd):
            guard ttd.isFinite, pressure.isFinite, pressure < SteamTable.criticalPressureMPa else {
                throw SteamError.outOfRange("设计TTD须有限，最高级抽汽压力须为亚临界绝压")
            }
            hotTemperature = try SteamTable.saturationTempC(pressureMPa: pressure) - ttd
            source = .estimatedFromDesignTTD
            warnings += [.estimatedOutletFromDesignTTD, .estimateUncertaintyNotQuantified]
        }
        let hot = try liquid(pressure: feedwaterPressureMPa, temperature: hotTemperature)
        let cold = try liquid(pressure: feedwaterPressureMPa, temperature: bypassInletTempC)
        let mixed = try liquid(pressure: feedwaterPressureMPa, temperature: mixedOutletTempC)
        let span = hot.enthalpy - cold.enthalpy
        guard span > 1e-3 else {
            throw SteamError.outOfRange("热冷焓差须大于 0.001 kJ/kg，否则旁路反推病态或无加热")
        }
        guard mixed.enthalpy >= cold.enthalpy, mixed.enthalpy <= hot.enthalpy else {
            throw SteamError.outOfRange("混水焓必须在冷、热支路焓之间，不能钳制为合法漏流比例")
        }
        let fraction = (hot.enthalpy - mixed.enthalpy) / span
        let leakage = totalFeedwaterFlowTH * fraction
        let effective = totalFeedwaterFlowTH * (1 - fraction)
        let deficit = totalFeedwaterFlowTH / 3.6 * (hot.enthalpy - mixed.enthalpy)
        var coal: CoalImpact?
        if let economics {
            try nonnegative(economics.netPowerLossPerHeatKW, "净功损/缺热系数")
            coal = try coalImpact(loss: deficit * economics.netPowerLossPerHeatKW, input: economics.economics)
            warnings.append(.calibratedCycleSensitivityRequired)
        }
        try finite([span, fraction, leakage, effective, deficit])
        return BypassLeakageResult(heaterOutletTemperatureInput: heaterOutlet,
            heaterOutletSource: source, heaterOutlet: hot, bypassInlet: cold,
            mixedOutlet: mixed, totalFeedwaterFlowTH: totalFeedwaterFlowTH, bypassFraction: fraction,
            bypassFlowTH: leakage, effectiveHeaterFlowTH: effective,
            mixingTempDropC: hotTemperature - mixedOutletTempC, hotColdEnthalpySpanKJPerKg: span,
            feedwaterHeatShortfallKW: deficit, economics: economics, coalImpact: coal, warnings: warnings)
    }

    private static func extractionState(_ input: ExtractionSteam) throws -> SteamState {
        let steam: SteamState
        switch input {
        case .pressureTemperature(let p, let t):
            let ts = try SteamTable.saturationTempC(pressureMPa: p)
            guard p < SteamTable.criticalPressureMPa, t > ts else {
                throw SteamError.outOfRange("PT抽汽须为亚临界过热蒸汽；饱和/湿蒸汽请指定干度")
            }
            steam = try SteamTable.fromPT(pressureMPa: p, temperatureC: t)
        case .pressureQuality(let p, let x):
            guard x.isFinite, x > 0, x <= 1 else { throw SteamError.outOfRange("抽汽干度须在 (0,1]") }
            steam = try SteamTable.fromPx(pressureMPa: p, quality: x)
        }
        return steam
    }

    private static func liquid(pressure p: Double, temperature t: Double) throws -> SteamState {
        guard t.isFinite, t >= 0, t < SteamTable.criticalTempC else {
            throw SteamError.outOfRange("液水测温须在 0...临界温度之间")
        }
        let ps = try SteamTable.saturationPressureMPa(temperatureC: t)
        guard p.isFinite, p >= SteamTable.minPressureMPa, p <= SteamTable.maxPressureMPa,
              p >= ps * (1 - 1e-10) else {
            throw SteamError.outOfRange("液水压力须合法且不得低于对应饱和压力")
        }
        if p < SteamTable.criticalPressureMPa {
            let ts = try SteamTable.saturationTempC(pressureMPa: p)
            if abs(t - ts) <= 1e-7 { return try SteamTable.fromPx(pressureMPa: p, quality: 0) }
        }
        return try SteamTable.fromPT(pressureMPa: p, temperatureC: t)
    }

    private static func remainingNetWork(_ steam: SteamState, _ input: ExpansionInput) throws -> Double {
        guard input.exhaustPressureMPa.isFinite, input.exhaustPressureMPa < steam.pressureMPa,
              input.isentropicEfficiency.isFinite, input.isentropicEfficiency > 0, input.isentropicEfficiency <= 1,
              input.netConversionEfficiency.isFinite, input.netConversionEfficiency > 0, input.netConversionEfficiency <= 1 else {
            throw SteamError.outOfRange("剩余膨胀需有效低背压及 (0,1] 内的等熵/净转换效率")
        }
        let ideal = try SteamTable.fromPS(pressureMPa: input.exhaustPressureMPa, entropy: steam.entropy)
        guard abs(ideal.entropy - steam.entropy) <= 2e-6, ideal.enthalpy < steam.enthalpy else {
            throw SteamError.solverDidNotConverge("抽汽剩余膨胀未满足等熵与正做功条件")
        }
        let work = (steam.enthalpy - ideal.enthalpy) * input.isentropicEfficiency * input.netConversionEfficiency
        try finite([work])
        return work
    }

    private static func coalImpact(loss: Double, input: EconomicInput) throws -> CoalImpact {
        guard input.netPowerMW.isFinite, input.netPowerMW > 0,
              input.marginalNetEfficiency.isFinite, input.marginalNetEfficiency > 0, input.marginalNetEfficiency <= 1 else {
            throw SteamError.outOfRange("净出力须为正有限值，边际净效率须在 (0,1]")
        }
        try nonnegative(input.durationHours, "评估时长")
        let coal = loss / input.marginalNetEfficiency * (3600 / ExergyAnalyzer.standardCoalLHV)
        let mass = coal * input.durationHours
        let delta = coal / input.netPowerMW
        try finite([loss, coal, mass, delta])
        return CoalImpact(input: input, netPowerLossKW: loss, standardCoalChangeKgPerH: coal,
            standardCoalChangeKg: mass, coalRateChangeGPerKWh: delta)
    }

    private static func nonnegative(_ value: Double, _ name: String) throws {
        guard value.isFinite, value >= 0 else { throw SteamError.outOfRange("\(name)须为非负有限值") }
    }

    private static func finite(_ values: [Double]) throws {
        guard values.allSatisfy(\.isFinite) else { throw SteamError.outOfRange("加热器计算出现非有限值或溢出") }
    }
}
