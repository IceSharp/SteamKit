"""uv run --python 3.12 --with iapws==1.5.5 python Scripts/export_heater_reference.py"""
import json
from pathlib import Path

import iapws
from iapws import IAPWS97

assert iapws.__version__ == "1.5.5"


def balance(p, steam, fw_p, ti, to, td, flow, drains=(), loss=0):
    a, b = IAPWS97(P=fw_p, T=ti + 273.15), IAPWS97(P=fw_p, T=to + 273.15)
    d = IAPWS97(P=p, T=td + 273.15)
    q = flow / 3.6 * (b.h - a.h)
    qd = sum(m / 3.6 * (h - d.h) for m, h in drains)
    extraction = (q + loss - qd) / (steam.h - d.h) * 3.6
    return dict(ttd=IAPWS97(P=p, x=0).T - 273.15 - to, dca=td - ti,
                heatKW=q, incomingHeatKW=qd, extractionTH=extraction,
                totalDrainTH=extraction + sum(m for m, _ in drains),
                inletH=a.h, outletH=b.h, drainH=d.h)


performance = []
for name, p, st, x, fp, ti, to, td, flow, drains, loss in [
    ("high-pressure", 3.5, 330, None, 20, 180, 230, 185, 1000, [], 50),
    ("negative-ttd", 3.5, 330, None, 20, 200, 245, 205, 1000, [], 0),
    ("low-pressure-wet-steam-cascade", 0.1, None, 0.95, 1, 50, 90, 55, 2000,
     [(30, IAPWS97(P=0.5, T=413.15).h)], 0),
]:
    steam = IAPWS97(P=p, T=st + 273.15) if st is not None else IAPWS97(P=p, x=x)
    performance.append(dict(name=name, steamPressureMPa=p, steamTempC=st, steamQuality=x,
        feedwaterPressureMPa=fp, inletTempC=ti, outletTempC=to, drainTempC=td,
        flowTH=flow, incomingDrains=[dict(flowTH=m, enthalpyKJPerKg=h) for m, h in drains],
        heatLossKW=loss, expected=balance(p, steam, fp, ti, to, td, flow, drains, loss)))

ls, hs = IAPWS97(P=0.5, T=493.15), IAPWS97(P=2, T=573.15)
results = []
for cascade in [False, True]:
    base_h = balance(2, hs, 10, 145, 200, 150, 1000)
    actual_h = balance(2, hs, 10, 135, 200, 140, 1000)
    base_d = [(base_h["extractionTH"], base_h["drainH"])] if cascade else []
    actual_d = [(actual_h["extractionTH"], actual_h["drainH"])] if cascade else []
    base_l = balance(0.5, ls, 10, 100, 145, 105, 1000, base_d)
    actual_l = balance(0.5, ls, 10, 100, 135, 110, 1000, actual_d)
    dm_l = actual_l["extractionTH"] - base_l["extractionTH"]
    dm_h = actual_h["extractionTH"] - base_h["extractionTH"]
    wl = (ls.h - IAPWS97(P=0.005, s=ls.s).h) * 0.85 * 0.95
    wh = (hs.h - IAPWS97(P=0.005, s=hs.s).h) * 0.85 * 0.95
    power = (dm_l * wl + dm_h * wh) / 3.6
    results.append(dict(cascade=cascade, baselineLower=base_l, actualLower=actual_l,
        baselineHigher=base_h, actualHigher=actual_h, lowerChangeTH=dm_l, higherChangeTH=dm_h,
        lowerRemainingWork=wl, higherRemainingWork=wh, powerLossKW=power,
        coalChangeKgPerH=power * 3600 / (0.4 * 29307.6)))

# Synthetic measurements from a prescribed enthalpy mixture, not a temperature average.
bypasses = []
for name, p, ti, th, fraction, flow in [
    ("high-pressure-mix", 20, 180, 280, 0.17, 1000),
    ("low-pressure-mix", 1, 50, 140, 0.08, 2000),
]:
    hc = IAPWS97(P=p, T=ti + 273.15).h
    hh = IAPWS97(P=p, T=th + 273.15).h
    hm = fraction * hc + (1 - fraction) * hh
    tm = IAPWS97(P=p, h=hm).T - 273.15
    bypasses.append(dict(name=name, pressureMPa=p, coldTempC=ti, hotTempC=th,
        mixedTempC=tm, fraction=fraction, flowTH=flow,
        deficitKW=flow / 3.6 * (hh - hm)))

# Temperature screening (HeaterAnalyzer.screenTemperatures): Tsat from the shell pressure only;
# None marks a measurement that is not available, so the dependent result must be absent too.
def tsat(p):
    return IAPWS97(P=p, x=0).T - 273.15


screening = []
for name, p, ti, to, td in [
    ("hp-complete", 3.9, 212, 246.5, 217.6),
    ("lp-vacuum-shell", 0.02, 50, 57.3, 55.0),
    ("ttd-only", 5.9, None, 276, None),
    ("dca-and-rise-without-pressure", None, 100, 124.6, 105.6),
    ("subcooling-only", 0.25, None, None, 105.6),
]:
    ts = tsat(p) if p is not None else None
    screening.append(dict(name=name, shellPressureMPa=p, inletTempC=ti, outletTempC=to, drainTempC=td,
        expected=dict(
            saturationTempC=ts,
            ttd=ts - to if ts is not None and to is not None else None,
            dca=td - ti if td is not None and ti is not None else None,
            rise=to - ti if to is not None and ti is not None else None,
            subcooling=ts - td if ts is not None and td is not None else None)))

# Deterministic app samples (illustrative operating points, not plant data or design values).
samples = []
for name, preset, p, st, fp, ti, to, td, flow, drains in [
    ("hp-heater", "highPressure", 3.9, 335, 19.5, 212, 246.5, 217.6, 950, []),
    ("lp-heater", "lowPressure", 0.25, 180, 1.6, 100, 124.6, 105.6, 750, []),
    ("negative-ttd", "highPressure", 5.9, 380, 20, 246.5, 276, 252, 950, []),
    ("ttd-high", "highPressure", 3.9, 335, 19.5, 212, 240, 217.6, 950, []),
    ("cascade-drain", "highPressure", 3.9, 335, 19.5, 212, 246.5, 217.6, 950, [(68, 1095.4)]),
]:
    steam = IAPWS97(P=p, T=st + 273.15)
    expected = balance(p, steam, fp, ti, to, td, flow, drains)
    expected.update(saturationTempC=tsat(p), subcooling=tsat(p) - td, steamH=steam.h)
    samples.append(dict(name=name, preset=preset, steamPressureMPa=p, steamTempC=st,
        feedwaterPressureMPa=fp, inletTempC=ti, outletTempC=to, drainTempC=td, flowTH=flow,
        incomingDrains=[dict(flowTH=m, enthalpyKJPerKg=h) for m, h in drains], expected=expected))

result = dict(generator="Scripts/export_heater_reference.py", iapwsVersion=iapws.__version__,
    units="MPa absolute, C, kJ/kg, t/h, kW; coal kg/h at eta_m=0.4 and LHV=29307.6 kJ/kg",
    performance=performance, deterioration=results, bypass=bypasses,
    screening=screening, samples=samples)
path = Path(__file__).resolve().parents[1] / "Tests/SteamKitTests/Fixtures/iapws-heater.json"
path.write_text(json.dumps(result, indent=2, allow_nan=False) + "\n")
print(f"Exported {len(performance)} performance, {len(results)} deterioration and {len(bypasses)} mixing cases: {path}")
