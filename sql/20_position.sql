-- ---------------------------------------------------------------------------
-- 20_position.sql: competitive position by rating area.
--
-- Why the second-lowest-cost silver plan is the metric that matters:
-- the ACA sets each household's premium subsidy from the second-lowest-cost
-- silver plan in its rating area. A carrier priced at or below that plan is
-- cheap for the subsidised buyer; a carrier priced above it is not, and the gap
-- is paid in full by the consumer. So a carrier's rank among silver plans in a
-- rating area, and its distance from the benchmark, decide whether it is a
-- live option in that market. This file computes both, for every carrier, in
-- every rating area, in both plan years.
-- ---------------------------------------------------------------------------

-- Rank every plan within its own state x rating area x metal x year contest.
CREATE OR REPLACE TABLE plan_rank AS
SELECT
    plan_year,
    state,
    rating_area,
    metal,
    issuer_id,
    component_id,
    plan_name,
    plan_type,
    premium,
    deductible_ind,
    moop_ind,
    RANK()       OVER w AS rank_in_metal,
    COUNT(*)     OVER w AS plans_in_metal,
    MIN(premium) OVER w AS lowest_in_metal,
    premium - MIN(premium) OVER w AS dollars_above_lowest
FROM market
WINDOW w AS (PARTITION BY plan_year, state, rating_area, metal ORDER BY premium);

-- The benchmark itself: second-lowest-cost silver premium per area and year.
-- NTH_VALUE over the ordered silver set, with the frame opened to the whole
-- partition so the second value is visible from the first row.
CREATE OR REPLACE TABLE benchmark AS
WITH silver AS (
    SELECT plan_year, state, rating_area, premium
    FROM market
    WHERE metal = 'Silver'
),
ordered AS (
    SELECT
        plan_year, state, rating_area,
        NTH_VALUE(premium, 2) OVER (
            PARTITION BY plan_year, state, rating_area
            ORDER BY premium
            ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING
        ) AS slcsp,
        MIN(premium) OVER (PARTITION BY plan_year, state, rating_area) AS lcsp,
        COUNT(*)     OVER (PARTITION BY plan_year, state, rating_area) AS silver_plans
    FROM silver
)
SELECT DISTINCT plan_year, state, rating_area, lcsp, slcsp, silver_plans
FROM ordered
WHERE slcsp IS NOT NULL;

-- Each carrier's best silver offer in each area, against the benchmark.
CREATE OR REPLACE TABLE carrier_position AS
WITH best_silver AS (
    SELECT
        plan_year, state, rating_area, issuer_id,
        MIN(premium) AS best_silver_premium
    FROM market
    WHERE metal = 'Silver'
    GROUP BY 1, 2, 3, 4
)
SELECT
    b.plan_year,
    b.state,
    b.rating_area,
    b.issuer_id,
    b.best_silver_premium,
    k.slcsp,
    k.lcsp,
    k.silver_plans,
    ROUND(b.best_silver_premium - k.slcsp, 2) AS dollars_vs_benchmark,
    ROUND(100.0 * (b.best_silver_premium - k.slcsp) / NULLIF(k.slcsp, 0), 2) AS pct_vs_benchmark,
    -- Carrier's standing among carriers (not plans) in this area.
    RANK() OVER (
        PARTITION BY b.plan_year, b.state, b.rating_area
        ORDER BY b.best_silver_premium
    ) AS carrier_rank,
    COUNT(*) OVER (
        PARTITION BY b.plan_year, b.state, b.rating_area
    ) AS carriers_in_area,
    CASE
        WHEN b.best_silver_premium <= k.lcsp  THEN 'lowest cost silver'
        WHEN b.best_silver_premium <= k.slcsp THEN 'at or below benchmark'
        ELSE 'above benchmark'
    END AS benchmark_standing
FROM best_silver b
JOIN benchmark k
  ON k.plan_year = b.plan_year
 AND k.state = b.state
 AND k.rating_area = b.rating_area;

-- ---------------------------------------------------------------------------
-- Year over year: how each carrier's position moved between the two plan years,
-- and where it entered or left a rating area. FULL JOIN so entries and exits
-- both survive; an inner join would hide exactly the movements worth reporting.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE TABLE position_yoy AS
WITH years AS (
    SELECT MIN(plan_year) AS y0, MAX(plan_year) AS y1 FROM carrier_position
),
prior AS (
    SELECT * FROM carrier_position WHERE plan_year = (SELECT y0 FROM years)
),
current AS (
    SELECT * FROM carrier_position WHERE plan_year = (SELECT y1 FROM years)
)
SELECT
    COALESCE(c.state, p.state)             AS state,
    COALESCE(c.rating_area, p.rating_area) AS rating_area,
    COALESCE(c.issuer_id, p.issuer_id)     AS issuer_id,
    p.plan_year            AS prior_year,
    c.plan_year            AS current_year,
    p.best_silver_premium  AS prior_premium,
    c.best_silver_premium  AS current_premium,
    ROUND(100.0 * (c.best_silver_premium - p.best_silver_premium)
          / NULLIF(p.best_silver_premium, 0), 2) AS premium_change_pct,
    p.carrier_rank         AS prior_rank,
    c.carrier_rank         AS current_rank,
    p.carrier_rank - c.carrier_rank         AS rank_improvement,
    p.benchmark_standing   AS prior_standing,
    c.benchmark_standing   AS current_standing,
    p.dollars_vs_benchmark AS prior_vs_benchmark,
    c.dollars_vs_benchmark AS current_vs_benchmark,
    CASE
        WHEN p.issuer_id IS NULL THEN 'entered'
        WHEN c.issuer_id IS NULL THEN 'exited'
        WHEN p.benchmark_standing = 'above benchmark'
             AND c.benchmark_standing <> 'above benchmark' THEN 'gained benchmark'
        WHEN p.benchmark_standing <> 'above benchmark'
             AND c.benchmark_standing = 'above benchmark' THEN 'lost benchmark'
        WHEN c.carrier_rank < p.carrier_rank THEN 'improved rank'
        WHEN c.carrier_rank > p.carrier_rank THEN 'lost rank'
        ELSE 'held'
    END AS movement
FROM current c
FULL JOIN prior p
  ON p.state = c.state
 AND p.rating_area = c.rating_area
 AND p.issuer_id = c.issuer_id;
