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
