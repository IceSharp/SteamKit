# 凝汽器计算（R3，计算优先）

`CondenserCalculation.swift` 在 `CondenserAnalyzer` 上新增 `calculateOperating` 及压力口径换算
（`absolutePressureKPa`、`vacuumPercent`、`pressureEquivalents`）。原有 `analyzePerformance`、
`estimateBackPressureImpact` 及其结果结构、Codable 形式均未改动，仅供旧调用方使用；App 的 R3
页面不调用它们，也不提供背压对出力或煤耗的影响估算。

原则：计算优先，校核必要，估算有据，诊断克制。只给出可直接计算的热力量，不输出设备状态判定。

## 压力口径

| 口径 | 定义 | 有效条件 |
| --- | --- | --- |
| 绝压 | Pa = 读数 | 有限且 > 0；不需要大气压 |
| 表压 | Pa = Patm + Pg（允许负表压） | 需有效大气压；换算后 Pa > 0 |
| 真空度 | Pa = Patm × (1 − V/100)，V 以 % 计 | 需有效大气压；0 ≤ V < 100（100% 对应 Pa = 0，拒绝） |

反向：V = (Patm − Pa)/Patm × 100%；Pa > Patm 时正真空度不适用，但绝压本身仍有效。
示例：Patm = 101.325 kPa、Pa = 7.200 kPa → Pg = −94.125 kPa(g)，V ≈ 92.894%。
大气压默认 101.325 kPa 为标准大气压参考值，不是当地实测，不按海拔、天气或设备类型推断。
无效大气压只影响需要它的量；绝压读数的饱和温度等不受影响。真空度不是压力单位，不与 kPa/MPa 混用。

## 运行参数（各量独立）

| 量 | 公式 | 所需输入 |
| --- | --- | --- |
| 背压对应饱和温度 Ts | Tsat(Pa)，IF97 Region 4 | 有效绝压（0.611 ~ 22064 kPa） |
| 凝汽器端差 | Ts − Tw2 | Ts、循环水出口温度 |
| 凝结水过冷度 | Ts − Tc | Ts、热井凝结水温度 |
| 循环水温升 | Tw2 − Tw1 | 循环水进、出口温度 |

结果均保留符号，缺测点不按 0 计。Ts 为测得总绝压对应的饱和温度，不代表已确定蒸汽分压或不凝气含量。
温升为负时只给出中性核对说明，不阻断其他量。温度只校验有限、不低于绝对零度，不设经验运行范围。

## 验证

- `CondenserCalculationTests`：CND-01 ~ CND-13（CND-13 为旧接口兼容）。饱和温度参考点 3.0 / 4.9 / 7.2 / 10.0 / 20.0 kPa
  取自 iapws 1.5.5（`IAPWS97(P=p/1000, x=0).T − 273.15`，用 `uv run --python 3.12 --with iapws==1.5.5`
  离线生成后固定在测试中），容差 1e-6 ℃；其余期望值为按定义手算的算术结果。
- 旧接口测试 `CondenserAnalyzerTests` 保持不变并通过。
- App：`CondenserCalculationStateTests`（口径切换、真空度精确换算、部分结果、过期结果清除、
  示例来源、报告组成、无判定用语、展示状态不重复调用 IF97）。
