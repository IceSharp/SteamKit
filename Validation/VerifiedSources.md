# 经校验的完整 Swift 文件

保留现有 SteamState.swift 与 SteamError。以下文件均为工作区已测试版本。

## Sources/SteamKit/Regions/Region1.swift

```swift
//
//  Region1.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// IAPWS-IF97 Region 1（过冷水 / 压缩水区）
/// 适用范围：273.15 K <= T <= 623.15 K，Psat(T) <= P <= 100 MPa
enum Region1 {
    private static let R: Double = 0.461526 // 比气体常数 kJ/(kg·K)
    private static let pStar: Double = 16.53
    private static let tStar: Double = 1386.0

    private struct Term: Sendable {
        let i: Int
        let j: Int
        let n: Double
    }

    // 官方 Table 2 全部 34 项吉布斯自由能系数
    private static let terms: [Term] = [
        Term(i: 0,  j: -2,  n:  0.14632971213167),
        Term(i: 0,  j: -1,  n: -0.84548187169114),
        Term(i: 0,  j:  0,  n: -0.37563603672040e1),
        Term(i: 0,  j:  1,  n:  0.33855169168385e1),
        Term(i: 0,  j:  2,  n: -0.95791963387872),
        Term(i: 0,  j:  3,  n:  0.15772038513228),
        Term(i: 0,  j:  4,  n: -0.16616417199501e-1),
        Term(i: 0,  j:  5,  n:  0.81214629983568e-3),
        Term(i: 1,  j: -9,  n:  0.28319080123804e-3),
        Term(i: 1,  j: -7,  n: -0.60706301565874e-3),
        Term(i: 1,  j: -1,  n: -0.18990068218419e-1),
        Term(i: 1,  j:  0,  n: -0.32529748770505e-1),
        Term(i: 1,  j:  1,  n: -0.21841717175414e-1),
        Term(i: 1,  j:  3,  n: -0.52838357969930e-4),
        Term(i: 2,  j: -3,  n: -0.47184321073267e-3),
        Term(i: 2,  j:  0,  n: -0.30001780793026e-3),
        Term(i: 2,  j:  1,  n:  0.47661393906987e-4),
        Term(i: 2,  j:  3,  n: -0.44141845330846e-5),
        Term(i: 2,  j: 17,  n: -0.72694996297594e-15),
        Term(i: 3,  j: -4,  n: -0.31679644845054e-4),
        Term(i: 3,  j:  0,  n: -0.28270797985312e-5),
        Term(i: 3,  j:  6,  n: -0.85205128120103e-9),
        Term(i: 4,  j: -5,  n: -0.22425281908000e-5),
        Term(i: 4,  j: -2,  n: -0.65171222895601e-6),
        Term(i: 4,  j: 10,  n: -0.14341729937924e-12),
        Term(i: 5,  j: -8,  n: -0.40516996860117e-6),
        Term(i: 8,  j: -11, n: -0.12734301741641e-8),
        Term(i: 8,  j: -6,  n: -0.17424871230634e-9),
        Term(i: 21, j: -29, n: -0.68762131295531e-18),
        Term(i: 23, j: -31, n:  0.14478307828521e-19),
        Term(i: 29, j: -38, n:  0.26335781662795e-22),
        Term(i: 30, j: -39, n: -0.11947622640071e-22),
        Term(i: 31, j: -40, n:  0.18228094581404e-23),
        Term(i: 32, j: -41, n: -0.93537087292458e-25)
    ]

    /// 计算压缩水区的比焓 (kJ/kg)、比熵 (kJ/(kg·K)) 与比容 (m³/kg)
    /// - Parameters:
    ///   - p: 绝压 (MPa)
    ///   - t: 热力学温度 (K)
    static func compute(p: Double, t: Double) -> (h: Double, s: Double, v: Double) {
        let pi = p / pStar
        let tau = tStar / t
        let piBase = 7.1 - pi
        let tauBase = tau - 1.222

        var gamma = 0.0
        var gammaPi = 0.0
        var gammaTau = 0.0

        for term in terms {
            let pTerm = pow(piBase, Double(term.i))
            let tTerm = pow(tauBase, Double(term.j))
            gamma += term.n * pTerm * tTerm
            if term.i != 0 {
                gammaPi -= term.n * Double(term.i) * pow(piBase, Double(term.i - 1)) * tTerm
            }
            if term.j != 0 {
                gammaTau += term.n * pTerm * Double(term.j) * pow(tauBase, Double(term.j - 1))
            }
        }

        let h = R * t * tau * gammaTau
        let s = R * (tau * gammaTau - gamma)
        let v = (R * t * pi * gammaPi) / (p * 1000.0)
        return (h, s, v)
    }
}
```

## Sources/SteamKit/Regions/Region2.swift

```swift

//
//  Region2.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// IAPWS-IF97 Region 2（过热蒸汽区）
/// 稳定蒸汽区：低温由 Psat 分界，中温由 B23 分界；
/// 863.15 K < T <= 1073.15 K 时适用于 P <= 100 MPa。
enum Region2 {
    private static let R: Double = 0.461526 // 比气体常数 kJ/(kg·K)
    private static let pStar: Double = 1.0
    private static let tStar: Double = 540.0

    private struct Term0: Sendable {
        let j: Int
        let n: Double
    }

    private struct TermR: Sendable {
        let i: Int
        let j: Int
        let n: Double
    }

    // 官方 Table 10 理想气体部分 9 项系数
    private static let idealTerms: [Term0] = [
        Term0(j:  0, n: -0.96927686500217e1),
        Term0(j:  1, n:  0.10086655968018e2),
        Term0(j: -5, n: -0.56087911283020e-2),
        Term0(j: -4, n:  0.71452738081455e-1),
        Term0(j: -3, n: -0.40710498223928),
        Term0(j: -2, n:  0.14240819171444e1),
        Term0(j: -1, n: -0.43839511319450e1),
        Term0(j:  2, n: -0.28408632460772),
        Term0(j:  3, n:  0.21268463753307e-1)
    ]

    // 官方 Table 11 残余部分 43 项系数
    private static let residualTerms: [TermR] = [
        TermR(i:  1, j:  0, n: -0.17731742473213e-2),
        TermR(i:  1, j:  1, n: -0.17834862292358e-1),
        TermR(i:  1, j:  2, n: -0.45996013696365e-1),
        TermR(i:  1, j:  3, n: -0.57581259083432e-1),
        TermR(i:  1, j:  6, n: -0.50325278727930e-1),
        TermR(i:  2, j:  1, n: -0.33032641670203e-4),
        TermR(i:  2, j:  2, n: -0.18948987516315e-3),
        TermR(i:  2, j:  4, n: -0.39392777243355e-2),
        TermR(i:  2, j:  7, n: -0.43797295650573e-1),
        TermR(i:  2, j: 36, n: -0.26674547914087e-4),
        TermR(i:  3, j:  0, n:  0.20481737692309e-7),
        TermR(i:  3, j:  1, n:  0.43870667284435e-6),
        TermR(i:  3, j:  3, n: -0.32277677238570e-4),
        TermR(i:  3, j:  6, n: -0.15033924542148e-2),
        TermR(i:  3, j: 35, n: -0.40668253562649e-1),
        TermR(i:  4, j:  1, n: -0.78847309559367e-9),
        TermR(i:  4, j:  2, n:  0.12790717852285e-7),
        TermR(i:  4, j:  3, n:  0.48225372718507e-6),
        TermR(i:  5, j:  7, n:  0.22922076337661e-5),
        TermR(i:  6, j:  3, n: -0.16714766451061e-10),
        TermR(i:  6, j: 16, n: -0.21171472321355e-2),
        TermR(i:  6, j: 35, n: -0.23895741934104e2),
        TermR(i:  7, j:  0, n: -0.59059564324270e-17),
        TermR(i:  7, j: 11, n: -0.12621808899101e-5),
        TermR(i:  7, j: 25, n: -0.38946842435739e-1),
        TermR(i:  8, j:  8, n:  0.11256211360459e-10),
        TermR(i:  8, j: 36, n: -0.82311340897998e1),
        TermR(i:  9, j: 13, n:  0.19809712802088e-7),
        TermR(i: 10, j:  4, n:  0.10406965210174e-18),
        TermR(i: 10, j: 10, n: -0.10234747095929e-12),
        TermR(i: 10, j: 14, n: -0.10018179379511e-8),
        TermR(i: 16, j: 29, n: -0.80882908646985e-10),
        TermR(i: 16, j: 50, n:  0.10693031879409),
        TermR(i: 18, j: 57, n: -0.33662250574171),
        TermR(i: 20, j: 20, n:  0.89185845355421e-24),
        TermR(i: 20, j: 35, n:  0.30629316876232e-12),
        TermR(i: 20, j: 48, n: -0.42002467698208e-5),
        TermR(i: 21, j: 21, n: -0.59056029685639e-25),
        TermR(i: 22, j: 53, n:  0.37826947613457e-5),
        TermR(i: 23, j: 39, n: -0.12768608934681e-14),
        TermR(i: 24, j: 26, n:  0.73087610595061e-28),
        TermR(i: 24, j: 40, n:  0.55414715350778e-16),
        TermR(i: 24, j: 58, n: -0.94369707241210e-6)
    ]

    /// 计算过热蒸汽区的比焓 (kJ/kg)、比熵 (kJ/(kg·K)) 与比容 (m³/kg)
    /// - Parameters:
    ///   - p: 绝压 (MPa)
    ///   - t: 热力学温度 (K)
    static func compute(p: Double, t: Double) -> (h: Double, s: Double, v: Double) {
        let pi = p / pStar
        let tau = tStar / t
        let tauBase = tau - 0.5

        var gamma0 = log(pi)
        var gamma0Tau = 0.0
        for term in idealTerms {
            let jD = Double(term.j)
            gamma0 += term.n * pow(tau, jD)
            if term.j != 0 {
                gamma0Tau += term.n * jD * pow(tau, jD - 1.0)
            }
        }

        var gammaR = 0.0
        var gammaRPi = 0.0
        var gammaRTau = 0.0
        for term in residualTerms {
            let iD = Double(term.i)
            let jD = Double(term.j)
            let pTerm = pow(pi, iD)
            let tTerm = pow(tauBase, jD)
            gammaR += term.n * pTerm * tTerm
            gammaRPi += term.n * iD * pow(pi, iD - 1.0) * tTerm
            if term.j != 0 {
                gammaRTau += term.n * pTerm * jD * pow(tauBase, jD - 1.0)
            }
        }

        let h = R * t * tau * (gamma0Tau + gammaRTau)
        let s = R * (tau * (gamma0Tau + gammaRTau) - (gamma0 + gammaR))
        let v = (R * t * (1.0 + pi * gammaRPi)) / (p * 1000.0)
        return (h, s, v)
    }
}
```

## Sources/SteamKit/Regions/Region3.swift

```swift
import Foundation

/// IAPWS-IF97 Region 3（超临界 / 近临界区）及 B23 边界方程
/// 适用范围：623.15 K (350 ℃) <= T <= T_B23(P)，P <= 100 MPa
enum Region3 {
    private static let R: Double = 0.461526     // 比气体常数 kJ/(kg·K)
    private static let Tc: Double = 647.096     // 临界温度 (K)
    private static let rhoC: Double = 322.0     // 临界密度 (kg/m³)

    private struct Term: Sendable {
        let i: Int
        let j: Int
        let n: Double
    }

    // B23 边界方程官方系数
    private static let b23n1: Double =  0.34805185628969e3
    private static let b23n2: Double = -0.11671859879975e1
    private static let b23n3: Double =  0.10192970039326e-2
    private static let b23n4: Double =  0.57254459862746e3
    private static let b23n5: Double =  0.13918839778870e2
    // iapws 1.5.5 的 _t_P 存在末位差异；只用于复现其区域路由。
    // 官方 B23 查询函数始终使用上面的 Table 1 系数。
    private static let b23RoutingN5: Double = 0.1391883977870e2

    // 官方 Table 30 亥姆霍兹自由能方程系数（共 40 项：第 1 项为 n1 * ln(delta)，其余 39 项为多项式）
    private static let logTermCoeff: Double = 0.10658070028513e1
    private static let polyTerms: [Term] = [
        Term(i:  0, j:  0, n: -0.15732845290239e2),
        Term(i:  0, j:  1, n:  0.20944396974307e2),
        Term(i:  0, j:  2, n: -0.76867707878716e1),
        Term(i:  0, j:  7, n:  0.26185947787954e1),
        Term(i:  0, j: 10, n: -0.28080781148620e1),
        Term(i:  0, j: 12, n:  0.12053369696517e1),
        Term(i:  0, j: 23, n: -0.84566812812502e-2),
        Term(i:  1, j:  2, n: -0.12654315477714e1),
        Term(i:  1, j:  6, n: -0.11524407806681e1),
        Term(i:  1, j: 15, n:  0.88521043984318e0),
        Term(i:  1, j: 17, n: -0.64207765181607e0),
        Term(i:  2, j:  0, n:  0.38493460186671e0),
        Term(i:  2, j:  2, n: -0.85214708824206e0),
        Term(i:  2, j:  6, n:  0.48972281541877e1),
        Term(i:  2, j:  7, n: -0.30502617256965e1),
        Term(i:  2, j: 22, n:  0.39420536879154e-1),
        Term(i:  2, j: 26, n:  0.12558408424308e0),
        Term(i:  3, j:  0, n: -0.27999329698710e0),
        Term(i:  3, j:  2, n:  0.13899799569460e1),
        Term(i:  3, j:  4, n: -0.20189915023570e1),
        Term(i:  3, j: 16, n: -0.82147637173963e-2),
        Term(i:  3, j: 26, n: -0.47596035734923e0),
        Term(i:  4, j:  0, n:  0.43984074473500e-1),
        Term(i:  4, j:  2, n: -0.44476435428739e0),
        Term(i:  4, j:  4, n:  0.90572070719733e0),
        Term(i:  4, j: 26, n:  0.70522450087967e0),
        Term(i:  5, j:  1, n:  0.10770512626332e0),
        Term(i:  5, j:  3, n: -0.32913623258954e0),
        Term(i:  5, j: 26, n: -0.50871062041158e0),
        Term(i:  6, j:  0, n: -0.22175400873096e-1),
        Term(i:  6, j:  2, n:  0.94260751665092e-1),
        Term(i:  6, j: 26, n:  0.16436278447961e0),
        Term(i:  7, j:  2, n: -0.13503372241348e-1),
        Term(i:  8, j: 26, n: -0.14834345352472e-1),
        Term(i:  9, j:  2, n:  0.57922953628084e-3),
        Term(i:  9, j: 26, n:  0.32308904703711e-2),
        Term(i: 10, j:  0, n:  0.80964802996215e-4),
        Term(i: 10, j:  1, n: -0.16557679795037e-3),
        Term(i: 11, j: 26, n: -0.44923899061815e-4)
    ]

    // MARK: - B23 边界方程
    /// 给定温度 T (K)，返回 Region 2 与 Region 3 分界压力 (MPa)
    static func b23Pressure(temperatureK t: Double) -> Double {
        b23n1 + b23n2 * t + b23n3 * t * t
    }

    /// 给定压力 P (MPa)，返回 Region 2 与 Region 3 分界温度 (K)
    static func b23Temperature(pressureMPa p: Double) -> Double {
        b23n4 + sqrt((p - b23n5) / b23n3)
    }

    static func routingBoundaryTemperature(pressureMPa p: Double) -> Double {
        b23n4 + sqrt((p - b23RoutingN5) / b23n3)
    }

    // MARK: - 核心计算
    /// 给定密度 ρ (kg/m³) 和温度 T (K)，直接计算压力 (MPa)、比焓 (kJ/kg)、比熵 (kJ/(kg·K)) 与比容 (m³/kg)
    static func propertiesFromRhoT(rho: Double, t: Double) -> (pMPa: Double, h: Double, s: Double, v: Double) {
        let delta = rho / rhoC
        let tau = Tc / t

        var phi = logTermCoeff * log(delta)
        var phiDelta = logTermCoeff / delta
        var phiTau = 0.0

        for term in polyTerms {
            let iD = Double(term.i)
            let jD = Double(term.j)
            let dTerm = pow(delta, iD)
            let tTerm = pow(tau, jD)
            phi += term.n * dTerm * tTerm
            if term.i != 0 {
                phiDelta += term.n * iD * pow(delta, iD - 1.0) * tTerm
            }
            if term.j != 0 {
                phiTau += term.n * dTerm * jD * pow(tau, jD - 1.0)
            }
        }

        let pMPa = (rho * R * t * delta * phiDelta) / 1000.0
        let h = R * t * (tau * phiTau + delta * phiDelta)
        let s = R * (tau * phiTau - phi)
        let v = 1.0 / rho
        return (pMPa, h, s, v)
    }

    /// 稳定单相的 P,T 反算。饱和线上必须指定干度，临界点除外。
    /// 初值仅影响速度，不决定物相；使用解析导数和带括区的牛顿/二分法。
    static func computeFromPT(
        pMPa: Double,
        t: Double,
        initialRho: Double = 322.0,
        maxIterations: Int = 80
    ) throws -> (h: Double, s: Double, v: Double, rho: Double) {
        guard pMPa.isFinite, t.isFinite, initialRho.isFinite, initialRho > 0,
              maxIterations > 0, t >= 623.15,
              t <= routingBoundaryTemperature(pressureMPa: 100.0),
              pMPa >= b23Pressure(temperatureK: t) - 1e-8, pMPa <= 100.0 else {
            throw SteamError.outOfRange("Region 3 需要有效的区域内 P,T、正密度初值和正迭代次数")
        }
        if t == Tc && pMPa == 22.064 {
            let r = propertiesFromRhoT(rho: rhoC, t: t)
            return (r.h, r.s, r.v, rhoC)
        }
        var liquid: Bool? = nil
        if t < Tc {
            let pSat = Region4.saturationPressureMPa(temperatureK: t)
            if abs(pMPa - pSat) <= 1e-10 * pSat {
                throw SteamError.atSaturationLine(tSatC: t - 273.15)
            }
            liquid = pMPa > pSat
        }
        return try solveDensity(
            pMPa: pMPa, t: t, liquid: liquid,
            initialRho: initialRho, maxIterations: maxIterations
        )
    }

    /// 623.15 K < Tsat < Tc 的饱和液/汽端点，供干度接口使用。
    static func saturationProperties(
        pMPa: Double, t: Double, liquid: Bool
    ) throws -> (h: Double, s: Double, v: Double, rho: Double) {
        try solveDensity(
            pMPa: pMPa, t: t, liquid: liquid,
            initialRho: liquid ? 600.0 : 150.0, maxIterations: 100
        )
    }

    /// Eq. (28): P=ρRTδφδ/1000；解析 dP/dρ，单位 MPa/(kg/m³)。
    private static func pressureAndSlope(rho: Double, t: Double) -> (p: Double, slope: Double) {
        let delta = rho / rhoC
        let tau = Tc / t
        var pressureFactor = logTermCoeff
        var slopeFactor = logTermCoeff
        for term in polyTerms where term.i != 0 {
            let i = Double(term.i)
            let value = term.n * i * pow(delta, i) * pow(tau, Double(term.j))
            pressureFactor += value
            slopeFactor += (i + 1.0) * value
        }
        return (rho * R * t * pressureFactor / 1000.0, R * t * slopeFactor / 1000.0)
    }

    private static func solveDensity(
        pMPa: Double, t: Double, liquid: Bool?, initialRho: Double, maxIterations: Int
    ) throws -> (h: Double, s: Double, v: Double, rho: Double) {
        // Region 3 稳定态的密度位于此区间；避开高密度多项式外推的伪根。
        var lower = 1.0
        var upper = 800.0
        if t < Tc, let liquid {
            // 先定位稳定极限（dP/dρ=0），将括区限制在目标稳定分支。
            // 与固定密度网格相比，这也可分辨临界附近的窄分支。
            var a = liquid ? rhoC : lower
            var b = liquid ? upper : rhoC
            for _ in 0..<60 {
                let mid = (a + b) / 2.0
                let positive = pressureAndSlope(rho: mid, t: t).slope > 0.0
                if positive == liquid { b = mid } else { a = mid }
            }
            if liquid { lower = b } else { upper = a }
        }
        guard pressureAndSlope(rho: lower, t: t).p <= pMPa,
              pressureAndSlope(rho: upper, t: t).p >= pMPa else {
            throw SteamError.solverDidNotConverge(
                "Region 3 稳定分支未括住目标压力；极近临界饱和线可能存在 Region 3/4 一致性误差"
            )
        }
        var rho = initialRho > lower && initialRho < upper ? initialRho : (lower + upper) / 2.0
        for _ in 0..<maxIterations {
            let current = pressureAndSlope(rho: rho, t: t)
            let error = current.p - pMPa
            let correction = current.slope > 0.0 ? abs(error / current.slope) : Double.infinity
            if abs(error) <= 1e-11 * max(1.0, pMPa),
               current.slope > 0.0,
               correction <= 1e-8 || upper - lower <= 1e-8 {
                let r = propertiesFromRhoT(rho: rho, t: t)
                if abs(r.pMPa - pMPa) <= 1e-10 * max(1.0, pMPa) {
                    return (r.h, r.s, r.v, rho)
                }
            }
            if error > 0.0 { upper = rho } else { lower = rho }
            let next = rho - error / current.slope
            rho = current.slope > 0.0 && next.isFinite && next > lower && next < upper
                ? next : (lower + upper) / 2.0
        }
        throw SteamError.solverDidNotConverge(
            "Region 3 密度迭代未收敛 (P=\(pMPa) MPa, T=\(t) K)"
        )
    }
}
```

## Sources/SteamKit/Regions/Region4.swift

```swift
//
//  Region4.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// IAPWS-IF97 Region 4（饱和线方程）
/// 适用范围：273.15 K <= T <= 647.096 K，0.000611213 MPa <= P <= 22.064 MPa
enum Region4 {
    // 官方 Table 34 饱和线方程 10 项系数
    private static let n: [Double] = [
         0.11670521452767e4,
        -0.72421316703206e6,
        -0.17073846940092e2,
         0.12020824702470e5,
        -0.32325550322333e7,
         0.14915108613530e2,
        -0.48232657361591e4,
         0.40511340542057e6,
        -0.23855557567849e0,
         0.65017534844798e3
    ]

    /// 给定温度 T (K)，计算饱和压力 Psat (MPa)
    static func saturationPressureMPa(temperatureK t: Double) -> Double {
        let theta = t + n[8] / (t - n[9])
        let a = theta * theta + n[0] * theta + n[1]
        let b = n[2] * theta * theta + n[3] * theta + n[4]
        let c = n[5] * theta * theta + n[6] * theta + n[7]
        let x = (2.0 * c) / (-b + sqrt(b * b - 4.0 * a * c))
        return pow(x, 4.0)
    }

    /// 给定压力 P (MPa)，计算饱和温度 Tsat (K)
    static func saturationTemperatureK(pressureMPa p: Double) -> Double {
        let beta = pow(p, 0.25)
        let e = beta * beta + n[2] * beta + n[5]
        let f = n[0] * beta * beta + n[3] * beta + n[6]
        let g = n[1] * beta * beta + n[4] * beta + n[7]
        let d = (2.0 * g) / (-f - sqrt(f * f - 4.0 * e * g))
        return (n[9] + d - sqrt(pow(n[9] + d, 2.0) - 4.0 * (n[8] + n[9] * d))) / 2.0
    }
}
```

## Sources/SteamKit/Regions/Region5.swift

```swift
import Foundation

/// IAPWS R7-97(2012), Section 9, Tables 38/39.
/// 1073.15 K < T <= 2273.15 K，0 < P <= 50 MPa。
enum Region5 {
    private static let R: Double = 0.461526
    private static let pStar: Double = 1.0
    private static let tStar: Double = 1000.0

    private struct Term0: Sendable {
        let j: Int
        let n: Double
    }

    private struct TermR: Sendable {
        let i: Int
        let j: Int
        let n: Double
    }

    private static let idealTerms: [Term0] = [
        Term0(j:  0, n: -0.13179983674201e2),
        Term0(j:  1, n:  0.68540841634434e1),
        Term0(j: -3, n: -0.24805148933466e-1),
        Term0(j: -2, n:  0.36901534980333),
        Term0(j: -1, n: -0.31161318213925e1),
        Term0(j:  2, n: -0.32961626538917)
    ]

    private static let residualTerms: [TermR] = [
        TermR(i: 1, j: 1, n:  0.15736404855259e-2),
        TermR(i: 1, j: 2, n:  0.90153761673944e-3),
        TermR(i: 1, j: 3, n: -0.50270077677648e-2),
        TermR(i: 2, j: 3, n:  0.22440037409485e-5),
        TermR(i: 2, j: 9, n: -0.41163275453471e-5),
        TermR(i: 3, j: 7, n:  0.37919454822955e-7)
    ]

    /// P: MPa，T: K；返回 h: kJ/kg，s: kJ/(kg·K)，v: m³/kg。
    static func compute(p: Double, t: Double) -> (h: Double, s: Double, v: Double) {
        let pi = p / pStar
        let tau = tStar / t
        var gamma = log(pi)
        var gammaTau = 0.0
        var gammaRPi = 0.0

        for term in idealTerms {
            let j = Double(term.j)
            gamma += term.n * pow(tau, j)
            if term.j != 0 {
                gammaTau += term.n * j * pow(tau, j - 1.0)
            }
        }
        for term in residualTerms {
            let i = Double(term.i)
            let j = Double(term.j)
            let pTerm = pow(pi, i)
            let tTerm = pow(tau, j)
            gamma += term.n * pTerm * tTerm
            gammaRPi += term.n * i * pow(pi, i - 1.0) * tTerm
            gammaTau += term.n * pTerm * j * pow(tau, j - 1.0)
        }
        return (
            R * t * tau * gammaTau,
            R * (tau * gammaTau - gamma),
            R * t * (1.0 + pi * gammaRPi) / (p * 1000.0)
        )
    }
}
```

## Sources/SteamKit/SteamTable.swift

```swift
//
//  SteamTable.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Foundation

/// SteamKit 唯一对外暴露的统一热力计算入口（IAPWS-IF97）
/// 完全无状态、纯函数设计，天然符合 Swift 6.4 严格并发安全（Sendable）
public enum SteamTable {
    public static let criticalTempK: Double = 647.096
    public static let criticalTempC: Double = 373.946
    public static let criticalPressureMPa: Double = 22.064
    public static let minPressureMPa: Double = 0.000611212677444
    public static let maxPressureMPa: Double = 100.0
    public static let minTempK: Double = 273.15
    public static let maxTempK: Double = 2273.15

    // MARK: - 1. 已知压力 (MPa 绝压) 和温度 (℃) 计算完整状态
    /// 自动路由至 Region 1、2、3 或 5；T > 1073.15 K 时压力上限为 50 MPa。
    public static func fromPT(pressureMPa p: Double, temperatureC tC: Double) throws -> SteamState {
        let t = tC + 273.15
        guard p >= minPressureMPa && p <= maxPressureMPa else {
            throw SteamError.outOfRange("压力需在 \(minPressureMPa) ~ \(maxPressureMPa) MPa 之间")
        }
        guard t >= minTempK && t <= maxTempK else {
            throw SteamError.outOfRange("温度需在 0 ~ 2000 ℃ 之间")
        }
        if t > 1073.15 {
            guard p <= 50.0 else {
                throw SteamError.outOfRange("Region 5 (T > 800 ℃) 压力不得超过 50 MPa")
            }
            let r = Region5.compute(p: p, t: t)
            let tSatC = p <= criticalPressureMPa
                ? Region4.saturationTemperatureK(pressureMPa: p) - 273.15 : nil
            return SteamState(
                pressureMPa: p, temperatureC: tC, region: .region5,
                enthalpy: r.h, entropy: r.s, specificVolume: r.v,
                saturationTempC: tSatC, superheatDegreeC: tSatC.map { tC - $0 }
            )
        }

        // 1. T <= 350 ℃ (623.15 K)：由饱和线 Psat(T) 区分 Region 1 与 Region 2
        if t <= 623.15 {
            let pSat = Region4.saturationPressureMPa(temperatureK: t)
            let tSatC = (p <= criticalPressureMPa)
                ? Region4.saturationTemperatureK(pressureMPa: p) - 273.15
                : nil

            if abs(p - pSat) <= 1e-10 * pSat {
                throw SteamError.atSaturationLine(tSatC: tC)
            } else if p > pSat {
                let r = Region1.compute(p: p, t: t)
                return SteamState(
                    pressureMPa: p,
                    temperatureC: tC,
                    region: .region1,
                    enthalpy: r.h,
                    entropy: r.s,
                    specificVolume: r.v,
                    saturationTempC: tSatC
                )
            } else {
                let r = Region2.compute(p: p, t: t)
                return SteamState(
                    pressureMPa: p,
                    temperatureC: tC,
                    region: .region2,
                    enthalpy: r.h,
                    entropy: r.s,
                    specificVolume: r.v,
                    saturationTempC: tSatC,
                    superheatDegreeC: tSatC.map { tC - $0 }
                )
            }
        }

        // 2. 350 ℃ < T <= 590 ℃ (863.15 K)：由 B23 边界方程区分 Region 2 与 Region 3
        if t < Region3.routingBoundaryTemperature(pressureMPa: 100.0) {
            // 与 iapws 1.5.5 的 _Bound_TP 相同，使用反函数决定 B23 归属。
            if p > Region4.saturationPressureMPa(temperatureK: 623.15),
               t < Region3.routingBoundaryTemperature(pressureMPa: p) {
                let r = try Region3.computeFromPT(pMPa: p, t: t)
                return SteamState(
                    pressureMPa: p,
                    temperatureC: tC,
                    region: .region3,
                    enthalpy: r.h,
                    entropy: r.s,
                    specificVolume: r.v
                )
            } else {
                let r = Region2.compute(p: p, t: t)
                let tSatC = (p <= criticalPressureMPa)
                    ? Region4.saturationTemperatureK(pressureMPa: p) - 273.15
                    : nil
                return SteamState(
                    pressureMPa: p,
                    temperatureC: tC,
                    region: .region2,
                    enthalpy: r.h,
                    entropy: r.s,
                    specificVolume: r.v,
                    saturationTempC: tSatC,
                    superheatDegreeC: tSatC.map { tC - $0 }
                )
            }
        }

        // 3. 863.15 K < T <= 1073.15 K：Region 2。
        let r = Region2.compute(p: p, t: t)
        let tSatC = (p <= criticalPressureMPa)
            ? Region4.saturationTemperatureK(pressureMPa: p) - 273.15
            : nil
        return SteamState(
            pressureMPa: p,
            temperatureC: tC,
            region: .region2,
            enthalpy: r.h,
            entropy: r.s,
            specificVolume: r.v,
            saturationTempC: tSatC,
            superheatDegreeC: tSatC.map { tC - $0 }
        )
    }

    // MARK: - 2. 已知压力 (MPa 绝压) 和干度 x (0~1) 计算饱和/湿蒸汽状态
    /// x = 0 为饱和水，x = 1 为饱和蒸汽，0 < x < 1 为两相湿蒸汽
    /// 极近临界处若 Region 3/4 的有限精度一致性误差导致无稳定根，则抛出 solverDidNotConverge。
    public static func fromPx(pressureMPa p: Double, quality x: Double) throws -> SteamState {
        guard p >= minPressureMPa && p < criticalPressureMPa else {
            throw SteamError.outOfRange("饱和区压力需在 \(minPressureMPa) ~ \(criticalPressureMPa) MPa 之间")
        }
        guard x >= 0.0 && x <= 1.0 else {
            throw SteamError.outOfRange("干度 x 必须在 0.0 ~ 1.0 之间")
        }

        let tSatK = Region4.saturationTemperatureK(pressureMPa: p)
        let tSatC = tSatK - 273.15
        let f: (h: Double, s: Double, v: Double)
        let g: (h: Double, s: Double, v: Double)
        if p > Region4.saturationPressureMPa(temperatureK: 623.15) {
            // 端点输入只求所需分支，避免另一端点的临界一致性误差影响结果。
            if x == 0.0 {
                let liquid = try Region3.saturationProperties(pMPa: p, t: tSatK, liquid: true)
                f = (liquid.h, liquid.s, liquid.v)
                g = f
            } else if x == 1.0 {
                let vapor = try Region3.saturationProperties(pMPa: p, t: tSatK, liquid: false)
                g = (vapor.h, vapor.s, vapor.v)
                f = g
            } else {
                let liquid = try Region3.saturationProperties(pMPa: p, t: tSatK, liquid: true)
                let vapor = try Region3.saturationProperties(pMPa: p, t: tSatK, liquid: false)
                f = (liquid.h, liquid.s, liquid.v)
                g = (vapor.h, vapor.s, vapor.v)
            }
        } else {
            f = Region1.compute(p: p, t: tSatK)
            g = Region2.compute(p: p, t: tSatK)
        }

        let region: IF97Region
        if x == 0.0 {
            region = .region4Liquid
        } else if x == 1.0 {
            region = .region4Vapor
        } else {
            region = .region4Mixture
        }

        return SteamState(
            pressureMPa: p,
            temperatureC: tSatC,
            region: region,
            enthalpy: f.h + x * (g.h - f.h),
            entropy: f.s + x * (g.s - f.s),
            specificVolume: f.v + x * (g.v - f.v),
            quality: x,
            saturationTempC: tSatC,
            superheatDegreeC: 0.0
        )
    }

    // MARK: - 3. 饱和线双向查询快捷接口
    /// 已知压力 (MPa) 计算饱和温度 (℃)
    public static func saturationTempC(pressureMPa p: Double) throws -> Double {
        guard p >= minPressureMPa && p <= criticalPressureMPa else {
            throw SteamError.outOfRange("压力需在 \(minPressureMPa) ~ \(criticalPressureMPa) MPa 之间")
        }
        return Region4.saturationTemperatureK(pressureMPa: p) - 273.15
    }

    /// 已知温度 (℃) 计算饱和压力 (MPa)
    public static func saturationPressureMPa(temperatureC tC: Double) throws -> Double {
        let t = tC + 273.15
        guard t >= minTempK && t <= criticalTempK else {
            throw SteamError.outOfRange("温度需在 0 ~ \(criticalTempC) ℃ 之间")
        }
        return Region4.saturationPressureMPa(temperatureK: t)
    }
}
```
