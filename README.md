# Benchmark Watch

Where every carrier on the ACA individual market sits against the subsidy
benchmark, in every HealthCare.gov rating area, and how that moved between plan
years 2026 and 2027. Built from the CMS Health Insurance Exchange Public Use
Files with SQL (DuckDB) and Python.

**Dashboard:** https://saraabia.github.io/benchmark-watch/

## Findings: Oscar, 2026 to 2027

| | 2026 | 2027 |
|---|---|---|
| HealthCare.gov rating areas with an Oscar silver plan | 102 | 124 |
| At or below the benchmark | 40 (39%) | 30 (24%) |
| Lowest-cost silver in the area | 35 | 17 |
| Median distance of Oscar's cheapest silver from the benchmark | +1.2% | +8.1% |
| Shared areas where Oscar is cheaper than Ambetter | 53 of 101 | 28 of 120 |

- Oscar expanded for 2027: 22 new rating areas, including South Carolina, and no exits.
- Over the same year its silver pricing moved away from the benchmark. In the 101
  areas where Oscar and Ambetter both sold silver in both years, Oscar's cheapest
  silver rose a median 11.5%, the benchmark 9.0% and Ambetter's 4.7%.
- Ambetter (Centene) is the competitor that matters most here. It sells in 120 of
  Oscar's 124 rating areas, and in 77 of the 94 areas where Oscar is above the
  benchmark, Ambetter is at or below it.
- Against UnitedHealthcare and Elevance, Oscar stays the cheaper option in most
  shared areas in both years.
- Cigna (7 of these states in 2026) and CareSource (3) filed no individual plans
  in them for 2027.

Every figure above was computed twice: by the SQL pipeline and by
`verify_independent.py`, a separate plain-Python pass over the raw CSVs that
shares no code with it. They agree.

## Why the benchmark

The ACA sets a household's premium tax credit from the **second-lowest-cost
silver plan (SLCSP)** in its area. A subsidised buyer pays a fixed share of
income for that plan, and every dollar a plan sits above it is paid in full by
the buyer. So a carrier's distance from the benchmark, not its headline premium,
decides whether it is a live option in a market. A carrier can raise rates less
than last year and still lose ground if its rivals raise them even less, because
the benchmark moves with them.

## Run it

```
python3 fetch.py        # downloads the four PUFs, records URL + SHA-256 of each
python3 run.py          # builds, validates (stops on any failure), computes position
python3 verify_independent.py   # recomputes the headline figures without the SQL
python3 build_dashboard.py      # writes docs/index.html from out/findings.json
```

`python3 make_fixture.py && python3 run.py --fixture` runs the same SQL against
a small synthetic dataset with known answers (see Validation).

## What it produces

| Table | Grain | What it answers |
|---|---|---|
| `benchmark` | area x year | Lowest and second-lowest silver premium in each rating area |
| `carrier_position` | issuer x area x year | Each legal entity against the benchmark |
| `brand_position` | brand x area x year | Each brand a shopper sees, ranked among brands |
| `oscar_yoy` | area | Oscar's movement: entered, exited, gained or lost the benchmark, rank change |
| `head_to_head` | rival x year | Share of shared areas where Oscar is cheaper, and the median gap |
| `benchmark_holders` | brand x year | Who sits at or below the benchmark where Oscar is above it |

## Sources

| File | Publisher | Rows used |
|---|---|---|
| Rate PUF, PY2026 and PY2027 | CMS / CCIIO | 43,832 and 41,480 rows at age 40 |
| Plan Attributes PUF, PY2026 and PY2027 | CMS / CCIIO | 22,059 and 20,076 plan variants |

https://www.cms.gov/marketplace/resources/data/public-use-files.
`out/manifest.json` records the URL, byte count and SHA-256 of each file.

## Method, and the decisions behind it

**Comparison point: age 40, non-tobacco, individual tier.** Every carrier prices
off the same federal age curve, so a 40-year-old rate orders carriers the same
way the full curve does.

**Tobacco.** Where a plan files one rate for both statuses, CMS records
`Tobacco = 'No Preference'`. Where it files a surcharge, CMS records
`Tobacco User/Non-Tobacco User` and puts the non-tobacco rate in
`IndividualRate`. So `IndividualRate` is the non-tobacco premium under both
labels and both are kept. In this data the second label covers 42,871 of the
85,312 age-40 rows: filtering on a plain `Non-Tobacco User` label, which does not
exist in the file, would drop half the market without an error.

**The join, and the trap in it.** The Rate PUF keys on the 14-character standard
component id. The Plan Attributes PUF repeats that component once per
cost-sharing-reduction variant, so joining on the component id alone fans every
rate row out several times. The plan dimension pins one variant per component,
and a validation check asserts the row count after the join equals the count
before it.

**Brands, not legal entities.** One company often files under several issuer
IDs: in Oscar's states, Ambetter appears under a different entity name in almost
every state and UnitedHealthcare under 17 issuer IDs. Carriers are rolled up to
the brand a shopper sees (`sql/30_oscar.sql`) so one company cannot take several
ranks in the same rating area. Each state's Blue Cross plan is an independent
company and is grouped only under the label "Local Blue plan".

**Sentinel premiums** for cells where a plan is not offered are dropped before
any `MIN()`.

## Validation

Nine checks run before any figure is reported, and the pipeline stops on any
failure:

1. `join_fanout`: row count after the plan join equals the count before it
2. `dim_plan_grain`: one row per plan year x component
3. `fact_rate_grain`: one premium per plan year x component x rating area
4. `premium_not_null`: every market row carries a positive premium
5. `metal_populated`: no null metal level, which would drop plans from the silver set
6. `unexplained_orphans`: under 1% of rate rows unmatched for no stated reason
7. `both_years_present`: two plan years loaded
8. `premium_plausible`: median age-40 premium in a sane band
9. `source_reconciliation`: raw row counts match the totals CMS's own datastore
   (data.healthcare.gov) reports for the same four files

The SQL is also proven against `fixture/`, a synthetic dataset in the exact PUF
schema that plants the traps above on purpose (variant fan-out, duplicate tobacco
filings, sentinel premiums, dental plans) and has hand-computed answers. Every
number in it is invented, and none is reported as a finding.

As an outside check, the average benchmark across all HealthCare.gov rating
areas here rose 12.5% for 2027, against 12.6% in KFF's enrollment-weighted
national figure ($625 to $704). Alabama matches KFF almost exactly ($644 and $710
here, $645 and $712 at KFF).

## Limits on comparability

- **HealthCare.gov states only.** States that run their own exchange are not in
  these files, including large markets such as California, New York,
  Pennsylvania, Illinois and Georgia.
- **Rating area, not county.** The real benchmark is set by which plans serve a
  given county or ZIP. Where a carrier serves only part of a rating area, the
  local benchmark can differ. Joining the Service Area PUF would resolve it.
- **Not weighted by enrollment.** Every rating area counts the same, which is
  why simple averages run high in states like Arizona, where sparsely populated
  rural areas are expensive.
- **Premium is not price to the buyer**, and says nothing about network breadth
  or benefits. Deductible and out-of-pocket maximum are carried through for
  context.
- **Filed rates are an offer, not a result.** No enrollment or market share.

## Next steps

- **County-level benchmark** from the Service Area PUF, to remove the
  rating-area approximation.
- **SERFF rate filings.** The PUFs give the approved rate, not the reasoning.
  Filing justifications carry the trend, morbidity and administrative-load
  assumptions behind each number. Attaching them to the movements computed here
  would turn "who moved" into "why".
- **Enrollment weighting** from the CMS Open Enrollment county PUF.

## Layout

```
fetch.py                download the PUFs, record provenance
run.py                  run the pipeline, stop on any failed check
verify_independent.py   recompute the headline figures without the SQL
make_fixture.py         build the synthetic test dataset
build_dashboard.py      inject out/findings.json into the dashboard template
sql/10_base.sql         typed views, plan dimension, rate fact, joined market
sql/11_validate.sql     the nine checks
sql/20_position.sql     benchmark, carrier position, year-over-year movement
sql/30_oscar.sql        brand rollup, Oscar's position, head to head, holders
dashboard/template.html the dashboard page
docs/index.html         the built dashboard, served by GitHub Pages
out/manifest.json       URL, size and SHA-256 of every input file
out/findings.json       the figures the dashboard shows
```
