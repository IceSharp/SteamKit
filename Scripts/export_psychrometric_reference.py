"""Reference data for the kPa / RH% psychrometric interface; no CoolProp dependency in the Swift package.

uv run --python 3.12 --with CoolProp==7.2.0 --with numpy python Scripts/export_psychrometric_reference.py

Prints (1) the least-squares cp0 fit used by AirProperties.cpDryAir and its maximum deviation,
and (2) the CoolProp values hard-coded in PsychrometricBenchmarkTests.
"""
import json

import CoolProp
import numpy as np
from CoolProp.CoolProp import HAPropsSI, PropsSI

assert CoolProp.__version__ == "7.2.0"
P = 101325

# 1. Dry air ideal-gas cp0 (Lemmon et al. 2000), -40...400 C every 5 C; quartic in tau = T/1000.
t = np.arange(-40, 401, 5, dtype=float)
cp0 = np.array([PropsSI("CP0MASS", "T", x + 273.15, "P", P, "Air") / 1000 for x in t])
coefficients = [float(f"{c:.10g}") for c in np.polyfit((t + 273.15) / 1000, cp0, 4)[::-1]]
fit = sum(c * ((t + 273.15) / 1000) ** i for i, c in enumerate(coefficients))
cp_points = {x: PropsSI("CP0MASS", "T", x + 273.15, "P", P, "Air") / 1000
             for x in (-40, 0, 25, 100, 200, 300, 400)}

# 2. Humid air reference states.
std = ("T", 298.15, "P", P, "R", 0.5)
standard = {k: HAPropsSI(k, *std) for k in ("W", "H", "B", "D", "Vda", "P_w")}
psychrometer = [
    dict(t=t_db, twb=t_wb, **{k: HAPropsSI(k, "T", t_db + 273.15, "P", P, "B", t_wb + 273.15)
                              for k in ("W", "R", "D")})
    for t_db, t_wb in [(25, 17.8), (35, 25), (5, 2), (60, 40)]
]
dew_point = [
    dict(t=t_db, tdp=t_dp, **{k: HAPropsSI(k, "T", t_db + 273.15, "P", P, "D", t_dp + 273.15)
                              for k in ("W", "R", "B")})
    for t_db, t_dp in [(25, 13.9), (30, 20)]
]
dry_wet_bulb = HAPropsSI("B", "T", 298.15, "P", P, "R", 0)

print(json.dumps(dict(
    coolPropVersion=CoolProp.__version__,
    coolPropGitRevision=CoolProp.__gitrevision__,
    units="SI (K, Pa, J/kg, kg/kg, m3/kg) as returned by CoolProp; cp in kJ/(kg K)",
    cpFit=dict(coefficients=coefficients, maxRelativeDeviation=float(np.abs(fit / cp0 - 1).max())),
    cp0=cp_points,
    standardAir=standard,
    psychrometer=psychrometer,
    dewPoint=dew_point,
    dryAirWetBulbKAt25C=dry_wet_bulb,
), indent=2))
