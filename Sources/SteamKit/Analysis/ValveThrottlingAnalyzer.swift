import Foundation

/// 阀门等焓节流及接续汽轮机的做功/供电煤耗影响；忽略散热、动能和位能变化。
public enum ValveThrottlingAnalyzer {
    /// 无阀工况的全厂净供电基准；固定燃料/固定净出力模型均使用该基准。
    public struct SupplyCoalReference: Codable, Sendable, Equatable {
        public let netPowerMW: Double
        public let coalConsumptionGPerKWh: Double

        public init(netPowerMW: Double, coalConsumptionGPerKWh: Double) {
            self.netPowerMW = netPowerMW
            self.coalConsumptionGPerKWh = coalConsumptionGPerKWh
        }
    }

    /// 固定净出力补煤输入：用节流后补偿区间的边际净效率，将失去的净供电补回。
    public struct FixedNetPowerInput: Codable, Sendable, Equatable {
        public let reference: SupplyCoalReference
        /// 低位热量到净供电的边际效率，(0,1]；已包含锅炉、机电和新增厂用电损失。
        /// 应适用于节流后的补偿区间，包含增流附加阀损；不在本模块内迭代求取。
        public let marginalNetEfficiency: Double
        /// 稳态评估时长（h），默认 1；零时长仅使累计补煤量为零。
        public let durationHours: Double

        public init(reference: SupplyCoalReference, marginalNetEfficiency: Double, durationHours: Double = 1) {
            self.reference = reference
            self.marginalNetEfficiency = marginalNetEfficiency
            self.durationHours = durationHours
        }
    }

    /// 无阀/有阀两条路径采用同流量、同等熵效率、同排压。
    public struct TurbineExpansionInput: Codable, Sendable, Equatable {
        public let exhaustPressureMPa: Double
        public let isentropicEfficiency: Double
        /// 机械与发电机效率乘积；默认 1，仅比较轴功。
        public let mechanicalGeneratorEfficiency: Double
        /// 厂用电随发电量同比例变化的比例，默认 0。固定厂用电模型应传 0。
        public let auxiliaryPowerFraction: Double
        public let coalReference: SupplyCoalReference?
        /// 可与 coalReference 同时提供以对照两种口径；不提供时不计算补煤。
        public let fixedNetPower: FixedNetPowerInput?

        public init(
            exhaustPressureMPa: Double,
            isentropicEfficiency: Double,
            mechanicalGeneratorEfficiency: Double = 1,
            auxiliaryPowerFraction: Double = 0,
            coalReference: SupplyCoalReference? = nil,
            fixedNetPower: FixedNetPowerInput? = nil
        ) {
            self.exhaustPressureMPa = exhaustPressureMPa
            self.isentropicEfficiency = isentropicEfficiency
            self.mechanicalGeneratorEfficiency = mechanicalGeneratorEfficiency
            self.auxiliaryPowerFraction = auxiliaryPowerFraction
            self.coalReference = coalReference
            self.fixedNetPower = fixedNetPower
        }
    }

    public struct FixedNetPowerImpact: Codable, Sendable, Equatable {
        public let input: FixedNetPowerInput
        /// 新增低位燃料热功率 ΔPnet/ηm，kW。
        public let additionalFuelHeatKW: Double
        /// 新增标准煤流率，kg/h，标准煤低位发热量 29307.6 kJ/kg。
        public let additionalCoalKgPerH: Double
        /// 稳态评估时段内新增标准煤量，kg。
        public let additionalCoalKg: Double
        /// 固定净出力口径的供电煤耗率增量，g/kWh。
        public let coalIncreaseGPerKWh: Double
        public let compensatedCoalConsumptionGPerKWh: Double
    }

    public struct SupplyCoalImpact: Codable, Sendable, Equatable {
        public let reference: SupplyCoalReference
        public let throttledNetPowerMW: Double
        public let relativeNetPowerLoss: Double
        public let throttledCoalConsumptionGPerKWh: Double
        /// 固定燃料口径：Δb=b0·ΔPnet/(P0−ΔPnet)，g/kWh。
        public let coalIncreaseGPerKWh: Double
    }

    public struct TurbineImpactResult: Codable, Sendable, Equatable {
        public let input: TurbineExpansionInput
        public let noValveExhaustIdeal: SteamState
        public let throttledExhaustIdeal: SteamState
        public let noValveExhaustActual: SteamState
        public let throttledExhaustActual: SteamState
        public let noValveWorkKJPerKg: Double
        public let throttledWorkKJPerKg: Double
        public let workLossKJPerKg: Double
        public let shaftPowerLossKW: Double
        public let electricPowerLossKW: Double
        public let netSupplyPowerLossKW: Double
        /// 未提供全厂供电基准时为 nil，不能仅由阀门参数推算供电煤耗率。
        public let coalImpact: SupplyCoalImpact?
        /// 固定净出力补煤评估；与固定燃料煤耗率增量独立列示。
        public let fixedNetPowerImpact: FixedNetPowerImpact?
    }

    public struct Result: Codable, Sendable, Equatable {
        /// 含熵增、温降、相对压损、单位/总火用损；其 coalLossKgPerH 仅为火用等效煤损。
        public let throttling: ExergyAnalyzer.ThrottlingLossResult
        public let turbineImpact: TurbineImpactResult?
    }

    /// 实际做功损失由两条汽轮机膨胀路径计算，一般不等于阀门火用损 T0Δs。
    /// plantEfficiency 仅用于已有火用等效煤损的换算，不用于 turbineImpact 的供电煤耗。
    public static func analyze(
        inletPressureMPa: Double,
        inletTempC: Double,
        outletPressureMPa: Double,
        flowTH: Double,
        environment: ExergyAnalyzer.EnvironmentState = .standard,
        plantEfficiency: Double = 0.40,
        expansion: TurbineExpansionInput? = nil
    ) throws -> Result {
        let throttling = try ExergyAnalyzer.throttlingLoss(
            inletPressureMPa: inletPressureMPa, inletTempC: inletTempC,
            outletPressureMPa: outletPressureMPa, flowTH: flowTH,
            environment: environment, plantEfficiency: plantEfficiency
        )
        let impact: TurbineImpactResult?
        if let expansion {
            impact = try turbineImpact(throttling, flowTH: flowTH, input: expansion)
        } else {
            impact = nil
        }
        return Result(throttling: throttling, turbineImpact: impact)
    }

    private static func turbineImpact(
        _ valve: ExergyAnalyzer.ThrottlingLossResult,
        flowTH: Double,
        input: TurbineExpansionInput
    ) throws -> TurbineImpactResult {
        let pe = input.exhaustPressureMPa
        guard pe.isFinite, pe >= SteamTable.minPressureMPa, pe < valve.outlet.pressureMPa else {
            throw SteamError.outOfRange("汽轮机排压必须在 SteamTable 范围内且低于阀后绝压")
        }
        guard input.isentropicEfficiency.isFinite, input.isentropicEfficiency > 0, input.isentropicEfficiency <= 1,
              input.mechanicalGeneratorEfficiency.isFinite, input.mechanicalGeneratorEfficiency > 0,
              input.mechanicalGeneratorEfficiency <= 1,
              input.auxiliaryPowerFraction.isFinite, (0..<1).contains(input.auxiliaryPowerFraction) else {
            throw SteamError.outOfRange("等熵/机电效率须在 (0,1]，厂用电率须在 [0,1)，且均为有限值")
        }

        let ideal0 = try SteamTable.fromPS(pressureMPa: pe, entropy: valve.inlet.entropy)
        let ideal1 = try SteamTable.fromPS(pressureMPa: pe, entropy: valve.outlet.entropy)
        guard abs(ideal0.entropy - valve.inlet.entropy) <= 2e-6,
              abs(ideal1.entropy - valve.outlet.entropy) <= 2e-6 else {
            throw SteamError.solverDidNotConverge("汽轮机理想排汽未满足等熵条件")
        }
        // 两条路径共用阀前焓，明确施加 h2=h1，避免反算残差混入比较。
        let h = valve.inlet.enthalpy
        let w0 = input.isentropicEfficiency * (h - ideal0.enthalpy)
        let w1 = input.isentropicEfficiency * (h - ideal1.enthalpy)
        let loss = w0 - w1
        guard w0.isFinite, w1.isFinite, w0 > 0, w1 > 0, loss >= 0 else {
            throw SteamError.solverDidNotConverge("汽轮机膨胀未得到正做功及非负节流功损")
        }
        let actual0 = try SteamTable.fromPH(pressureMPa: pe, enthalpy: h - w0)
        let actual1 = try SteamTable.fromPH(pressureMPa: pe, enthalpy: h - w1)
        guard abs(actual0.enthalpy - (h - w0)) <= 1e-4,
              abs(actual1.enthalpy - (h - w1)) <= 1e-4,
              actual0.entropy >= valve.inlet.entropy - 2e-6,
              actual1.entropy >= valve.outlet.entropy - 2e-6 else {
            throw SteamError.solverDidNotConverge("汽轮机实际排汽未满足焓降或熵增条件")
        }
        let shaftLoss = flowTH / 3.6 * loss
        let electricLoss = shaftLoss * input.mechanicalGeneratorEfficiency
        let netLoss = electricLoss * (1 - input.auxiliaryPowerFraction)
        guard [shaftLoss, electricLoss, netLoss].allSatisfy(\.isFinite) else {
            throw SteamError.outOfRange("汽轮机功率损失计算溢出")
        }

        var coal: SupplyCoalImpact?
        if let reference = input.coalReference {
            try validateCoalReference(reference)
            let remaining = reference.netPowerMW - netLoss / 1000
            guard remaining > 0 else {
                throw SteamError.outOfRange("节流后的全厂净供电功率必须大于 0 MW")
            }
            let fraction = (netLoss / 1000) / reference.netPowerMW
            let increase = reference.coalConsumptionGPerKWh * ((netLoss / 1000) / remaining)
            let degraded = reference.coalConsumptionGPerKWh + increase
            guard increase.isFinite, degraded.isFinite else {
                throw SteamError.outOfRange("供电煤耗增量计算溢出")
            }
            coal = SupplyCoalImpact(reference: reference, throttledNetPowerMW: remaining,
                relativeNetPowerLoss: fraction, throttledCoalConsumptionGPerKWh: degraded,
                coalIncreaseGPerKWh: increase)
        }
        var fixedNetPower: FixedNetPowerImpact?
        if let compensation = input.fixedNetPower {
            try validateCoalReference(compensation.reference)
            let eta = compensation.marginalNetEfficiency
            let hours = compensation.durationHours
            guard eta.isFinite, eta > 0, eta <= 1, hours.isFinite, hours >= 0 else {
                throw SteamError.outOfRange("边际净效率须在 (0,1]，评估时长须非负，且均为有限值")
            }
            // eta 已是净效率；不得再乘/除机电效率或厂用电比例。
            let heat = netLoss / eta
            let coalRate = heat * (3600 / ExergyAnalyzer.standardCoalLHV)
            let coalMass = coalRate * hours
            // (kg/h) / MW 数值等于 g/kWh，避免不必要的 1000 倍中间量。
            let increase = coalRate / compensation.reference.netPowerMW
            let compensated = compensation.reference.coalConsumptionGPerKWh + increase
            guard [heat, coalRate, coalMass, increase, compensated].allSatisfy(\.isFinite) else {
                throw SteamError.outOfRange("固定净出力补煤计算溢出")
            }
            fixedNetPower = FixedNetPowerImpact(input: compensation,
                additionalFuelHeatKW: heat, additionalCoalKgPerH: coalRate, additionalCoalKg: coalMass,
                coalIncreaseGPerKWh: increase, compensatedCoalConsumptionGPerKWh: compensated)
        }
        return TurbineImpactResult(input: input,
            noValveExhaustIdeal: ideal0, throttledExhaustIdeal: ideal1,
            noValveExhaustActual: actual0, throttledExhaustActual: actual1,
            noValveWorkKJPerKg: w0, throttledWorkKJPerKg: w1, workLossKJPerKg: loss,
            shaftPowerLossKW: shaftLoss, electricPowerLossKW: electricLoss,
            netSupplyPowerLossKW: netLoss, coalImpact: coal, fixedNetPowerImpact: fixedNetPower)
    }

    private static func validateCoalReference(_ reference: SupplyCoalReference) throws {
        guard reference.netPowerMW.isFinite, reference.netPowerMW > 0,
              reference.coalConsumptionGPerKWh.isFinite, reference.coalConsumptionGPerKWh > 0 else {
            throw SteamError.outOfRange("无阀净供电功率和基准供电煤耗必须为正有限值")
        }
    }
}
