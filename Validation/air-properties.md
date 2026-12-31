# 空气物性与能量单位验证

## 模型与单位

`AirProperties` 是工程理想气体近似，不是 CoolProp 非理想湿空气方程的移植。
所有输入要求有限值。主接口压力为绝压 kPa（10...200），RH 为百分数（0...100），
输入校验失败抛类型化 `AirPropertiesError`；旧接口（绝压 MPa 0.01...0.2、RH 0...1、
抛 `SteamError`）保留，与主接口共用同一计算核心。

### 干空气变比热

`cpDryAir` / `dryAirEnthalpy` 范围 −40...400℃（环境空气至空预器出口）。令 τ=(t+273.15)/1000：

```text
cp = 1.006606424 + 0.01060744145 τ − 0.3814267012 τ² + 1.356434346 τ³ − 0.9083368833 τ⁴   kJ/(kg·K)
```

系数为对 Lemmon et al. (2000) 空气理想气体 cp₀（CoolProp 7.2.0 `CP0MASS`，−40...400℃每5℃共89点）
的四次最小二乘拟合，最大相对偏差 0.011%；300℃ 时 cp=1.04476（CoolProp 1.04475）。
拟合由 `Scripts/export_psychrometric_reference.py` 复现。原 Çengel 三次式（0...1500℃）
在 300℃ 偏高 0.6%、在 −40℃ 偏高 0.8%，且不能用于零下，已被替换；`dryAirSpecificHeat`
更名为 `cpDryAir`。

`dryAirEnthalpy` 解析积分此多项式并令 h_a(0℃)=0，幂差按 (τ−τ₀)Στᵏτ₀ⁿ⁻¹⁻ᵏ 展开以免 0℃ 附近丢失有效位。
这是理想气体焓，与 CoolProp 常压实际气体焓差约 0.1%（400℃：411.37 vs 411.65 kJ/kg）。
`dryAirDensity(temperatureC:pressureKPa:)` 为 p/(RT)，R=0.287042 kJ/(kg·K)，−100...1500℃。

标准湿空气温度范围 −100...200℃，采用常用定比热近似：

- pw=RH·psat(t)。t≥0℃时复用 `SteamTable.saturationPressureMPa`；t<0℃时使用冰面升华压力。
- W=0.621945pw/(p−pw)，单位 kg水/kg干空气（`humidityRatioGPerKg` 为 g/kg）。
- h=1.006t+W(2501+1.86t)，单位 kJ/kg干空气。
- v=R(T)/(p)·(1+W/0.621945)，单位 m³/kg干空气；总密度为 (1+W)/v。

这些理想混合式与常数可核对
[PsychroLib 的 ASHRAE 公式实现](https://raw.githubusercontent.com/psychrometrics/psychrolib/master/src/python/psychrolib/__init__.py)。
标准湿空气的定比热焓和干空气变比热积分焓是两种不同近似，不能假设零湿度时逐位相等。

RH 在零下参考冰面，在非负温参考液水面，不能将气象数据中“对过冷液水”的零下 RH
未经转换就作为冰面 RH 输入。湿空气基础状态不包含凝结水或冰晶的质量与焓。

`dewPointTemperatureC` 保持液水露点语义，由 pw 反查 `SteamTable.saturationTempC`。
零湿度返回 nil；非零湿度但液水露点低于0℃时仍抛 `outOfRange`，应改查霜点。
`wetBulbTemperatureC` 保持 ≥0℃的液水湿球语义，以饱和状态求解
h+(Ws−W)hf(Tw)=hs(Tw)，其中 hf 来自 `SteamTable.fromPx` 的饱和液焓，
扣除0℃液态水焓以统一零点。干球或液水湿球低于0℃时抛 `outOfRange`。

### 主接口：三种输入模式

```swift
// 命名构造（等价于下列 AirProperties.humidAir 重载）
let a = try HumidAirState.fromDryBulbAndRelativeHumidity(dryBulbC: 25, relativeHumidity: 50, pressureKPa: 101.325)
let b = try HumidAirState.fromDryBulbAndWetBulb(dryBulbC: 25, wetBulbC: 17.8)
let c = try HumidAirState.fromDryBulbAndDewPoint(dryBulbC: 25, dewPointC: 13.9)
let dry = try DryAirState(temperatureC: 300, pressureKPa: 101.325) // cp, enthalpy, density, specificVolume

let ambient = try AirProperties.humidAir(dryBulbC: 25, relativeHumidity: 50, pressureKPa: 101.325)
let field   = try AirProperties.humidAir(dryBulbC: 25, wetBulbC: 17.8)   // 干湿球计
let dew     = try AirProperties.humidAir(dryBulbC: 25, dewPointC: 13.9)
// HumidAirState: dryBulbC, wetBulbC, dewPointC?, relativeHumidity (%), humidityRatio (kg/kg),
// humidityRatioGPerKg, enthalpy, specificVolume, density, vaporPressureKPa, pressureKPa
```

- (t, RH)：pw=RH/100·psat(t)。
- (t, t_wb)：由 h(t,W)+(Ws−W)h_w(t_wb)=h(t_wb,Ws) 解析求 W，
  W=[Ws(2501+1.86t_wb−h_w)−1.006(t−t_wb)]/(2501+1.86t−h_w)。t_wb≥0℃ 时 h_w、Ws 取液水
  （与 `wetBulbTemperatureC` 同一 SteamTable 饱和液焓），t_wb<0℃ 取冰（与冰芯湿球同一式），
  因此与正向湿球求解器严格互逆。W<0 抛 `wetBulbBelowDryAirLimit`（附该干球绝干空气湿球）。
- (t, t_dp)：pw=psat(t_dp)，t_dp<0℃ 按冰面霜点。
- 饱和水蒸气压：液水面复用 `SteamTable.saturationPressureMPa`（IF97 Region 4，内部 `Region4` 经此公开入口复用），
  冰面用 IAPWS R14-08(2011) 而非 ASHRAE Hyland-Wexler 冰面式：R14-08 是现行 IAPWS 标准，与 CoolProp 7.2.0
  逐位一致（冰相回归阈值 1e−12），Hyland-Wexler (1983) 与之差异在 0.1% 量级。参考面在 0℃ 切换（CoolProp 为 0.01℃）。
- 状态额外字段：`saturationVaporPressureKPa`（干球温度下，负温为冰面，热风可超过总压）、
  `dryAirCp`（干球温度下 `cpDryAir`，超出 −40...400℃ 为 nil）、`humidityRatioKgPerKg` / `humidityRatioGPerKg`。
- 湿球求根：先求露点，再在 [max(0, t_dp), t] 内二分液水湿球（t_wb=t_dp 处残差 −(1.006+1.86d)(t−t_dp)<0，
  t_wb=t 处 ≥0，保证有界括根）；液水根低于0℃时在 [t_fp, min(0,t)] 内二分冰芯湿球。容差 1e−8℃。
- 状态内湿球：液水根优先，干球<0℃或液水根<0℃时取冰芯湿球；露点<0℃时为冰面霜点，
  绝干空气或霜点低于 −100℃ 为 nil。
- 类型化错误：`temperatureOutOfRange`、`nonPositivePressure`、`pressureOutOfRange`、
  `relativeHumidityOutOfRange`、`wetBulbAboveDryBulb`、`wetBulbBelowDryAirLimit`、
  `dewPointAboveDryBulb`、`vaporPressureExceedsTotal`。

### 旧接口

```swift
let cp = try AirProperties.cpDryAir(temperatureC: 180)
let ha = try AirProperties.dryAirEnthalpy(temperatureC: 180)
let air = try AirProperties.humidAir(
    temperatureC: 20, pressureMPa: 0.101325, relativeHumidity: 0.5
)
let dew = try AirProperties.dewPointTemperatureC(temperatureC: 20, relativeHumidity: 0.5)
let wet = try AirProperties.wetBulbTemperatureC(temperatureC: 20, relativeHumidity: 0.5)
let winter = try AirProperties.humidAir(temperatureC: -20, relativeHumidity: 0.5)
let frost = try AirProperties.frostPointTemperatureC(temperatureC: -20, relativeHumidity: 0.5)
let iceBulb = try AirProperties.iceBulbTemperatureC(temperatureC: -20, relativeHumidity: 0.5)
```

高温工况允许 psat(t)>p，只要求实际水蒸气分压 pw<p。湿球二分求解遇到
psat(Tw)>=p 时仅将其视为根的上侧，避免计算奇异饱和含湿量。

## 冰面饱和、霜点与冰芯湿球

`iceSaturationPressureMPa` 实现 [IAPWS R14-08(2011) 式(6)](https://iapws.org/technical-guidance/release/MeltSub)，
本模块限定 −100...0℃。θ=(t+273.15)/273.16，三相点压力 pt=0.000611657 MPa：

```text
ln(pi/pt) = (−21.2144006 θ^0.00333333333
            +27.3203819 θ^1.20666667
            −6.10598130 θ^1.70333333) / θ
```

`frostPointTemperatureC` 将实际分压反查冰面饱和线，返回 −100...0℃的霜点。
零湿度返回 nil；分压超出该冰面温度域时抛 `outOfRange`，不钳制到端点。
正温低湿空气也可能具有霜点，输入 RH 仍按干球温度选择参考面。

`iceEnthalpy` 使用工程近似 hi=−333.5+2.1ti kJ/kg冰，以0℃液水为零点。
熔化热333.5 kJ/kg和冰比热约2.1 kJ/(kg·K)可核对
[挪威事故调查报告 Appendix J](https://skybrary.aero/sites/default/files/bookshelf/1494.pdf)。
这不是 IAPWS 冰 Ih 状态方程，不包含变比热或压力修正，也不等同于
PsychroLib 使用2830常数的冰湿球近似。

`iceBulbTemperatureC` 独立求解 h+(Wi−W)hi(Ti)=hs,i(Ti)，
在 −100...min(0,T干球)℃ 内括根，补给相为冰；这与等焓饱和或仅补冰显热不同。
无根时抛 `outOfRange`，不会自动切为液水湿球。
冰、水湿球的零点因熔化潜热而不连续，同一干球工况在零度附近可有不同的冰、水湿球根，
因此必须按湿球表面相态选用接口，不能跨分支直接二分。

本模块在0℃切换 RH 参考面；CoolProp 7.2.0 在三相点0.01℃附近切换。
0℃液水饱和压力略高于0℃冰面压力，因此0℃、液水RH=1的空气没有本模块域内的冰霜点/冰芯根，
冰接口明确抛错；负温冰面RH=1的霜点及冰芯湿球等于干球温度。
−100℃未饱和空气的霜点或冰芯根可能低于本模块下界，同样明确抛错。

## CoolProp 独立基准

数据文件：`Tests/SteamKitTests/Fixtures/coolprop-air.json`。
由真实运行的 CoolProp 7.2.0 导出，记录版本、git revision、单位与生成脚本。
使用 HAPropsSI 的 W、H、D、B、Vha；密度为 1/Vha，不能用 1/V 替代。
干空气 cp 使用 PropsSI CP0MASS，焓使用同压力下相对0℃的 PropsSI H 差值，
密度使用 PropsSI D。

|工况|干球 ℃|绝压 MPa|RH|
|---|---:|---:|---:|
|低温|5|0.101325|0.8|
|常温|20|0.101325|0.5|
|夏季|35|0.101325|0.6|
|高温高湿|60|0.101325|0.9|
|高原低压|15|0.07|0.6|
|热风|180|0.101325|0.005|

回归阈值：W、湿空气焓、干空气cp和相对焓为1%；两种密度为0.3%；
露点绝对误差0.2℃，湿球0.3℃。全部六组通过。
这是这些样本的回归标准，不是整个输入域的精度保证。
[CoolProp 官方模型说明](https://coolprop.org/fluid_properties/HumidAir.html)
包含增强因子和 virial 修正，故不能宣称本模块与之具有 IF97 级别的一致性。

新增 `coolprop-ice-air.json`，同一脚本导出12组冰相基准：

|工况|干球 ℃|绝压 MPa|RH|
|---|---:|---:|---:|
|极寒|−80|0.101325|0.5|
|寒冷低压|−60|0.01|0.8|
|寒冷高压|−40|0.2|0.2|
|冬季|−20|0.101325|0.5|
|高原冬季|−10|0.07|0.7|
|接近饱和|−5|0.101325|0.9|
|近冻结点|−0.1|0.101325|0.5|
|零度干球|0|0.101325|0.5|
|正温干球、负温冰芯|2|0.101325|0.3|
|冰面饱和|−20|0.101325|1|
|近零度冰面饱和|−0.01|0.101325|1|
|零湿度|−20|0.101325|0|

脚本确认 CoolProp `D`（非零湿度时）及 `B` 均小于0，分别用作霜点和冰芯湿球参考。
另用 HAProps_Aux `psub_Ice`/`h_Ice` 导出冰面压力和冰焓；
具体相态约定可核对 [CoolProp 7.2.0 湿空气源码](https://raw.githubusercontent.com/CoolProp/CoolProp/v7.2.0/src/HumidAirProp.cpp)。

冰相样本的回归阈值：含湿量2%、湿/干空气密度1%、湿空气焓取2%或0.15 kJ/kg干空气的较大值、
霜点0.2℃、冰芯湿球0.15℃。冰面升华压力与 CoolProp 使用同一IAPWS式，相对误差阈值1e−12。
线性冰焓本身的参考误差阈值为25 kJ/kg冰（覆盖−80℃点），仅作为工程近似检查，
不宣称与 CoolProp 完整冰 Ih 焓同等精度。以上仍仅为所列样本的回归阈值。

### 主接口基准（`PsychrometricBenchmarkTests`）

参考值由 `Scripts/export_psychrometric_reference.py`（CoolProp 7.2.0）导出并写入测试：

|检查|参考|阈值|
|---|---|---|
|标准空气 25℃/50%/101.325 kPa|ASHRAE 理想气体：d≈9.88 g/kg、h≈50.3、t_wb≈17.8、t_dp≈13.9|0.02 g/kg、0.1 kJ/kg、0.1℃|
|同上对 CoolProp|W、P_w（含增强因子，本模块低约0.4%）、H、B、D、Vda|0.6%、0.4%、0.1℃、0.05℃、0.1%|
|干空气 cp −40...400℃ 七点|CoolProp CP0MASS|1.2e−4 相对|
|空预器 300℃|cp≈1.045；解析焓对 Simpson 积分|0.001；1e−10 相对|
|干湿球计反算四组、露点反算两组|CoolProp HAPropsSI(T,B)/(T,D)|W 1.2%/0.6%，RH 0.5/0.3 个百分点，温度 0.1–0.15℃|
|(t,RH)→(t,t_wb)/(t,t_dp) 往返十组|含高原、热风120℃、正温冰芯湿球、零下冰面、饱和|RH 1e−5 个百分点|
|非法输入|t_wb>t、t_dp>t、RH∉0...100、p≤0、p∉10...200、t_wb 过低、pw≥p|类型化错误|

25℃ 绝干空气湿球 CoolProp 为 8.2431℃，本模块 8.2709℃。

复现：

```sh
uv run --python 3.12 --with CoolProp==7.2.0 python Scripts/export_air_reference.py
uv run --python 3.12 --with CoolProp==7.2.0 --with numpy python Scripts/export_psychrometric_reference.py
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

额外检查解析焓导数=cp、零焓基准、零湿度与饱和边界、湿球补水能量守恒、
热风工况以及 NaN/Inf、非法湿度/压力、分压奇异点、液水与冰相独立分支、
冰补给焓能量守恒、−100℃端点、冰面饱和闭环和无冰根时的明确拒绝。
Swift 包运行时保持零第三方依赖。

## 能量/热量/电量单位

`EnergyUnit` 的 GJ、MJ、kcal、Gcal、kWh、MWh 通过静态方法
`toMJ`、`fromMJ`、`convertEnergy` 互转。Gcal=10⁶ kcal，
1 kcal(IT)=4.1868 kJ，1 kWh=3.6 MJ，1 MWh=3.6 GJ（本次需求给定口径）。
这是能量维度换算，不引入发电效率、热电折算系数或时长。

历史 `kcalToKJ=4.184` 与比焓 kcal/kg 接口仍使用热化学卡，
新增 `kcalITToKJ=4.1868` 仅用于能量单位，避免改变原有结果。
例如 `SteamUnitConverter.convertEnergy(1, from: .mwh, to: .gj)` 返回3.6，
交换 `from` 和 `to` 即可反向换算。
Swift Testing 覆盖六单位36个有向组合、零值、负值、小数、大数及往返闭环，
并以独立已知换算值验证比例，防止错误比例在闭环中相互抵消。
