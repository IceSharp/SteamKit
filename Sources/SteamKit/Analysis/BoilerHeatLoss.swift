import Foundation

// R5 锅炉效率（反平衡法）：分项热损失 q2~q6 的独立取值、未燃碳 q4、燃烧物料平衡、
// 排烟热损失 q2 与 CO 未完全燃烧损失 q3。所有热损失均以收到基低位发热量 Qnet,ar 为
// 基准（qi = Qi / Qnet,ar × 100，单位为百分点）。不含任何默认热损失、设备判断或经济估算。
// 公式、常数及来源见 Validation/boiler-efficiency.md。

/// 锅炉效率计算（R5）的输入或求解问题。`fields` 指向需要修改的输入。
public struct BoilerCalculationError: Error, Codable, Sendable, Equatable, LocalizedError {
    public enum Code: String, Codable, Sendable {
        case nonFiniteInput = "NON_FINITE_INPUT"
        case negativeHeatLoss = "NEGATIVE_HEAT_LOSS"
        case heatLossOutOfRange = "HEAT_LOSS_OUT_OF_RANGE"
        /// 已知热损失合计 ≥ 100%。
        case totalLossNotBelow100 = "TOTAL_LOSS_NOT_BELOW_100"
        case nonPositiveHeatingValue = "NON_POSITIVE_HEATING_VALUE"
        case componentOutOfRange = "COMPONENT_OUT_OF_RANGE"
        /// 元素分析各项（不含氧）合计超过 100%（超出化验修约容差）。
        case compositionExceeds100 = "COMPOSITION_EXCEEDS_100"
        case ashShareOutOfRange = "ASH_SHARE_OUT_OF_RANGE"
        case carbonContentOutOfRange = "CARBON_CONTENT_OUT_OF_RANGE"
        /// 份额大于 0 的灰渣流缺少含碳量（不按 0 处理）。
        case missingAshCarbon = "MISSING_ASH_CARBON"
        case unburnedCarbonExceedsFuelCarbon = "UNBURNED_CARBON_EXCEEDS_FUEL_CARBON"
        case oxygenOutOfRange = "OXYGEN_OUT_OF_RANGE"
        case carbonMonoxideOutOfRange = "CARBON_MONOXIDE_OUT_OF_RANGE"
        case temperatureOutOfRange = "TEMPERATURE_OUT_OF_RANGE"
        case flueGasNotAboveReference = "FLUE_GAS_NOT_ABOVE_REFERENCE"
        case humidityInvalid = "HUMIDITY_INVALID"
        /// 物料平衡缺少该项计算所需的量（如未输入 CO 或空气含湿量）。
        case missingBalanceQuantity = "MISSING_BALANCE_QUANTITY"
        case nonFiniteResult = "NON_FINITE_RESULT"
    }

    public enum Field: String, Codable, Sendable, CaseIterable {
        case q2, q3, q4, q5, q6
        case lowerHeatingValue, ash, moisture, carbon, hydrogen, nitrogen, sulfur
        case flyAshCarbon, bottomAshCarbon, flyAshShare
        case flueGasTemperature, flueGasOxygen, flueGasCO, referenceAirTemperature, relativeHumidity, atmosphericPressure
    }

    public enum Category: String, Codable, Sendable {
        case invalidInput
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
        code == .nonFiniteResult ? .calculationFailure : .invalidInput
    }

    public var errorDescription: String? { message }
}

extension BoilerAnalyzer {
    public typealias CalculationError = BoilerCalculationError
    private typealias Field = BoilerCalculationError.Field

    // MARK: - Constants

    /// 未燃碳发热量 (kJ/kg)。ASME PTC 4 的未燃碳取值 14,500 Btu/lb（× 2.326 = 33,727 kJ/kg）；
    /// 碳无氢，高低位相同。该值为试验规程约定值，高于石墨燃烧热（约 32,764 kJ/kg）。
    /// 未核对 GB/T 10184-2025 原文，见 Validation/boiler-efficiency.md。
    public static let carbonHeatingValueKJPerKg: Double = 33_727.0

    /// 元素分析合计容差（百分点）：氧（差减）在 [−0.05, 0) 内视为化验修约，按原值参与计算，不归一化。
    public static let compositionClosureTolerancePercent: Double = 0.05

    /// 标准状态（0 ℃、101.325 kPa）理想气体摩尔体积 (m³/kmol)，CODATA 2018。仅用于 Nm³ 显示。
    public static let normalMolarVolumeM3PerKmol: Double = 22.413_969_54

    /// 干空气摩尔组成（U.S. Standard Atmosphere 1976）：O₂ 0.209476、Ar 0.00934、CO₂ 0.000314，
    /// 其余（含微量 Ne 等）计为 N₂。
    public static let dryAirO2Fraction: Double = 0.209_476
    public static let dryAirArgonFraction: Double = 0.009_34
    public static let dryAirCO2Fraction: Double = 0.000_314
    public static var dryAirN2Fraction: Double { 1 - dryAirO2Fraction - dryAirArgonFraction - dryAirCO2Fraction }

    /// CO → CO₂ 燃烧热 (kJ/mol, 298.15 K)：NIST-JANAF ΔfH°(CO₂) −393.522、ΔfH°(CO) −110.527。
    public static let carbonMonoxideHeatOfCombustionKJPerMol: Double = 393.522 - 110.527

    /// 气体焓多项式适用温度 (K)：NASA TM-4513 低温段 200–1000 K（SO₂ 为 300–1000 K，
    /// 200 K 外推与 JANAF 偏差 0.014 kJ/mol）。
    public static let gasEnthalpyRangeK: ClosedRange<Double> = 200...1000

    // IUPAC 常规原子量 (g/mol = kg/kmol)。
    static let molarMassC = 12.011
    static let molarMassH = 1.008
    static let molarMassO2 = 31.998
    static let molarMassN2 = 28.014
    static let molarMassS = 32.06
    static let molarMassH2O = 18.015

    // MARK: - Heat-loss values and reverse balance

    public enum HeatLoss: String, Codable, Sendable, CaseIterable, Comparable {
        case q2, q3, q4, q5, q6

        public var symbol: String {
            switch self {
            case .q2: "q₂"
            case .q3: "q₃"
            case .q4: "q₄"
            case .q5: "q₅"
            case .q6: "q₆"
            }
        }

        public var title: String {
            switch self {
            case .q2: "排烟热损失"
            case .q3: "气体未完全燃烧热损失"
            case .q4: "固体未完全燃烧热损失"
            case .q5: "锅炉散热损失"
            case .q6: "灰渣物理热损失"
            }
        }

        public static func < (lhs: Self, rhs: Self) -> Bool {
            allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
        }

        var field: BoilerCalculationError.Field {
            switch self {
            case .q2: .q2
            case .q3: .q3
            case .q4: .q4
            case .q5: .q5
            case .q6: .q6
            }
        }
    }

    /// 参与效率计算的热损失来源。
    public enum LossSource: String, Codable, Sendable {
        /// 用户提供（试验报告或其他计算），本模块未核验。
        case direct
        /// 由本模块按完整定义分项计算。
        case calculated
        /// 由本模块按明确简化口径计算（如 q3 仅计 CO）。
        case simplified

        public var title: String {
            switch self {
            case .direct: "直接输入"
            case .calculated: "分项计算"
            case .simplified: "简化计算"
            }
        }
    }

    public struct LossValue: Codable, Sendable, Equatable {
        /// 百分点：5.20 表示 5.20%。
        public let percent: Double
        public let source: LossSource

        public init(percent: Double, source: LossSource) {
            self.percent = percent
            self.source = source
        }
    }

    /// 反平衡结果：五项齐全才给出总热损失与效率；否则只给已知热损失小计。
    public struct ReverseBalanceResult: Codable, Sendable, Equatable {
        public let values: [HeatLoss: LossValue]
        public let missing: [HeatLoss]
        /// 已知各项之和（百分点）。
        public let knownLossSubtotalPercent: Double
        public let totalLossPercent: Double?
        public let efficiencyPercent: Double?
        /// 0–1，供既有 SteamKit 调用方使用。
        public let efficiency: Double?

        public var isComplete: Bool { missing.isEmpty }
    }

    /// 单项热损失校验：有限、≥ 0、< 100（百分点）。0 为合法显式值。
    public static func validatedHeatLossPercent(_ value: Double, for loss: HeatLoss)
        throws(BoilerCalculationError) -> Double {
        guard value.isFinite else {
            throw .init(.nonFiniteInput, fields: [loss.field], message: "\(loss.symbol) 必须为有限数值")
        }
        guard value >= 0 else {
            throw .init(.negativeHeatLoss, fields: [loss.field], message: "\(loss.symbol) 不能为负数")
        }
        guard value < 100 else {
            throw .init(.heatLossOutOfRange, fields: [loss.field], message: "\(loss.symbol) 必须小于 100%")
        }
        return value
    }

    /// η = 100 − (q2 + q3 + q4 + q5 + q6)。缺项不补 0；缺项时只返回已知热损失小计。
    public static func reverseBalance(_ values: [HeatLoss: LossValue])
        throws(BoilerCalculationError) -> ReverseBalanceResult {
        var subtotal = 0.0
        for loss in HeatLoss.allCases {
            if let value = values[loss] {
                subtotal += try validatedHeatLossPercent(value.percent, for: loss)
            }
        }
        let present = HeatLoss.allCases.filter { values[$0] != nil }
        guard subtotal < 100 else {
            throw .init(.totalLossNotBelow100, fields: present.map(\.field),
                        message: "热损失合计必须小于 100%")
        }
        let missing = HeatLoss.allCases.filter { values[$0] == nil }
        let complete = missing.isEmpty
        let efficiency = complete ? 100 - subtotal : nil
        return ReverseBalanceResult(values: values, missing: missing, knownLossSubtotalPercent: subtotal,
                                    totalLossPercent: complete ? subtotal : nil,
                                    efficiencyPercent: efficiency, efficiency: efficiency.map { $0 / 100 })
    }

    // MARK: - Fuel

    /// 收到基低位发热量 Qnet,ar (kJ/kg)：有限且 > 0。
    public static func validatedLowerHeatingValue(_ kJPerKg: Double) throws(BoilerCalculationError) -> Double {
        guard kJPerKg.isFinite else {
            throw .init(.nonFiniteInput, fields: [.lowerHeatingValue], message: "收到基低位发热量必须为有限数值")
        }
        guard kJPerKg > 0 else {
            throw .init(.nonPositiveHeatingValue, fields: [.lowerHeatingValue], message: "收到基低位发热量必须大于 0")
        }
        return kJPerKg
    }

    /// 收到基（ar）元素分析，质量百分数。Har 为元素氢（不含水分中的氢），Sar 为全硫，
    /// Oar 按差减法：Oar = 100 − Car − Har − Nar − Sar − Aar − Mar。
    public struct UltimateAnalysis: Codable, Sendable, Equatable {
        public let carbonPercent: Double
        public let hydrogenPercent: Double
        public let nitrogenPercent: Double
        public let sulfurPercent: Double
        public let ashPercent: Double
        public let moisturePercent: Double

        public init(carbonPercent: Double, hydrogenPercent: Double, nitrogenPercent: Double,
                    sulfurPercent: Double, ashPercent: Double, moisturePercent: Double) {
            self.carbonPercent = carbonPercent
            self.hydrogenPercent = hydrogenPercent
            self.nitrogenPercent = nitrogenPercent
            self.sulfurPercent = sulfurPercent
            self.ashPercent = ashPercent
            self.moisturePercent = moisturePercent
        }

        public var oxygenByDifferencePercent: Double {
            100 - carbonPercent - hydrogenPercent - nitrogenPercent - sulfurPercent - ashPercent - moisturePercent
        }
    }

    /// 各组分有限且在 [0, 100]；差减氧不得低于 −容差。不归一化、不补 0。
    public static func validate(_ fuel: UltimateAnalysis) throws(BoilerCalculationError) {
        let parts: [(Double, Field, String)] = [
            (fuel.carbonPercent, .carbon, "元素碳"), (fuel.hydrogenPercent, .hydrogen, "元素氢"),
            (fuel.nitrogenPercent, .nitrogen, "元素氮"), (fuel.sulfurPercent, .sulfur, "全硫"),
            (fuel.ashPercent, .ash, "收到基灰分"), (fuel.moisturePercent, .moisture, "全水分"),
        ]
        for (value, field, name) in parts {
            guard value.isFinite else {
                throw .init(.nonFiniteInput, fields: [field], message: "\(name)必须为有限数值")
            }
            guard (0...100).contains(value) else {
                throw .init(.componentOutOfRange, fields: [field], message: "\(name)必须在 0–100% 之间")
            }
        }
        guard fuel.oxygenByDifferencePercent >= -compositionClosureTolerancePercent else {
            throw .init(.compositionExceeds100, fields: parts.map(\.1),
                        message: "元素分析（C、H、N、S、A、M）合计超过 100%，差减氧为负")
        }
    }

    // MARK: - q4 solid incomplete combustion

    /// 两股灰渣流（飞灰、炉渣）的未燃碳平衡。含碳量为灰渣样品中残碳的质量百分数（不是烧失量）；
    /// 飞灰份额为总灰量分配给飞灰的百分数，炉渣份额 = 100 − 飞灰份额。
    public struct AshCarbonInput: Codable, Sendable, Equatable {
        public let lowerHeatingValueKJPerKg: Double
        public let ashPercent: Double
        public let flyAshSharePercent: Double
        /// 份额为 0 的流可为 nil；份额 > 0 时必须提供。
        public let flyAshCarbonPercent: Double?
        public let bottomAshCarbonPercent: Double?

        public init(lowerHeatingValueKJPerKg: Double, ashPercent: Double, flyAshSharePercent: Double,
                    flyAshCarbonPercent: Double?, bottomAshCarbonPercent: Double?) {
            self.lowerHeatingValueKJPerKg = lowerHeatingValueKJPerKg
            self.ashPercent = ashPercent
            self.flyAshSharePercent = flyAshSharePercent
            self.flyAshCarbonPercent = flyAshCarbonPercent
            self.bottomAshCarbonPercent = bottomAshCarbonPercent
        }
    }

    public struct SolidLossResult: Codable, Sendable, Equatable {
        public let flyAshSharePercent: Double
        public let bottomAshSharePercent: Double
        /// 未燃碳，kg / 100 kg 收到基燃料。
        public let unburnedCarbonPercentOfFuel: Double
        public let flyAshContributionPercent: Double
        public let bottomAshContributionPercent: Double
        /// = 飞灰贡献 + 炉渣贡献（百分点）。
        public let q4Percent: Double
    }

    /// q4 = Hc × Aar / Qnet,ar × [a_fh × C_fh/(100 − C_fh) + a_lz × C_lz/(100 − C_lz)]
    /// （Aar、C 为百分数，a 为份额 0–1，Hc = 33,727 kJ/kg）。
    public static func solidIncompleteCombustionLoss(_ input: AshCarbonInput)
        throws(BoilerCalculationError) -> SolidLossResult {
        let q = try validatedLowerHeatingValue(input.lowerHeatingValueKJPerKg)
        guard input.ashPercent.isFinite else {
            throw .init(.nonFiniteInput, fields: [.ash], message: "收到基灰分必须为有限数值")
        }
        guard input.ashPercent >= 0, input.ashPercent < 100 else {
            throw .init(.componentOutOfRange, fields: [.ash], message: "收到基灰分必须在 0–100% 之间")
        }
        guard input.flyAshSharePercent.isFinite else {
            throw .init(.nonFiniteInput, fields: [.flyAshShare], message: "飞灰份额必须为有限数值")
        }
        guard (0...100).contains(input.flyAshSharePercent) else {
            throw .init(.ashShareOutOfRange, fields: [.flyAshShare], message: "飞灰份额必须在 0–100% 之间")
        }
        let flyShare = input.flyAshSharePercent / 100
        let bottomShare = 1 - flyShare

        func term(_ share: Double, _ carbon: Double?, _ field: Field, _ name: String)
            throws(BoilerCalculationError) -> Double {
            guard share > 0 else { return 0 }
            guard let carbon else {
                throw .init(.missingAshCarbon, fields: [field], message: "\(name)份额大于 0，需要\(name)含碳量")
            }
            guard carbon.isFinite else {
                throw .init(.nonFiniteInput, fields: [field], message: "\(name)含碳量必须为有限数值")
            }
            guard carbon >= 0, carbon < 100 else {
                throw .init(.carbonContentOutOfRange, fields: [field], message: "\(name)含碳量必须在 0 至小于 100% 之间")
            }
            return share * carbon / (100 - carbon)
        }
        let fly = try term(flyShare, input.flyAshCarbonPercent, .flyAshCarbon, "飞灰")
        let bottom = try term(bottomShare, input.bottomAshCarbonPercent, .bottomAshCarbon, "炉渣")

        let flyCarbon = input.ashPercent * fly          // kg C / 100 kg fuel
        let bottomCarbon = input.ashPercent * bottom
        let flyLoss = carbonHeatingValueKJPerKg * flyCarbon / q
        let bottomLoss = carbonHeatingValueKJPerKg * bottomCarbon / q
        let total = flyLoss + bottomLoss
        guard [flyLoss, bottomLoss, total].allSatisfy(\.isFinite) else {
            throw .init(.nonFiniteResult, fields: [.q4], message: "q₄ 计算结果无效")
        }
        return SolidLossResult(flyAshSharePercent: input.flyAshSharePercent,
                               bottomAshSharePercent: bottomShare * 100,
                               unburnedCarbonPercentOfFuel: flyCarbon + bottomCarbon,
                               flyAshContributionPercent: flyLoss, bottomAshContributionPercent: bottomLoss,
                               q4Percent: total)
    }

    /// 由已给定的 q4 反算未燃碳（kg / 100 kg 燃料）：Cu = q4 × Qnet,ar / Hc，即 q4 全部视为未燃碳。
    public static func unburnedCarbonPercentOfFuel(q4Percent: Double, lowerHeatingValueKJPerKg: Double)
        throws(BoilerCalculationError) -> Double {
        let q4 = try validatedHeatLossPercent(q4Percent, for: .q4)
        let q = try validatedLowerHeatingValue(lowerHeatingValueKJPerKg)
        return q4 * q / carbonHeatingValueKJPerKg
    }

    // MARK: - Combustion material balance

    /// 燃烧物料平衡输入。O₂、CO 为同一测点的干基体积分数（实测值，非折算至基准氧量）。
    public struct CombustionInput: Codable, Sendable, Equatable {
        public let fuel: UltimateAnalysis
        /// 未燃碳，kg / 100 kg 燃料（由灰渣含碳或 q4 得到），从燃料碳中扣除一次。
        public let unburnedCarbonPercentOfFuel: Double
        /// 干基 O₂ (%)。
        public let flueGasO2DryPercent: Double
        /// 干基 CO (ppm)；nil 时物料平衡不计 CO，且不能计算 q3。
        public let flueGasCODryPPM: Double?
        /// 燃烧空气含湿量 (kg/kg 干空气)；nil 时不计算烟气水蒸气，不能计算 q2。
        public let airHumidityRatio: Double?

        public init(fuel: UltimateAnalysis, unburnedCarbonPercentOfFuel: Double, flueGasO2DryPercent: Double,
                    flueGasCODryPPM: Double?, airHumidityRatio: Double?) {
            self.fuel = fuel
            self.unburnedCarbonPercentOfFuel = unburnedCarbonPercentOfFuel
            self.flueGasO2DryPercent = flueGasO2DryPercent
            self.flueGasCODryPPM = flueGasCODryPPM
            self.airHumidityRatio = airHumidityRatio
        }
    }

    /// 干烟气各组分，kmol / kg 收到基燃料。
    public struct DryFlueGas: Codable, Sendable, Equatable {
        public let co2: Double
        public let co: Double
        public let so2: Double
        /// 燃料氮 + 空气氮。
        public let n2: Double
        public let ar: Double
        public let o2: Double

        public var total: Double { co2 + co + so2 + n2 + ar + o2 }
    }

    public struct WaterVapor: Codable, Sendable, Equatable {
        public let fromHydrogen: Double
        public let fromFuelMoisture: Double
        public let fromCombustionAir: Double

        public var total: Double { fromHydrogen + fromFuelMoisture + fromCombustionAir }
    }

    /// 全部物质的量为 kmol / kg 收到基燃料；`…Nm3PerKg` 为 0 ℃、101.325 kPa 理想气体体积。
    public struct CombustionBalance: Codable, Sendable, Equatable {
        public let oxygenByDifferencePercent: Double
        /// 实际燃尽碳，kg / 100 kg 燃料 = Car − 未燃碳。
        public let burnedCarbonPercent: Double
        public let theoreticalO2: Double
        /// 按燃尽碳计算的理论干空气量。
        public let theoreticalDryAir: Double
        public let actualDryAir: Double
        /// α = 实际干空气 / 理论干空气。
        public let excessAirRatio: Double
        public let dryFlueGas: DryFlueGas
        public let includesCO: Bool
        /// nil：未提供空气含湿量。
        public let waterVapor: WaterVapor?

        public var theoreticalDryAirNm3PerKg: Double { theoreticalDryAir * BoilerAnalyzer.normalMolarVolumeM3PerKmol }
        public var actualDryAirNm3PerKg: Double { actualDryAir * BoilerAnalyzer.normalMolarVolumeM3PerKmol }
        public var dryFlueGasNm3PerKg: Double { dryFlueGas.total * BoilerAnalyzer.normalMolarVolumeM3PerKmol }
        public var waterVaporNm3PerKg: Double? { waterVapor.map { $0.total * BoilerAnalyzer.normalMolarVolumeM3PerKmol } }
        /// 干基 CO₂ 体积分数（0–1）。
        public var co2DryFraction: Double { dryFlueGas.co2 / dryFlueGas.total }
        /// 湿烟气中水蒸气体积分数（0–1）。
        public var waterVaporWetFraction: Double? {
            waterVapor.map { $0.total / ($0.total + dryFlueGas.total) }
        }
    }

    /// 燃烧空气含湿量 (kg/kg 干空气)，复用 `AirProperties.humidAir(dryBulbC:relativeHumidity:pressureKPa:)`。
    public static func combustionAirHumidityRatio(airTemperatureC: Double, relativeHumidityPercent: Double,
                                                  pressureKPa: Double) throws(BoilerCalculationError) -> Double {
        guard airTemperatureC.isFinite, relativeHumidityPercent.isFinite, pressureKPa.isFinite else {
            throw .init(.nonFiniteInput, fields: [.referenceAirTemperature, .relativeHumidity, .atmosphericPressure],
                        message: "空气温度、相对湿度与大气压必须为有限数值")
        }
        do {
            return try AirProperties.humidAir(dryBulbC: airTemperatureC, relativeHumidity: relativeHumidityPercent,
                                              pressureKPa: pressureKPa).humidityRatio
        } catch let error as AirPropertiesError {
            let fields: [Field] = switch error {
            case .relativeHumidityOutOfRange: [.relativeHumidity]
            case .pressureOutOfRange, .nonPositivePressure: [.atmosphericPressure]
            case .vaporPressureExceedsTotal: [.relativeHumidity, .atmosphericPressure]
            default: [.referenceAirTemperature]
            }
            throw .init(.humidityInvalid, fields: fields, message: "空气含湿量无法计算：\(error.localizedDescription)")
        } catch {
            throw .init(.humidityInvalid, fields: [.relativeHumidity], message: "空气含湿量无法计算")
        }
    }

    /// 元素化学计量物料平衡（每 kg 收到基燃料）：
    /// 燃尽碳 → CO₂/CO，H → H₂O，S → SO₂，燃料 N → N₂，O 抵减需氧；空气按干空气组成，
    /// 由实测干基 O₂ 与 CO 联立解得实际空气量与干烟气量（闭式解，见 Validation 文档）。
    public static func combustionBalance(_ input: CombustionInput) throws(BoilerCalculationError) -> CombustionBalance {
        let fuel = input.fuel
        try validate(fuel)
        let cu = input.unburnedCarbonPercentOfFuel
        guard cu.isFinite, cu >= 0 else {
            throw .init(.nonFiniteInput, fields: [.q4], message: "未燃碳必须为有限非负数值")
        }
        let burned = fuel.carbonPercent - cu
        guard burned > 0 else {
            throw .init(.unburnedCarbonExceedsFuelCarbon, fields: [.carbon, .q4],
                        message: "未燃碳（\(cu) kg/100 kg）不小于燃料元素碳，物料平衡不成立")
        }
        let yO2 = input.flueGasO2DryPercent / 100
        guard input.flueGasO2DryPercent.isFinite else {
            throw .init(.nonFiniteInput, fields: [.flueGasOxygen], message: "排烟氧量必须为有限数值")
        }
        guard yO2 >= 0, yO2 < dryAirO2Fraction else {
            throw .init(.oxygenOutOfRange, fields: [.flueGasOxygen],
                        message: "排烟干基氧量必须在 0 至小于 \(dryAirO2Fraction * 100)% 之间")
        }
        var yCO = 0.0
        if let ppm = input.flueGasCODryPPM {
            guard ppm.isFinite else {
                throw .init(.nonFiniteInput, fields: [.flueGasCO], message: "排烟 CO 必须为有限数值")
            }
            guard ppm >= 0, ppm < 1_000_000 else {
                throw .init(.carbonMonoxideOutOfRange, fields: [.flueGasCO], message: "排烟 CO 必须为非负 ppm 值")
            }
            yCO = ppm / 1_000_000
        }
        if let w = input.airHumidityRatio {
            guard w.isFinite, w >= 0 else {
                throw .init(.humidityInvalid, fields: [.relativeHumidity], message: "空气含湿量必须为有限非负数值")
            }
        }

        let x = dryAirO2Fraction
        let nC = burned / 100 / molarMassC
        let nS = fuel.sulfurPercent / 100 / molarMassS
        let nNf = fuel.nitrogenPercent / 100 / molarMassN2
        let oxygen = fuel.oxygenByDifferencePercent
        let nTh = nC + fuel.hydrogenPercent / 100 / (4 * molarMassH) + nS - oxygen / 100 / molarMassO2
        guard nTh > 0 else {
            throw .init(.nonFiniteResult, fields: [.carbon, .hydrogen], message: "理论需氧量不为正，元素分析不成立")
        }
        // Products other than air inerts and residual O₂: carbon (CO₂ + CO), SO₂, fuel N₂.
        let p = nC + nS + nNf
        let denominator = x - yO2 + yCO * (1 - x) / 2
        let dry = ((1 - x) * nTh + x * p) / denominator
        let nCO = yCO * dry
        let air = dry * (1 - yCO / 2) - p + nTh
        let co2Fuel = nC - nCO
        guard co2Fuel >= 0 else {
            throw .init(.carbonMonoxideOutOfRange, fields: [.flueGasCO], message: "排烟 CO 超过燃尽碳可生成的量")
        }
        let gas = DryFlueGas(co2: co2Fuel + dryAirCO2Fraction * air, co: nCO, so2: nS,
                             n2: nNf + dryAirN2Fraction * air, ar: dryAirArgonFraction * air, o2: yO2 * dry)
        let water = input.airHumidityRatio.map { w in
            WaterVapor(fromHydrogen: fuel.hydrogenPercent / 100 / (2 * molarMassH),
                       fromFuelMoisture: fuel.moisturePercent / 100 / molarMassH2O,
                       fromCombustionAir: w * air / AirProperties.waterToAirMolarMassRatio)
        }
        let theoreticalAir = nTh / x
        let numbers = [dry, air, nCO, gas.total, theoreticalAir, water?.total ?? 0]
        guard denominator > 0, numbers.allSatisfy({ $0.isFinite && $0 >= 0 }), air > 0 else {
            throw .init(.nonFiniteResult, fields: [.flueGasOxygen, .flueGasCO], message: "燃烧物料平衡无有效解")
        }
        return CombustionBalance(oxygenByDifferencePercent: oxygen, burnedCarbonPercent: burned,
                                 theoreticalO2: nTh, theoreticalDryAir: theoreticalAir, actualDryAir: air,
                                 excessAirRatio: air / theoreticalAir, dryFlueGas: gas,
                                 includesCO: input.flueGasCODryPPM != nil, waterVapor: water)
    }

    // MARK: - q2 flue gas loss

    public struct FlueGasLossResult: Codable, Sendable, Equatable {
        public let flueGasTemperatureC: Double
        public let referenceAirTemperatureC: Double
        /// 干烟气显热 (kJ/kg 燃料)。
        public let dryGasHeatKJPerKg: Double
        /// 水蒸气显热 (kJ/kg 燃料)，不含汽化潜热（低位发热量基准）。
        public let waterVaporHeatKJPerKg: Double
        public var totalHeatKJPerKg: Double { dryGasHeatKJPerKg + waterVaporHeatKJPerKg }
        public let q2Percent: Double
    }

    /// Q2 = Σ nᵢ [Hᵢ(t_py) − Hᵢ(t₀)]，理想气体焓（NASA 多项式），基准温度 t₀ 为进入锅炉的空气温度；
    /// q2 = Q2 / Qnet,ar × 100。
    public static func flueGasHeatLoss(balance: CombustionBalance, flueGasTemperatureC: Double,
                                       referenceAirTemperatureC: Double, lowerHeatingValueKJPerKg: Double)
        throws(BoilerCalculationError) -> FlueGasLossResult {
        let q = try validatedLowerHeatingValue(lowerHeatingValueKJPerKg)
        guard let water = balance.waterVapor else {
            throw .init(.missingBalanceQuantity, fields: [.relativeHumidity], message: "q₂ 计算需要燃烧空气湿度")
        }
        let tFlue = try kelvin(flueGasTemperatureC, .flueGasTemperature, "排烟温度")
        let tRef = try kelvin(referenceAirTemperatureC, .referenceAirTemperature, "基准空气温度")
        guard tFlue > tRef else {
            throw .init(.flueGasNotAboveReference, fields: [.flueGasTemperature, .referenceAirTemperature],
                        message: "排烟温度必须高于基准空气温度")
        }
        let g = balance.dryFlueGas
        let dry: [(GasSpecies, Double)] = [(.co2, g.co2), (.co, g.co), (.so2, g.so2), (.n2, g.n2), (.ar, g.ar), (.o2, g.o2)]
        // kmol/kg × kJ/mol × 1000 mol/kmol = kJ/kg.
        let dryHeat = dry.reduce(0.0) { $0 + $1.1 * $1.0.enthalpyChangeKJPerMol(from: tRef, to: tFlue) * 1000 }
        let waterHeat = water.total * GasSpecies.h2o.enthalpyChangeKJPerMol(from: tRef, to: tFlue) * 1000
        let q2 = (dryHeat + waterHeat) / q * 100
        guard dryHeat.isFinite, waterHeat.isFinite, q2.isFinite else {
            throw .init(.nonFiniteResult, fields: [.q2], message: "q₂ 计算结果无效")
        }
        return FlueGasLossResult(flueGasTemperatureC: flueGasTemperatureC, referenceAirTemperatureC: referenceAirTemperatureC,
                                 dryGasHeatKJPerKg: dryHeat, waterVaporHeatKJPerKg: waterHeat, q2Percent: q2)
    }

    private static func kelvin(_ celsius: Double, _ field: Field, _ name: String) throws(BoilerCalculationError) -> Double {
        guard celsius.isFinite else {
            throw .init(.nonFiniteInput, fields: [field], message: "\(name)必须为有限数值")
        }
        let k = celsius + 273.15
        guard gasEnthalpyRangeK.contains(k) else {
            throw .init(.temperatureOutOfRange, fields: [field],
                        message: "\(name)超出气体焓数据范围（−73.15–726.85 ℃）")
        }
        return k
    }

    // MARK: - q3 gaseous incomplete combustion (CO only)

    public struct GaseousLossResult: Codable, Sendable, Equatable {
        /// kmol CO / kg 燃料。
        public let carbonMonoxide: Double
        public let heatKJPerKg: Double
        public let q3Percent: Double
    }

    /// 仅计 CO：Q3 = n_CO × ΔHc(CO)，q3 = Q3 / Qnet,ar × 100。物料平衡已按燃尽碳计，
    /// 不再乘 (100 − q4)/100。未计 H₂、CH₄ 等其他可燃气体。
    public static func carbonMonoxideLoss(balance: CombustionBalance, lowerHeatingValueKJPerKg: Double)
        throws(BoilerCalculationError) -> GaseousLossResult {
        let q = try validatedLowerHeatingValue(lowerHeatingValueKJPerKg)
        guard balance.includesCO else {
            throw .init(.missingBalanceQuantity, fields: [.flueGasCO], message: "q₃ 计算需要排烟 CO")
        }
        let heat = balance.dryFlueGas.co * carbonMonoxideHeatOfCombustionKJPerMol * 1000
        let q3 = heat / q * 100
        guard q3.isFinite else {
            throw .init(.nonFiniteResult, fields: [.q3], message: "q₃ 计算结果无效")
        }
        return GaseousLossResult(carbonMonoxide: balance.dryFlueGas.co, heatKJPerKg: heat, q3Percent: q3)
    }
}

// MARK: - Ideal-gas enthalpy (NASA 7-coefficient polynomials)

/// 低温段（200–1000 K；SO₂ 300–1000 K）NASA 7 系数，McBride, Gordon & Reno, NASA TM-4513 (1993)，
/// 经 Cantera nasa_gas.yaml 转录；H/(RT) = a1 + a2T/2 + a3T²/3 + a4T³/4 + a5T⁴/5 + a6/T。
/// 焓差与 NIST-JANAF 表在 200–600 K 内偏差 ≤ 0.005 kJ/mol（SO₂ 200 K 外推 0.014）。
enum GasSpecies: CaseIterable {
    case co2, co, so2, n2, ar, o2, h2o

    private static let gasConstant = 8.314_462_618e-3  // kJ/(mol·K)

    private var a: (Double, Double, Double, Double, Double) {
        switch self {
        case .n2: (3.53100528, -1.23660987e-04, -5.02999437e-07, 2.43530612e-09, -1.40881235e-12)
        case .o2: (3.78245636, -2.99673415e-03, 9.847302e-06, -9.68129508e-09, 3.24372836e-12)
        case .co2: (2.35677352, 8.98459677e-03, -7.12356269e-06, 2.45919022e-09, -1.43699548e-13)
        case .h2o: (4.19864056, -2.0364341e-03, 6.52040211e-06, -5.48797062e-09, 1.77197817e-12)
        case .so2: (3.2665338, 5.3237902e-03, 6.8437552e-07, -5.2810047e-09, 2.5590454e-12)
        case .co: (3.57953347, -6.1035368e-04, 1.01681433e-06, 9.07005884e-10, -9.04424499e-13)
        case .ar: (2.5, 0, 0, 0, 0)
        }
    }

    /// H(T) without the a6 constant (cancels in differences), kJ/mol.
    private func enthalpy(_ t: Double) -> Double {
        let (a1, a2, a3, a4, a5) = a
        return Self.gasConstant * t * (a1 + t * (a2 / 2 + t * (a3 / 3 + t * (a4 / 4 + t * a5 / 5))))
    }

    func enthalpyChangeKJPerMol(from t0: Double, to t1: Double) -> Double {
        enthalpy(t1) - enthalpy(t0)
    }
}
