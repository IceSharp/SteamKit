import Foundation

// R6 热电联产计算：供热量（蒸汽 / 热水，IF97 焓差 + 质量守恒）与热电燃料分摊
// （供热比 / 总耗热量 / 效率反算三种分摊依据，共用一套分摊模型）。
// 与旧接口 `allocateByHeatMethod`（终端能量比例 Q/(Q+3.6W)）相互独立，旧接口行为不变。
// 公式与口径见 Validation/chp-calculation.md。不含经济、排放或设备判断。

/// R6 热电计算的输入、边界或求解问题。`fields` 指向需要修改的输入。
public struct CHPCalculationError: Error, Codable, Sendable, Equatable, LocalizedError {
    public enum Code: String, Codable, Sendable {
        case nonFiniteInput = "NON_FINITE_INPUT"
        case negativeQuantity = "NEGATIVE_QUANTITY"
        case nonPositiveQuantity = "NON_POSITIVE_QUANTITY"
        case fractionOutOfRange = "FRACTION_OUT_OF_RANGE"
        case efficiencyOutOfRange = "EFFICIENCY_OUT_OF_RANGE"
        /// P-T 恰在饱和线上：须改用 P-x。
        case saturationAmbiguity = "SATURATION_AMBIGUITY"
        case outsideSupportedRange = "OUTSIDE_SUPPORTED_RANGE"
        /// 回水 / 补水 / 热水在所给温压下不是液态水；或供汽为液态水。
        case unexpectedPhase = "UNEXPECTED_PHASE"
        /// 回水量大于供汽量。
        case returnExceedsSupply = "RETURN_EXCEEDS_SUPPLY"
        /// 供热量大于总耗热量。
        case heatExceedsReference = "HEAT_EXCEEDS_REFERENCE"
        /// 效率反算的供热煤量大于总标准煤量。
        case heatCoalExceedsTotal = "HEAT_COAL_EXCEEDS_TOTAL"
        /// 供热比与供热量（或电量与发电分摊煤量）相互矛盾。
        case inconsistentAllocation = "INCONSISTENT_ALLOCATION"
        /// 供电量大于发电量。
        case netExceedsGross = "NET_EXCEEDS_GROSS"
        case nonFiniteResult = "NON_FINITE_RESULT"
    }

    public enum Field: String, Codable, Sendable, CaseIterable {
        // Heat supply
        case steamPressure, steamTemperature, steamQuality, steamQuantity
        case returnPressure, returnTemperature, returnQuantity
        case makeupPressure, makeupTemperature
        case supplyWaterPressure, supplyWaterTemperature, returnWaterPressure, returnWaterTemperature, waterQuantity
        // Allocation
        case standardCoal, rawCoal, lowerHeatingValue
        case heatSupply, grossGeneration, netSupply
        case heatRatio, referenceHeat, boilerEfficiency, pipelineEfficiency, heatExchangerEfficiency
    }

    public enum Category: String, Codable, Sendable {
        case invalidInput
        /// 输入各自合法，但组合违反所选计算边界。
        case inconsistentBoundary
        case ambiguousState
        case unsupportedState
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
        case .saturationAmbiguity: .ambiguousState
        case .outsideSupportedRange, .unexpectedPhase: .unsupportedState
        case .returnExceedsSupply, .heatExceedsReference, .heatCoalExceedsTotal,
             .inconsistentAllocation, .netExceedsGross: .inconsistentBoundary
        case .nonFiniteResult: .calculationFailure
        default: .invalidInput
        }
    }

    public var errorDescription: String? { message }
}

/// 累计质量单位；基准单位 kg。
public enum MassUnit: String, LinearEngineeringUnit {
    case t, kg

    public var id: Self { self }
    public var symbol: String { rawValue }
    public var name: String { self == .t ? "吨" : "千克" }
    public var baseFactor: Double { self == .t ? 1_000 : 1 }
}

/// 电量单位；基准单位 MWh。1 万kWh = 10 MWh。
public enum ElectricityUnit: String, LinearEngineeringUnit {
    case kwh, mwh, tenThousandKWh

    public var id: Self { self }

    public var symbol: String {
        switch self {
        case .kwh: "kWh"
        case .mwh: "MWh"
        case .tenThousandKWh: "万kWh"
        }
    }

    public var name: String {
        switch self {
        case .kwh: "千瓦时"
        case .mwh: "兆瓦时"
        case .tenThousandKWh: "万千瓦时"
        }
    }

    public var baseFactor: Double {
        switch self {
        case .kwh: 0.001
        case .mwh: 1
        case .tenThousandKWh: 10
        }
    }
}

extension CHPAnalyzer {
    public typealias CalculationError = CHPCalculationError
    private typealias Field = CHPCalculationError.Field

    /// 1 tce = 29.3076 GJ（29,307.6 kJ/kgce，`SteamUnitConverter.kgceToKJ`）。
    public static var standardCoalGJPerTce: Double { SteamUnitConverter.kgceToKJ / 1_000 }

    // MARK: - Quantity basis

    /// 质量流量（t/h → GJ/h 与 MW）或累计质量（t → GJ），两者不混用，不按时长互相折算。
    public enum QuantityBasis: String, Codable, Sendable {
        case flowRate
        case accumulated
    }

    /// 供热量：累计时 `amountGJ` 为 GJ，流量时为 GJ/h，并给出 MW。
    public struct HeatAmount: Codable, Sendable, Equatable {
        public let basis: QuantityBasis
        /// GJ（累计）或 GJ/h（流量）。
        public let amountGJ: Double
        /// 仅流量口径：MW = (t/h × kJ/kg) / 3600。
        public var thermalPowerMW: Double? { basis == .flowRate ? amountGJ / 3.6 : nil }
        /// 仅累计口径。
        public var energyGJ: Double? { basis == .accumulated ? amountGJ : nil }
        public var rateGJPerHour: Double? { basis == .flowRate ? amountGJ : nil }
    }

    // MARK: - States

    public enum SteamSpecification: Codable, Sendable, Hashable {
        case pressureTemperature(pressureMPa: Double, temperatureC: Double)
        /// 干度 0–1。
        case pressureQuality(pressureMPa: Double, quality: Double)
    }

    /// 液态水测点（绝压 MPa、℃），按 IF97 在该温压下取焓，须为压缩（过冷）水。
    public struct WaterCondition: Codable, Sendable, Hashable {
        public let pressureMPa: Double
        public let temperatureC: Double

        public init(pressureMPa: Double, temperatureC: Double) {
            self.pressureMPa = pressureMPa
            self.temperatureC = temperatureC
        }
    }

    /// 供汽状态（拒绝液态水，P-T 恰在饱和线上要求改用 P-x）。
    public static func supplySteamState(_ spec: SteamSpecification) throws(CHPCalculationError) -> SteamState {
        switch spec {
        case let .pressureTemperature(p, t):
            try finite(p, .steamPressure, "供汽压力")
            try finite(t, .steamTemperature, "供汽温度")
            try positive(p, .steamPressure, "供汽压力")
            let state: SteamState
            do {
                state = try SteamTable.fromPT(pressureMPa: p, temperatureC: t)
            } catch SteamError.atSaturationLine {
                throw .init(.saturationAmbiguity, fields: [.steamTemperature],
                            message: "供汽温度等于该压力下的饱和温度，干度不能由 P-T 确定，请改用 P-x")
            } catch {
                throw .init(.outsideSupportedRange, fields: [.steamPressure, .steamTemperature],
                            message: "供汽状态超出 IF97 范围：\(error.localizedDescription)")
            }
            if state.region == .region1 {
                throw .init(.unexpectedPhase, fields: [.steamTemperature],
                            message: "该温压下为液态水（饱和温度 \(fixed(state.saturationTempC)) ℃），请核对供汽温度或改用热水供热")
            }
            return state
        case let .pressureQuality(p, x):
            try finite(p, .steamPressure, "供汽压力")
            try finite(x, .steamQuality, "供汽干度")
            try positive(p, .steamPressure, "供汽压力")
            guard (0...1).contains(x) else {
                throw .init(.fractionOutOfRange, fields: [.steamQuality], message: "供汽干度必须在 0–1 之间")
            }
            do {
                return try SteamTable.fromPx(pressureMPa: p, quality: x)
            } catch {
                throw .init(.outsideSupportedRange, fields: [.steamPressure],
                            message: "供汽状态超出饱和区范围：\(error.localizedDescription)")
            }
        }
    }

    /// 液态水状态：在实际温压下取 IF97 Region 1 焓，不按大气压近似。
    public static func liquidWaterState(_ water: WaterCondition, pressureField: CHPCalculationError.Field,
                                        temperatureField: CHPCalculationError.Field, name: String)
        throws(CHPCalculationError) -> SteamState {
        try finite(water.pressureMPa, pressureField, "\(name)压力")
        try finite(water.temperatureC, temperatureField, "\(name)温度")
        try positive(water.pressureMPa, pressureField, "\(name)压力")
        let state: SteamState
        do {
            state = try SteamTable.fromPT(pressureMPa: water.pressureMPa, temperatureC: water.temperatureC)
        } catch SteamError.atSaturationLine {
            throw .init(.unexpectedPhase, fields: [temperatureField],
                        message: "\(name)温度等于该压力下的饱和温度，不是确定的液态水状态")
        } catch {
            throw .init(.outsideSupportedRange, fields: [pressureField, temperatureField],
                        message: "\(name)状态超出 IF97 范围：\(error.localizedDescription)")
        }
        guard state.region == .region1 else {
            let sat = state.saturationTempC.map { "（该压力饱和温度 \(fixed($0)) ℃）" } ?? ""
            throw .init(.unexpectedPhase, fields: [pressureField, temperatureField],
                        message: "\(name)在所填温压下不是液态水\(sat)，请核对压力或温度")
        }
        return state
    }

    // MARK: - Steam heat supply

    /// 回水边界。全部回水 Mr = Ms；部分回水 Mm = Ms − Mr；无回水 Mm = Ms。
    public enum CondensateReturn: Codable, Sendable, Hashable {
        case full(returnWater: WaterCondition)
        /// `returnQuantity` 与供汽量同一口径与单位（t 或 t/h）。
        case partial(returnQuantity: Double, returnWater: WaterCondition, makeupWater: WaterCondition)
        case none(makeupWater: WaterCondition)
    }

    /// 与质量无关的物性：供汽、回水、补水状态及单位质量焓差（全部 / 无回水时可直接给出）。
    public struct SteamSupplyStates: Codable, Sendable, Equatable {
        public let steam: SteamState
        public let returnWater: SteamState?
        public let makeupWater: SteamState?

        /// 全部回水：hs − hr；无回水：hs − hm；部分回水：nil（取决于回水比例）。
        public var specificNetHeatKJPerKg: Double? {
            switch (returnWater, makeupWater) {
            case let (r?, nil): steam.enthalpy - r.enthalpy
            case let (nil, m?): steam.enthalpy - m.enthalpy
            default: nil
            }
        }
    }

    public static func steamSupplyStates(steam: SteamSpecification, condensate: CondensateReturn)
        throws(CHPCalculationError) -> SteamSupplyStates {
        let s = try supplySteamState(steam)
        switch condensate {
        case let .full(r):
            return .init(steam: s, returnWater: try liquidWaterState(r, pressureField: .returnPressure,
                                                                      temperatureField: .returnTemperature, name: "回水"),
                         makeupWater: nil)
        case let .partial(_, r, m):
            return .init(steam: s,
                         returnWater: try liquidWaterState(r, pressureField: .returnPressure,
                                                           temperatureField: .returnTemperature, name: "回水"),
                         makeupWater: try liquidWaterState(m, pressureField: .makeupPressure,
                                                           temperatureField: .makeupTemperature, name: "补水"))
        case let .none(m):
            return .init(steam: s, returnWater: nil,
                         makeupWater: try liquidWaterState(m, pressureField: .makeupPressure,
                                                           temperatureField: .makeupTemperature, name: "补水"))
        }
    }

    public struct SteamHeatSupply: Codable, Sendable, Equatable {
        public let basis: QuantityBasis
        /// 与输入同单位：t（累计）或 t/h（流量）。
        public let steamQuantity: Double
        public let returnQuantity: Double
        public let makeupQuantity: Double
        public let heat: HeatAmount
    }

    /// Q = [Ms·hs − Mr·hr − Mm·hm] / 1000（M 为 t 或 t/h，h 为 kJ/kg → GJ 或 GJ/h）。
    /// 不钳制：回水量须满足 0 ≤ Mr ≤ Ms。净供热可为 0 或负值，按符号返回。
    public static func steamHeatSupply(states: SteamSupplyStates, condensate: CondensateReturn,
                                       steamQuantity ms: Double, basis: QuantityBasis)
        throws(CHPCalculationError) -> SteamHeatSupply {
        try finite(ms, .steamQuantity, "供汽量")
        guard ms >= 0 else {
            throw .init(.negativeQuantity, fields: [.steamQuantity], message: "供汽量不能为负数")
        }
        let mr: Double
        switch condensate {
        case .full: mr = ms
        case .none: mr = 0
        case let .partial(returned, _, _):
            try finite(returned, .returnQuantity, "回水量")
            guard returned >= 0 else {
                throw .init(.negativeQuantity, fields: [.returnQuantity], message: "回水量不能为负数")
            }
            guard returned <= ms else {
                throw .init(.returnExceedsSupply, fields: [.returnQuantity, .steamQuantity],
                            message: "回水量大于供汽量，质量平衡不成立")
            }
            mr = returned
        }
        let mm = ms - mr
        let hr = states.returnWater?.enthalpy ?? 0
        let hm = states.makeupWater?.enthalpy ?? 0
        guard mr == 0 || states.returnWater != nil, mm == 0 || states.makeupWater != nil else {
            throw .init(.nonFiniteResult, fields: [.returnQuantity], message: "回水边界与物性状态不匹配")
        }
        let gj = (ms * states.steam.enthalpy - mr * hr - mm * hm) / 1_000
        guard gj.isFinite else {
            throw .init(.nonFiniteResult, fields: [.steamQuantity], message: "供热量计算结果无效")
        }
        return .init(basis: basis, steamQuantity: ms, returnQuantity: mr, makeupQuantity: mm,
                     heat: .init(basis: basis, amountGJ: gj))
    }

    // MARK: - Hot water heat supply

    public struct HotWaterStates: Codable, Sendable, Equatable {
        public let supply: SteamState
        public let returnWater: SteamState
        /// ΔT = T供 − T回（有符号）。
        public var temperatureDifferenceC: Double { supply.temperatureC - returnWater.temperatureC }
        /// Δh = h供 − h回（有符号）。
        public var enthalpyDifferenceKJPerKg: Double { supply.enthalpy - returnWater.enthalpy }
    }

    public static func hotWaterStates(supply: WaterCondition, returnWater: WaterCondition)
        throws(CHPCalculationError) -> HotWaterStates {
        .init(supply: try liquidWaterState(supply, pressureField: .supplyWaterPressure,
                                           temperatureField: .supplyWaterTemperature, name: "供水"),
              returnWater: try liquidWaterState(returnWater, pressureField: .returnWaterPressure,
                                                temperatureField: .returnWaterTemperature, name: "回水"))
    }

    /// Q = M × (h供 − h回) / 1000，供回水质量相等（闭式循环）。
    public static func hotWaterHeatSupply(states: HotWaterStates, waterQuantity m: Double, basis: QuantityBasis)
        throws(CHPCalculationError) -> HeatAmount {
        try finite(m, .waterQuantity, "循环水量")
        guard m >= 0 else {
            throw .init(.negativeQuantity, fields: [.waterQuantity], message: "循环水量不能为负数")
        }
        let gj = m * states.enthalpyDifferenceKJPerKg / 1_000
        guard gj.isFinite else {
            throw .init(.nonFiniteResult, fields: [.waterQuantity], message: "供热量计算结果无效")
        }
        return .init(basis: basis, amountGJ: gj)
    }

    // MARK: - Fuel

    /// B标 = B原 × Qnet,ar / 29307.6（B 为 t，Qnet,ar 为 kJ/kg）。
    public static func standardCoalTce(rawCoalTonnes: Double, lowerHeatingValueKJPerKg: Double)
        throws(CHPCalculationError) -> Double {
        try finite(rawCoalTonnes, .rawCoal, "原煤消耗量")
        try finite(lowerHeatingValueKJPerKg, .lowerHeatingValue, "收到基低位发热量")
        try positive(rawCoalTonnes, .rawCoal, "原煤消耗量")
        try positive(lowerHeatingValueKJPerKg, .lowerHeatingValue, "收到基低位发热量")
        let b = rawCoalTonnes * lowerHeatingValueKJPerKg / SteamUnitConverter.kgceToKJ
        guard b.isFinite else {
            throw .init(.nonFiniteResult, fields: [.rawCoal], message: "折标煤量计算结果无效")
        }
        return b
    }

    // MARK: - Allocation

    /// 分摊依据。供热比与效率均为 0–1 的无量纲数。
    public enum AllocationBasis: Codable, Sendable, Hashable {
        /// 已知供热比 α。
        case heatRatio(Double)
        /// α = Q供热 / Q总耗热（按所采用的热量分摊口径）。
        case referenceHeat(totalReferenceGJ: Double)
        /// Bh = Q供热 / (29.3076 × ηb × ηp [× ηhx])。
        case efficiency(boiler: Double, pipeline: Double, heatExchanger: Double?)
    }

    /// 所有量均可独立缺省；nil 表示未提供，0 为显式零。
    public struct HeatAllocationInput: Codable, Sendable, Equatable {
        public let totalStandardCoalTce: Double?
        public let heatSupplyGJ: Double?
        public let grossGenerationMWh: Double?
        public let netSupplyMWh: Double?
        public let basis: AllocationBasis

        public init(totalStandardCoalTce: Double?, heatSupplyGJ: Double?, grossGenerationMWh: Double?,
                    netSupplyMWh: Double?, basis: AllocationBasis) {
            self.totalStandardCoalTce = totalStandardCoalTce
            self.heatSupplyGJ = heatSupplyGJ
            self.grossGenerationMWh = grossGenerationMWh
            self.netSupplyMWh = netSupplyMWh
            self.basis = basis
        }
    }

    /// 单位煤耗指标的可用状态。
    public enum Indicator: Codable, Sendable, Equatable {
        case value(Double)
        /// 分母为显式 0（如纯凝工况的供热煤耗）。
        case notApplicable
        /// 缺少所需输入或所需上游结果。
        case unavailable

        public var value: Double? { if case let .value(v) = self { v } else { nil } }
    }

    /// 分摊结果：各量独立给出，任一错误只阻断依赖它的量。
    public struct HeatAllocationResult: Codable, Sendable, Equatable {
        public let basis: AllocationBasis
        /// 效率反算的总供热路径效率 ηb·ηp[·ηhx]。
        public let deliveryEfficiency: Double?
        /// 效率反算的理论供热煤耗 1000 / (29.3076 η)，kgce/GJ，不依赖总煤量与供热量。
        public let efficiencyHeatCoalKgPerGJ: Double?
        public let heatRatio: Double?
        public let heatCoalTce: Double?
        public let electricityCoalTce: Double?
        /// kgce/GJ = Bh × 1000 / Q。
        public let heatCoalRate: Indicator
        /// gce/kWh = Be × 1000 / W发电。
        public let grossGenerationCoalRate: Indicator
        /// gce/kWh = Be × 1000 / W供电。
        public let netSupplyCoalRate: Indicator
        public let errors: [CHPCalculationError]

        public init(basis: AllocationBasis, deliveryEfficiency: Double?, efficiencyHeatCoalKgPerGJ: Double?,
                    heatRatio: Double?, heatCoalTce: Double?, electricityCoalTce: Double?, heatCoalRate: Indicator,
                    grossGenerationCoalRate: Indicator, netSupplyCoalRate: Indicator, errors: [CHPCalculationError]) {
            self.basis = basis
            self.deliveryEfficiency = deliveryEfficiency
            self.efficiencyHeatCoalKgPerGJ = efficiencyHeatCoalKgPerGJ
            self.heatRatio = heatRatio
            self.heatCoalTce = heatCoalTce
            self.electricityCoalTce = electricityCoalTce
            self.heatCoalRate = heatCoalRate
            self.grossGenerationCoalRate = grossGenerationCoalRate
            self.netSupplyCoalRate = netSupplyCoalRate
            self.errors = errors
        }
    }

    public static func allocate(_ input: HeatAllocationInput) -> HeatAllocationResult {
        var errors: [CHPCalculationError] = []
        func check(_ body: () throws(CHPCalculationError) -> Double?) -> Double? {
            do { return try body() } catch { errors.append(error); return nil }
        }

        let total = check { () throws(CHPCalculationError) in
            try input.totalStandardCoalTce.map { v throws(CHPCalculationError) in
                try finite(v, .standardCoal, "总标准煤量"); try positive(v, .standardCoal, "总标准煤量"); return v
            }
        }
        let heat = check { () throws(CHPCalculationError) in
            try input.heatSupplyGJ.map { v throws(CHPCalculationError) in
                try finite(v, .heatSupply, "对外供热量"); try nonNegative(v, .heatSupply, "对外供热量"); return v
            }
        }
        var gross = check { () throws(CHPCalculationError) in
            try input.grossGenerationMWh.map { v throws(CHPCalculationError) in
                try finite(v, .grossGeneration, "发电量"); try nonNegative(v, .grossGeneration, "发电量"); return v
            }
        }
        var net = check { () throws(CHPCalculationError) in
            try input.netSupplyMWh.map { v throws(CHPCalculationError) in
                try finite(v, .netSupply, "供电量"); try nonNegative(v, .netSupply, "供电量"); return v
            }
        }
        if let g = gross, let n = net, n > g {
            errors.append(.init(.netExceedsGross, fields: [.netSupply, .grossGeneration],
                                message: "供电量大于发电量，与发电计算边界不符"))
            gross = nil
            net = nil
        }

        var ratio: Double?
        var heatCoal: Double?
        var deliveryEfficiency: Double?
        var efficiencyRate: Double?

        switch input.basis {
        case let .heatRatio(a):
            ratio = check { () throws(CHPCalculationError) in
                try finite(a, .heatRatio, "供热比")
                guard (0...1).contains(a) else {
                    throw .init(.fractionOutOfRange, fields: [.heatRatio], message: "供热比必须在 0–100% 之间")
                }
                if let q = heat, (q == 0) != (a == 0) {
                    throw .init(.inconsistentAllocation, fields: [.heatRatio, .heatSupply],
                                message: q == 0 ? "供热量为 0 而供热比大于 0，分摊不成立"
                                                : "供热量大于 0 而供热比为 0，分摊不成立")
                }
                return a
            }
        case let .referenceHeat(reference):
            ratio = check { () throws(CHPCalculationError) in
                try finite(reference, .referenceHeat, "总耗热量")
                try positive(reference, .referenceHeat, "总耗热量")
                guard let q = heat else { return nil }
                guard q <= reference else {
                    throw .init(.heatExceedsReference, fields: [.heatSupply, .referenceHeat],
                                message: "供热量大于总耗热量，供热比将超过 100%")
                }
                return q / reference
            }
        case let .efficiency(boiler, pipeline, exchanger):
            deliveryEfficiency = check { () throws(CHPCalculationError) in
                var eta = try efficiency(boiler, .boilerEfficiency, "锅炉效率")
                    * (try efficiency(pipeline, .pipelineEfficiency, "管道效率"))
                if let exchanger { eta *= try efficiency(exchanger, .heatExchangerEfficiency, "换热效率") }
                return eta
            }
            if let eta = deliveryEfficiency {
                efficiencyRate = 1_000 / (standardCoalGJPerTce * eta)
                if let q = heat {
                    let bh = q / (standardCoalGJPerTce * eta)
                    if let b = total {
                        if bh > b {
                            errors.append(.init(.heatCoalExceedsTotal, fields: [.heatSupply, .standardCoal],
                                                message: "按所填效率反算的供热煤量大于总标准煤量，请核对供热量、效率或煤量的计算边界"))
                        } else {
                            heatCoal = bh
                            ratio = bh / b
                        }
                    } else {
                        heatCoal = bh
                    }
                }
            }
        }

        if case .efficiency = input.basis {} else if let a = ratio, let b = total {
            heatCoal = b * a
        }
        let electricityCoal: Double? = {
            guard let b = total, let bh = heatCoal else { return nil }
            if case .efficiency = input.basis, ratio == nil { return nil }
            return b - bh
        }()

        var heatRate: Indicator = .unavailable
        if let q = heat, let bh = heatCoal {
            heatRate = q > 0 ? .value(bh * 1_000 / q) : (bh == 0 ? .notApplicable : .unavailable)
        } else if heat == 0 {
            heatRate = .notApplicable
        }

        func electricRate(_ w: Double?, _ field: Field, _ name: String) -> Indicator {
            guard let w else { return .unavailable }
            guard w > 0 else { return .notApplicable }
            guard let be = electricityCoal else { return .unavailable }
            if be == 0 {
                errors.append(.init(.inconsistentAllocation, fields: [field, .heatRatio],
                                    message: "\(name)大于 0 而发电分摊煤量为 0，分摊不成立"))
                return .unavailable
            }
            return .value(be * 1_000 / w)
        }
        let grossRate = electricRate(gross, .grossGeneration, "发电量")
        let netRate = electricRate(net, .netSupply, "供电量")

        let numbers = [ratio, heatCoal, electricityCoal, efficiencyRate, heatRate.value, grossRate.value, netRate.value]
        guard numbers.allSatisfy({ $0?.isFinite ?? true }) else {
            return HeatAllocationResult(basis: input.basis, deliveryEfficiency: nil, efficiencyHeatCoalKgPerGJ: nil,
                                    heatRatio: nil, heatCoalTce: nil, electricityCoalTce: nil,
                                    heatCoalRate: .unavailable, grossGenerationCoalRate: .unavailable,
                                    netSupplyCoalRate: .unavailable,
                                    errors: errors + [.init(.nonFiniteResult, fields: [.standardCoal],
                                                            message: "分摊计算结果超出数值范围")])
        }
        return HeatAllocationResult(basis: input.basis, deliveryEfficiency: deliveryEfficiency,
                                efficiencyHeatCoalKgPerGJ: efficiencyRate, heatRatio: ratio, heatCoalTce: heatCoal,
                                electricityCoalTce: electricityCoal, heatCoalRate: heatRate,
                                grossGenerationCoalRate: grossRate, netSupplyCoalRate: netRate, errors: errors)
    }

    // MARK: - Validation helpers

    private static func finite(_ v: Double, _ field: Field, _ name: String) throws(CHPCalculationError) {
        guard v.isFinite else { throw .init(.nonFiniteInput, fields: [field], message: "\(name)必须为有限数值") }
    }

    private static func positive(_ v: Double, _ field: Field, _ name: String) throws(CHPCalculationError) {
        guard v > 0 else { throw .init(.nonPositiveQuantity, fields: [field], message: "\(name)必须大于 0") }
    }

    private static func nonNegative(_ v: Double, _ field: Field, _ name: String) throws(CHPCalculationError) {
        guard v >= 0 else { throw .init(.negativeQuantity, fields: [field], message: "\(name)不能为负数") }
    }

    private static func efficiency(_ v: Double, _ field: Field, _ name: String) throws(CHPCalculationError) -> Double {
        try finite(v, field, name)
        guard v > 0, v <= 1 else {
            throw .init(.efficiencyOutOfRange, fields: [field], message: "\(name)必须大于 0 且不超过 100%")
        }
        return v
    }

    private static func fixed(_ v: Double?) -> String {
        v.map { String(format: "%.2f", $0) } ?? "—"
    }
}
