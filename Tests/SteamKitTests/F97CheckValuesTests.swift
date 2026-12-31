import Testing
import Foundation
@testable import SteamKit

@Suite("IAPWS-IF97 官方基准校验测试", .tags(.physics, .regression))
struct IF97CheckValuesTests {

    // 辅助函数：断言相对误差在容差范围内
    private func expectClose(
        _ actual: Double,
        _ expected: Double,
        relTol: Double = 1e-6,
        _ label: String = "",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let diff = abs(actual - expected)
        let limit = abs(expected) * relTol
        #expect(
            actual.isFinite && diff < limit,
            "\(label) 超出容差: 实际=\(actual), 期望=\(expected), 误差=\(diff)",
            sourceLocation: sourceLocation
        )
    }

    // MARK: - Region 1 (过冷水 / 压缩水) 参数化校验
    struct Region1Case: Sendable {
        let pMPa: Double
        let tK: Double
        let expectedH: Double
        let expectedS: Double
        let expectedV: Double
    }

    @Test("Region 1 官方 Check Values", arguments: [
        Region1Case(pMPa: 3.0,  tK: 300.0, expectedH: 115.331273, expectedS: 0.392294792, expectedV: 0.00100215168),
        Region1Case(pMPa: 80.0, tK: 300.0, expectedH: 184.142828, expectedS: 0.368563852, expectedV: 0.000971180894),
        Region1Case(pMPa: 3.0,  tK: 500.0, expectedH: 975.542239, expectedS: 2.58041912,  expectedV: 0.00120241800)
    ])
    func verifyRegion1(_ c: Region1Case) throws {
        let state = try SteamTable.fromPT(pressureMPa: c.pMPa, temperatureC: c.tK - 273.15)
        #expect(state.region == .region1)
        expectClose(state.enthalpy, c.expectedH, "Region1 h")
        expectClose(state.entropy, c.expectedS, "Region1 s")
        expectClose(state.specificVolume, c.expectedV, "Region1 v")
    }

    // MARK: - Region 2 (过热蒸汽) 参数化校验
    struct Region2Case: Sendable {
        let pMPa: Double
        let tK: Double
        let expectedH: Double
        let expectedS: Double
        let expectedV: Double
    }

    @Test("Region 2 官方 Check Values", arguments: [
        Region2Case(pMPa: 0.0035, tK: 300.0, expectedH: 2549.91145, expectedS: 8.52238967, expectedV: 39.4913866),
        Region2Case(pMPa: 0.0035, tK: 700.0, expectedH: 3335.68375, expectedS: 10.1749996, expectedV: 92.3015898),
        Region2Case(pMPa: 30.0,   tK: 700.0, expectedH: 2631.49474, expectedS: 5.17540298, expectedV: 0.00542946619)
    ])
    func verifyRegion2(_ c: Region2Case) throws {
        let state = try SteamTable.fromPT(pressureMPa: c.pMPa, temperatureC: c.tK - 273.15)
        #expect(state.region == .region2)
        expectClose(state.enthalpy, c.expectedH, "Region2 h")
        expectClose(state.entropy, c.expectedS, "Region2 s")
        expectClose(state.specificVolume, c.expectedV, "Region2 v")
    }

    // MARK: - Region 3 (超临界 / 近临界) 官方 Check Values
    @Test("Region 3 全部官方 Check Values", arguments: [
        [500.0, 650.0, 25.5837018, 1863.43019, 4.05427273],
        [200.0, 650.0, 22.2930643, 2375.12401, 4.85438792],
        [500.0, 750.0, 78.3095639, 2258.68845, 4.46971906]
    ])
    func verifyRegion3(_ c: [Double]) throws {
        let r = Region3.propertiesFromRhoT(rho: c[0], t: c[1])
        expectClose(r.pMPa, c[2], "Region3 P")
        expectClose(r.h, c[3], "Region3 h")
        expectClose(r.s, c[4], "Region3 s")
        let inverse = try Region3.computeFromPT(pMPa: r.pMPa, t: c[1])
        expectClose(inverse.rho, c[0], relTol: 1e-9, "Region3 PT rho")
    }

    // MARK: - Region 4 (饱和线双向方程) 校验
    @Test("Region 4 Psat(T) 官方校验")
    func verifySaturationPressure() throws {
        let p300 = try SteamTable.saturationPressureMPa(temperatureC: 300.0 - 273.15)
        let p500 = try SteamTable.saturationPressureMPa(temperatureC: 500.0 - 273.15)
        let p600 = try SteamTable.saturationPressureMPa(temperatureC: 600.0 - 273.15)
        expectClose(p300, 0.00353658941, "Psat(300K)")
        expectClose(p500, 2.63889776, "Psat(500K)")
        expectClose(p600, 12.3443146, "Psat(600K)")
    }

    @Test("Region 4 Tsat(P) 官方校验")
    func verifySaturationTemperature() throws {
        let t1 = try SteamTable.saturationTempC(pressureMPa: 1.0) + 273.15
        let t10 = try SteamTable.saturationTempC(pressureMPa: 10.0) + 273.15
        let t01 = try SteamTable.saturationTempC(pressureMPa: 0.1) + 273.15
        expectClose(t1, 453.035632, "Tsat(1MPa)")
        expectClose(t10, 584.149488, "Tsat(10MPa)")
        expectClose(t01, 372.755919, "Tsat(0.1MPa)")
    }

    @Test("B23 双向边界")
    func verifyB23() {
        expectClose(Region3.b23Pressure(temperatureK: 623.15), 16.5291643, "B23 P")
        for t in [623.15, 650, 750, 863.15] {
            expectClose(Region3.b23Temperature(pressureMPa: Region3.b23Pressure(temperatureK: t)),
                        t, relTol: 1e-11, "B23 round trip")
        }
    }

    @Test("Region 5 全部官方 Check Values", arguments: [
        [0.5, 1500.0, 1.38455090, 5219.76855, 9.65408875],
        [30.0, 1500.0, 0.0230761299, 5167.23514, 7.72970133],
        [30.0, 2000.0, 0.0311385219, 6571.22604, 8.53640523]
    ])
    func verifyRegion5(_ c: [Double]) throws {
        let r = try SteamTable.fromPT(pressureMPa: c[0], temperatureC: c[1] - 273.15)
        #expect(r.region == .region5)
        expectClose(r.specificVolume, c[2], "Region5 v")
        expectClose(r.enthalpy, c[3], "Region5 h")
        expectClose(r.entropy, c[4], "Region5 s")
    }

    private struct ReferencePT: Decodable, Sendable {
        let p: Double
        let t: Double
        let region: Int
        let h: Double
        let s: Double
        let v: Double
    }

    @Test("iapws 1.5.5 独立 PT 网格对照")
    func verifyReferenceGrid() throws {
        let url = try #require(Bundle.module.url(forResource: "iapws-pt", withExtension: "json"))
        let cases = try JSONDecoder().decode([ReferencePT].self, from: Data(contentsOf: url))
        let regions: [Int: IF97Region] = [1: .region1, 2: .region2, 3: .region3, 5: .region5]
        for c in cases {
            let r = try SteamTable.fromPT(pressureMPa: c.p, temperatureC: c.t - 273.15)
            let label = "P=\(c.p),T=\(c.t)"
            #expect(r.region == regions[c.region], "\(label) 区域错误")
            expectClose(r.enthalpy, c.h, "\(label) h")
            expectClose(r.entropy, c.s, "\(label) s")
            expectClose(r.specificVolume, c.v, "\(label) v")
            if r.region == .region3 {
                let forward = Region3.propertiesFromRhoT(rho: r.density, t: c.t)
                expectClose(forward.pMPa, c.p, relTol: 1e-10, "\(label) P residual")
            }
        }
    }

    @Test("高压饱和液汽、双相拒绝与临界点")
    func verifyHighPressureSaturation() throws {
        for p in [17.0, 20, 21, 22, 22.063, 22.0639] {
            let liquid = try SteamTable.fromPx(pressureMPa: p, quality: 0)
            let vapor = try SteamTable.fromPx(pressureMPa: p, quality: 1)
            let mixture = try SteamTable.fromPx(pressureMPa: p, quality: 0.5)
            #expect(liquid.density > 322 && vapor.density < 322)
            #expect(liquid.enthalpy < vapor.enthalpy)
            expectClose(mixture.enthalpy, (liquid.enthalpy + vapor.enthalpy) / 2, "mixture h")
            for r in [liquid, vapor] {
                let forward = Region3.propertiesFromRhoT(rho: r.density, t: r.temperatureC + 273.15)
                expectClose(forward.pMPa, p, relTol: 1e-10, "saturation P residual")
            }
            #expect(throws: SteamError.atSaturationLine(tSatC: liquid.temperatureC)) {
                try SteamTable.fromPT(pressureMPa: p, temperatureC: liquid.temperatureC)
            }
        }
        let critical = try SteamTable.fromPT(pressureMPa: 22.064, temperatureC: 647.096 - 273.15)
        expectClose(critical.density, 322, relTol: 1e-12, "critical density")
    }

    private struct ReferencePx: Decodable, Sendable {
        let p: Double
        let x: Double
        let h: Double
        let s: Double
        let v: Double
    }

    @Test("iapws 高压饱和端点独立对照")
    func verifySaturationReference() throws {
        let url = try #require(Bundle.module.url(forResource: "iapws-saturation-endpoints", withExtension: "json"))
        let cases = try JSONDecoder().decode([ReferencePx].self, from: Data(contentsOf: url))
        for c in cases {
            let r = try SteamTable.fromPx(pressureMPa: c.p, quality: c.x)
            expectClose(r.enthalpy, c.h, "saturated endpoint h P=\(c.p),x=\(c.x)")
            expectClose(r.entropy, c.s, "saturated endpoint s P=\(c.p),x=\(c.x)")
            expectClose(r.specificVolume, c.v, "saturated endpoint v P=\(c.p),x=\(c.x)")
        }
    }

    @Test("密度初值不改变稳定分支", arguments: [20.0, 25, 80])
    func verifyDensityBranches(_ p: Double) throws {
        let t = p == 20 ? 640.0 : (p == 25 ? 650.0 : 700.0)
        let reference = try Region3.computeFromPT(pMPa: p, t: t)
        for initial in [1.0, 100, 322, 600, 1000] {
            let result = try Region3.computeFromPT(pMPa: p, t: t, initialRho: initial)
            expectClose(result.rho, reference.rho, relTol: 1e-9, "initial density")
        }
    }

    @Test("非法输入和未收敛不得返回伪结果")
    func verifyRejections() {
        #expect(throws: SteamError.self) { try SteamTable.fromPT(pressureMPa: 51, temperatureC: 900) }
        #expect(throws: SteamError.self) { try SteamTable.fromPT(pressureMPa: 1, temperatureC: 2001) }
        #expect(throws: SteamError.self) { try SteamTable.fromPT(pressureMPa: .nan, temperatureC: 500) }
        #expect(throws: SteamError.self) { try Region3.computeFromPT(pMPa: 25, t: 650, maxIterations: 0) }
        #expect(throws: SteamError.self) { try Region3.computeFromPT(pMPa: 25, t: 650, maxIterations: 1) }
    }

    @Test("极近临界的一致性误差不得伪造稳定端点")
    func verifyNearCriticalConsistencyLimit() throws {
        let t = 647.096 - 1e-5
        let p = Region4.saturationPressureMPa(temperatureK: t)
        #expect(throws: SteamError.self) { try SteamTable.fromPx(pressureMPa: p, quality: 1) }
        let liquid = try SteamTable.fromPx(pressureMPa: p, quality: 0)
        #expect(liquid.density > 322)
    }

    // MARK: - 并发安全性测试
    @Test("多线程并发调用 SteamTable 无数据竞争")
    func verifyConcurrencySafety() async throws {
        await withTaskGroup(of: Double?.self) { group in
            for p in stride(from: 1.0, through: 20.0, by: 2.0) {
                group.addTask {
                    try? SteamTable.fromPT(pressureMPa: p, temperatureC: 538.0).enthalpy
                }
            }
            var count = 0
            for await result in group {
                #expect(result != nil)
                count += 1
            }
            #expect(count == 10)
        }
    }
}

extension Tag {
    @Tag static var physics: Self
    @Tag static var regression: Self
}
