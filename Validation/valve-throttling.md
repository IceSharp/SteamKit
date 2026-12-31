# 阀门节流损失及接续汽轮机影响

`ValveThrottlingAnalyzer.analyze` 复用 `ExergyAnalyzer.throttlingLoss`，增加可选的
接续汽轮机路径比较、固定燃料供电煤耗率影响，以及固定净出力的边际补煤评估。
所有结果均为 `Codable`、`Sendable`、`Equatable`。

## 基础节流

假设稳态、绝热、无轴功，忽略动能及位能变化。压力用绝压MPa，入口温度用℃，流量用t/h。
阀后压力必须严格低于阀前压力；零流量允许，单位质量损失仍有意义。

```text
h2 = h1
state2 = SteamTable.fromPH(P2, h1)
Δs = s2 − s1                          kJ/(kg K)
Δe = T0(K) × Δs                      kJ/kg
Sgen = (flowTH/3.6) × Δs              kW/K
I_loss = (flowTH/3.6) × Δe            kW
ΔT = T1 − T2                         ℃，有符号
relativePressureLoss = (P1−P2)/P1     比例，非百分数
```

基础结果位于 `result.throttling`。熵增、温降及相对压损也直接补充在
`ExergyAnalyzer.ThrottlingLossResult` 上，旧调用方法保持不变。
温降是有限等焓降压后的温差；负数表示节流升温，不钳制为0，也不称为局部焦耳–汤姆逊系数。
节流焓与温度变化的定义可核对 [Michigan Tech 热力学讲义](https://pages.mtu.edu/~tbco/cm3230/lecture_16_2016.pdf)。

`totalLossKW` 是按流量计算的火用损功率；若需某时段的损失能量，应再乘该时段时长。
旧字段 `coalLossKgPerH` 仍为火用等效煤损：
I_loss×3600/(29307.6×plantEfficiency)，不能当作接续汽轮机的真实补煤量。
`plantEfficiency` 默认0.40，仅参与这一历史折算，与下面的供电煤耗比较无关。

## 接续汽轮机的实际做功损失

传入 `TurbineExpansionInput` 才进行膨胀比较，未传时 `turbineImpact=nil`。
两条路径的质量流量、等熵效率η及排汽压力Pe相同，且 Pe<P2：

```text
无阀：入口(P1,h1,s1) → 排汽Pe
有阀：入口(P2,h1,s2) → 排汽Pe
h0s = SteamTable.fromPS(Pe,s1).enthalpy
h1s = SteamTable.fromPS(Pe,s2).enthalpy
w0 = η(h1−h0s)
w1 = η(h1−h1s)
Δw = w0−w1                          kJ/kg
两条实际排汽 = SteamTable.fromPH(Pe,h1−wi)
shaftPowerLossKW = (flowTH/3.6)Δw
electricPowerLossKW = shaftPowerLossKW × mechanicalGeneratorEfficiency
netSupplyPowerLossKW = electricPowerLossKW × (1−auxiliaryPowerFraction)
```

η须由用户提供；机电效率默认1，厂用电率默认0。将厂用电率用于损失增量换算，
假设厂用电随发电量同比例变化；若厂用电为固定功率，应将该比例设为0。
汽轮机效率和实际排汽焓关系可核对
[University of Illinois 热力学例题](https://glumac.mechse.illinois.edu/me200/H11s.pdf)。

Δw与T0Δs是不同评价量，不能相互代替或强制比较大小。
例如3.5MPa/330℃节流至1.2MPa，再以η=0.85膨胀至0.1MPa时，
Δw约148.877 kJ/kg，而25℃环境下阀门火用损约140.093 kJ/kg。
这来自所列两条路径比较，包含两条汽轮机路径自身不可逆性差异，
不是将阀门单独火用损全部转成轴功的预测。

本模型不预测阀门流量特性、工况变化后的效率曲线、抽汽/再热变化或全循环重新平衡。
输入PT恰在饱和线上时沿用 `SteamTable` 的拒绝语义，不能仅由PT确定入口干度。

## 固定燃料下的供电煤耗率增量

在膨胀输入中提供 `coalReference` 才计算，未提供时 `coalImpact=nil`。
参考输入为无阀工况的全厂净供电功率P0和基准供电标准煤耗率b0；
P0与ΔPnet须使用同一功率单位：

```text
P_with_valve = P0 − ΔPnet
b_with_valve = b0 × P0/(P0−ΔPnet)
Δb = b0 × ΔPnet/(P0−ΔPnet)           g/kWh
```

由煤耗定义 b=煤质量/净供电量，在燃料投入不变时直接推得上述式。
这表示等燃料、等流量下供电量降低导致的煤耗率上升，不表示实际新增燃煤量，
此口径不估算保持净出力时需要增加的燃料；下面的固定净出力模型需另提供边际净效率。
损失不小于基准净功率时明确抛 `outOfRange`。

```swift
let result = try ValveThrottlingAnalyzer.analyze(
    inletPressureMPa: 3.5,
    inletTempC: 330,
    outletPressureMPa: 1.2,
    flowTH: 100,
    expansion: .init(
        exhaustPressureMPa: 0.1,
        isentropicEfficiency: 0.85,
        mechanicalGeneratorEfficiency: 0.98,
        auxiliaryPowerFraction: 0.05,
        coalReference: .init(netPowerMW: 300, coalConsumptionGPerKWh: 280)
    )
)
// result.throttling.temperatureDropC ≈ 25.7195℃
// result.turbineImpact?.netSupplyPowerLossKW ≈ 3850.13 kW
// result.turbineImpact?.coalImpact?.coalIncreaseGPerKWh ≈ 3.64017 g/kWh
```

## 固定净出力的边际补煤评估

在 `TurbineExpansionInput.fixedNetPower` 中提供独立的 `FixedNetPowerInput`：
无阀基准净功率/供电煤耗、边际净效率、评估时长。结果位于 `fixedNetPowerImpact`。
旧的 `coalReference`/`coalImpact` 仍表示固定燃料模型；两个模型可单独启用，也可同时启用。
同时比较时应提供相同的无阀基准；不提供新输入时旧结果不变，旧JSON缺少新增可选字段仍可解码。

设已计算的净供电损失为ΔPnet（kW），标准煤低位发热量Q=29307.6 kJ/kg，
用户输入边际净效率ηm=新增净电能/新增燃料低位热量，则：

```text
additionalFuelHeatKW = ΔPnet/ηm
additionalCoalKgPerH = ΔPnet × 3600/(ηm × Q)
additionalCoalKg = additionalCoalKgPerH × durationHours
Δb = additionalCoalKgPerH × 1000 / (P0(MW) × 1000)
   = additionalCoalKgPerH / P0(MW)                       g/kWh
compensatedCoalConsumptionGPerKWh = b0 + Δb
补偿后目标净功率 = P0
```

边际热耗是新增燃料热输入与新增出力的比值，可核对
[PJM Manual 15（2022版），2.1节](https://www.pjm.com/-/media/DotCom/documents/manuals/archive/m15/m15v40-cost-development-guidelines-06-07-2022.pdf)。
净发电口径扣除电厂自身用电，见 [EIA 热耗与净发电定义](https://www.eia.gov/tools/faqs/faq.php?id=107&t=1)。
本模块要求输入的ηm按低位热量计，已包含补偿区间的锅炉、机电及新增厂用电损失，
因此在ΔPnet之后不会再次扣除机电效率、厂用电率或历史 `plantEfficiency`。

这是以给定ηm将已算出的净损失补回的估算，不在内部重算补煤后的流量、汽温汽压及效率曲线。
ηm应适用于**节流后的补偿区间**，包含增流带来的附加阀损及厂用电影响。
若输入的是无阀平均效率，或补偿量大到效率显著变化，结果仅是局部线性近似，
不能当作完整循环重新平衡后的精确补煤量或机组容量保证。

时长默认1h，允许0h：零时长只使累计补煤量为0，瞬时补煤流率和煤耗率增量仍有效。
边际净效率须为(0,1]内有限值，时长须为非负有限值，基准净功率与煤耗须为正有限值；
结果溢出时抛 `outOfRange`。固定净出力模型不复用固定燃料模型的 `P0−ΔPnet>0` 分母条件，
但不会验证实际补偿能力或运行可行性。

```swift
let reference = ValveThrottlingAnalyzer.SupplyCoalReference(
    netPowerMW: 300, coalConsumptionGPerKWh: 280
)
let result = try ValveThrottlingAnalyzer.analyze(
    inletPressureMPa: 3.5, inletTempC: 330,
    outletPressureMPa: 1.2, flowTH: 100,
    expansion: .init(
        exhaustPressureMPa: 0.1, isentropicEfficiency: 0.85,
        mechanicalGeneratorEfficiency: 0.98, auxiliaryPowerFraction: 0.05,
        coalReference: reference,  // 固定燃料模型
        fixedNetPower: .init(reference: reference, marginalNetEfficiency: 0.40, durationHours: 8)
    )
)
// turbineImpact?.coalImpact?.coalIncreaseGPerKWh ≈ 3.64017 g/kWh
// turbineImpact?.fixedNetPowerImpact?.additionalCoalKgPerH ≈ 1182.32690 kg/h
// turbineImpact?.fixedNetPowerImpact?.additionalCoalKg ≈ 9458.61523 kg（8h）
// turbineImpact?.fixedNetPowerImpact?.coalIncreaseGPerKWh ≈ 3.94109 g/kWh
```

两种口径的供电煤耗增量没有固定大小关系，取决于边际效率。令
r=ΔPnet/P0、无阀平均净效率η0=3,600,000/(b0Q)，则：

|边际净效率假设|固定净出力Δb|与固定燃料Δb的关系|
|---|---|---|
|ηm=η0|b0r|固定燃料增量的(1−r)倍|
|ηm=(1−r)η0（节流后平均净效率）|b0r/(1−r)|两者相等|
|外部给定ηm|3,600,000r/(ηmQ)|须按输入计算|

上例η0约0.438697，取ηm=0.40时，固定净出力增量约3.94109g/kWh，
大于固定燃料增量约3.64017g/kWh；取ηm=η0时约为3.59345g/kWh。
这些比较是同一净损失与基准下的模型恒等关系，不把平均效率等同于真实边际效率。

## 验证与数值边界

`Scripts/export_valve_reference.py` 实际运行 iapws 1.5.5，导出
`Tests/SteamKitTests/Fixtures/iapws-valve.json` 五组独立基准：主汽湿排汽、工业蒸汽、
过热排汽、液水节流升温、液水闪蒸。Swift 回归检查入口及出口状态、熵增、火用损、
温降、压损率、两条理想与实际排汽焓和做功损失。
状态焓/温度阈值为1e−4（或1e−7相对误差的较大值），熵增为2e−6，
膨胀焓与功损为1e−3 kJ/kg（功损另允许1e−5相对误差），属于所列样本的回归阈值。

另检查：零流量及流量线性缩放；η=0.5/0.85/1；机电/厂用电缩放；
环境温度只影响火用损；固定燃料煤量守恒；非法输入、非有限值、溢出及无正净出力拒绝；
并发与Codable闭环。

`ValveFixedNetPowerTests` 另覆盖补煤能量守恒、固定净功率下的煤量/煤耗一致性、
上述两种效率假设下的新旧模型对照、效率反比与流量缩放、时长仅缩放累计量、
零流量/零时长、ηm=1边界、非法效率/时长/基准及溢出拒绝、两种可选输入独立启用、
新增结果Codable闭环和旧JSON缺字段兼容。

共同湿蒸汽排压下，独立检查 Δw≈ηTsatΔs，及饱和端点斜率精确关系
Δw=η(hg−hf)/(sg−sf)·Δs。在0.005MPa，IF97独立饱和拟合的
(hg−hf)/(sg−sf)=306.02472785K，而Tsat=306.02548952K；
iapws 1.5.5 同样存在约2.49e−6的相对一致性误差，故前者使用3e−6容差，
端点斜率关系仍使用1e−7 kJ/kg绝对容差。

本分析器检查阀后等焓残差≤1e−4 kJ/kg、膨胀等熵残差≤2e−6 kJ/(kg K)，
实际排汽焓残差≤1e−4 kJ/kg，并验证熵增、正做功和非负功损。
底层 `fromPH/fromPS` 的区域覆盖或边界精度不足时会传播异常或明确抛
`solverDidNotConverge`，不将不满足平衡的反算值当作有效结果。
极小压差仍可能受反算精度影响；没有钳制负熵增/负功损以掩盖该问题。

```sh
uv run --python 3.12 --with iapws==1.5.5 python Scripts/export_valve_reference.py
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

## R4 阀门节流计算（`ValveThrottlingCalculation.swift`）

应用页（`VLV-THR`）只用以下增量接口，不调用汽轮机影响、煤耗或火用效率：

```text
inletState(.pressureTemperature(P1, T1) | .pressureQuality(P1, x1))   x1 ∈ [0, 1]
throttle(state1, P2)  → ExergyAnalyzer.isenthalpicOutlet：h2 = h1，state2 = fromPH(P2, h1)
calculateState = inletState + throttle         （只依赖 P1、T1/x1、P2，一次 IF97）
phaseDistribution(G)：仅 0 < x2 < 1；Gv = G·x2，Gl = G·(1 − x2)
exergyDestruction(T0)：e = T0(K) × (s2 − s1)
exergyDestructionRateKW(G)：(G/3.6) × e
```

- `throttlingLoss` 与 R4 共用同一等焓核心（等焓 ≤ 1e-4 kJ/kg、s2 ≥ s1 校验不变），旧接口行为不变。
- P-T 恰在饱和线上时返回 `saturationAmbiguity`（“阀前状态位于饱和线上，请切换至 P-x 输入干度。”），不静默取饱和水或饱和蒸汽；P-x 仅限 P < 22.064 MPa。
- 压力须为有限正绝压且 P1 > P2（相等也拒绝）；表压换算在应用层用当地大气压完成后再校验顺序。
- 流量可选：未提供时不计算总量；0 合法，总量为 0；负值、非有限值或溢出只拒绝流量相关结果。
- 阀后干度 `outletQuality` 只在饱和线/两相区有值；过热蒸汽与压缩水为 nil（iapws 对单相给出的 x = 1 / 0 不作为干度）。
- 汽液分配 `isFlashFromLiquid`：阀前为压缩水或饱和水时汽相即闪蒸汽；阀前已含汽时只称阀后汽相/液相流量。
- 参考温度只影响㶲损，不改变任何物性状态；R4 不需要环境压力，因此不会因环境死态或机组效率参数失败。
- 㶲损功率是不可逆做功能力损失，不等同于发电功率、轴功或燃料损失。

验证（`ValveThrottlingCalculationTests`，R4-01…11）：P-T 期望值取自 `iapws-valve.json`；
P-x 期望值为 iapws 1.5.5 独立计算的字面量（`IAPWS97(P=p1, x=x1)` → `IAPWS97(P=p2, h=a.h)`）：

| 工况 | 阀前 h1 (kJ/kg) | 阀后 T2 (℃) | 阀后 x2 | Δs (kJ/(kg·K)) |
| --- | --- | --- | --- | --- |
| 3.5 MPa x=0 → 0.3 MPa | 1049.7753295380767 | 133.52535794654545 | 0.22571495594523178 | 0.1471327997197931 |
| 3.5 MPa x=1 → 1.0 MPa | 2802.7435407002813 | 189.69318470181935 | 过热，无 | 0.5164293933313928 |
| 3.5 MPa x=0.9 → 0.5 MPa | 2627.4467195840607 | 151.83624387684512 | 0.9427583757432044 | 0.7520620566728908 |

容差沿用阀门基准：相对 1e-7、绝对 1e-6。
