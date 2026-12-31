import Foundation

// MARK: - State

/// 湿空气完整状态（理想气体混合物，ASHRAE Handbook—Fundamentals 2017 第 1 章口径）。
/// 含湿量、比焓、比容按每 kg 干空气计；密度按湿空气总质量计。
public struct HumidAirState: Sendable, Codable, Equatable {
    /// 干球温度 (℃)
    public let dryBulbC: Double
    /// 热力学湿球温度 (℃)。干球低于 0 ℃，或湿球根低于 0 ℃ 时为冰芯湿球。
    public let wetBulbC: Double
    /// 露点 (℃)。低于 0 ℃ 时为冰面霜点；绝干空气或霜点低于 −100 ℃ 时为 nil。
    public let dewPointC: Double?
    /// 相对湿度 (%)，0...100。干球低于 0 ℃ 时相对冰面，否则相对液水面。
    public let relativeHumidity: Double
    /// 含湿量 d (kg 水/kg 干空气)
    public let humidityRatio: Double
    /// 比焓 h (kJ/kg 干空气)，0 ℃ 干空气与 0 ℃ 液水为零点。
    public let enthalpy: Double
    /// 比容 (m³/kg 干空气)
    public let specificVolume: Double
    /// 密度 (kg 湿空气/m³)
    public let density: Double
    /// 水蒸气分压 (kPa)
    public let vaporPressureKPa: Double
    /// 干球温度下的饱和水蒸气压 (kPa)；负温为冰面。高温热风可超过总压。
    public let saturationVaporPressureKPa: Double
    /// 干球温度下干空气 cp (kJ/(kg·K))；超出 −40...400 ℃ 关联式范围时为 nil。
    public let dryAirCp: Double?
    /// 总压，绝压 (kPa)
    public let pressureKPa: Double

    /// 含湿量 d (kg 水/kg 干空气)，同 `humidityRatio`。
    public var humidityRatioKgPerKg: Double { humidityRatio }
    /// 含湿量 d (g 水/kg 干空气)
    public var humidityRatioGPerKg: Double { humidityRatio * 1000 }
    /// 与旧接口兼容：干球温度 (℃)
    public var temperatureC: Double { dryBulbC }
    /// 与旧接口兼容：总压，绝压 (MPa)
    public var pressureMPa: Double { pressureKPa / 1000 }
}

extension HumidAirState {
    /// 干球 + 相对湿度 (%)，见 `AirProperties.humidAir(dryBulbC:relativeHumidity:pressureKPa:)`。
    public static func fromDryBulbAndRelativeHumidity(
        dryBulbC: Double, relativeHumidity: Double,
        pressureKPa: Double = AirProperties.standardPressureKPa
    ) throws -> HumidAirState {
        try AirProperties.humidAir(dryBulbC: dryBulbC, relativeHumidity: relativeHumidity, pressureKPa: pressureKPa)
    }

    /// 干球 + 热力学湿球（干湿球计），见 `AirProperties.humidAir(dryBulbC:wetBulbC:pressureKPa:)`。
    public static func fromDryBulbAndWetBulb(
        dryBulbC: Double, wetBulbC: Double,
        pressureKPa: Double = AirProperties.standardPressureKPa
    ) throws -> HumidAirState {
        try AirProperties.humidAir(dryBulbC: dryBulbC, wetBulbC: wetBulbC, pressureKPa: pressureKPa)
    }

    /// 干球 + 露点，见 `AirProperties.humidAir(dryBulbC:dewPointC:pressureKPa:)`。
    public static func fromDryBulbAndDewPoint(
        dryBulbC: Double, dewPointC: Double,
        pressureKPa: Double = AirProperties.standardPressureKPa
    ) throws -> HumidAirState {
        try AirProperties.humidAir(dryBulbC: dryBulbC, dewPointC: dewPointC, pressureKPa: pressureKPa)
    }
}

/// 干空气理想气体状态，−40...400 ℃、10...200 kPa。
public struct DryAirState: Sendable, Codable, Equatable {
    /// 温度 (℃)
    public let temperatureC: Double
    /// 绝压 (kPa)
    public let pressureKPa: Double
    /// 定压比热 (kJ/(kg·K))
    public let cp: Double
    /// 比焓 (kJ/kg)，0 ℃ 为零点
    public let enthalpy: Double
    /// 密度 (kg/m³)
    public let density: Double
    /// 比容 (m³/kg)
    public let specificVolume: Double

    public init(temperatureC: Double, pressureKPa: Double = AirProperties.standardPressureKPa) throws {
        let density = try AirProperties.dryAirDensity(temperatureC: temperatureC, pressureKPa: pressureKPa)
        self.temperatureC = temperatureC
        self.pressureKPa = pressureKPa
        self.cp = try AirProperties.cpDryAir(temperatureC: temperatureC)
        self.enthalpy = try AirProperties.dryAirEnthalpy(temperatureC: temperatureC)
        self.density = density
        self.specificVolume = 1 / density
    }
}

// MARK: - Errors

/// 空气物性输入校验错误。数值求解失败仍以 `SteamError` 抛出。
public enum AirPropertiesError: LocalizedError, Sendable, Equatable {
    public enum Quantity: String, Sendable, Codable {
        case dryBulb = "干球温度"
        case wetBulb = "湿球温度"
        case dewPoint = "露点温度"
        case dryAir = "干空气温度"
    }

    case temperatureOutOfRange(Quantity, valueC: Double, range: ClosedRange<Double>)
    case nonPositivePressure(kPa: Double)
    case pressureOutOfRange(kPa: Double, range: ClosedRange<Double>)
    case relativeHumidityOutOfRange(percent: Double)
    case wetBulbAboveDryBulb(wetBulbC: Double, dryBulbC: Double)
    /// 湿球低于该干球下绝干空气的湿球，对应负含湿量。
    case wetBulbBelowDryAirLimit(wetBulbC: Double, limitC: Double?)
    case dewPointAboveDryBulb(dewPointC: Double, dryBulbC: Double)
    case vaporPressureExceedsTotal(vaporKPa: Double, totalKPa: Double)

    public var errorDescription: String? {
        switch self {
        case let .temperatureOutOfRange(quantity, value, range):
            return "\(quantity.rawValue) \(Self.format(value)) ℃ 超出 \(Self.format(range.lowerBound)) ~ \(Self.format(range.upperBound)) ℃"
        case let .nonPositivePressure(p):
            return "总压必须为正值（当前 \(Self.format(p)) kPa）"
        case let .pressureOutOfRange(p, range):
            return "总压 \(Self.format(p)) kPa 超出 \(Self.format(range.lowerBound)) ~ \(Self.format(range.upperBound)) kPa"
        case let .relativeHumidityOutOfRange(rh):
            return "相对湿度 \(Self.format(rh))% 超出 0 ~ 100%"
        case let .wetBulbAboveDryBulb(wet, dry):
            return "湿球温度 \(Self.format(wet)) ℃ 不得高于干球温度 \(Self.format(dry)) ℃"
        case let .wetBulbBelowDryAirLimit(wet, limit):
            let suffix = limit.map { "（该干球下绝干空气湿球约 \(Self.format($0)) ℃）" } ?? ""
            return "湿球温度 \(Self.format(wet)) ℃ 过低，对应负含湿量\(suffix)"
        case let .dewPointAboveDryBulb(dew, dry):
            return "露点温度 \(Self.format(dew)) ℃ 不得高于干球温度 \(Self.format(dry)) ℃"
        case let .vaporPressureExceedsTotal(pw, p):
            return "水蒸气分压 \(Self.format(pw)) kPa 不得达到总压 \(Self.format(p)) kPa"
        }
    }

    private static func format(_ value: Double) -> String {
        value.isFinite ? String(format: "%.2f", value) : "\(value)"
    }
}

// MARK: - AirProperties

/// 干空气与湿空气工程物性（理想气体，不含 CoolProp 增强因子及 virial 修正）。
///
/// - 饱和压力：液水面用 IAPWS-IF97 Region 4（`SteamTable`），冰面用 IAPWS R14-08(2011)；
///   与 ASHRAE 2017 采用的 IAPWS-95 基准一致到 0.01% 量级。
/// - 湿空气焓：ASHRAE 式 h = 1.006t + d(2501 + 1.86t)。
/// - 主接口：压力 kPa（绝压）、RH 百分数；`MPa` + RH 0...1 的旧接口保留并共用同一核心。
public enum AirProperties {
    /// 干空气气体常数，kJ/(kg·K)。
    public static let dryAirGasConstant: Double = 0.287042
    /// 水/干空气摩尔质量比。
    public static let waterToAirMolarMassRatio: Double = 0.621945
    /// 标准大气压 (kPa)。
    public static let standardPressureKPa: Double = 101.325

    /// 湿空气温度范围 (℃)：干球、湿球、露点。
    public static let humidAirTemperatureRangeC: ClosedRange<Double> = -100...200
    /// 理想气体模型总压范围 (kPa)。
    public static let pressureRangeKPa: ClosedRange<Double> = 10...200
    /// 干空气变比热关联式有效范围 (℃)：环境空气至空预器出口。
    public static let dryAirCpRangeC: ClosedRange<Double> = -40...400

    // MARK: Dry air

    /// cp₀(T) 四次多项式系数（τ = T/1000，T 为 K），kJ/(kg·K)。
    /// 对 Lemmon et al. (2000) 空气理想气体 cp₀（CoolProp 7.2.0 `CP0MASS`，−40...400 ℃ 每 5 ℃）
    /// 最小二乘拟合，最大相对偏差 0.011%。见 Scripts/export_psychrometric_reference.py。
    private static let cpCoefficients: [Double] = [
        1.006606424, 0.01060744145, -0.3814267012, 1.356434346, -0.9083368833,
    ]

    /// 干空气定压比热 cp (kJ/(kg·K))，−40...400 ℃。
    public static func cpDryAir(temperatureC t: Double) throws -> Double {
        try validate(t, .dryAir, in: dryAirCpRangeC)
        let tau = (t + 273.15) / 1000
        return cpCoefficients.reversed().reduce(0) { $0 * tau + $1 }
    }

    /// 干空气比焓 (kJ/kg)，`cpDryAir` 的解析积分，h(0 ℃) = 0；−40...400 ℃。
    public static func dryAirEnthalpy(temperatureC t: Double) throws -> Double {
        try validate(t, .dryAir, in: dryAirCpRangeC)
        // ∫cp dT = 1000·Σ cᵢ(τⁱ⁺¹ − τ₀ⁱ⁺¹)/(i+1)；幂差按 (τ−τ₀)·Σ τᵏτ₀ⁿ⁻¹⁻ᵏ 展开，
        // 避免 0 ℃ 附近相减丢失有效位。τ − τ₀ = t/1000，与外层 1000 相消。
        let a = (t + 273.15) / 1000
        let b = 0.27315
        var sum = 0.0
        for (i, c) in cpCoefficients.enumerated() {
            let n = i + 1
            var powerDifferenceQuotient = 0.0
            for k in 0..<n {
                powerDifferenceQuotient += pow(a, Double(k)) * pow(b, Double(n - 1 - k))
            }
            sum += c * powerDifferenceQuotient / Double(n)
        }
        return t * sum
    }

    /// 干空气密度 (kg/m³)，理想气体；−100...1500 ℃，10...200 kPa。
    public static func dryAirDensity(temperatureC t: Double, pressureKPa p: Double) throws -> Double {
        try validate(t, .dryAir, in: -100...1500)
        try validatePressure(kPa: p)
        return p / (dryAirGasConstant * (t + 273.15))
    }

    // MARK: Humid air — primary input modes

    /// 干球 + 相对湿度 (%)：常规环境 / 冷却塔工况。
    public static func humidAir(
        dryBulbC t: Double,
        relativeHumidity rh: Double,
        pressureKPa p: Double = standardPressureKPa
    ) throws -> HumidAirState {
        try validate(t, .dryBulb, in: humidAirTemperatureRangeC)
        try validatePressure(kPa: p)
        guard rh.isFinite, (0...100).contains(rh) else {
            throw AirPropertiesError.relativeHumidityOutOfRange(percent: rh)
        }
        let pMPa = p / 1000
        let pw = rh / 100 * (try saturationPressure(t))
        guard pw < pMPa else {
            throw AirPropertiesError.vaporPressureExceedsTotal(vaporKPa: pw * 1000, totalKPa: p)
        }
        return try state(Mixture(t: t, p: pMPa, pw: pw), relativeHumidity: rh / 100)
    }

    /// 干球 + 热力学湿球：干湿球温度计现场测量。
    /// 由能量平衡 h(t,d) + (dₛ − d)h_w(t_wb) = h(t_wb,dₛ) 解析反算 d；
    /// t_wb ≥ 0 ℃ 补给相为液水，< 0 ℃ 为冰（冰芯湿球）。
    public static func humidAir(
        dryBulbC t: Double,
        wetBulbC twb: Double,
        pressureKPa p: Double = standardPressureKPa
    ) throws -> HumidAirState {
        try validate(t, .dryBulb, in: humidAirTemperatureRangeC)
        try validatePressure(kPa: p)
        try validate(twb, .wetBulb, in: humidAirTemperatureRangeC)
        guard twb <= t else {
            throw AirPropertiesError.wetBulbAboveDryBulb(wetBulbC: twb, dryBulbC: t)
        }
        let pMPa = p / 1000
        let psw = try saturationPressure(twb)
        guard psw < pMPa else {
            throw AirPropertiesError.vaporPressureExceedsTotal(vaporKPa: psw * 1000, totalKPa: p)
        }
        let hw = twb >= 0 ? try liquidEnthalpy(twb) : try iceEnthalpy(temperatureC: twb)
        let ws = waterToAirMolarMassRatio * psw / (pMPa - psw)
        let w = (ws * (2501 + 1.86 * twb - hw) - 1.006 * (t - twb)) / (2501 + 1.86 * t - hw)
        // 1e-9 kg/kg ≈ 1e-6 ℃ of wet bulb: absorbs the 1e-8 ℃ bisection tolerance of the
        // forward solver, so a computed dry-air wet bulb maps back to d = 0.
        guard w >= -1e-9 else {
            let limit = try? wetBulb(of: Mixture(t: t, p: pMPa, pw: 0), relativeHumidity: 0)
            throw AirPropertiesError.wetBulbBelowDryAirLimit(wetBulbC: twb, limitC: limit)
        }
        let d = max(w, 0)
        let pw = pMPa * d / (waterToAirMolarMassRatio + d)
        let rh = min(pw / (try saturationPressure(t)), 1)
        return try state(Mixture(t: t, p: pMPa, pw: pw), relativeHumidity: rh, knownWetBulb: twb)
    }

    /// 干球 + 露点。露点低于 0 ℃ 按冰面霜点处理。
    public static func humidAir(
        dryBulbC t: Double,
        dewPointC tdp: Double,
        pressureKPa p: Double = standardPressureKPa
    ) throws -> HumidAirState {
        try validate(t, .dryBulb, in: humidAirTemperatureRangeC)
        try validatePressure(kPa: p)
        try validate(tdp, .dewPoint, in: humidAirTemperatureRangeC)
        guard tdp <= t else {
            throw AirPropertiesError.dewPointAboveDryBulb(dewPointC: tdp, dryBulbC: t)
        }
        let pMPa = p / 1000
        let pw = try saturationPressure(tdp)
        guard pw < pMPa else {
            throw AirPropertiesError.vaporPressureExceedsTotal(vaporKPa: pw * 1000, totalKPa: p)
        }
        let rh = min(pw / (try saturationPressure(t)), 1)
        return try state(Mixture(t: t, p: pMPa, pw: pw), relativeHumidity: rh, knownDewPoint: tdp)
    }

    // MARK: Ice

    /// 冰 Ih 升华压力（MPa），IAPWS R14-08(2011) 式(6)。本模块限定 −100...0℃。
    public static func iceSaturationPressureMPa(temperatureC t: Double) throws -> Double {
        try legacyValidateTemperature(t, minimum: -100, maximum: 0)
        let theta = (t + 273.15) / 273.16
        let sum = -21.2144006 * pow(theta, 0.00333333333)
            + 27.3203819 * pow(theta, 1.20666667)
            - 6.10598130 * pow(theta, 1.70333333)
        return 0.000611657 * exp(sum / theta)
    }

    /// 工程冰焓（kJ/kg），以 0℃液水为零点：hi=−333.5+2.1t。
    /// 采用定比热近似，不是 IAPWS 冰 Ih 状态方程；限定 −100...0℃。
    public static func iceEnthalpy(temperatureC t: Double) throws -> Double {
        try legacyValidateTemperature(t, minimum: -100, maximum: 0)
        return -333.5 + 2.1 * t
    }

    // MARK: Legacy interface (MPa, RH 0...1, throws SteamError)

    /// 旧接口：绝压 MPa（0.01...0.2）、RH 为 0...1；返回与主接口相同的完整状态。
    public static func humidAir(
        temperatureC t: Double,
        pressureMPa p: Double = SteamUnitConverter.standardAtmosphereMPa,
        relativeHumidity rh: Double
    ) throws -> HumidAirState {
        let air = try legacyMixture(t, p, rh)
        return try state(air, relativeHumidity: rh)
    }

    /// 旧接口干空气密度，绝压 MPa。
    public static func dryAirDensity(temperatureC t: Double, pressureMPa p: Double) throws -> Double {
        try legacyValidateTemperature(t, minimum: -100, maximum: 1500)
        try legacyValidatePressure(p)
        return p * 1000 / (dryAirGasConstant * (t + 273.15))
    }

    /// 零湿度返回 nil（露点趋于负无穷）；低于 0℃的露点抛 outOfRange，禁止外推饱和线。
    public static func dewPointTemperatureC(
        temperatureC t: Double,
        pressureMPa p: Double = SteamUnitConverter.standardAtmosphereMPa,
        relativeHumidity rh: Double
    ) throws -> Double? {
        let air = try legacyMixture(t, p, rh)
        if rh == 0 { return nil }
        if rh == 1 && t >= 0 { return t }
        return try SteamTable.saturationTempC(pressureMPa: air.pw)
    }

    /// 冰面霜点（−100...0℃）；零湿度返回 nil。冰根在域外时抛 outOfRange。
    /// 正温低湿空气也可求霜点；输入 RH 仍按干球温度选择冰/液水参考面。
    public static func frostPointTemperatureC(
        temperatureC t: Double,
        pressureMPa p: Double = SteamUnitConverter.standardAtmosphereMPa,
        relativeHumidity rh: Double
    ) throws -> Double? {
        let air = try legacyMixture(t, p, rh)
        if rh == 0 { return nil }
        return try frostPoint(vaporPressureMPa: air.pw)
    }

    /// 冰芯热力学湿球：h+(Wi−W)hi(Ti)=hs,i(Ti)。补给相为冰，含升华潜热。
    /// 独立在 −100...min(0,T干球)℃ 括根；无冰根时抛 outOfRange，不切换为液水根。
    public static func iceBulbTemperatureC(
        temperatureC t: Double,
        pressureMPa p: Double = SteamUnitConverter.standardAtmosphereMPa,
        relativeHumidity rh: Double
    ) throws -> Double {
        try iceBulb(of: try legacyMixture(t, p, rh))
    }

    /// 热力学湿球：h + (Ws−W)hf(Tw) = hs(Tw)，补水为 Tw 下的液态水。
    /// 复用 SteamTable 饱和液焓，以 0℃液态水为零点；不是简单等焓饱和近似。
    /// 本接口仍限定液水湿球；低于 0℃时抛 outOfRange，请使用 iceBulbTemperatureC。
    public static func wetBulbTemperatureC(
        temperatureC t: Double,
        pressureMPa p: Double = SteamUnitConverter.standardAtmosphereMPa,
        relativeHumidity rh: Double
    ) throws -> Double {
        let air = try legacyMixture(t, p, rh)
        guard t >= 0 else {
            throw SteamError.outOfRange("液水湿球干球温度不得低于 0℃，请使用冰芯湿球接口")
        }
        if rh == 1 { return t }
        guard let tw = try liquidWetBulb(of: air) else {
            throw SteamError.outOfRange("液水湿球低于 0℃，请使用冰芯湿球接口")
        }
        return tw
    }

    // MARK: - Core

    /// 干球 t (℃)、总压 p 与水蒸气分压 pw (MPa) 确定的理想湿空气。
    private struct Mixture {
        let t: Double
        let p: Double
        let pw: Double

        var humidityRatio: Double { AirProperties.waterToAirMolarMassRatio * pw / (p - pw) }
        var enthalpy: Double { AirProperties.humidEnthalpy(t, humidityRatio) }
        /// m³/kg 干空气
        var specificVolume: Double {
            AirProperties.dryAirGasConstant * (t + 273.15)
                * (1 + humidityRatio / AirProperties.waterToAirMolarMassRatio) / (p * 1000)
        }
    }

    private static func state(
        _ air: Mixture,
        relativeHumidity rh: Double,
        knownWetBulb: Double? = nil,
        knownDewPoint: Double? = nil
    ) throws -> HumidAirState {
        let w = air.humidityRatio
        let volume = air.specificVolume
        let dewPoint = try knownDewPoint ?? dewPoint(of: air, relativeHumidity: rh)
        let wetBulb = try knownWetBulb ?? wetBulb(of: air, relativeHumidity: rh, dewPointC: dewPoint)
        return HumidAirState(
            dryBulbC: air.t,
            wetBulbC: wetBulb,
            dewPointC: dewPoint,
            relativeHumidity: rh * 100,
            humidityRatio: w,
            enthalpy: air.enthalpy,
            specificVolume: volume,
            density: (1 + w) / volume,
            vaporPressureKPa: air.pw * 1000,
            saturationVaporPressureKPa: try saturationPressure(air.t) * 1000,
            dryAirCp: dryAirCpRangeC.contains(air.t) ? try cpDryAir(temperatureC: air.t) : nil,
            pressureKPa: air.p * 1000
        )
    }

    /// 液水湿球优先；干球 < 0 ℃ 或液水根低于 0 ℃ 时取冰芯湿球。
    /// 根在 [露点, 干球] 内：t_wb = t_dp 时残差为 −(1.006 + 1.86d)(t − t_dp) < 0，t_wb = t 时 ≥ 0。
    private static func wetBulb(of air: Mixture, relativeHumidity rh: Double,
                                dewPointC: Double? = nil) throws -> Double {
        if rh == 1 { return air.t }
        if air.t >= 0, let tw = try liquidWetBulb(of: air, lowerBound: dewPointC) { return tw }
        return try iceBulb(of: air, lowerBound: dewPointC)
    }

    /// 露点 ≥ 0 ℃ 用液水饱和线，否则用冰面霜点；绝干或霜点低于 −100 ℃ 返回 nil。
    private static func dewPoint(of air: Mixture, relativeHumidity rh: Double) throws -> Double? {
        if air.pw == 0 { return nil }
        if rh == 1 { return air.t }
        if air.pw >= (try SteamTable.saturationPressureMPa(temperatureC: 0)) {
            return try SteamTable.saturationTempC(pressureMPa: air.pw)
        }
        // 0 ℃ 处冰面与液面饱和压力相差约 0.01%，落在两者之间时取 0 ℃。
        if air.pw >= (try iceSaturationPressureMPa(temperatureC: 0)) { return 0 }
        do {
            return try frostPoint(vaporPressureMPa: air.pw)
        } catch SteamError.outOfRange {
            return nil
        }
    }

    private static func frostPoint(vaporPressureMPa pw: Double) throws -> Double {
        try iceRoot(upper: 0, label: "霜点") { tf in
            try iceSaturationPressureMPa(temperatureC: tf) - pw
        }
    }

    private static func iceBulb(of air: Mixture, lowerBound: Double? = nil) throws -> Double {
        let h = air.enthalpy
        let w = air.humidityRatio
        let upper = min(0, air.t)
        // Frost point brackets the root from below; fall back to −100 ℃ if it is missing or degenerate.
        let lower = lowerBound.flatMap { $0 < upper ? max($0, -100) : nil } ?? -100
        return try iceRoot(lower: lower, upper: upper, label: "冰芯湿球") { ti in
            let ps = try iceSaturationPressureMPa(temperatureC: ti)
            let wi = waterToAirMolarMassRatio * ps / (air.p - ps)
            let hi = try iceEnthalpy(temperatureC: ti)
            return humidEnthalpy(ti, wi) - h - (wi - w) * hi
        }
    }

    /// 液水湿球根，在 [max(0, 露点), t] 内二分；根低于 0 ℃ 时返回 nil。
    private static func liquidWetBulb(of air: Mixture, lowerBound: Double? = nil) throws -> Double? {
        let h = air.enthalpy
        let w = air.humidityRatio
        func residual(_ tw: Double) throws -> Double {
            let ps = try SteamTable.saturationPressureMPa(temperatureC: tw)
            // 在当地沸点以上，饱和含湿量趋于无穷；仅用来确定根的上侧。
            if ps >= air.p { return .infinity }
            let ws = waterToAirMolarMassRatio * ps / (air.p - ps)
            return humidEnthalpy(tw, ws) - h - (ws - w) * (try liquidEnthalpy(tw))
        }
        var lower = min(max(lowerBound ?? 0, 0), air.t)
        var upper = air.t
        let r0 = try residual(lower)
        guard r0 <= 0 else { return nil }
        if r0 == 0 { return 0 }
        for _ in 0..<100 {
            let mid = (lower + upper) / 2
            if try residual(mid) > 0 { upper = mid } else { lower = mid }
            if upper - lower < 1e-8 { return (lower + upper) / 2 }
        }
        throw SteamError.solverDidNotConverge("湿球温度二分求解未收敛")
    }

    /// 饱和液水焓 (kJ/kg)，以 0 ℃ 饱和液为零点，取自 SteamTable。
    private static func liquidEnthalpy(_ t: Double) throws -> Double {
        let ps = try SteamTable.saturationPressureMPa(temperatureC: t)
        let p0 = try SteamTable.saturationPressureMPa(temperatureC: 0)
        return try SteamTable.fromPx(pressureMPa: ps, quality: 0).enthalpy
            - SteamTable.fromPx(pressureMPa: p0, quality: 0).enthalpy
    }

    private static func humidEnthalpy(_ t: Double, _ w: Double) -> Double {
        1.006 * t + w * (2501 + 1.86 * t)
    }

    /// 负温相对冰面，非负温相对液水面 (MPa)。
    private static func saturationPressure(_ t: Double) throws -> Double {
        if t < 0 { return try iceSaturationPressureMPa(temperatureC: t) }
        return try SteamTable.saturationPressureMPa(temperatureC: t)
    }

    /// 仅对连续、单调的冰分支求根；端点同号表示物理根在支持范围之外。
    private static func iceRoot(lower: Double = -100, upper: Double, label: String,
                                residual: (Double) throws -> Double) throws -> Double {
        var lo = lower
        var hi = upper
        let lowResidual = try residual(lo)
        let highResidual = try residual(hi)
        guard lowResidual.isFinite, highResidual.isFinite,
              lowResidual <= 0, highResidual >= 0 else {
            throw SteamError.outOfRange("\(label)在 \(lower)...\(upper)℃ 内无冰相根")
        }
        if lowResidual == 0 { return lo }
        if highResidual == 0 { return hi }
        for _ in 0..<100 {
            let mid = (lo + hi) / 2
            if try residual(mid) > 0 { hi = mid } else { lo = mid }
            if hi - lo < 1e-8 { return (lo + hi) / 2 }
        }
        throw SteamError.solverDidNotConverge("\(label)冰相二分求解未收敛")
    }

    // MARK: - Validation

    private static func validate(_ t: Double, _ quantity: AirPropertiesError.Quantity,
                                 in range: ClosedRange<Double>) throws {
        guard t.isFinite, range.contains(t) else {
            throw AirPropertiesError.temperatureOutOfRange(quantity, valueC: t, range: range)
        }
    }

    private static func validatePressure(kPa p: Double) throws {
        if p <= 0 { throw AirPropertiesError.nonPositivePressure(kPa: p) }
        guard p.isFinite, pressureRangeKPa.contains(p) else {
            throw AirPropertiesError.pressureOutOfRange(kPa: p, range: pressureRangeKPa)
        }
    }

    private static func legacyMixture(_ t: Double, _ p: Double, _ rh: Double) throws -> Mixture {
        try legacyValidateTemperature(t, minimum: -100, maximum: 200)
        try legacyValidatePressure(p)
        guard rh.isFinite, (0...1).contains(rh) else {
            throw SteamError.outOfRange("相对湿度必须为 0...1 的有限值")
        }
        let pw = rh * (try saturationPressure(t))
        guard pw < p else {
            throw SteamError.outOfRange("水蒸气分压必须小于湿空气总压")
        }
        return Mixture(t: t, p: p, pw: pw)
    }

    private static func legacyValidateTemperature(_ t: Double, minimum: Double, maximum: Double) throws {
        guard t.isFinite, (minimum...maximum).contains(t) else {
            throw SteamError.outOfRange("空气温度必须为 \(minimum)...\(maximum)℃ 的有限值")
        }
    }

    private static func legacyValidatePressure(_ p: Double) throws {
        guard p.isFinite, (0.01...0.2).contains(p) else {
            throw SteamError.outOfRange("理想空气模型绝压必须为 0.01...0.2 MPa 的有限值")
        }
    }
}
