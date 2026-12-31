"""uv run --python 3.12 --with iapws==1.5.5 python Scripts/export_valve_reference.py"""
import json
from pathlib import Path

import iapws
from iapws import IAPWS97

assert iapws.__version__ == "1.5.5"
rows = []
for name, p1, t1, p2, pe, eta in [
    ("main-steam-wet-exhaust", 16.7, 538, 15, 0.005, 0.88),
    ("industrial-steam", 3.5, 330, 1.2, 0.1, 0.85),
    ("superheated-exhaust", 3.5, 450, 2, 0.5, 0.9),
    ("liquid-heating", 10, 30, 0.1, None, None),
    ("flashing-water", 3.5, 220, 0.3, None, None),
]:
    a = IAPWS97(P=p1, T=t1 + 273.15)
    b = IAPWS97(P=p2, h=a.h)
    row = dict(name=name, inletPressureMPa=p1, inletTempC=t1, outletPressureMPa=p2,
               inletEnthalpy=a.h, outletTempC=b.T - 273.15, outletQuality=b.x,
               entropyIncrease=b.s - a.s, exergyLoss=298.15 * (b.s - a.s),
               temperatureDrop=t1 + 273.15 - b.T, relativePressureLoss=(p1 - p2) / p1,
               exhaustPressureMPa=pe, isentropicEfficiency=eta)
    if pe is not None:
        s0 = IAPWS97(P=pe, s=a.s)
        s1 = IAPWS97(P=pe, s=b.s)
        w0, w1 = eta * (a.h - s0.h), eta * (a.h - s1.h)
        row.update(noValveIdealH=s0.h, throttledIdealH=s1.h,
                   noValveWork=w0, throttledWork=w1, workLoss=w0 - w1,
                   noValveActualH=a.h - w0, throttledActualH=a.h - w1)
    rows.append(row)
result = dict(generator="Scripts/export_valve_reference.py", iapwsVersion=iapws.__version__,
              units="MPa absolute, C, kJ/kg, kJ/(kg K); exergy at T0=298.15 K", cases=rows)
path = Path(__file__).resolve().parents[1] / "Tests/SteamKitTests/Fixtures/iapws-valve.json"
path.write_text(json.dumps(result, indent=2, allow_nan=False) + "\n")
print(f"Exported {len(rows)} valve cases: {path}")
