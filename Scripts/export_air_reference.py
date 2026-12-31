"""Export independent reference data; no CoolProp dependency in the Swift package.

uv run --python 3.12 --with CoolProp==7.2.0 python Scripts/export_air_reference.py
"""
import json
from pathlib import Path

import CoolProp
from CoolProp.CoolProp import HAPropsSI, HAProps_Aux, PropsSI

assert CoolProp.__version__ == "7.2.0"
cases = [
    ("low-temperature", 5, 101325, 0.8),
    ("room-temperature", 20, 101325, 0.5),
    ("summer", 35, 101325, 0.6),
    ("hot-humid", 60, 101325, 0.9),
    ("high-altitude", 15, 70000, 0.6),
    ("hot-air", 180, 101325, 0.005),
]
rows = []
for name, t, p, rh in cases:
    inputs = ("T", t + 273.15, "P", p, "R", rh)
    rows.append(dict(
        name=name, temperatureC=t, pressureMPa=p / 1e6, relativeHumidity=rh,
        humidityRatio=HAPropsSI("W", *inputs),
        density=1 / HAPropsSI("Vha", *inputs),
        enthalpy=HAPropsSI("H", *inputs) / 1000,
        dewPointC=HAPropsSI("D", *inputs) - 273.15,
        wetBulbC=HAPropsSI("B", *inputs) - 273.15,
        dryCp=PropsSI("CP0MASS", "T", t + 273.15, "P", p, "Air") / 1000,
        dryEnthalpy=(PropsSI("H", "T", t + 273.15, "P", p, "Air")
                     - PropsSI("H", "T", 273.15, "P", p, "Air")) / 1000,
        dryDensity=PropsSI("D", "T", t + 273.15, "P", p, "Air"),
    ))
result = dict(
    generator="Scripts/export_air_reference.py", coolPropVersion=CoolProp.__version__,
    coolPropGitRevision=CoolProp.__gitrevision__,
    source="https://coolprop.org/fluid_properties/HumidAir.html",
    units="C, MPa absolute, kg water/kg dry air, kg humid air/m3, kJ/kg dry air; dryCp kJ/(kg K)",
    cases=rows,
)
path = Path(__file__).resolve().parents[1] / "Tests/SteamKitTests/Fixtures/coolprop-air.json"
path.write_text(json.dumps(result, indent=2, allow_nan=False) + "\n")
print(f"Exported {len(rows)} cases using CoolProp {CoolProp.__version__}: {path}")

# D is a frost point below freezing; B must lie on the ice-wick branch.
# Keep these separate from the original six above-freezing regression cases.
ice_cases = [
    ("arctic", -80, 101325, 0.5),
    ("cold-low-pressure", -60, 10000, 0.8),
    ("cold-high-pressure", -40, 200000, 0.2),
    ("winter", -20, 101325, 0.5),
    ("winter-high-altitude", -10, 70000, 0.7),
    ("near-saturation", -5, 101325, 0.9),
    ("near-freezing", -0.1, 101325, 0.5),
    ("zero-dry-bulb", 0, 101325, 0.5),
    ("positive-dry-bulb", 2, 101325, 0.3),
    ("ice-saturated", -20, 101325, 1),
    ("near-zero-saturated", -0.01, 101325, 1),
    ("dry-subzero", -20, 101325, 0),
]
ice_rows = []
for name, t, p, rh in ice_cases:
    inputs = ("T", t + 273.15, "P", p, "R", rh)
    frost = HAPropsSI("D", *inputs) - 273.15 if rh > 0 else None
    bulb = HAPropsSI("B", *inputs) - 273.15
    assert (frost is None or frost < 0) and bulb < 0, (name, frost, bulb)
    ti = min(0, t)
    ice_rows.append(dict(
        name=name, temperatureC=t, pressureMPa=p / 1e6, relativeHumidity=rh,
        humidityRatio=HAPropsSI("W", *inputs),
        density=1 / HAPropsSI("Vha", *inputs),
        enthalpy=HAPropsSI("H", *inputs) / 1000,
        frostPointC=frost, iceBulbC=bulb,
        iceTemperatureC=ti,
        iceSaturationPressureMPa=HAProps_Aux("psub_Ice", ti + 273.15, p, 0)[0] / 1e6,
        iceEnthalpy=HAProps_Aux("h_Ice", ti + 273.15, p, 0)[0] / 1000,
        dryDensity=PropsSI("D", "T", t + 273.15, "P", p, "Air"),
    ))
ice_result = dict(result, cases=ice_rows)
ice_result["units"] = "C, MPa absolute, kg water/kg dry air, kg humid air/m3, kJ/kg dry air; iceEnthalpy kJ/kg ice"
ice_result["phaseConvention"] = "CoolProp uses ice below 273.16 K; D<0 is frost point, B<0 is ice-wick bulb. RH below 0 C is relative to ice."
ice_path = path.with_name("coolprop-ice-air.json")
ice_path.write_text(json.dumps(ice_result, indent=2, allow_nan=False) + "\n")
print(f"Exported {len(ice_rows)} ice cases using CoolProp {CoolProp.__version__}: {ice_path}")
