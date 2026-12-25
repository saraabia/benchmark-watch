-- ---------------------------------------------------------------------------
-- 30_oscar.sql: Oscar against its rivals, brand by brand.
--
-- Issuer IDs are legal entities, not competitors. Oscar files under two
-- entities in Ohio; Centene files Ambetter under a different entity name in
-- almost every state; UnitedHealthcare under seventeen issuer IDs. Ranking
-- issuer IDs would let one company occupy several places in the same rating
-- area. So carriers are first rolled up to the brand a shopper sees, and every
-- rank below is a rank among brands.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE TABLE carrier AS
SELECT
    plan_year,
    state,
    issuer_id,
    ANY_VALUE(issuer_name) AS issuer_name,
    CASE
        WHEN ANY_VALUE(issuer_name) ILIKE '%oscar%'              THEN 'Oscar'
        WHEN ANY_VALUE(issuer_name) ILIKE 'ambetter%'            THEN 'Ambetter (Centene)'
        WHEN ANY_VALUE(issuer_name) ILIKE '%unitedhealthcare%'   THEN 'UnitedHealthcare'
        WHEN ANY_VALUE(issuer_name) ILIKE 'cigna%'               THEN 'Cigna'
        WHEN ANY_VALUE(issuer_name) ILIKE 'molina%'              THEN 'Molina'
        WHEN ANY_VALUE(issuer_name) ILIKE 'anthem%'
          OR ANY_VALUE(issuer_name) ILIKE 'wellpoint%'           THEN 'Elevance (Anthem, Wellpoint)'
        WHEN ANY_VALUE(issuer_name) ILIKE '%blue cross%'
          OR ANY_VALUE(issuer_name) ILIKE '%bluecross%'
          OR ANY_VALUE(issuer_name) ILIKE '%blue care%'
          OR ANY_VALUE(issuer_name) ILIKE 'florida blue%'
          OR ANY_VALUE(issuer_name) ILIKE 'wellmark%'            THEN 'Local Blue plan'
        WHEN ANY_VALUE(issuer_name) ILIKE 'amerihealth caritas%'
          OR ANY_VALUE(issuer_name) ILIKE 'first choice next%'   THEN 'AmeriHealth Caritas'
        WHEN ANY_VALUE(issuer_name) = 'Medica'                   THEN 'Medica'
        ELSE ANY_VALUE(issuer_name)
    END AS brand
FROM dim_plan
GROUP BY plan_year, state, issuer_id;

-- Each brand's cheapest silver offer in each rating area, against the
-- benchmark, ranked among brands.
CREATE OR REPLACE TABLE brand_position AS
WITH best AS (
    SELECT m.plan_year, m.state, m.rating_area, c.brand,
           MIN(m.premium) AS best_silver
    FROM market m
    JOIN carrier c USING (plan_year, state, issuer_id)
    WHERE m.metal = 'Silver'
    GROUP BY ALL
)
SELECT
    b.plan_year, b.state, b.rating_area, b.brand, b.best_silver,
    k.lcsp, k.slcsp,
    ROUND(b.best_silver - k.slcsp, 2)                       AS dollars_vs_benchmark,
    ROUND(100.0 * (b.best_silver - k.slcsp) / k.slcsp, 2)   AS pct_vs_benchmark,
    RANK()   OVER (PARTITION BY b.plan_year, b.state, b.rating_area ORDER BY b.best_silver) AS brand_rank,
    COUNT(*) OVER (PARTITION BY b.plan_year, b.state, b.rating_area)                        AS brands_in_area,
    CASE
        WHEN b.best_silver <= k.lcsp  THEN 'lowest cost silver'
        WHEN b.best_silver <= k.slcsp THEN 'at or below benchmark'
        ELSE 'above benchmark'
    END AS standing
FROM best b
JOIN benchmark k USING (plan_year, state, rating_area);

-- Oscar's own rows, year against year. FULL JOIN keeps entries and exits.
CREATE OR REPLACE TABLE oscar_yoy AS
WITH o AS (SELECT * FROM brand_position WHERE brand = 'Oscar'),
p AS (SELECT * FROM o WHERE plan_year = 2026),
c AS (SELECT * FROM o WHERE plan_year = 2027)
SELECT
    COALESCE(c.state, p.state)             AS state,
    COALESCE(c.rating_area, p.rating_area) AS rating_area,
    p.best_silver  AS silver_2026,
    c.best_silver  AS silver_2027,
    p.slcsp        AS benchmark_2026,
    c.slcsp        AS benchmark_2027,
    ROUND(100.0 * (c.best_silver - p.best_silver) / p.best_silver, 2) AS oscar_change_pct,
    ROUND(100.0 * (c.slcsp - p.slcsp) / p.slcsp, 2)                   AS benchmark_change_pct,
    p.pct_vs_benchmark AS pct_vs_benchmark_2026,
    c.pct_vs_benchmark AS pct_vs_benchmark_2027,
    p.brand_rank   AS rank_2026,
    c.brand_rank   AS rank_2027,
    p.brands_in_area AS brands_2026,
    c.brands_in_area AS brands_2027,
    p.standing     AS standing_2026,
    c.standing     AS standing_2027,
    CASE
        WHEN p.brand IS NULL THEN 'entered'
        WHEN c.brand IS NULL THEN 'exited'
        WHEN p.standing = 'above benchmark' AND c.standing <> 'above benchmark' THEN 'gained benchmark'
        WHEN p.standing <> 'above benchmark' AND c.standing = 'above benchmark' THEN 'lost benchmark'
        WHEN c.brand_rank < p.brand_rank THEN 'improved rank'
        WHEN c.brand_rank > p.brand_rank THEN 'lost rank'
        ELSE 'held'
    END AS movement
FROM c
FULL JOIN p ON p.state = c.state AND p.rating_area = c.rating_area;

-- Head to head: in every rating area where Oscar and a rival both sell silver
-- in the same year, how often is Oscar the cheaper of the two, and by how much.
CREATE OR REPLACE TABLE head_to_head AS
SELECT
    r.plan_year,
    r.brand AS rival,
    COUNT(*) AS shared_areas,
    SUM(CASE WHEN o.best_silver < r.best_silver THEN 1 ELSE 0 END) AS oscar_cheaper,
    SUM(CASE WHEN o.best_silver = r.best_silver THEN 1 ELSE 0 END) AS tied,
    ROUND(100.0 * SUM(CASE WHEN o.best_silver < r.best_silver THEN 1 ELSE 0 END) / COUNT(*), 1) AS oscar_cheaper_pct,
    ROUND(MEDIAN(100.0 * (o.best_silver - r.best_silver) / r.best_silver), 2) AS median_oscar_gap_pct
FROM brand_position o
JOIN brand_position r
  ON r.plan_year = o.plan_year AND r.state = o.state AND r.rating_area = o.rating_area
WHERE o.brand = 'Oscar' AND r.brand <> 'Oscar'
GROUP BY 1, 2;

-- Where Oscar sits above the benchmark, who holds it.
CREATE OR REPLACE TABLE benchmark_holders AS
WITH above AS (
    SELECT plan_year, state, rating_area
    FROM brand_position
    WHERE brand = 'Oscar' AND standing = 'above benchmark'
),
holders AS (
    SELECT bp.plan_year, bp.state, bp.rating_area, bp.brand
    FROM brand_position bp
    JOIN above a USING (plan_year, state, rating_area)
    WHERE bp.standing <> 'above benchmark'
)
SELECT plan_year, brand,
       COUNT(*) AS areas_holding_benchmark_over_oscar
FROM holders
GROUP BY 1, 2;
