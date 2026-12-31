# SteamKit

基于 **IAPWS-IF97** 工业国际标准的高精度水和水蒸气热力性质计算与电厂能耗分析 Swift 公共组件。

`SteamKit` 采用纯无状态 `enum` 与全值类型设计，零第三方依赖，严格遵循 **Swift 6.4 并发安全规范（`Sendable` 零警告）**，适用于火电与热电联产（CHP）生产管理、移动端/桌面端精密计算工具开发。

---

## 核心特性

* **IAPWS-IF97 全区域覆盖（Region 1–4）**：
  * **Region 1**：过冷水 / 压缩水区
  * **Region 2**：过热蒸汽区
  * **Region 3**：超临界 / 近临界流体区及 B23 边界方程
  * **Region 4**：饱和线双向方程（`Psat(T)` 与 `Tsat(P)`）
* **正反算一体化**：支持 `fromPT`、`fromPx`、`fromPH`、`fromPS`，内置基于单调性与边界钳位的牛顿-二分混合求解器。
* **工程单位双向换算（`SteamUnitConverter`）**：支持压力、温度、比焓，以及 `GJ`、`MJ`、`kcal(IT)`、`Gcal(IT)`、`kWh`、`MWh` 的纯数值双向换算。历史比焓 `kcal/kg` 保持热化学卡口径。
* **空气基础物性（`AirProperties`）**：干空气变比热 `cpDryAir`（−40...400℃，拟合 Lemmon 理想气体 cp₀，偏差 ≤0.011%）、解析积分焓和密度；−100...200℃理想湿空气支持 (干球, RH%)、(干球, 湿球)、(干球, 露点) 三种输入，返回含湿球/露点/含湿量/焓/比容/密度/分压的 `HumidAirState`，输入错误抛类型化 `AirPropertiesError`；液水露点/湿球及冰面霜点/冰芯湿球分别计算。详见[模型范围与 CoolProp 基准](Validation/air-properties.md)。
* **电厂专业能耗分析模块**：
  * `TurbineAnalyzer`：高中低压缸（含末级湿蒸汽）相对内效率、热耗率与发电标准煤耗率估算。
  * `CHPAnalyzer`：热电联产。R6 接口：蒸汽供热（P-T / P-x，全部 / 部分 / 无回水，按供汽焓流扣除回水及补水基准焓流）、热水供热（供回水各自温压下的 IF97 焓差）、原煤折标、按供热比 / 总耗热量 / 效率反算分摊燃料，并分别给出供热、发电、供电标准煤耗（分母为 0 时不适用）。旧接口 `allocateByHeatMethod`（α = Q/(Q+3.6W)）与 `heatLoadGJH` 保持原结果，仅作兼容。详见[口径、公式与验证](Validation/chp-calculation.md)。
  * `ExergyAnalyzer`：物理比火用、绝热节流火用损（含折算等效煤损）与双股流换热器火用效率分析（旧接口 `heatExchangerLoss` 以绝热热平衡为前提，行为不变）；`specificExergyDecrease` 给出同一流股的比㶲减少量（不需环境压力）。
  * `HeatExchangerAnalyzer`（R7）：稳态双股流单相显热换热（IF97 液态水或自定义定比热），温度效率、有效度 Q/Qmax、逆流/顺流 LMTD、两侧独立热量与热平衡、单一未知量反算、UA/K 与有条件的㶲分析；`resolve`（物性与反算）与 `evaluate`（纯算术）分两级。`SteamStream`（`SteamState` + kg/s）、`ConstantCpStream` 与 `ThermalBalance` 供后续串联计算复用。详见[口径、公式与验证](Validation/heat-exchanger.md)。
  * `ValveThrottlingAnalyzer`：阀门熵增、等焓温降、相对压损及火用损；比较接续汽轮机的实际做功损失，支持固定燃料煤耗率增量，以及输入边际净效率后的固定净出力补煤量和煤耗率增量。详见[公式、调用示例与验证](Validation/valve-throttling.md)。
  * `BoilerAnalyzer`（R5）：反平衡法锅炉效率，五项热损失按来源（直接输入 / 分项计算 / 简化计算）汇总，缺项不补 0；q4 由灰渣含碳计算，元素化学计量燃烧物料平衡，q2 理想气体焓（NASA 多项式，JANAF 核对），q3 仅计 CO。详见[口径、公式与验证](Validation/boiler-efficiency.md)。
  * `HeaterAnalyzer`：高加/低加TTD、DCA、给水温升和抽汽反推；两级端差恶化及疏水级联的抽汽转移、净功损与煤耗估算；旁路焓混合漏流反推，支持缺测出口温度的设计TTD兜底及误差标记。详见[模型、调用示例与独立基准](Validation/heater-analysis.md)。
* **Swift 6 严格并发安全**：所有接口均为纯函数，数据模型均遵守 `Sendable` 与 `Codable`，可在 `TaskGroup` / `actor` 中安全高频并发调用。

---

## 环境要求

* **Swift**：6.0+（已在 Swift 6.4.4 / Xcode 27.3 下验证）
* **平台**：iOS 18.0+ / macOS 15.0+

---

## 安装方法

### 1. 通过 Swift Package Manager 集成（推荐）

在你的 `Package.swift` 中添加依赖：

```swift
dependencies: [
    .package(url: "[https://github.com/your-org/SteamKit.git](https://github.com/your-org/SteamKit.git)", from: "1.0.0")
],
targets: [
    .target(
        name: "YourApp",
        dependencies: ["SteamKit"]
    )
]
