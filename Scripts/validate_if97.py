"""uv run --python 3.12 --with iapws==1.5.5 python Scripts/validate_if97.py

Extract the actual Swift coefficients; --candidate validates the four proposed
Region 1/3 corrections in memory BEFORE any Swift source is changed.
Reference: IAPWS R7-97(2012), https://iapws.org/public/documents/UWTF-/IF97-Rev.pdf
"""
import json
import math
from pathlib import Path
import re
import sys
import random

import iapws
from iapws import _iapws97Constants as C
from iapws import iapws97 as ref

ROOT = Path(__file__).resolve().parents[1]
candidate = "--candidate" in sys.argv
regions = {}

def terms(source, name, ideal=False):
    body = re.search(r"let " + name + r": \[\w+\] = \[(.*?)\n    \]", source, re.S)[1]
    if ideal:
        return [(int(j), float(n)) for j, n in re.findall(r"\(j:\s*(-?\d+),\s*n:\s*([-+\deE.]+)\)", body)]
    return [(int(i), int(j), float(n)) for i, j, n in re.findall(r"\(i:\s*(-?\d+),\s*j:\s*(-?\d+),\s*n:\s*([-+\deE.]+)\)", body)]

for region in (1, 2, 3, 5):
    path = ROOT / f"Sources/SteamKit/Regions/Region{region}.swift"
    if not path.exists():
        assert candidate and region == 5
        regions[5] = (list(zip(C.Region5_cp0_Jo, C.Region5_cp0_no)),
                      list(zip(C.Region5_Li, C.Region5_Lj, C.Region5_n)))
        continue
    source = path.read_text()
    if candidate and region == 1:
        source = source.replace("-0.68762131295581e-18", "-0.68762131295531e-18")
    if candidate and region == 5:
        source = source.replace("-0.32961632796417", "-0.32961626538917")
    if candidate and region == 3:
        for old, new in [("-0.20189915823501e1", "-0.20189915023570e1"),
                         ("Term(i:  7, j:  0,", "Term(i:  7, j:  2,"),
                         ("Term(i:  8, j:  1,", "Term(i:  8, j: 26,")]:
            source = source.replace(old, new)
    if region in (2, 5):
        ideal = terms(source, "idealTerms", True)
        residual = terms(source, "residualTerms")
        assert ideal == list(zip(getattr(C, f"Region{region}_cp0_Jo"), getattr(C, f"Region{region}_cp0_no")))
        regions[region] = (ideal, residual)
        actual = residual
    else:
        actual = terms(source, "terms" if region == 1 else "polyTerms")
        regions[region] = actual
    expected = list(zip(getattr(C, f"Region{region}_Li"), getattr(C, f"Region{region}_Lj"), getattr(C, f"Region{region}_n")))
    assert actual == expected, f"Region {region}: coefficient mismatch"

r3source = (ROOT / "Sources/SteamKit/Regions/Region3.swift").read_text()
log_n = float(re.search(r"logTermCoeff: Double =\s*([-+\deE.]+)", r3source)[1])
assert log_n == 1.0658070028513
b23 = [float(x) for x in re.findall(r"b23n\d: Double =\s*([-+\deE.]+)", r3source)]
assert b23 == [348.05185628969, -1.1671859879975, .0010192970039326, 572.54459862746, 13.91883977887]
r4source = (ROOT / "Sources/SteamKit/Regions/Region4.swift").read_text()
n = [float(x.strip()) for x in re.search(r"let n: \[Double\] = \[(.*?)\]", r4source, re.S)[1].split(",")]
assert n == [1167.0521452767, -724213.16703206, -17.073846940092, 12020.82470247, -3232555.0322333,
             14.91510861353, -4823.2657361591, 405113.40542057, -.23855557567849, 650.17534844798]
R = .461526

def gibbs(region, p, t):
    if region == 1:
        pi, tau = p / 16.53, 1386 / t
        x, y = 7.1 - pi, tau - 1.222
        g = sum(n * x**i * y**j for i, j, n in regions[1])
        gp = sum(-n*i*x**(i-1)*y**j for i, j, n in regions[1] if i)
        gt = sum(n*x**i*j*y**(j-1) for i, j, n in regions[1] if j)
    else:
        pi, tau = p, (540 if region == 2 else 1000) / t
        y = tau - .5 if region == 2 else tau
        ideal, residual = regions[region]
        g = math.log(pi) + sum(n*tau**j for j, n in ideal) + sum(n*pi**i*y**j for i, j, n in residual)
        gp = 1/pi + sum(n*i*pi**(i-1)*y**j for i, j, n in residual)
        gt = sum(n*j*tau**(j-1) for j, n in ideal if j) + sum(n*pi**i*j*y**(j-1) for i, j, n in residual if j)
    return dict(v=R*t*pi*gp/(p*1000), h=R*t*tau*gt, s=R*(tau*gt-g))

def helmholtz(rho, t):
    d, tau = rho/322, 647.096/t
    f = log_n*math.log(d) + sum(n*d**i*tau**j for i,j,n in regions[3])
    fd = log_n/d + sum(n*i*d**(i-1)*tau**j for i,j,n in regions[3] if i)
    ft = sum(n*d**i*j*tau**(j-1) for i,j,n in regions[3] if j)
    return dict(P=rho*R*t*d*fd/1000, h=R*t*(tau*ft+d*fd), s=R*(tau*ft-f), v=1/rho)

def psat(t):
    theta=t+n[8]/(t-n[9])
    a=theta**2+n[0]*theta+n[1]
    b=n[2]*theta**2+n[3]*theta+n[4]
    c=n[5]*theta**2+n[6]*theta+n[7]
    return (2*c/(-b+math.sqrt(b*b-4*a*c)))**4

def tsat(p):
    beta=p**.25
    e=beta**2+n[2]*beta+n[5]
    f=n[0]*beta**2+n[3]*beta+n[6]
    g=n[1]*beta**2+n[4]*beta+n[7]
    d=2*g/(-f-math.sqrt(f*f-4*e*g))
    return (n[9]+d-math.sqrt((n[9]+d)**2-4*(n[8]+n[9]*d)))/2

checks=[]
def check(label, actual, expected):
    error=abs(actual/expected-1)
    assert math.isfinite(actual) and error < 1e-6, (label, actual, expected, error)
    checks.append(dict(label=label, actual=float(actual), expected=float(expected), relativeError=float(error)))

for r, cases in {
    1:[(3,300,.00100215168,115.331273,.392294792),(80,300,.000971180894,184.142828,.368563852),(3,500,.00120241800,975.542239,2.58041912)],
    2:[(.0035,300,39.4913866,2549.91145,8.52238967),(.0035,700,92.3015898,3335.68375,10.1749996),(30,700,.00542946619,2631.49474,5.17540298)],
    5:[(.5,1500,1.38455090,5219.76855,9.65408875),(30,1500,.0230761299,5167.23514,7.72970133),(30,2000,.0311385219,6571.22604,8.53640523)]
}.items():
    for p,t,v,h,s in cases:
        actual=gibbs(r,p,t)
        for k,value in dict(v=v,h=h,s=s).items():
            check(f"R{r} P={p} T={t} {k}",actual[k],value)
            check(f"iapws R{r} P={p} T={t} {k}",actual[k],getattr(ref,f"_Region{r}")(t,p)[k])
for rho,t,p,h,s in [(500,650,25.5837018,1863.43019,4.05427273),(200,650,22.2930643,2375.12401,4.85438792),(500,750,78.3095639,2258.68845,4.46971906)]:
    actual=helmholtz(rho,t)
    for k,value in dict(P=p,h=h,s=s).items():
        check(f"R3 rho={rho} T={t} {k}",actual[k],value)
        check(f"iapws R3 rho={rho} T={t} {k}",actual[k],ref._Region3(rho,t)[k])
for t,p in [(300,.00353658941),(500,2.63889776),(600,12.3443146)]:
    check(f"Psat T={t}",psat(t),p)
    check(f"iapws Psat T={t}",psat(t),ref._PSat_T(t))
for p,t in [(.1,372.755919),(1,453.035632),(10,584.149488)]:
    check(f"Tsat P={p}",tsat(p),t)
    check(f"iapws Tsat P={p}",tsat(p),ref._TSat_P(p))
check("B23 T=623.15",b23[0]+b23[1]*623.15+b23[2]*623.15**2,16.5291643)
check("B23 inverse",b23[3]+math.sqrt((16.5291642526-b23[4])/b23[2]),623.15)

report=dict(iapwsVersion=iapws.__version__, candidate=candidate, checks=checks,
            maximumRelativeError=max(c["relativeError"] for c in checks))
(ROOT/"Validation"/("candidate-checks.json" if candidate else "if97-checks.json")).write_text(json.dumps(report,indent=2)+"\n")
print(f"PASS: {len(checks)} comparisons, maximum relative error {report['maximumRelativeError']:.3e}; iapws {iapws.__version__}")

if not candidate:
    # Fixed seed + region boundaries + near-critical inputs; reference full PT
    # solver is independent of the Swift solver and its chosen density brackets.
    rng = random.Random(97)
    inputs = [(p, t) for t in [273.15, 300, 500, 623.15, 623.1501, 640, 647,
               647.095, 647.096, 647.097, 650, 700, 750, 800, 863.15, 1000,
               1073.15, 1073.1501, 1500, 2000, 2273.15]
              for p in [.001, .0035, .1, 1, 3, 16.53, 17, 20, 21, 22, 22.064, 25, 30, 50, 80, 100]
              if t <= 1073.15 or p <= 50]
    inputs += [(rng.uniform(16.54,100),rng.uniform(623.151,863.149)) for _ in range(400)]
    inputs += [(p, t) for t in [647.095,647.0959,647.0961,647.097]
               for p in [22.0637,22.0639,22.064,22.0641,22.0643]]
    fixtures=[]
    for p,t in inputs:
        r=ref.IAPWS97(P=p,T=t)
        fixtures.append(dict(p=p,t=t,region=r.region,h=r.h,s=r.s,v=r.v))
    directory=ROOT/"Tests/SteamKitTests/Fixtures"
    directory.mkdir(exist_ok=True)
    (directory/"iapws-pt.json").write_text(json.dumps(fixtures,indent=2)+"\n")
    print(f"Generated {len(fixtures)} independent iapws PT fixtures")
    endpoints=[]
    for p in [17,20,21,22,22.063,22.0639]:
        for x in [0,1]:
            r=ref.IAPWS97(P=p,x=x)
            endpoints.append(dict(p=p,x=x,h=r.h,s=r.s,v=r.v))
    (directory/"iapws-saturation-endpoints.json").write_text(json.dumps(endpoints,indent=2)+"\n")
    print(f"Generated {len(endpoints)} independent saturated endpoint fixtures")
