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
