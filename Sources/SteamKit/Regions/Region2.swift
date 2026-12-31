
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
