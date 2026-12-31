//
//  FluidViscosity.swift
//  SteamKit
//
//  Dynamic viscosity μ (Pa·s) for Reynolds-number calculations.
//
//  • Dry air: Sutherland's law.
//  • Water & steam: IAPWS R12-08 (2008), "Release on the IAPWS Formulation 2008 for the
//    Viscosity of Ordinary Water Substance", industrial form μ = μ* · μ̄₀(T̄) · μ̄₁(T̄, ρ̄),
//    with the critical enhancement μ̄₂ = 1 (recommended by the release for industrial use;
//    the enhancement is only significant within ≈ ±0.2 K / ±5% ρ of the critical point).
//  • Saturated two-phase steam: homogeneous mixture viscosity (McAdams 1942 or Cicchitti 1960)
//    from IAPWS 2008 saturated-liquid / saturated-vapour values; mixture density comes from
//    `SteamTable.fromPx` (homogeneous model, v = v' + x(v'' − v')).
//

import Foundation

/// 黏度计算输入校验错误。
public enum FluidViscosityError: Error, LocalizedError, Sendable, Equatable {
    case nonFinite(quantity: String, value: Double)
    case temperatureOutOfRange(valueC: Double, range: ClosedRange<Double>)
    case densityOutOfRange(value: Double, range: ClosedRange<Double>)
    case qualityOutOfRange(Double)
    case steamState(SteamError)

    public var errorDescription: String? {
        switch self {
        case let .nonFinite(quantity, value):
            return "\(quantity)数值无效（\(value)）"
        case let .temperatureOutOfRange(value, range):
            return String(format: "黏度关联式温度 %.2f ℃ 超出适用范围 %g ~ %g ℃",
                          value, range.lowerBound, range.upperBound)
        case let .densityOutOfRange(value, range):
            return String(format: "黏度关联式密度 %g kg/m³ 超出适用范围 (%g, %g] kg/m³",
                          value, range.lowerBound, range.upperBound)
        case let .qualityOutOfRange(x):
            return "干度 x 必须在 0 ~ 1 之间（当前 \(x)）"
        case let .steamState(error):
            return error.errorDescription
        }
    }
}

/// 两相均相混合黏度模型。
public enum TwoPhaseViscosityModel: String, CaseIterable, Identifiable, Codable, Sendable {
    /// McAdams (1942)：1/μ = x/μ'' + (1 − x)/μ'
    case mcAdams
    /// Cicchitti (1960)：μ = x·μ'' + (1 − x)·μ'
    case cicchitti

    public var id: Self { self }
    public var name: String { self == .mcAdams ? "McAdams" : "Cicchitti" }
}

public enum FluidViscosity {

    // MARK: - Dry air (Sutherland)

    /// Sutherland 参考温度 T₀ (K)
    public static let sutherlandReferenceTemperatureK: Double = 273.15
    /// Sutherland 参考黏度 μ₀ (Pa·s)
    public static let sutherlandReferenceViscosityPaS: Double = 1.716e-5
    /// Sutherland 常数 S (K)
    public static let sutherlandConstantK: Double = 110.4
    /// 干空气黏度适用温度 (℃)，与 `AirProperties.dryAirCpRangeC` 一致。
    public static let dryAirTemperatureRangeC: ClosedRange<Double> = AirProperties.dryAirCpRangeC

    /// 干空气动力黏度 (Pa·s)，Sutherland 定律 μ = μ₀ (T/T₀)^1.5 (T₀ + S)/(T + S)；−40 ~ 400 ℃。
    public static func dryAirViscosityPaS(temperatureC t: Double) throws -> Double {
        guard t.isFinite else { throw FluidViscosityError.nonFinite(quantity: "温度", value: t) }
        guard dryAirTemperatureRangeC.contains(t) else {
            throw FluidViscosityError.temperatureOutOfRange(valueC: t, range: dryAirTemperatureRangeC)
        }
        let tK = t + 273.15
        let t0 = sutherlandReferenceTemperatureK
        let s = sutherlandConstantK
        return sutherlandReferenceViscosityPaS * pow(tK / t0, 1.5) * (t0 + s) / (tK + s)
    }

    // MARK: - Water & steam (IAPWS 2008)

    /// IAPWS 2008 本实现的温度适用范围 (℃)：273.15 ~ 1173.15 K。
    public static let waterSteamTemperatureRangeC: ClosedRange<Double> = 0...900
    /// 密度适用范围 (kg/m³)，下限为开区间（必须 > 0）。
    public static let waterSteamDensityRange: ClosedRange<Double> = 0...1250

    private static let referenceTemperatureK = 647.096   // T*
    private static let referenceDensity = 322.0          // ρ* (kg/m³)
    private static let referenceViscosity = 1.0e-6       // μ* (Pa·s)

    /// μ̄₀ 系数 Hᵢ (IAPWS 2008 Table 1)
    private static let h0: [Double] = [1.67752, 2.20462, 0.6366564, -0.241605]

    /// μ̄₁ 系数 Hᵢⱼ (IAPWS 2008 Table 2)，行 i = 0…5 对应 (1/T̄ − 1)ⁱ，列 j = 0…6 对应 (ρ̄ − 1)ʲ。
    private static let h1: [[Double]] = [
        [ 5.20094e-1,  2.22531e-1, -2.81378e-1,  1.61913e-1, -3.25372e-2, 0,           0],
        [ 8.50895e-2,  9.99115e-1, -9.06851e-1,  2.57399e-1,  0,          0,           0],
        [-1.08374,     1.88797,    -7.72479e-1,  0,           0,          0,           0],
        [-2.89555e-1,  1.26613,    -4.89837e-1,  0,           6.98452e-2, 0,          -4.35673e-3],
        [ 0,           0,          -2.57040e-1,  0,           0,          8.72102e-3,  0],
        [ 0,           1.20573e-1,  0,           0,           0,          0,          -5.93264e-4],
    ]

    /// 水/水蒸气动力黏度 (Pa·s)，IAPWS 2008 工业形式（μ̄₂ = 1）。
    /// 适用于压缩水、过热蒸汽及饱和线上的单相端点；密度请取 IF97 同状态值（`SteamState.density`）。
    public static func waterSteamViscosityPaS(temperatureC t: Double, densityKgPerM3 rho: Double) throws -> Double {
        guard t.isFinite else { throw FluidViscosityError.nonFinite(quantity: "温度", value: t) }
        guard rho.isFinite else { throw FluidViscosityError.nonFinite(quantity: "密度", value: rho) }
        // 1e-9 ℃ 容差吸收 K ↔ ℃ 换算的舍入（如 1173.15 K − 273.15 = 900.0000000000001 ℃）。
        guard t >= waterSteamTemperatureRangeC.lowerBound - 1e-9,
              t <= waterSteamTemperatureRangeC.upperBound + 1e-9 else {
            throw FluidViscosityError.temperatureOutOfRange(valueC: t, range: waterSteamTemperatureRangeC)
        }
        guard rho > waterSteamDensityRange.lowerBound, rho <= waterSteamDensityRange.upperBound else {
            throw FluidViscosityError.densityOutOfRange(value: rho, range: waterSteamDensityRange)
        }

        let tr = (t + 273.15) / referenceTemperatureK
        let dr = rho / referenceDensity

        // Eq. (11)：稀薄气体极限 μ̄₀ = 100 √T̄ / Σ Hᵢ / T̄ⁱ
        var denominator = 0.0
        for (i, h) in h0.enumerated() {
            denominator += h / pow(tr, Double(i))
        }
        let mu0 = 100 * tr.squareRoot() / denominator

        // Eq. (12)：有限密度贡献 μ̄₁ = exp[ρ̄ Σᵢ (1/T̄ − 1)ⁱ Σⱼ Hᵢⱼ (ρ̄ − 1)ʲ]
        let tauTerm = 1 / tr - 1
        let rhoTerm = dr - 1
        var sum = 0.0
        var tauPower = 1.0
        for row in h1 {
            var inner = 0.0
            var rhoPower = 1.0
            for h in row {
                inner += h * rhoPower
                rhoPower *= rhoTerm
            }
            sum += tauPower * inner
            tauPower *= tauTerm
        }
        let mu1 = exp(dr * sum)

        return referenceViscosity * mu0 * mu1
    }

    /// 饱和两相湿蒸汽均相混合黏度 (Pa·s)。
    /// 端点黏度由 IAPWS 2008 以 IF97 饱和水/饱和汽密度计算；x = 0 / 1 时退化为单相端点值。
    /// 均相模型仅用于雷诺数初筛，不代表分相流动的真实摩阻特性。
    public static func saturatedMixtureViscosityPaS(
        pressureMPa p: Double,
        quality x: Double,
        model: TwoPhaseViscosityModel = .mcAdams
    ) throws -> Double {
        guard x.isFinite else { throw FluidViscosityError.nonFinite(quantity: "干度", value: x) }
        guard (0...1).contains(x) else { throw FluidViscosityError.qualityOutOfRange(x) }
        let liquid: SteamState
        let vapor: SteamState
        do {
            liquid = try SteamTable.fromPx(pressureMPa: p, quality: 0)
            vapor = try SteamTable.fromPx(pressureMPa: p, quality: 1)
        } catch let error as SteamError {
            throw FluidViscosityError.steamState(error)
        }
        let muL = try waterSteamViscosityPaS(temperatureC: liquid.temperatureC, densityKgPerM3: liquid.density)
        let muV = try waterSteamViscosityPaS(temperatureC: vapor.temperatureC, densityKgPerM3: vapor.density)
        switch model {
        case .mcAdams:
            return 1 / (x / muV + (1 - x) / muL)
        case .cicchitti:
            return x * muV + (1 - x) * muL
        }
    }

    /// 任意 IF97 状态的动力黏度 (Pa·s)：单相直接按 (T, ρ) 计算，湿蒸汽按均相混合模型计算。
    public static func steamViscosityPaS(
        state: SteamState,
        twoPhaseModel: TwoPhaseViscosityModel = .mcAdams
    ) throws -> Double {
        if state.region == .region4Mixture, let x = state.quality {
            return try saturatedMixtureViscosityPaS(pressureMPa: state.pressureMPa, quality: x, model: twoPhaseModel)
        }
        return try waterSteamViscosityPaS(temperatureC: state.temperatureC, densityKgPerM3: state.density)
    }
}
