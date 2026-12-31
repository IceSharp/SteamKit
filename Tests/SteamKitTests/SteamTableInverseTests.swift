//
//  SteamTableInverseTests.swift
//  SteamKit
//
//  Created by LiuBing on 2026/12/28.
//

import Testing
import Foundation
@testable import SteamKit

@Suite("SteamTable.fromPH / fromPS 反算闭环与业务场景测试", .tags(.physics, .inverse))
struct SteamTableInverseTests {

    // 辅助函数：断言相对误差在容差范围内
    private func expectClose(
        _ actual: Double,
        _ expected: Double,
        relTol: Double = 1e-5,
        _ label: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let diff = abs(actual - expected)
        let limit = max(abs(expected) * relTol, 1e-6)
        #expect(
            diff <= limit,
            "\(label) 超出容差: 实际=\(actual), 期望=\(expected), 误差=\(diff)",
            sourceLocation: sourceLocation
        )
    }

    // MARK: - 1. 单相区 (Region 1 / 2 / 3) fromPH 与 fromPS 往返闭环校验
    struct PTCase: Sendable {
        let name: String
        let pMPa: Double
        let tC: Double
        let expectedRegion: IF97Region
    }

    @Test("Region 1 / 2 / 3 fromPH 往返闭环校验", arguments: [
        PTCase(name: "Region 1 过冷水", pMPa: 10.0, tC: 180.0, expectedRegion: .region1),
        PTCase(name: "Region 1 高压给水", pMPa: 25.0, tC: 280.0, expectedRegion: .region1),
        PTCase(name: "Region 2 过热主汽", pMPa: 16.7, tC: 538.0, expectedRegion: .region2),
        PTCase(name: "Region 2 低压排汽", pMPa: 0.5,  tC: 220.0, expectedRegion: .region2),
        PTCase(name: "Region 3 超临界流体", pMPa: 25.0, tC: 390.0, expectedRegion: .region3)
    ])
    func verifyFromPHRoundTrip(_ c: PTCase) throws {
        let original = try SteamTable.fromPT(pressureMPa: c.pMPa, temperatureC: c.tC)
        #expect(original.region == c.expectedRegion)

        let restored = try SteamTable.fromPH(pressureMPa: c.pMPa, enthalpy: original.enthalpy)
        #expect(restored.region == c.expectedRegion)
        expectClose(restored.temperatureC, original.temperatureC, relTol: 1e-4, "\(c.name) T")
        expectClose(restored.entropy, original.entropy, relTol: 1e-5, "\(c.name) s")
        expectClose(restored.specificVolume, original.specificVolume, relTol: 1e-4, "\(c.name) v")
    }

    @Test("Region 1 / 2 / 3 fromPS 往返闭环校验", arguments: [
        PTCase(name: "Region 1 过冷水", pMPa: 10.0, tC: 180.0, expectedRegion: .region1),
        PTCase(name: "Region 2 过热主汽", pMPa: 16.7, tC: 538.0, expectedRegion: .region2),
        PTCase(name: "Region 2 再热蒸汽", pMPa: 3.5,  tC: 538.0, expectedRegion: .region2),
        PTCase(name: "Region 3 超临界流体", pMPa: 25.0, tC: 390.0, expectedRegion: .region3)
    ])
    func verifyFromPSRoundTrip(_ c: PTCase) throws {
        let original = try SteamTable.fromPT(pressureMPa: c.pMPa, temperatureC: c.tC)
        #expect(original.region == c.expectedRegion)

        let restored = try SteamTable.fromPS(pressureMPa: c.pMPa, entropy: original.entropy)
        #expect(restored.region == c.expectedRegion)
        expectClose(restored.temperatureC, original.temperatureC, relTol: 1e-4, "\(c.name) T")
        expectClose(restored.enthalpy, original.enthalpy, relTol: 1e-5, "\(c.name) h")
        expectClose(restored.specificVolume, original.specificVolume, relTol: 1e-4, "\(c.name) v")
    }

    // MARK: - 2. 两相区 (Region 4) 干度 x 反算校验
    @Test("Region 4 两相湿蒸汽 fromPH 与 fromPS 干度反算", arguments: [0.0, 0.25, 0.5, 0.88, 1.0])
    func verifyRegion4Inverse(_ x: Double) throws {
        let p = 1.0 // 1 MPa 饱和区
        let original = try SteamTable.fromPx(pressureMPa: p, quality: x)

        let fromH = try SteamTable.fromPH(pressureMPa: p, enthalpy: original.enthalpy)
        let fromS = try SteamTable.fromPS(pressureMPa: p, entropy: original.entropy)

        #expect(fromH.quality != nil)
        #expect(fromS.quality != nil)
        expectClose(fromH.quality ?? -1, x, relTol: 1e-6, "fromPH quality x=\(x)")
        expectClose(fromS.quality ?? -1, x, relTol: 1e-6, "fromPS quality x=\(x)")
        expectClose(fromH.temperatureC, original.temperatureC, relTol: 1e-6, "fromPH Tsat")
        expectClose(fromS.temperatureC, original.temperatureC, relTol: 1e-6, "fromPS Tsat")
    }

    // MARK: - 3. 汽轮机等熵膨胀相对内效率业务场景校验
    @Test("汽轮机高压缸等熵效率计算场景")
    func verifyTurbineIsentropicEfficiency() throws {
        // 典型亚临界/超临界机组高压缸工况
        let inlet = try SteamTable.fromPT(pressureMPa: 16.7, temperatureC: 538.0)
        let exhaustActual = try SteamTable.fromPT(pressureMPa: 3.5, temperatureC: 330.0)
        let exhaustIdeal = try SteamTable.fromPS(pressureMPa: 3.5, entropy: inlet.entropy)

        // 校验等熵终点确实保持比熵不变且比焓低于实际排汽
        expectClose(exhaustIdeal.entropy, inlet.entropy, relTol: 1e-5, "等熵比熵守恒")
        #expect(exhaustIdeal.enthalpy < exhaustActual.enthalpy)

        let actualDrop = inlet.enthalpy - exhaustActual.enthalpy
        let idealDrop = inlet.enthalpy - exhaustIdeal.enthalpy
        let efficiency = actualDrop / idealDrop

        // 实际高压缸相对内效率通常在 75% ~ 92% 合理工程区间内
        #expect(efficiency > 0.75 && efficiency < 0.92, "计算得到的效率超出合理范围: \(efficiency)")
    }

    // MARK: - 4. 多线程并发反算安全校验
    @Test("多线程并发调用 fromPH / fromPS 无数据竞争")
    func verifyInverseConcurrency() async {
        await withTaskGroup(of: Bool.self) { group in
            for p in stride(from: 2.0, through: 20.0, by: 2.0) {
                group.addTask {
                    guard let s = try? SteamTable.fromPT(pressureMPa: p, temperatureC: 500.0),
                          let hBack = try? SteamTable.fromPH(pressureMPa: p, enthalpy: s.enthalpy),
                          let sBack = try? SteamTable.fromPS(pressureMPa: p, entropy: s.entropy)
                    else {
                        return false
                    }
                    return abs(hBack.temperatureC - sBack.temperatureC) < 1e-2
                }
            }
            var passCount = 0
            for await passed in group where passed {
                passCount += 1
            }
            #expect(passCount == 10)
        }
    }
}

extension Tag {
    @Tag static var inverse: Self
}
