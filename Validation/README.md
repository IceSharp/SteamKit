# IF97 核对记录

依据 IAPWS R7-97(2012)：https://iapws.org/public/documents/UWTF-/IF97-Rev.pdf
及 Python iapws 1.5.5 的 iapws97.py、_iapws97Constants.py。
iapws 是第三方参考实现，不属于 Python 标准库；SteamKit 本身不添加第三方依赖。

## 系数修正

|表/项|原值|标准值|
|---|---|---|
|Table 2，第29项 n|−0.68762131295581e−18|−0.68762131295531e−18|
|Table 30，第21项 n|−0.20189915823501e1|−0.20189915023570e1|
|Table 30，第34项 J|0|2|
|Table 30，第35项 J|1|26|

Table 10/11、Table 34 及官方 B23 Table 1 原有系数正确。
新增 Region 5，Table 38/39 各6项；全部系数由脚本逐项精确比较。
Region 1/2/3/5 的基本方程和一阶导数、Region 4 的正反公式均已核对。
R=0.461526 kJ/(kg K)，MPa 与 kPa 的换算因子为1000。

## 验证

先执行候选系数 Python 校验，通过后才修改 Swift 源码；候选及最终记录分别为
candidate-checks.json、if97-checks.json。全部指定官方值和 Region 5 官方值均通过，
含 Python 基本方程对照共86项比较，最大相对误差2.866350268249107e−9。

Swift 6.4.2：完整严格并发检查，warnings-as-errors；748个独立 PT 样本及12个高压
饱和端点与 iapws 1.5.5 对照，h/s/v 相对误差阈值严格小于1e−6。
Region 3 另检查压力残差、不同初值的分支选择、迭代失败和临界点。

复现：

```sh
uv run --python 3.12 --with iapws==1.5.5 python Scripts/validate_if97.py
swift test -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

## 直接公式与数值算法的比较

只修系数不足以修复 PT 计算：原牛顿法可收敛到负压缩率分支，或在密度钳制后
未满足压力残差就返回。当前使用解析 dP/dρ、稳定分支括区和牛顿/二分法。
代价是比简单牛顿法多做分支定位计算；好处是初值不再决定物相，失败时明确抛错。

高压饱和端点改用 Region 3，避免 Region 1/2 越界外推。混合物由收敛端点按干度线性插值。
饱和线上未指定干度的 PT 输入仍按本包已有语义抛错（Python 通常选择饱和液），
因此本包并非 Python 全部 API 的行为复制。

## 已知来源差异与精度边界

1. 官方 B23 n5=13.91883977887，iapws 1.5.5 的 _t_P 使用13.91883977870。
   官方 b23Temperature 保持标准值，公共入口的区域路由单独保留 Python 兼容常量。
   此微差会改变恰在边界附近的区域选择；不能同时宣称二者逐位相同。
2. iapws 对高压湿蒸汽采用补充反算近似；它的 x=0.5 状态不总等于其迭代端点的平均值。
   例如22 MPa：Python混合焓2088.2845105678653 kJ/kg，迭代端点平均焓2093.049209195334。
   本包采用基本方程端点线性插值，不复制此差异。
3. 极近临界处，Region 3/4 的有限精度一致性误差可使指定饱和压力不落在某一稳定分支内。
   例如T=647.096−1e−5 K的饱和汽端点。当前明确抛 solverDidNotConverge，
   不放宽密度/压力条件后伪称得到精确物理解。Python 在更近临界点也可能出现迭代警告、
   液汽根重合等行为。因此有限校验点通过不能证明所有合法输入都与 Python 全部 API 完全相同。

本次一致性承诺限于所列基本方程、完整系数、官方校验值和已执行的独立对照；
不包含未实现的 p(h,s)、T(p,h)、T(p,s) 等补充反算接口。
