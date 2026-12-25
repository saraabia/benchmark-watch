"""
Build a small synthetic dataset in the exact shape of the CMS Exchange PUFs,
so the SQL can be proven correct before the real files are available.

This is a TEST FIXTURE. Every number in it is invented. Nothing from this file
is ever reported as a finding; it exists only to check that the joins, the
de-duplication, the sentinel filter and the window functions behave.

It deliberately contains the three traps the real data sets:
  1. CSR variant fan-out   each component repeated 4x in plan attributes
  2. duplicate rate rows   one plan filed under two tobacco labels
  3. sentinel premiums     9999.00 rows for cells where a plan is not offered
"""
import csv
import os

HERE = os.path.dirname(os.path.abspath(__file__))
FX = os.path.join(HERE, "fixture")
os.makedirs(FX, exist_ok=True)

PLAN_COLS = [
    "BusinessYear", "StateCode", "IssuerId", "IssuerMarketPlaceMarketingName",
    "StandardComponentId", "PlanId",
    "PlanMarketingName", "MetalLevel", "PlanType", "MarketCoverage",
    "DentalOnlyPlan", "CSRVariationType", "ServiceAreaId", "NetworkId",
    "TEHBDedInnTier1Individual", "TEHBInnTier1IndividualMOOP",
]
RATE_COLS = [
    "BusinessYear", "StateCode", "IssuerId", "PlanId", "RatingAreaId",
    "Tobacco", "Age", "IndividualRate",
]

VARIANTS = [
    ("01", "Standard Plan On Exchange"),
    ("02", "Zero Cost Sharing Plan Variation"),
    ("03", "Limited Cost Sharing Plan Variation"),
    ("00", "Standard Plan Off Exchange"),
]

# (year, state, area, issuer, component, name, metal, premium)
# Silver premiums per area are chosen so the benchmark is unambiguous.
ROWS = [
    # --- 2026, FL Rating Area 1: four silver carriers ---
    (2026, "FL", "Rating Area 1", "11111", "11111FL0010001", "Alpha Silver",  "Silver", 400.00),
    (2026, "FL", "Rating Area 1", "22222", "22222FL0010001", "Bravo Silver",  "Silver", 420.00),  # SLCSP
    (2026, "FL", "Rating Area 1", "33333", "33333FL0010001", "Cobalt Silver", "Silver", 455.00),
    (2026, "FL", "Rating Area 1", "44444", "44444FL0010001", "Delta Silver",  "Silver", 500.00),
    (2026, "FL", "Rating Area 1", "11111", "11111FL0010002", "Alpha Gold",    "Gold",   520.00),
    (2026, "FL", "Rating Area 1", "22222", "22222FL0010002", "Bravo Gold",    "Gold",   540.00),

    # --- 2027, FL Rating Area 1: Cobalt cuts under the benchmark, Delta exits ---
    (2027, "FL", "Rating Area 1", "11111", "11111FL0010001", "Alpha Silver",  "Silver", 430.00),
    (2027, "FL", "Rating Area 1", "22222", "22222FL0010001", "Bravo Silver",  "Silver", 465.00),
    (2027, "FL", "Rating Area 1", "33333", "33333FL0010001", "Cobalt Silver", "Silver", 441.00),  # SLCSP
    (2027, "FL", "Rating Area 1", "55555", "55555FL0010001", "Echo Silver",   "Silver", 480.00),  # entered
    (2027, "FL", "Rating Area 1", "11111", "11111FL0010002", "Alpha Gold",    "Gold",   560.00),

    # --- 2026, TX Rating Area 7 ---
    (2026, "TX", "Rating Area 7", "11111", "11111TX0070001", "Alpha Silver",  "Silver", 390.00),
    (2026, "TX", "Rating Area 7", "33333", "33333TX0070001", "Cobalt Silver", "Silver", 412.00),  # SLCSP
    (2026, "TX", "Rating Area 7", "66666", "66666TX0070001", "Foxtrot Silver","Silver", 450.00),

    # --- 2027, TX Rating Area 7: Alpha slips to third ---
    (2027, "TX", "Rating Area 7", "11111", "11111TX0070001", "Alpha Silver",  "Silver", 448.00),
    (2027, "TX", "Rating Area 7", "33333", "33333TX0070001", "Cobalt Silver", "Silver", 405.00),
    (2027, "TX", "Rating Area 7", "66666", "66666TX0070001", "Foxtrot Silver","Silver", 430.00),  # SLCSP
]


def main():
    by_year_plans, by_year_rates = {}, {}

    for (yr, st, area, issuer, comp, name, metal, prem) in ROWS:
        plans = by_year_plans.setdefault(yr, {})
        # Trap 1: emit every CSR variant for this component.
        if comp not in plans:
            plans[comp] = []
            for suffix, csr in VARIANTS:
                plans[comp].append({
                    "BusinessYear": yr, "StateCode": st, "IssuerId": issuer,
                    "IssuerMarketPlaceMarketingName": "Oscar Insurance Company" if issuer == "33333" else f"Carrier {issuer}",
                    "StandardComponentId": comp, "PlanId": f"{comp}-{suffix}",
                    "PlanMarketingName": name, "MetalLevel": metal, "PlanType": "EPO",
                    "MarketCoverage": "Individual", "DentalOnlyPlan": "No",
                    "CSRVariationType": csr, "ServiceAreaId": f"{st}S001",
                    "NetworkId": f"{st}N001",
                    "TEHBDedInnTier1Individual": "$5,000",
                    "TEHBInnTier1IndividualMOOP": "$9,200",
                })

        rates = by_year_rates.setdefault(yr, [])
        base = {"BusinessYear": yr, "StateCode": st, "IssuerId": issuer,
                "PlanId": comp, "RatingAreaId": area}
        # The age band around the comparison point, so the age filter is exercised.
        for age, mult in (("21", 0.72), ("40", 1.00), ("64", 2.40)):
            rates.append({**base, "Tobacco": "No Preference", "Age": age,
                          "IndividualRate": f"{prem * mult:.2f}"})
        # Trap 2: the same plan also filed under the separate-tobacco label,
        # which carries the non-tobacco rate in IndividualRate.
        rates.append({**base, "Tobacco": "Tobacco User/Non-Tobacco User", "Age": "40",
                      "IndividualRate": f"{prem:.2f}"})
        # Trap 3: sentinel row for an area this plan is not sold in.
        rates.append({**base, "RatingAreaId": "Rating Area 99",
                      "Tobacco": "No Preference", "Age": "40",
                      "IndividualRate": "9999.00"})

    # A dental-only and a small-group row that must be filtered out entirely.
    by_year_plans[2026]["99999FL0019999"] = [{
        "BusinessYear": 2026, "StateCode": "FL", "IssuerId": "99999",
        "IssuerMarketPlaceMarketingName": "Dental Co",
        "StandardComponentId": "99999FL0019999", "PlanId": "99999FL0019999-01",
        "PlanMarketingName": "Dental Only", "MetalLevel": "High", "PlanType": "PPO",
        "MarketCoverage": "Individual", "DentalOnlyPlan": "Yes",
        "CSRVariationType": "Standard Plan On Exchange", "ServiceAreaId": "FLS001",
        "NetworkId": "FLN001", "TEHBDedInnTier1Individual": "$50",
        "TEHBInnTier1IndividualMOOP": "$350",
    }]
    by_year_rates[2026].append({
        "BusinessYear": 2026, "StateCode": "FL", "IssuerId": "99999",
        "PlanId": "99999FL0019999", "RatingAreaId": "Rating Area 1",
        "Tobacco": "No Preference", "Age": "40", "IndividualRate": "25.00"})

    for yr in sorted(by_year_plans):
        p = os.path.join(FX, f"plan_attributes_{yr}.csv")
        with open(p, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=PLAN_COLS)
            w.writeheader()
            for comp_rows in by_year_plans[yr].values():
                w.writerows(comp_rows)
        r = os.path.join(FX, f"rate_{yr}.csv")
        with open(r, "w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=RATE_COLS)
            w.writeheader()
            w.writerows(by_year_rates[yr])
        print(f"  {yr}: {sum(len(v) for v in by_year_plans[yr].values())} plan rows, "
              f"{len(by_year_rates[yr])} rate rows")


if __name__ == "__main__":
    main()
