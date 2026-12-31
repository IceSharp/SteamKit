# 锅炉效率（反平衡法，R5）

`BoilerAnalyzer`（`Sources/SteamKit/Analysis/BoilerHeatLoss.swift`）提供分项热损失的独立计算与汇总。
这是运行计算工具，不是锅炉验收试验系统；未声称符合 GB/T 10184-2025（本次未取得该标准原文）。

## 热平衡口径

```text
qi = Qi / Qnet,ar × 100          （百分点；Qi 为每 kg 收到基燃料的损失热量）
Σq = q2 + q3 + q4 + q5 + q6
ηb = 100 − Σq                     （另返回 0–1 的 efficiency）
```

- 基准：收到基低位发热量 Qnet,ar，必须为有限正数；不使用标准煤热值代替。
- `reverseBalance(_:)`：五项齐全才返回总热损失与效率；缺项只返回 `knownLossSubtotalPercent`
  与 `missing`。缺项不按 0 处理，显式 0 是合法值。每项须有限、≥0、<100，已知项合计须 <100。
- 每项带来源 `LossSource`：`direct`（用户提供，未核验）、`calculated`、`simplified`（q3 仅计 CO）。
- 未包含：脱硫剂反应热、石灰石煅烧/硫酸盐化、CFB 附加损失、外来热量及其他正式规程修正项。

## q4 固体未完全燃烧热损失

```text
q4 = Hc × Aar / Qnet,ar × [a_fh × C_fh/(100 − C_fh) + a_lz × C_lz/(100 − C_lz)]
a_lz = 1 − a_fh
未燃碳 Cu = Aar × [ … ]           kg / 100 kg 燃料
```

- Aar、C 为百分数；a 为份额（输入为飞灰份额 %，炉渣份额自动计算）。无默认份额。
- C 为灰渣样品中残碳的质量分数（不是烧失量 LOI，也不是可燃物）；C/(100−C) 把每 kg 灰渣中的碳
  换算为每 kg 矿物灰中的碳。份额为 0 的流不需要含碳量；份额 >0 而含碳量缺失时报错，不按 0。
- Hc = 33,727 kJ/kg：ASME PTC 4 的未燃碳取值 14,500 Btu/lb（×2.326 kJ/kg per Btu/lb）。
  核对程度：仅见 PTC 4 公式摘录的二手资料，标准原文未核对；GB/T 10184 中同值的出处亦未核对。
  该值高于石墨燃烧热（393.522/12.011 = 32,764 kJ/kg），属规程约定值。
- 原测试目标中的同一关系式经核对后移入生产代码；其默认份额 0.15/0.85 未保留。

## 燃烧物料平衡

每 kg 收到基燃料，物质的量单位 kmol/kg（质量分数 / 摩尔质量）。燃料按收到基元素分析，
Har 为元素氢（不含水分中的氢），Sar 为全硫且全部按 SO₂，燃料 N → N₂（不计 NOx），
Oar = 100 − Car − Har − Nar − Sar − Aar − Mar（容差 0.05 百分点，不归一化）。
未燃碳从燃料碳中扣除一次（来自灰渣含碳；q4 直接输入时按 Cu = q4·Qnet/Hc 折算）。

```text
nC = (Car − Cu)/100/12.011    nS = Sar/100/32.06    nNf = Nar/100/28.014
nO2,th = nC + Har/100/(4×1.008) + nS − Oar/100/31.998
P = nC + nS + nNf
干烟气  D = [(1 − x) nO2,th + x P] / [x − yO2 + yCO (1 − x)/2]
实际干空气 A = D (1 − yCO/2) − P + nO2,th
n_CO = yCO D, n_O2 = yO2 D, n_CO2 = nC − n_CO + x_CO2·A
H₂O = Har/100/2.016 + Mar/100/18.015 + ω A / 0.621945
α = A / (nO2,th / x)
```

推导：干烟气 = 碳产物 + SO₂ + 燃料 N₂ + 空气中非氧组分 (1−x)A + 剩余 O₂；
剩余 O₂ = xA − (nO2,th − n_CO/2)；联立实测 yO2 = n_O2/D、yCO = n_CO/D。

- 干空气（U.S. Standard Atmosphere 1976）：x = O₂ 0.209476、Ar 0.00934、CO₂ 0.000314，其余计 N₂。
- yO2、yCO 为同一测点干基实测体积分数；CO 以 ppm 输入（100 ppm = 1×10⁻⁴）。未输入 CO 时平衡不计 CO。
- ω：燃烧空气含湿量，由 `AirProperties.humidAir(dryBulbC:relativeHumidity:pressureKPa:)` 计算。
- Nm³：0 ℃、101.325 kPa，22.41396954 m³/kmol（CODATA 2018），仅用于显示。
- 原子量为 IUPAC 常规值：C 12.011、H 1.008、O 15.999、N 14.007、S 32.06。

## q2 排烟热损失

```text
Q2 = Σ nᵢ [Hᵢ(t_py) − Hᵢ(t₀)]       i = CO₂、CO、SO₂、N₂、Ar、O₂、H₂O
q2 = Q2 / Qnet,ar × 100
```

- t₀ 为基准空气温度（进入锅炉的空气），燃烧空气按 t₀ 进入，显热为 0。
- 水蒸气只计显热（理想气体焓差），汽化潜热已由低位发热量扣除，不重复计入。
- Hᵢ：NASA 7 系数理想气体多项式低温段（McBride, Gordon & Reno, NASA TM-4513, 1993；
  转录自 Cantera `nasa_gas.yaml`）。适用 200–1000 K（SO₂ 原始范围 300–1000 K）。
- 独立核对（NIST-JANAF 表 C-095、C-093、O-034、N-023、Ar-001、O-029、H-064）：
  200–600 K 内 H − H°(298.15) 偏差 ≤ 0.005 kJ/mol；SO₂ 在 200 K 外推偏差 0.014 kJ/mol（0.4%）。
- 不使用 Siegert 公式，也不在数据不全时退回 Siegert；不使用固定烟气量或固定比热。

## q3 气体未完全燃烧热损失（仅计 CO）

```text
Q3 = n_CO × 282.995 kJ/mol        （JANAF ΔfH°：CO₂ −393.522，CO −110.527）
q3 = Q3 / Qnet,ar × 100
```

- 来源标记为 `simplified`：未计 H₂、CH₄ 等其他可燃气体。
- 原测试目标式 `V_gy × (126.36 CO + 107.98 H2 + 358.18 CH4)/Qnet × (100 − q4)` 未移入生产：
  其 (100 − q4) 修正针对按 Car 计算的烟气量；本模型已按燃尽碳计，不再修正，以免重复计入。

## q5、q6

R5 仅直接输入。原测试目标中的 `q5 = q5,e × De/D`（无可靠主汽流量）与 q6 灰渣显热
（默认 600 ℃、0.88/0.84 kJ/(kg·K)、飞灰温度取排烟温度）未移入生产，因缺少已核实的排渣条件、
物性与边界。`evaluateFullReverseBalance`（Siegert q2 + 默认值）同样未保留。

## 旧接口

`calculateEfficiency(from:)`、`HeatLossInput`（含 q3~q6 默认值）、`estimateQ2FlueGasLossPercent`
（Siegert）及 `estimateFlueGasTempImpact` 保持原行为供旧调用方使用，R5 页面不调用。

## 验证

`Tests/SteamKitTests/BoilerAnalyzerTests.swift`（23 项）。期望值来自：手算字面量（五项汇总、q4、
纯碳化学计量极限）；独立 Python 参考（对空气量二分、CO 不动点迭代，焓取 JANAF 400 K 表值，
不调用本模块）；JANAF 表值（气体焓）。q2 容差 1×10⁻³ 相对，即多项式与表值的一致程度。

```sh
swift test --filter BoilerAnalyzerTests -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```
