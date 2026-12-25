-- ---------------------------------------------------------------------------
-- 11_validate.sql: checks that run before any figure is reported.
--
-- Each row is one assertion. `status` is PASS or FAIL; the runner stops on any
-- FAIL so a broken join can never reach the dashboard. The checks are the ones
-- that actually bite on this data: variant fan-out on the join, duplicate grain,
-- null denominators, and reconciliation of the joined market back to the raw
-- source row counts.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TABLE validation AS

-- 1. Join fan-out. If dim_plan still held multiple CSR variants per component,
--    market would carry more rows than fact_rate. They must match exactly.
SELECT
    'join_fanout' AS check_name,
    'market rows equal rate rows that found a plan' AS description,
    (SELECT COUNT(*) FROM market) AS observed,
    (SELECT COUNT(*) FROM fact_rate r WHERE EXISTS (
        SELECT 1 FROM dim_plan p
        WHERE p.plan_year = r.plan_year AND p.component_id = r.component_id)) AS expected,
    CASE WHEN (SELECT COUNT(*) FROM market) =
              (SELECT COUNT(*) FROM fact_rate r WHERE EXISTS (
                  SELECT 1 FROM dim_plan p
                  WHERE p.plan_year = r.plan_year AND p.component_id = r.component_id))
         THEN 'PASS' ELSE 'FAIL' END AS status

UNION ALL

-- 2. Grain of the plan dimension: one row per plan year x component.
SELECT
    'dim_plan_grain',
    'no duplicate plan_year + component_id in dim_plan',
    (SELECT COUNT(*) FROM (
        SELECT plan_year, component_id FROM dim_plan
        GROUP BY 1, 2 HAVING COUNT(*) > 1)),
    0,
    CASE WHEN (SELECT COUNT(*) FROM (
        SELECT plan_year, component_id FROM dim_plan
        GROUP BY 1, 2 HAVING COUNT(*) > 1)) = 0
         THEN 'PASS' ELSE 'FAIL' END

UNION ALL

-- 3. Grain of the rate fact: one premium per plan year x component x area.
SELECT
    'fact_rate_grain',
    'no duplicate plan_year + component_id + rating_area in fact_rate',
    (SELECT COUNT(*) FROM (
        SELECT plan_year, component_id, rating_area FROM fact_rate
        GROUP BY 1, 2, 3 HAVING COUNT(*) > 1)),
    0,
    CASE WHEN (SELECT COUNT(*) FROM (
        SELECT plan_year, component_id, rating_area FROM fact_rate
        GROUP BY 1, 2, 3 HAVING COUNT(*) > 1)) = 0
         THEN 'PASS' ELSE 'FAIL' END

UNION ALL

-- 4. No null or non-positive premiums survived into the joined market.
SELECT
    'premium_not_null',
    'every market row carries a positive premium',
    (SELECT COUNT(*) FROM market WHERE premium IS NULL OR premium <= 0),
    0,
    CASE WHEN (SELECT COUNT(*) FROM market WHERE premium IS NULL OR premium <= 0) = 0
         THEN 'PASS' ELSE 'FAIL' END

UNION ALL

-- 5. Every plan carries a metal level. A null metal would silently drop plans
--    out of the silver benchmark and understate the competitive set.
SELECT
    'metal_populated',
    'every market row carries a metal level',
    (SELECT COUNT(*) FROM market WHERE metal IS NULL OR TRIM(metal) = ''),
    0,
    CASE WHEN (SELECT COUNT(*) FROM market WHERE metal IS NULL OR TRIM(metal) = '') = 0
         THEN 'PASS' ELSE 'FAIL' END

UNION ALL

-- 6. Unexplained orphans: rate rows whose component is neither in dim_plan nor
--    in the deliberate exclusions. Dental and small-group rates are expected to
--    miss the join; anything else means the join key is wrong. Measured per
--    10,000 rate rows so the threshold reads as a rate, not a raw count.
SELECT
    'unexplained_orphans',
    'under 1% of rate rows are orphaned for no stated reason (per 10,000)',
    (SELECT CAST(COALESCE(10000.0 * SUM(CASE WHEN p.component_id IS NULL
                                              AND x.component_id IS NULL
                                         THEN 1 ELSE 0 END)
                 / NULLIF(COUNT(*), 0), 0) AS BIGINT)
     FROM fact_rate r
     LEFT JOIN dim_plan p
       ON p.plan_year = r.plan_year AND p.component_id = r.component_id
     LEFT JOIN excluded_component x
       ON x.plan_year = r.plan_year AND x.component_id = r.component_id),
    100,
    CASE WHEN (SELECT COALESCE(10000.0 * SUM(CASE WHEN p.component_id IS NULL
                                                   AND x.component_id IS NULL
                                              THEN 1 ELSE 0 END)
                      / NULLIF(COUNT(*), 0), 0)
               FROM fact_rate r
               LEFT JOIN dim_plan p
                 ON p.plan_year = r.plan_year AND p.component_id = r.component_id
               LEFT JOIN excluded_component x
                 ON x.plan_year = r.plan_year AND x.component_id = r.component_id) < 100
         THEN 'PASS' ELSE 'FAIL' END

UNION ALL

-- 7. Both plan years are present, otherwise the year-over-year view is empty.
SELECT
    'both_years_present',
    'market contains two distinct plan years',
    (SELECT COUNT(DISTINCT plan_year) FROM market),
    2,
    CASE WHEN (SELECT COUNT(DISTINCT plan_year) FROM market) = 2
         THEN 'PASS' ELSE 'FAIL' END

UNION ALL

-- 8. Premiums sit in a plausible band. Catches a decimal or units error that
--    would otherwise look like a real competitive move.
SELECT
    'premium_plausible',
    'median age-40 premium falls between $150 and $1,500',
    (SELECT CAST(MEDIAN(premium) AS BIGINT) FROM market),
    0,
    CASE WHEN (SELECT MEDIAN(premium) FROM market) BETWEEN 150 AND 1500
         THEN 'PASS' ELSE 'FAIL' END

UNION ALL

-- 9. Reconciliation to an independent source. The row totals below are the
--    counts CMS's own datastore returned for the same files through the
--    data.healthcare.gov query API (queried 2026-12-25). If the local files
--    do not match them exactly, a file is truncated, stale, or the wrong year.
SELECT
    'source_reconciliation',
    'raw row counts match the CMS datastore totals for all four files',
    (SELECT COUNT(*) FROM (
        SELECT 'plan' AS f, CAST(BusinessYear AS INTEGER) AS y, COUNT(*) AS n FROM plan_raw GROUP BY 1, 2
        UNION ALL
        SELECT 'rate40', CAST(BusinessYear AS INTEGER), COUNT(*) FROM rate_raw WHERE Age = '40' GROUP BY 1, 2
     ) got
     JOIN (VALUES ('plan', 2026, 22059), ('plan', 2027, 20076),
                  ('rate40', 2026, 43832), ('rate40', 2027, 41480)) AS cms(f, y, n)
       ON got.f = cms.f AND got.y = cms.y AND got.n = cms.n),
    4,
    CASE WHEN (SELECT COUNT(*) FROM (
        SELECT 'plan' AS f, CAST(BusinessYear AS INTEGER) AS y, COUNT(*) AS n FROM plan_raw GROUP BY 1, 2
        UNION ALL
        SELECT 'rate40', CAST(BusinessYear AS INTEGER), COUNT(*) FROM rate_raw WHERE Age = '40' GROUP BY 1, 2
     ) got
     JOIN (VALUES ('plan', 2026, 22059), ('plan', 2027, 20076),
                  ('rate40', 2026, 43832), ('rate40', 2027, 41480)) AS cms(f, y, n)
       ON got.f = cms.f AND got.y = cms.y AND got.n = cms.n) = 4
         THEN 'PASS' ELSE 'FAIL' END
;
