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
