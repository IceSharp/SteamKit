import Foundation
import Testing
@testable import SteamKit

@Suite("管道流速、管径选型与压降", .tags(.analysis, .pipeFlow))
struct PipeFlowTests {
    private typealias Analyzer = PipeFlowAnalyzer

    private func close(_ actual: Double, _ expected: Double, relative: Double,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(actual.isFinite && abs(actual - expected) <= abs(expected) * relative,
                "actual=\(actual), expected=\(expected)", sourceLocation: sourceLocation)
    }

    private let water1000 = PipeMediumSpec.custom(densityKgPerM3: 1000, dynamicViscosityPaS: 1.0e-3)
    private let pipe219x6 = SteelPipeSpec(outerDiameterMM: 219, wallThicknessMM: 6)

    private func extractionSteam(flowTH: Double, lengthM: Double) throws -> PipeFlowResult {
        try Analyzer.analyze(
            medium: .superheatedSteam(pressureMPa: 1.0, temperatureC: 220),
            preset: .superheatedSteam,
            problem: .velocity(geometry: pipe219x6.geometry, flow: .massFlowTPerHour(flowTH)),
            pressureDrop: PressureDropOptions(lengthM: lengthM))
    }

    // MARK: Continuity

    @Test("连续性方程精确值与三向回代：ρ=1000, d=200 mm, w=2 m/s")
    func continuityRoundTrip() throws {
        let flow = try Analyzer.analyze(medium: water1000, preset: .customFluid,
                                        problem: .flowRate(geometry: .innerDiameterMM(200), velocityMPerS: 2))
        let expectedQ = Double.pi * 0.2 * 0.2 / 4 * 2 * 3600
        close(flow.volumetricFlowM3PerHour, expectedQ, relative: 1e-12)
        #expect(abs(flow.volumetricFlowM3PerHour - 226.1947) < 1e-4)
        #expect(abs(flow.massFlowTPerHour - 226.1947) < 1e-4)
        #expect(abs(flow.massFlowKgPerSecond - 62.8319) < 1e-4)
        #expect(flow.mode == .flowRate)

        let velocity = try Analyzer.analyze(
            medium: water1000, preset: .customFluid,
            problem: .velocity(geometry: .innerDiameterMM(200), flow: .massFlowTPerHour(flow.massFlowTPerHour)))
        close(velocity.velocityMPerS, 2, relative: 1e-9)

        let byVolume = try Analyzer.analyze(
            medium: water1000, preset: .customFluid,
            problem: .velocity(geometry: .innerDiameterMM(200),
                               flow: .volumetricFlowM3PerHour(flow.volumetricFlowM3PerHour)))
        close(byVolume.velocityMPerS, 2, relative: 1e-9)

        let diameter = try Analyzer.analyze(
            medium: water1000, preset: .customFluid,
            problem: .innerDiameter(flow: .massFlowTPerHour(flow.massFlowTPerHour), targetVelocityMPerS: 2))
        close(diameter.innerDiameterMM, 200, relative: 1e-9)
        close(diameter.massFlowKgPerSecond, flow.massFlowKgPerSecond, relative: 1e-9)
        #expect(diameter.recommendedSmallerPipe != nil && diameter.recommendedLargerPipe != nil)
    }

    @Test("求管径模式给出相邻规格及其流速")
    func innerDiameterRecommendations() throws {
        let r = try Analyzer.analyze(
            medium: .water(pressureMPa: 1.6, temperatureC: 40), preset: .condensateSuction,
            problem: .innerDiameter(flow: .massFlowTPerHour(150), targetVelocityMPerS: 1.0))
        let smaller = try #require(r.recommendedSmallerPipe)
        let larger = try #require(r.recommendedLargerPipe)
        #expect(smaller.innerDiameterMM < r.innerDiameterMM)
        #expect(larger.innerDiameterMM >= r.innerDiameterMM)
        #expect(try #require(r.smallerPipeVelocityMPerS) > 1.0)
        #expect(try #require(r.largerPipeVelocityMPerS) <= 1.0)
        #expect(r.findings.map(\.code) == ["WITHIN_TYPICAL_BAND"])
    }

    // MARK: Friction factor

    @Test("摩擦系数锚点：层流、Colebrook 湍流")
    func frictionAnchors() throws {
        #expect(try Analyzer.darcyFrictionFactor(reynolds: 1000, relativeRoughness: 0.001) == 0.064)
        let turbulent = try Analyzer.darcyFrictionFactor(reynolds: 1e5, relativeRoughness: 0.001)
        #expect(abs(turbulent - 0.02217) <= 0.0002, "λ=\(turbulent)")
        // Colebrook 残差
        let residual = 1 / turbulent.squareRoot() + 2 * log10(0.001 / 3.7 + 2.51 / (1e5 * turbulent.squareRoot()))
        #expect(abs(residual) < 1e-8)
        // 光滑管 Re = 1e6 → λ ≈ 0.01165
        let smooth = try Analyzer.darcyFrictionFactor(reynolds: 1e6, relativeRoughness: 0)
        #expect(abs(smooth - 0.01165) < 0.0001)
    }

    @Test("Re = 2300 与 4000 处摩擦系数连续", arguments: [0.0, 0.0002, 0.001, 0.01])
    func frictionContinuity(relativeRoughness rr: Double) throws {
        let f = { (re: Double) in try Analyzer.darcyFrictionFactor(reynolds: re, relativeRoughness: rr) }
        let eps = 1e-6
        #expect(abs(try f(2300 - eps) - f(2300)) < 1e-8)
        #expect(abs(try f(4000 - eps) - f(4000)) < 1e-8)
        #expect(Analyzer.flowRegime(reynolds: 2299) == .laminar)
        #expect(Analyzer.flowRegime(reynolds: 3000) == .transitional)
        #expect(Analyzer.flowRegime(reynolds: 4000) == .turbulent)
    }

    @Test("摩擦系数非法输入")
    func frictionInvalid() {
        #expect(throws: PipeFlowError.self) { try Analyzer.darcyFrictionFactor(reynolds: 0, relativeRoughness: 0) }
        #expect(throws: PipeFlowError.self) { try Analyzer.darcyFrictionFactor(reynolds: .nan, relativeRoughness: 0) }
        #expect(throws: PipeFlowError.self) { try Analyzer.darcyFrictionFactor(reynolds: 1e5, relativeRoughness: -1e-4) }
    }

    // MARK: Darcy–Weisbach

    @Test("Darcy–Weisbach 公式：ρ=1000, d=0.2 m, w=2 m/s, L=100 m")
    func darcyWeisbach() throws {
        let r = try Analyzer.analyze(
            medium: water1000, preset: .customFluid,
            problem: .flowRate(geometry: .innerDiameterMM(200), velocityMPerS: 2),
            pressureDrop: PressureDropOptions(lengthM: 100))
        let dp = try #require(r.pressureDrop)
        close(dp.reynoldsNumber, 4e5, relative: 1e-12)
        close(dp.relativeRoughness, 0.05 / 200, relative: 1e-12)
        let expected = dp.frictionFactor * (100 / 0.2) * (1000 * 4 / 2) / 1000
        close(dp.frictionDropKPa, expected, relative: 1e-9)
        close(dp.specificFrictionLossPaPerM, dp.frictionDropKPa * 10, relative: 1e-9)
        #expect(dp.localDropKPa == 0)
        #expect(dp.totalDropKPa == dp.frictionDropKPa)
        #expect(dp.outletVelocityMPerS == r.velocityMPerS)
        #expect(!dp.usedSegmentedMarching && !dp.isCompressible)
        #expect(dp.outletPressureMPaAbs == nil && dp.pressureDropRatioPercent == nil)
    }

    @Test("局部阻力 Σζ 与给水出口压力")
    func localLossAndWaterOutlet() throws {
        let r = try Analyzer.analyze(
            medium: .water(pressureMPa: 18, temperatureC: 250), preset: .feedwater,
            problem: .velocity(geometry: SteelPipeSpec(outerDiameterMM: 273, wallThicknessMM: 9).geometry,
                               flow: .massFlowTPerHour(400)),
            pressureDrop: PressureDropOptions(lengthM: 200, localLossCoeffSum: 5, temperatureDropC: 1))
        let dp = try #require(r.pressureDrop)
        close(dp.localDropKPa, 5 * r.densityKgPerM3 * pow(r.velocityMPerS, 2) / 2 / 1000, relative: 1e-12)
        close(try #require(dp.outletPressureMPaAbs), 18 - dp.totalDropKPa / 1000, relative: 1e-12)
        close(try #require(dp.outletTemperatureC), 249, relative: 1e-12)
        #expect(r.phaseSummary.hasPrefix("压缩水"))
        #expect(r.velocityMPerS > 1.5 && r.velocityMPerS < 3.5)
    }

    // MARK: Viscosity

    @Test("黏度校核点：干空气、液态水、水蒸气")
    func viscosityCheckpoints() throws {
        close(try FluidViscosity.dryAirViscosityPaS(temperatureC: 20), 1.81e-5, relative: 0.03)

        let w20 = try SteamTable.fromPT(pressureMPa: 0.101325, temperatureC: 20)
        close(try FluidViscosity.waterSteamViscosityPaS(temperatureC: 20, densityKgPerM3: w20.density),
              1.00e-3, relative: 0.03)
        let w100 = try SteamTable.fromPT(pressureMPa: 0.5, temperatureC: 100)
        close(try FluidViscosity.waterSteamViscosityPaS(temperatureC: 100, densityKgPerM3: w100.density),
              0.282e-3, relative: 0.03)
        let steam = try SteamTable.fromPT(pressureMPa: 0.1, temperatureC: 100)
        #expect(steam.region == .region2)
        close(try FluidViscosity.steamViscosityPaS(state: steam), 1.22e-5, relative: 0.05)
    }

    @Test("IAPWS 2008 Table 4 校核值（μ̄₂ = 1）",
          arguments: [(298.15, 998.0, 889.735100), (298.15, 1200.0, 1437.649467),
                      (373.15, 1000.0, 307.883622), (433.15, 1.0, 14.538324),
                      (873.15, 600.0, 77.430195), (1173.15, 100.0, 47.640433),
                      (1173.15, 400.0, 64.154608)])
    func iapws2008CheckValues(_ tK: Double, _ rho: Double, _ muMicro: Double) throws {
        let mu = try FluidViscosity.waterSteamViscosityPaS(temperatureC: tK - 273.15, densityKgPerM3: rho)
        // 表值保留 6 位小数
        #expect(abs(mu * 1e6 - muMicro) <= 1e-6, "μ=\(mu * 1e6) μPa·s, table=\(muMicro)")
    }

    @Test("两相均相混合黏度位于饱和水与饱和汽之间")
    func twoPhaseViscosity() throws {
        let muL = try FluidViscosity.saturatedMixtureViscosityPaS(pressureMPa: 1, quality: 0)
        let muV = try FluidViscosity.saturatedMixtureViscosityPaS(pressureMPa: 1, quality: 1)
        let mcAdams = try FluidViscosity.saturatedMixtureViscosityPaS(pressureMPa: 1, quality: 0.9)
        let cicchitti = try FluidViscosity.saturatedMixtureViscosityPaS(pressureMPa: 1, quality: 0.9, model: .cicchitti)
        #expect(muV < mcAdams && mcAdams < cicchitti && cicchitti < muL)
        let wet = try SteamTable.fromPx(pressureMPa: 1, quality: 0.9)
        #expect(try FluidViscosity.steamViscosityPaS(state: wet) == mcAdams)
    }

    @Test("黏度非法输入")
    func viscosityInvalid() {
        #expect(throws: FluidViscosityError.self) { try FluidViscosity.dryAirViscosityPaS(temperatureC: 500) }
        #expect(throws: FluidViscosityError.self) { try FluidViscosity.dryAirViscosityPaS(temperatureC: .infinity) }
        #expect(throws: FluidViscosityError.self) {
            try FluidViscosity.waterSteamViscosityPaS(temperatureC: 100, densityKgPerM3: 0)
        }
        #expect(throws: FluidViscosityError.self) {
            try FluidViscosity.waterSteamViscosityPaS(temperatureC: 1000, densityKgPerM3: 10)
        }
        #expect(throws: FluidViscosityError.self) {
            try FluidViscosity.saturatedMixtureViscosityPaS(pressureMPa: 1, quality: 1.2)
        }
    }

    // MARK: Pipe catalog

    @Test("无缝钢管规格与相邻规格推荐")
    func pipeCatalog() throws {
        #expect(pipe219x6.innerDiameterMM == 207)
        #expect(pipe219x6.label == "Φ219×6")
        #expect(SteelPipeSpec(outerDiameterMM: 25, wallThicknessMM: 2.5).label == "Φ25×2.5")

        let sizes = SteelPipeSpec.nearestSizes(forInnerDiameterMM: 215)
        #expect(sizes.smaller?.label == "Φ219×6")
        #expect(sizes.smaller?.innerDiameterMM == 207)
        #expect(sizes.larger?.label == "Φ273×7")
        #expect(sizes.larger?.innerDiameterMM == 259)

        let catalog = SteelPipeSpec.commonPowerPlantCatalog
        #expect(catalog.count == 24)
        #expect(Set(catalog.map(\.id)).count == catalog.count)
        #expect(catalog.allSatisfy { $0.innerDiameterMM > 0 && $0.note != nil })

        #expect(SteelPipeSpec.nearestSizes(forInnerDiameterMM: 10).smaller == nil)
        #expect(SteelPipeSpec.nearestSizes(forInnerDiameterMM: 700).larger == nil)
        #expect(SteelPipeSpec.nearestSizes(forInnerDiameterMM: 207).larger?.label == "Φ219×6")
        // 同外径档取最薄壁：149 mm 两侧为 Φ159×6 (147) 与 Φ159×4.5 (150)
        let sizes149 = SteelPipeSpec.nearestSizes(forInnerDiameterMM: 149)
        #expect(sizes149.smaller?.label == "Φ159×6" && sizes149.larger?.label == "Φ159×4.5")
        let invalid = SteelPipeSpec.nearestSizes(forInnerDiameterMM: -1)
        #expect(invalid.smaller == nil && invalid.larger == nil)
    }

    // MARK: Compressible steam

    @Test("长距离 Φ219×6 抽汽管：出口压力、密度下降，流速升高")
    func compressibleSteamOutlet() throws {
        let r = try extractionSteam(flowTH: 20, lengthM: 1000)
        let dp = try #require(r.pressureDrop)
        let pOut = try #require(dp.outletPressureMPaAbs)
        #expect(dp.isCompressible && dp.usedSegmentedMarching && !dp.isTruncated)
        #expect(pOut < 1.0)
        #expect(dp.outletDensityKgPerM3 < r.densityKgPerM3)
        #expect(dp.outletVelocityMPerS > r.velocityMPerS)
        close(pOut, 1.0 - dp.totalDropKPa / 1000, relative: 1e-12)
        // 等焓节流：过热蒸汽温度略降但仍为过热
        #expect(try #require(dp.outletTemperatureC) < 220)
        #expect(try #require(dp.outletPhaseSummary).hasPrefix("过热蒸汽"))
        // 质量守恒
        close(dp.outletDensityKgPerM3 * dp.outletVelocityMPerS, r.densityKgPerM3 * r.velocityMPerS, relative: 1e-12)
        #expect(r.findings.contains { $0.code == "HIGH_PRESSURE_DROP_RATIO" })
    }

    @Test("推进结果随分段数收敛")
    func marchingConvergence() throws {
        func outlet(_ n: Int) throws -> Double {
            let r = try Analyzer.analyze(
                medium: .superheatedSteam(pressureMPa: 1.0, temperatureC: 220), preset: .superheatedSteam,
                problem: .velocity(geometry: pipe219x6.geometry, flow: .massFlowTPerHour(20)),
                pressureDrop: PressureDropOptions(lengthM: 1000, segmentCount: n))
            return try #require(r.pressureDrop?.outletPressureMPaAbs)
        }
        let coarse = try outlet(10)
        let fine = try outlet(200)
        #expect(abs(coarse - fine) / fine < 1e-3)
    }

    @Test("小压降单次计算并重查出口状态")
    func compressibleSinglePass() throws {
        let r = try extractionSteam(flowTH: 20, lengthM: 50)
        let dp = try #require(r.pressureDrop)
        #expect(!dp.usedSegmentedMarching)
        #expect(try #require(dp.pressureDropRatioPercent) <= 5)
        #expect(dp.outletDensityKgPerM3 < r.densityKgPerM3)
        #expect(dp.outletVelocityMPerS > r.velocityMPerS)
        #expect(r.findings.map(\.code) == ["WITHIN_TYPICAL_BAND"])
    }

    @Test("入口流速合格但出口膨胀超限 → OUTLET_VELOCITY_HIGH")
    func outletVelocityHigh() throws {
        let r = try extractionSteam(flowTH: 25, lengthM: 1000)
        #expect(r.velocityMPerS <= 60)
        let finding = try #require(r.findings.first { $0.code == "OUTLET_VELOCITY_HIGH" })
        #expect(try #require(r.pressureDrop).outletVelocityMPerS > 60)
        #expect(finding.severity >= .warning)
        #expect(!r.findings.contains { $0.code == "WITHIN_TYPICAL_BAND" })
    }

    @Test("40 t/h × 1000 m 超长管：入口超速且压力耗尽，干净截断")
    func pressureExhausted() throws {
        let r = try extractionSteam(flowTH: 40, lengthM: 1000)
        let dp = try #require(r.pressureDrop)
        #expect(dp.outletPressureMPaAbs == nil)
        #expect(dp.isTruncated && dp.completedLengthM > 0 && dp.completedLengthM < 1000)
        #expect(dp.totalDropKPa < 1000)
        #expect(dp.outletVelocityMPerS.isFinite && dp.outletDensityKgPerM3 > 0)
        #expect(r.findings.first?.severity == .critical)
        #expect(r.findings.contains { $0.code == "OUTLET_PRESSURE_NONPOSITIVE" && $0.severity == .critical })
        #expect(r.findings.contains { $0.code == "VELOCITY_HIGH" && $0.severity == .critical })
        #expect(r.worstSeverity == .critical)
    }

    @Test("不可压缩介质压降超过入口绝压")
    func incompressibleExhausted() throws {
        let r = try Analyzer.analyze(
            medium: .water(pressureMPa: 0.3, temperatureC: 40), preset: .condensateSuction,
            problem: .flowRate(geometry: .innerDiameterMM(50), velocityMPerS: 3),
            pressureDrop: PressureDropOptions(lengthM: 5000))
        #expect(r.pressureDrop?.outletPressureMPaAbs == nil)
        #expect(r.findings.contains { $0.code == "OUTLET_PRESSURE_NONPOSITIVE" })
        #expect(r.findings.contains { $0.code == "VELOCITY_HIGH" && $0.severity == .critical })
    }

    @Test("过热蒸汽散热温降至饱和 → STEAM_PHASE_TRANSITION")
    func steamPhaseTransition() throws {
        let r = try Analyzer.analyze(
            medium: .superheatedSteam(pressureMPa: 1.0, temperatureC: 190), preset: .superheatedSteam,
            problem: .velocity(geometry: pipe219x6.geometry, flow: .massFlowTPerHour(20)),
            pressureDrop: PressureDropOptions(lengthM: 300, temperatureDropC: 15))
        #expect(r.findings.contains { $0.code == "STEAM_PHASE_TRANSITION" })
    }

    @Test("饱和蒸汽按表压输入，等焓降压后出口轻微过热")
    func saturatedSteamGauge() throws {
        let r = try Analyzer.analyze(
            medium: .saturatedSteam(pressureMPa: 0.8, basis: .gauge), preset: .saturatedSteam,
            problem: .velocity(geometry: SteelPipeSpec(outerDiameterMM: 325, wallThicknessMM: 8).geometry,
                               flow: .massFlowTPerHour(30)),
            pressureDrop: PressureDropOptions(lengthM: 800, roughnessMM: PressureDropOptions.RoughnessPreset.inService.roughnessMM,
                                              localLossCoeffSum: 8))
        close(try #require(r.inletPressureMPaAbs), 0.901325, relative: 1e-12)
        #expect(r.phaseSummary == "干饱和蒸汽")
        let dp = try #require(r.pressureDrop)
        #expect(dp.localDropKPa > 0)
        #expect(try #require(dp.outletPhaseSummary).hasPrefix("过热蒸汽"))
    }

    // MARK: Air

    @Test("送风道：标况流量换算与流速带")
    func airDuctNormalFlow() throws {
        let r = try Analyzer.analyze(
            medium: .dryAir(pressureKPa: 3, temperatureC: 30, basis: .gauge), preset: .airDuct,
            problem: .innerDiameter(flow: .normalVolumetricFlowNm3PerHour(100_000), targetVelocityMPerS: 12),
            pressureDrop: PressureDropOptions(lengthM: 60, localLossCoeffSum: 2))
        close(try #require(r.normalVolumetricFlowNm3PerHour), 100_000, relative: 1e-12)
        let rhoN = try AirProperties.dryAirDensity(temperatureC: 0, pressureKPa: 101.325)
        close(r.volumetricFlowM3PerHour, 100_000 * rhoN / r.densityKgPerM3, relative: 1e-12)
        close(r.velocityMPerS, 12, relative: 1e-12)
        #expect(r.recommendedLargerPipe == nil || r.recommendedLargerPipe!.innerDiameterMM >= r.innerDiameterMM)
        #expect(try #require(r.pressureDrop).flowRegime == .turbulent)
    }

    @Test("层流/过渡流提示")
    func flowRegimeNote() throws {
        let laminar = try Analyzer.analyze(
            medium: .custom(densityKgPerM3: 900, dynamicViscosityPaS: 0.1), preset: .customFluid,
            problem: .flowRate(geometry: .innerDiameterMM(50), velocityMPerS: 1),
            pressureDrop: PressureDropOptions(lengthM: 10))
        #expect(laminar.findings.contains { $0.code == "FLOW_REGIME_NOTE" && $0.severity == .normal })
        let transitional = try Analyzer.analyze(
            medium: .custom(densityKgPerM3: 900, dynamicViscosityPaS: 0.015), preset: .customFluid,
            problem: .flowRate(geometry: .innerDiameterMM(50), velocityMPerS: 1),
            pressureDrop: PressureDropOptions(lengthM: 10))
        #expect(transitional.pressureDrop?.flowRegime == .transitional)
        #expect(transitional.findings.contains { $0.code == "FLOW_REGIME_NOTE" && $0.severity == .warning })
        // 自定义介质无流速带时不给出 WITHIN_TYPICAL_BAND
        #expect(!laminar.findings.contains { $0.code == "WITHIN_TYPICAL_BAND" })
    }

    @Test("自定义流速带与流速偏低")
    func customBandLowVelocity() throws {
        let r = try Analyzer.analyze(
            medium: water1000, preset: .customFluid,
            problem: .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 0.3),
            screeningBandMPerS: 1...3)
        #expect(r.findings.map(\.code) == ["VELOCITY_LOW"])
        #expect(r.screeningBandMPerS == 1...3 && r.cautionLimitsMPerS == nil)
    }

    @Test("结果可 Codable 往返")
    func codableRoundTrip() throws {
        let r = try extractionSteam(flowTH: 25, lengthM: 1000)
        let decoded = try JSONDecoder().decode(PipeFlowResult.self, from: JSONEncoder().encode(r))
        #expect(decoded == r)
        let request = PipeFlowRequest(medium: .dryAir(pressureKPa: 101.325, temperatureC: 20), preset: .airDuct,
                                      problem: .flowRate(geometry: pipe219x6.geometry, velocityMPerS: 10),
                                      pressureDrop: PressureDropOptions(lengthM: 10))
        #expect(try JSONDecoder().decode(PipeFlowRequest.self, from: JSONEncoder().encode(request)) == request)
    }

    // MARK: Errors

    @Test("非法输入抛出 PipeFlowError")
    func invalidInputs() {
        #expect(throws: PipeFlowError.wallTooThick(outerDiameterMM: 100, wallThicknessMM: 50)) {
            try PipeGeometryInput.outerDiameterAndWall(outerDiameterMM: 100, wallThicknessMM: 50).resolvedInnerDiameterMM()
        }
        #expect(throws: PipeFlowError.self) {
            try Analyzer.analyze(medium: water1000, preset: .customFluid,
                                 problem: .flowRate(geometry: .outerDiameterAndWall(outerDiameterMM: 100, wallThicknessMM: 50),
                                                    velocityMPerS: 1))
        }
        let cases: [(PipeMediumSpec, PipeMediumPreset, PipeFlowProblem, PressureDropOptions?)] = [
            (water1000, .customFluid, .flowRate(geometry: .innerDiameterMM(0), velocityMPerS: 1), nil),
            (water1000, .customFluid, .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: -1), nil),
            (water1000, .customFluid, .velocity(geometry: .innerDiameterMM(100), flow: .massFlowTPerHour(0)), nil),
            (water1000, .customFluid, .flowRate(geometry: .outerDiameterAndWall(outerDiameterMM: 100, wallThicknessMM: 0),
                                                velocityMPerS: 1), nil),
            (.custom(densityKgPerM3: 0, dynamicViscosityPaS: nil), .customFluid,
             .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 1), nil),
            (.custom(densityKgPerM3: 1000, dynamicViscosityPaS: nil), .customFluid,
             .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 1), PressureDropOptions(lengthM: 10)),
            (water1000, .customFluid, .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 1),
             PressureDropOptions(lengthM: 0)),
            (water1000, .customFluid, .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 1),
             PressureDropOptions(lengthM: 10, segmentCount: 0)),
            (.superheatedSteam(pressureMPa: 1, temperatureC: 220), .superheatedSteam,
             .velocity(geometry: .innerDiameterMM(100), flow: .normalVolumetricFlowNm3PerHour(1000)), nil),
            (.superheatedSteam(pressureMPa: 1, temperatureC: 150), .superheatedSteam,
             .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 30), nil),
            (.water(pressureMPa: 0.1, temperatureC: 150), .feedwater,
             .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 2), nil),
            (.water(pressureMPa: 1, temperatureC: 20), .airDuct,
             .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 2), nil),
            (.saturatedSteam(pressureMPa: 1, quality: 1.5), .saturatedSteam,
             .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 20), nil),
            (.dryAir(pressureKPa: -200, temperatureC: 20, basis: .gauge), .airDuct,
             .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 10), nil),
            (.superheatedSteam(pressureMPa: 200, temperatureC: 500), .superheatedSteam,
             .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 30), nil),
        ]
        for (medium, preset, problem, options) in cases {
            #expect(throws: PipeFlowError.self, "\(medium) \(problem)") {
                try Analyzer.analyze(medium: medium, preset: preset, problem: problem, pressureDrop: options)
            }
        }
        #expect(throws: PipeFlowError.self) {
            try Analyzer.analyze(medium: water1000, preset: .customFluid,
                                 problem: .flowRate(geometry: .innerDiameterMM(100), velocityMPerS: 1),
                                 screeningBandMPerS: 3...3)
        }
    }
}

extension Tag {
    @Tag static var pipeFlow: Self
}
