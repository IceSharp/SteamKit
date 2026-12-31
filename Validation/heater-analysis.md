# 闭式回热加热器性能、抽汽转移与旁路漏流

`HeaterAnalyzer` 提供 `analyzePerformance`、`estimateDeteriorationImpact` 和
`bypassLeakage`。压力均为绝压MPa，温度℃，流量t/h，焓kJ/kg，功率kW。
结果采用 `Codable`、`Sendable`、`Equatable`，不增加Swift运行时第三方依赖。

## 性能与抽汽反推

对象为闭式高加/低加，不是除氧器等直接混合式加热器。
抽汽压力应为壳侧入口压力；若只有汽轮机抽汽口压力，应先处理抽汽管道压损。
抽汽可用PT过热状态，或Px饱和/湿蒸汽状态；不能仅由饱和线上的PT确定干度。
给水侧采用同一压力，忽略管侧压降；给水与出口疏水要求为液态，饱和液按x=0处理。

```text
TTD = Tsat(Pshell) − Tfw,out
DCA = Tdrain,out − Tfw,in
给水温升 = Tfw,out − Tfw,in
Qfw = (Mfw/3.6)(hfw,out − hfw,in)
Qdrains = Σ(Md,in/3.6)(hd,in − hd,out)
Mextract = 3.6 (Qfw + Qloss − Qdrains)/(hextract − hd,out)
Mdrain,out = Mextract + ΣMd,in
```

定义及抽汽机会功影响见
[EPRI Steam Turbine Performance Engineer’s Guide](https://restservice.epri.com/publicdownload/000000000001019657/0/Product)；
带外来疏水的平衡式可核对 [FireCAD Feedwater heater](https://firecad.com/library/feedwater-heater)。

TTD允许为负，表示给水在去过热段被加热到壳侧饱和温度以上。
除了总热量平衡，还检查该部分给水升焓需求不超过抽汽及外来疏水所带的过热焓。
该检查是必要的供热上限，不替代换热面积、传热系数和内部局部夹点校核。
DCA要求非负，给水不降温，给水出口不高于抽汽入口温度。
外来疏水已超过给水及散热需求、需反推出负抽汽量时明确拒绝，不钳制为零。

`PerformanceInput.feedwaterFlowTH` 必须是实际穿过管侧的流量。
有旁路时应传入 `bypassLeakage` 返回的 `effectiveHeaterFlowTH`，不能使用汇合总流量。
`extractionToFeedwaterRatio` 是抽汽/给水比，不是主蒸汽抽汽份额；零给水流量时返回nil。

```swift
let performance = try HeaterAnalyzer.analyzePerformance(.init(
    extraction: .pressureTemperature(pressureMPa: 3.5, temperatureC: 330),
    feedwaterPressureMPa: 20,
    feedwaterInletTempC: 180, feedwaterOutletTempC: 230,
    drainOutletTempC: 185, feedwaterFlowTH: 1000,
    incomingDrains: [], heatLossKW: 50
))
// TTD ≈ 12.56171℃，DCA=5℃，抽汽量≈97.56980 t/h。
```

## 加热器计算（计算优先，R2.1）

IgnisCompass 的加热器计算只使用 `HeaterCalculation.swift` 中的接口。它不区分高压、低压加热器，
也不需要结构参数（去过热段、疏水冷却段）。原因是：整台加热器的热力计算只依赖实测进出口状态与
IF97 物性，结构对结果的影响已经反映在实测温度中；本工具不做分段传热、设备设计或结构性能诊断。

- `calculateTemperatures`：每个量只依赖自己的输入。Tsat 需要有效的汽侧绝压；TTD 需要 Tsat 和 Two；
  DCA 需要 Td 和 Twi；温升需要 Twi 和 Two；疏水过冷度需要 Tsat 和 Td。每个输入单独校验
  （`issues`），无效的汽侧压力不影响 DCA 和温升，无效的疏水温度不影响 TTD。所有温差保留符号，不取绝对值，
  不钳制为 0。
- 测点之间的物理一致性只作为输入核查附注（`HeaterCalculationNote.Kind.inputCheck`）给出：
  给水降温、DCA 为负、疏水温度高于 Tsat。附注只说明与计算前提哪里不一致，并注明是否在 1 ℃ 测温
  容差内，不推断故障原因。
- `compareWithDesign`：TTD、DCA 各自独立给出偏差 = 实际 − 设计，保留符号。只填设计 TTD 时只有
  TTD 一行；没有实际值的指标不出对比行。不应用任何经验阈值或 +3 ℃ 筛查线，也不作合格判定。对比是
  纯数值，未进行工况修正。
- `calculateHeatBalance`：校验与 `analyzePerformance` 相同（同一 `classifiedPerformance`）。失败时返回
  分类代码而不抛出。负 TTD 的过热焓必要条件仍在热平衡中强制校核：不满足时求解失败；满足时只给出
  “满足必要热量条件、未校核换热面积与局部温差”的附注（`verifiedCondition`）。上级疏水比焓低于本级
  疏水出口比焓时给出输入核查附注。
- 不给出正常/异常、健康度、性能劣化或处理建议。负 TTD、大 TTD、大 DCA 本身都不产生提示。
- 兼容性：`HeaterPreset`、`screenTemperatures`、`reviewHeatBalance` 及其 `DiagnosticFinding` 经验筛查原样保留，
  供既有调用方使用，Codable 载荷不变。新工作流不依赖它们，也不在内部映射回设备类型。
  `screenTemperatures` 的 Tsat 校验与新接口共用同一函数，数值完全相同（CAL-01）。

测试：`HeaterCalculationTests`（CAL 系列，不含仅针对结构参数的 CAL-03/04/09/10/17，因为结构参数已移除）
覆盖独立量、带符号偏差、无强制诊断、物理一致性、过热焓校核、数值安全与旧接口兼容。数值基准复用
`iapws-heater.json` 的 `screening` 与 `samples`，没有重新生成。

## 端差体检（缺测点）与热平衡复核（旧接口，保留兼容）


`screenTemperatures` 只用汽侧绝压 Ps 与三支温度，按可得测点分别给出结果，缺测点只使依赖它的结果为 nil，
绝不以 0 代替：

| 可得测点 | 结果 |
| --- | --- |
| Ps + Two | Tsat(Ps)、TTD = Tsat − Two |
| Twi + Td | DCA = Td − Twi |
| Twi + Two | 给水温升 = Two − Twi |
| Ps + Td | 疏水过冷度 = Tsat − Td |

物理越界作为诊断返回而非抛出，便于现场排查：给水降温判严重；DCA 为负、疏水高于 Tsat 在
`temperatureMeasurementToleranceC`（1 ℃，常见现场热电阻/热电偶误差量级）内判注意，超出判严重。
仅非有限值、绝压 ≤ 0、超出饱和区或液态温度范围时抛出 `HeaterBalanceError`（含稳定代码与相关输入）。

性能筛查与物理约束分开：

- 有设计值时只看偏差，`designDeviationCautionC` = 3 ℃（约 5 ℉）以上提示注意。
- 无设计值时按 `HeaterPreset` 经验筛查带提示注意，量级参照 HEI 闭式给水加热器常见设计
  （带去过热段 TTD 约 −1.7…0 ℃，无去过热段约 2.8 ℃，DCA 约 5.6 ℃）。这些是复核提示，
  不是设计保证值、验收标准或故障判据；性能偏差从不判严重。
- 负TTD：温度体检缺少进汽温度，无法校核过热焓。高加且在经验带内判正常并说明依据，
  设计值亦为负判正常，其余判注意并说明“现有测点不足以判断”。热平衡成功时引擎已校核
  过热焓必要条件，判正常但注明未校核换热面积。

`reviewHeatBalance` 先做端差体检，再调用与 `analyzePerformance` 完全相同的热平衡
（`classifiedPerformance`），失败时返回分类代码而非抛出：给水未被加热、DCA 为负、给水出口高于进汽温度、
疏水非液态、抽汽放热不为正、上级疏水已超供致抽汽量为负、负TTD过热热量不足等。
`analyzePerformance` 的公开行为不变，仍抛 `SteamError`。上级疏水比焓低于本级疏水出口比焓时提示注意。
未引入独立流量测量，故不给出“热平衡偏差”。

`Tests/SteamKitTests/Fixtures/iapws-heater.json` 新增 `screening`（5组，含缺测点及真空汽侧）与
`samples`（5组应用示例：高加、低加、负TTD、上端差偏大、上级疏水），由同一 iapws 1.5.5 脚本独立生成。
验收阈值：温度与比焓绝对误差 ≤ 0.01，抽汽量、吸热量、疏水量相对误差 ≤ 0.01%。

## 端差恶化与两级抽汽份额转移

`estimateDeteriorationImpact` 比较同一进口给水、同给水流量、相同最终出口状态的串联两级。
本级基准出口为 Tsat−设计TTD，基准疏水温度为给水进口+设计DCA；实际工况来自测量输入。
后续高级保持给水出口与DCA不变，因此高级疏水温度随进口给水温度分别重算。
该模型也接受改善工况，变化量保留符号。

必须显式选择疏水路由：

- `.independentDrains`：两级疏水独立排出。
- `.higherDrainsCascadeToLower`：先解高级抽汽，再把高级全部疏水的质量和焓加入低级热平衡。
  `actualLower.incomingDrains` 只包括其他外来疏水，不能重复包含本函数自动计入的高级疏水。

两种路由不能混用。外部其他疏水在两工况中按输入不变，后续高级没有额外外来疏水输入。
这是两级边界，不是任意多级疏水网络求解器。

```text
ΔMlower = Mlower,actual − Mlower,baseline
ΔMhigher = Mhigher,actual − Mhigher,baseline
各级抽汽份额变化 = ΔM / 独立输入的主蒸汽流量
wremaining,net = ηis × ηnet × (hextract − h(Pexhaust, sextract))
ΔPnet = (ΔMlower wlower + ΔMhigher whigher)/3.6
```

输出包含两级基准/实际状态、抽汽量和四个主蒸汽抽汽份额，以及各级剩余净比功。
两级抽汽增减质量一般不相等，因为单位抽汽供热量不同；两工况抽汽总量均不得超过主蒸汽流量。
正ΔPnet表示抽汽转移导致少发净电，负数表示改善。
剩余膨胀采用相同背压、同等熵效率与净转换比例，使用 `SteamTable.fromPS` 并检查等熵残差。
不能用给水缺热直接替代净功损，也不能把增加高级抽汽的机会功与减少低级抽汽的做功收益分开漏算。

```swift
let ts = try SteamTable.saturationTempC(pressureMPa: 0.5)
let deterioration = try HeaterAnalyzer.estimateDeteriorationImpact(
    actualLower: .init(
        extraction: .pressureTemperature(pressureMPa: 0.5, temperatureC: 220),
        feedwaterPressureMPa: 10, feedwaterInletTempC: 100,
        feedwaterOutletTempC: 135, drainOutletTempC: 110, feedwaterFlowTH: 1000
    ),
    designTTDC: ts - 145, designDCAC: 5,
    higherHeater: .init(
        extraction: .pressureTemperature(pressureMPa: 2, temperatureC: 300),
        feedwaterOutletTempC: 200, drainCoolerApproachC: 5
    ),
    drainRouting: .higherDrainsCascadeToLower, mainSteamFlowTH: 1000,
    expansion: .init(exhaustPressureMPa: 0.005, isentropicEfficiency: 0.85, netConversionEfficiency: 0.95),
    economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4)
)
// 本级抽汽变化≈−15.07482 t/h，高级≈+15.73258 t/h，净功损≈961.1112 kW。
// 若改为独立疏水，净功损≈682.2048 kW；疏水路由会实质改变结果。
```

结果始终带 `.twoHeaterCycleApproximation` 警示：没有重平衡主流量、再热/其他抽汽、设备效率曲线或补偿容量。

## 旁路漏流：按汇合焓平衡反推

假设只有冷旁路与热管侧出口两股同质液水，稳态绝热混合，无其他漏入支路。
三个测温点都应对应输入的汇合压力；不把上游不同压力下的温度直接按汇合压力计算。
在这些假设和测量值给定时，按真实液水焓反推：

```text
λ = (hhot − hmixed)/(hhot − hcold)
Mbypass = Mtotal λ
Meffective = Mtotal (1−λ)
混水温降 = Thot − Tmixed
Qshortfall = (Mtotal/3.6)(hhot − hmixed)
```

λ是质量流量占比，不是体积占比。这里的精确性只针对上述双股能量平衡模型，
不表示测量或现场模型没有误差。禁止用温差比替代焓比，也不将域外比例钳制到[0,1]。
混水焓必须在两支路之间；热冷焓差≤0.001 kJ/kg时拒绝病态反推。
这只是数值下限，不是仪表精度保证；热冷焓差越小，测量误差对λ的影响越大。
零及全旁路都支持；总流量为零时仍可给出由温度反推的比例，但漏流量及缺热为零。

```swift
let leakage = try HeaterAnalyzer.bypassLeakage(
    feedwaterPressureMPa: 20, bypassInletTempC: 180,
    mixedOutletTempC: 264.0897191399, totalFeedwaterFlowTH: 1000,
    heaterOutlet: .measured(temperatureC: 280)
)
// 旁路比例≈0.17，漏流≈170 t/h，有效过加热器流量≈830 t/h。
```

缺少汇合前热出口温度时，改传：

```swift
heaterOutlet: .estimatedFromDesignTTD(
    highestExtractionPressureMPa: 6, designTTDC: 3
)
```

模块以 Thot=Tsat(最高级抽汽压力)−设计TTD 兜底。压力需在SteamTable亚临界饱和范围内。
返回 `heaterOutletSource=.estimatedFromDesignTTD`，保留原始兜底输入，并返回
`.estimatedOutletFromDesignTTD` 与 `.estimateUncertaintyNotQuantified`。
调用者可通过 `warnings.map(\.message)` 展示中文误差提示。
负荷、结垢、设计端差偏离和抽汽管压损均可能使估算失准，不能将其标成实测精确漏流。
热出口估计偏高会高估漏流；不虚构未经校准的固定百分比误差带。

## 煤耗增量口径

两级端差模型已有ΔPnet，传 `EconomicInput` 后按固定净出力、给定边际净效率估算：

```text
ΔB(kg/h) = ΔPnet × 3600/(ηm × 29307.6)
ΔB_period(kg) = ΔB × durationHours
Δb(g/kWh) = ΔB / netPowerMW
```

净转换比例ηnet用于轴功到净供电，边际净效率ηm用于新增低位燃料热到净供电，二者不重复扣除。
ηm应代表补偿区间，包含增流的反馈；本模型不迭代求取ηm。
未传经济输入时 `coalImpact=nil`；不能仅由温度指标唯一推算供电煤耗。
输出名含 `Change`，改善时可为负；零时长只使累计量为零，不改变小时流率和煤耗率。

旁路模型仅算出Qshortfall：减少过加热器流量也减少抽汽、释放汽轮机做功，
所以不能把Qshortfall简单当作净功损。
必须另提供 `BypassEconomicInput.netPowerLossPerHeatKW`（kW_e/kW_th），
由用户的完整循环模型或机组试验校准；模块没有默认经验系数：

```swift
economics: .init(
    netPowerLossPerHeatKW: 0.2, // 仅为调用示意，不能直接当作本机组已校准值
    economics: .init(netPowerMW: 300, marginalNetEfficiency: 0.4, durationHours: 8)
)
```

先算ΔPnet=Qshortfall×系数，再按上式折煤，返回 `.calibratedCycleSensitivityRequired` 警示。
未提供该输入时只返回漏流、流量和混水缺热，`coalImpact=nil`。
此项是循环敏感系数估算，不是旁路现场测量本身确定的煤耗。

## 独立验证与复现

`Scripts/export_heater_reference.py` 使用真实运行的 iapws 1.5.5 导出
`Tests/SteamKitTests/Fixtures/iapws-heater.json`，包含：

- 3组性能：高加、供热可行的负TTD、低加湿抽汽及外来疏水。
- 2组端差恶化：独立疏水与高级疏水级联，核对两级抽汽、疏水焓、剩余比功、净功损及煤耗。
- 2组旁路：高/低压液水的已知焓混合比例，独立生成混水温度后由Swift反推。

性能基准阈值为1e−6相对误差或1e−4对应量绝对误差的较大值。
剩余比功允许1e−3 kJ/kg绝对误差，功损0.02 kW，煤量0.01 kg/h。
旁路比例允许1e−7绝对误差，混水缺热允许0.002 kW或1e−6相对误差。
这些仅为所列样本的回归阈值，不是完整输入域的精度保证。

额外检查两侧能量与疏水质量守恒、去过热段供热不足拒绝、基准不变零增量、
改善的符号、主汽份额分母、零/全旁路、非线性焓温关系、兜底警示、经济缩放、
非有限值/溢出、无效液水相态与病态反推、Codable及并发一致性。

```sh
uv run --python 3.12 --with iapws==1.5.5 python Scripts/export_heater_reference.py
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```
