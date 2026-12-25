"""
Independent re-derivation of the headline figures, straight from the raw CSVs,
in plain Python with no DuckDB and no shared code with sql/. If this agrees with
the SQL pipeline, the numbers do not depend on a bug in either one.
"""
import csv
import os
import statistics
import sys
from collections import defaultdict

DATA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data")
TOBACCO_OK = {"No Preference", "Tobacco User/Non-Tobacco User"}


def plans(year):
    out = {}
    with open(os.path.join(DATA, f"plan_attributes_{year}.csv"), encoding="utf-8-sig", newline="") as f:
        for r in csv.DictReader(f):
            if r["MarketCoverage"] != "Individual" or r["DentalOnlyPlan"] != "No":
                continue
            out[r["StandardComponentId"]] = (r["IssuerMarketPlaceMarketingName"], r["MetalLevel"])
    return out


def silver_by_area(year, plan_map):
    best = {}  # (state, area, component) -> min premium
    with open(os.path.join(DATA, f"rate_{year}.csv"), encoding="utf-8-sig", newline="") as f:
        for r in csv.DictReader(f):
            if r["Age"] != "40" or r["Tobacco"] not in TOBACCO_OK:
                continue
            try:
                p = float(r["IndividualRate"])
            except ValueError:
                continue
            if not (1 <= p <= 9000):
                continue
            comp = r["PlanId"]
            info = plan_map.get(comp)
            if not info or info[1] != "Silver":
                continue
            k = (r["StateCode"], r["RatingAreaId"], comp)
            if k not in best or p < best[k]:
                best[k] = p
    areas = defaultdict(list)  # (state, area) -> [(premium, issuer_name)]
    for (st, ar, comp), p in best.items():
        areas[(st, ar)].append((p, plan_map[comp][0]))
    return areas


def summarize(year):
    pm = plans(year)
    areas = silver_by_area(year, pm)
    n_oscar = atbelow = lowest = 0
    gaps = []
    vs_amb_cheaper = vs_amb_shared = 0
    for key, rows in areas.items():
        prem = sorted(p for p, _ in rows)
        if len(prem) < 2:
            continue
        lcsp, slcsp = prem[0], prem[1]
        osc = [p for p, n in rows if "oscar" in n.lower()]
        if not osc:
            continue
        ob = min(osc)
        n_oscar += 1
        gaps.append(100 * (ob - slcsp) / slcsp)
        if ob <= lcsp:
            lowest += 1
        if ob <= slcsp:
            atbelow += 1
        amb = [p for p, n in rows if n.lower().startswith("ambetter")]
        if amb:
            vs_amb_shared += 1
            if ob < min(amb):
                vs_amb_cheaper += 1
    return {
        "year": year,
        "oscar_areas": n_oscar,
        "at_or_below_benchmark": atbelow,
        "lowest_cost_silver": lowest,
        "median_pct_vs_benchmark": round(statistics.median(gaps), 2),
        "ambetter_shared": vs_amb_shared,
        "oscar_cheaper_than_ambetter": vs_amb_cheaper,
    }


if __name__ == "__main__":
    for y in (2026, 2027):
        print(summarize(y))
        sys.stdout.flush()
