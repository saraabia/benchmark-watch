-- ---------------------------------------------------------------------------
-- 10_base.sql: analytic base tables for the ACA individual-market comparison
--
-- Source files (CMS/CCIIO Exchange PUFs, see out/manifest.json for the exact
-- URL, byte count and SHA-256 of every input):
--   rate_<year>.csv             Rate PUF, one row per plan x rating area x age x tobacco
--   plan_attributes_<year>.csv  Plan Attributes PUF, one row per plan variant
--
-- Grain note that drives every join below: the Rate PUF's PlanId is the
-- 14-character standard component id (e.g. 21989AK0030001). The Plan Attributes
-- PUF repeats that component once per cost-sharing-reduction variant, so its
-- PlanId carries a variant suffix (…-01, -02, -03). Joining on the component id
-- without pinning one variant fans every rate row out 3-6x. We pin the base
-- on-exchange variant and 11_validate.sql asserts the fan-out did not happen.
-- ---------------------------------------------------------------------------

-- Raw views over the CSVs. all_varchar keeps CMS's mixed types from silently
-- coercing; every cast below is deliberate and visible.
CREATE OR REPLACE VIEW rate_raw AS
SELECT * FROM read_csv_auto(getvariable('rate_glob'), all_varchar = true, union_by_name = true);

CREATE OR REPLACE VIEW plan_raw AS
SELECT * FROM read_csv_auto(getvariable('plan_glob'), all_varchar = true, union_by_name = true);

-- ---------------------------------------------------------------------------
-- Plan dimension: one row per plan year x standard component.
--
-- Filters, each one a stated scope decision:
--   MarketCoverage = 'Individual'   the role's market; excludes small group
--   DentalOnlyPlan = 'No'           stand-alone dental is a separate product
--   CSRVariationType pinned         collapses the variant fan-out to one row
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_plan AS
WITH ranked AS (
    SELECT
        CAST(BusinessYear AS INTEGER)        AS plan_year,
        StateCode                            AS state,
        IssuerId                             AS issuer_id,
        IssuerMarketPlaceMarketingName       AS issuer_name,
        StandardComponentId                  AS component_id,
        PlanMarketingName                    AS plan_name,
        MetalLevel                           AS metal,
        PlanType                             AS plan_type,
        ServiceAreaId                        AS service_area_id,
        NetworkId                            AS network_id,
        CSRVariationType                     AS csr_variation,
        TRY_CAST(REPLACE(REPLACE(TEHBDedInnTier1Individual, '$', ''), ',', '') AS DOUBLE)  AS deductible_ind,
        TRY_CAST(REPLACE(REPLACE(TEHBInnTier1IndividualMOOP, '$', ''), ',', '') AS DOUBLE) AS moop_ind,
        ROW_NUMBER() OVER (
            PARTITION BY BusinessYear, StandardComponentId
            ORDER BY
                -- prefer the plain on-exchange variant; fall back deterministically
                CASE
                    WHEN CSRVariationType ILIKE 'Standard Plan On Exchange%' THEN 0
                    WHEN CSRVariationType ILIKE '%On Exchange%'              THEN 1
                    WHEN CSRVariationType ILIKE '%Off Exchange%'             THEN 2
                    ELSE 3
                END,
                PlanId
        ) AS variant_rank
    FROM plan_raw
    WHERE MarketCoverage = 'Individual'
      AND DentalOnlyPlan = 'No'
)
SELECT * EXCLUDE (variant_rank)
FROM ranked
WHERE variant_rank = 1;

-- ---------------------------------------------------------------------------
-- Rate fact, cut to the single comparison point used throughout.
--
-- Age 40, non-tobacco, individual (not family tier). Age 40 is the conventional
-- reference age for marketplace premium comparison: it sits near the middle of
-- the 3:1 federal age curve, so a 40-year-old rate orders carriers the same way
-- the full curve does, without averaging across a state's age mix.
--
-- Tobacco: where a plan files a single rate for both statuses, CMS records
-- Tobacco = 'No Preference' and IndividualRate applies to everyone. Where a plan
-- files separately, CMS records Tobacco = 'Tobacco User/Non-Tobacco User', puts
-- the non-tobacco rate in IndividualRate and the surcharged rate in
-- IndividualTobaccoRate. So IndividualRate is the non-tobacco premium under
-- both labels, and both labels are kept. (Confirmed against the live PY2026
-- datastore; filtering on 'Non-Tobacco User' alone would silently drop every
-- plan that files a tobacco surcharge.)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TABLE fact_rate AS
SELECT
    CAST(BusinessYear AS INTEGER)   AS plan_year,
    StateCode                       AS state,
    IssuerId                        AS issuer_id,
    PlanId                          AS component_id,
    RatingAreaId                    AS rating_area,
    TRY_CAST(IndividualRate AS DOUBLE) AS premium
FROM rate_raw
WHERE Age = '40'
  AND Tobacco IN ('No Preference', 'Tobacco User/Non-Tobacco User')
  AND TRY_CAST(IndividualRate AS DOUBLE) IS NOT NULL
  -- CMS uses a sentinel far above any real premium for plans not offered to a
  -- given cell; drop it so it cannot win a MIN().
  AND TRY_CAST(IndividualRate AS DOUBLE) BETWEEN 1 AND 9000
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY BusinessYear, PlanId, RatingAreaId
    ORDER BY TRY_CAST(IndividualRate AS DOUBLE)
) = 1;

-- ---------------------------------------------------------------------------
-- Components deliberately excluded from dim_plan, kept so the orphan check can
-- tell an explained exclusion (stand-alone dental, small group) apart from a
-- rate row whose plan is genuinely missing from the attributes file. Without
-- this, every dental rate row would read as a broken join.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TABLE excluded_component AS
SELECT DISTINCT
    CAST(BusinessYear AS INTEGER) AS plan_year,
    StandardComponentId           AS component_id,
    CASE WHEN DentalOnlyPlan = 'Yes' THEN 'stand-alone dental'
         ELSE 'not individual market' END AS exclusion_reason
FROM plan_raw
WHERE DentalOnlyPlan = 'Yes'
   OR MarketCoverage <> 'Individual';

-- ---------------------------------------------------------------------------
-- The joined market: every individual-market plan priced in every rating area
-- it is sold in, with its metal level and issuer attached.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TABLE market AS
SELECT
    r.plan_year,
    r.state,
    r.rating_area,
    r.issuer_id,
    r.component_id,
    p.plan_name,
    p.metal,
    p.plan_type,
    p.deductible_ind,
    p.moop_ind,
    r.premium
FROM fact_rate r
JOIN dim_plan p
  ON p.plan_year = r.plan_year
 AND p.component_id = r.component_id;
