# 换热器计算（R7）口径、公式与验证

实现：`Sources/SteamKit/Analysis/HeatExchangerAnalyzer.swift`；共享流股：`Sources/SteamKit/Core/SteamStream.swift`。
测试：`Tests/SteamKitTests/HeatExchangerAnalyzerTests.swift`（套件 “R7 换热器计算”、“SteamStream 流股”）。

## 1. 范围与 R2 边界

稳态、间壁式、双股流单相显热换热：两股流不混合、无相变、各侧进出口质量流量相等、不计动能/位能与轴功；
每侧一个压力（忽略压降），两侧压力互不假定相同。流动方式仅理想逆流、顺流（无多流程 F 修正、无交叉流）。

R2 加热器计算（`HeaterAnalyzer`，抽汽、饱和温度、疏水、TTD/DCA、疏水逐级自流）不在 R7 内；R7 不含任何凝结或沸腾侧模型，
不按设备名称分类。

## 2. 介质模型

- 水（IF97）：在该侧压力下由 `SteamTable.fromPT` 取进、出口状态，必须为 Region 1 单相液态水；饱和线、两相、汽相或超出范围均报错，不改用大气压。
  缺压力时不计算物性，但温度类结果照常给出。
- 自定义比热：所填平均 cp（kJ/(kg·K)），不需压力，不推断其他物性，不建立熵模型（不计算㶲）。

## 3. 公式（内部单位 kg/s、kJ/kg、kJ/(kg·K)、kW、K）

| 量 | 公式 | 前提 |
| --- | --- | --- |
| 热侧温降 | ΔTh = Thi − Tho | 两温度 |
| 冷侧温升 | ΔTc = Tco − Tci | 两温度 |
| 温度效率 | εh = ΔTh / (Thi − Tci)，εc = ΔTc / (Thi − Tci) | Thi > Tci（不自动交换冷热侧），保留符号、不钳制 |
| 温度估算有效度 | max(εh, εc) | εh、εc ∈ (0, 1]，无温度交叉，两侧实测热量未出现不一致；标注“按绝热、定热容量率条件由温度估算” |
| 热侧放热 | Qh = ṁh (hhi − hho) 或 ṁh cp,h (Thi − Tho) | |
| 冷侧吸热 | Qc = ṁc (hco − hci) 或 ṁc cp,c (Tco − Tci) | |
| 热量差 | ΔQ = Qh − Qc；δQ = ΔQ / Qh；ηQ = Qc / Qh | 两侧均为独立测量；比值要求 Qh > 0 |
| 极限热量 | 水：ṁ [h(p, Thi) − h(p, Tci)]；定比热：ṁ cp (Thi − Tci) | 极限状态须为液态水，否则不给 Qmax |
| 有效度 | ε = Q / min(Qmax,h, Qmax,c) | 超出 [0, 1] 时不作为有效度，仅说明 |
| LMTD | 逆流 ΔT₁ = Thi − Tco，ΔT₂ = Tho − Tci；顺流 ΔT₁ = Thi − Tci，ΔT₂ = Tho − Tco；ΔTlm = b·x / log1p(x)，x = (a − b)/b；相等时取 ΔT₁ | 两端差 > 0；为 0 时说明数学极限、不作分母；为负（温度交叉）时不给值 |
| UA | Q / ΔTlm（kW/K） | Q > 0 |
| K | 1000 Q / (A ΔTlm)（W/(m²·K)） | A > 0 |

热量口径（`DutyBasis`）：反算时为“热平衡反算”（Qh = Qc 为模型条件）；两侧实测相对差 ≤ 1×10⁻⁹（浮点闭合容差，非测量验收阈值）时为一个值；
否则热侧、冷侧分别给出表观有效度 / UA / K，不取平均、不择大小。仅一侧有热量时注明该侧。

## 4. 单一未知量反算（绝热 Qh = Qc）

- 冷侧流量 ṁc = Qh / Δc（Δc = hco − hci 或 cp,c ΔTc，须 > 0，Qh > 0）；热侧流量对称。
- 冷侧出口：水 hco = hci + Qh / ṁc，`SteamTable.fromPH(pc, hco)` 得完整状态，须为液态水；定比热 Tco = Tci + Qh / (ṁc cp,c)。
  热侧出口对称。出口须满足 Tco ≤ Thi（或 Tho ≥ Tci），否则拒绝。
- 反算时不给出热量差与冷热侧热量比（为模型强加）。不做多未知量、进口温度、压力或散热量反算。

## 5. 㶲分析（有条件）

仅两侧均为完整 IF97 液态水状态且流量已知时计算，环境基准温度 T₀ 由调用方给定（App 默认 25 ℃）：

- ΔEh = ṁh [(hhi − hho) − T₀ (shi − sho)]，ΔEc = ṁc [(hco − hci) − T₀ (sco − sci)]（`ExergyAnalyzer.specificExergyDecrease`，死态项抵消，不需环境压力）。
- Sgen = ṁh (sho − shi) + ṁc (sco − sci)，由两股熵流独立计算。恒有 ΔEh − ΔEc = (Qh − Qc) + T₀ Sgen。
- 仅当热平衡成立（反算强加，或两侧闭合于上述容差）且 Sgen ≥ 0 时给出 ED = T₀ Sgen；否则只给 ΔEh、ΔEc 与“㶲流差”（含热量差），不称不可逆㶲损。
- ηex = ΔEc / ΔEh 另需 ΔEh > 0、ΔEc > 0 且所有流股温度不低于 T₀。
- T₀ 只影响㶲结果，不改变状态、热量、有效度、LMTD、UA、K。

旧接口 `ExergyAnalyzer.heatExchangerLoss` 行为不变：它以绝热热平衡为前提，熵产由 (ΔEh − ΔEc)/T₀ 反推，不适合直接用于实测数据。

## 6. 复用与串联边界

- `SteamStream`：`SteamState` + kg/s（有限、≥ 0；显式 0 合法），提供焓流、熵流、相对给定环境的㶲流，不保存派生值。
- `ConstantCpStream`：温度 + 平均 cp + kg/s，不伪造 `SteamState`。
- `ThermalBalance`：焓流、放热量、热容量率、熵流变化等共用算术。
- 输入两级入口汇于同一核心：`StreamSide(fluid:inletTemperatureC:outletTemperatureC:massFlowKgPerS:)`（独立计算）
  与 `StreamSide(inlet: SteamStream / ConstantCpStream, outletTemperatureC:)`（上游已求解状态，原样使用，压力取自该状态）。
- 输出 `ResolvedSide` 保留进出口完整 `SteamState`、流量及其来源（实测 / 反算），`inletStream` / `outletStream` / `outletConstantCpStream`
  可直接作为下一计算的入口，全程为 `Double`，不经格式化字符串。

```swift
let source = try SteamStream(state: SteamTable.fromPT(pressureMPa: 1.0, temperatureC: 150), massFlow: 100, unit: .tPerHour)
let hx1 = HeatExchangerAnalyzer.evaluate(.init(
    hot: .init(inlet: source),
    cold: .init(fluid: .water(pressureMPa: 0.6), inletTemperatureC: 40, outletTemperatureC: 120, massFlowKgPerS: 50 / 3.6),
    arrangement: .counterflow, target: .hotOutletTemperature))
if let next = hx1.hot.outletStream {
    let hx2 = HeatExchangerAnalyzer.evaluate(.init(
        hot: .init(inlet: next, outletTemperatureC: 60),
        cold: .init(inlet: try ConstantCpStream(temperatureC: 20, specificHeatKJPerKgK: 3.5, massFlowKgPerS: 80 / 3.6)),
        arrangement: .counterflow, target: .coldOutletTemperature))
}
```

不含流程编辑器、网络求解、循环迭代或设备库。

## 7. 验证

- 定比热：规格示例 22.1（ε = 57.142857%，Qmax = 8166.666667 kW，LMTD = 30 K，UA = 155.555556 kW/K，K = 777.777778 W/(m²·K)）、
  22.2（Cmin 在冷侧，ε = 75%，εh = 50%，εc = 75%，Q = 7000 kW，逆流 Tco > Tho 合法）、22.3（反算冷侧流量 100 t/h），手算。
- IF97：Python `iapws` 1.5.5 独立计算（`IAPWS97(P, T)`、`IAPWS97(P, h)`）。热侧 1.0 MPa 150 → 90 ℃、100 t/h，冷侧 0.6 MPa 40 → 120 ℃：
  Qh = 7080.194031772238 kW，反算 ṁc = 21.071982832830322 kg/s（75.859138 t/h），ε = 0.7237304623544418，LMTD = 39.15230377942435 K，
  T₀ = 298.15 K 时 ΔEh = 1702.0675911156052 kW、ΔEc = 1078.7260106495041 kW、Sgen = 2.090697905303042 kW/K、ED = 623.3415804661018 kW、
  ηex = 0.6337738972765838。冷侧实测 80 t/h 时 ΔQ = −386.4808606048018 kW，不给出 ED。
- 串联：上例热源 → 冷侧 50 t/h 反算热侧出口 h = 464.57473451548356 kJ/kg（110.61201007864389 ℃）→ 第二台热侧至 60 ℃、
  冷侧 cp 3.5、20 ℃、80 t/h，反算冷侧出口 95.92762677111416 ℃；边界状态与流量逐位一致。
