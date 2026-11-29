/*
=============================================================================
AgriPulse - 06_analytics.sql
=============================================================================
Business queries (OLAP) on the Gold star schema: roll-up, cube, pivot, slice,
dice and drill-down of the shock rate by crop, region, decade, climate band
and weather condition. Each query starts with its question and the grain of
its result.
=============================================================================
*/

USE AgriPulse;
GO

-- ---------------------------------------------------------------------------
-- Q1. Roll-up: region -> crop group -> crop  (GROUPING() labels the subtotals)
--     Question: where are shocks most frequent, from region down to crop?
--     Grain: one row per region x crop group x crop, plus subtotal rows.
-- ---------------------------------------------------------------------------
SELECT
    CASE WHEN GROUPING(c.region) = 1 THEN '(All regions)' ELSE c.region END          AS region,
    CASE WHEN GROUPING(cr.crop_group) = 1 THEN '(All groups)' ELSE cr.crop_group END  AS crop_group,
    CASE WHEN GROUPING(cr.crop_name) = 1 THEN '(All crops)' ELSE cr.crop_name END     AS crop_name,
    COUNT(*)                                        AS crop_years,
    SUM(CAST(f.is_shock AS INT))                    AS shocks,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct
FROM gold.fact_crop_year f
JOIN gold.dim_country c ON c.country_key = f.country_key
JOIN gold.dim_crop cr   ON cr.crop_key = f.crop_key
GROUP BY ROLLUP (c.region, cr.crop_group, cr.crop_name)
ORDER BY GROUPING(c.region), c.region, GROUPING(cr.crop_group), cr.crop_group,
         GROUPING(cr.crop_name), cr.crop_name;

-- ---------------------------------------------------------------------------
-- Q2. Cube: crop group x decade, every combination of subtotals
--     Question: has the shock rate of each crop group changed by decade?
--     Grain: one row per crop group x decade, plus every subtotal.
-- ---------------------------------------------------------------------------
SELECT
    CASE WHEN GROUPING(cr.crop_group) = 1 THEN '(All)' ELSE cr.crop_group END AS crop_group,
    CASE WHEN GROUPING(y.decade) = 1 THEN '(All)' ELSE y.decade END           AS decade,
    COUNT(*)                                                   AS crop_years,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct,
    CAST(AVG(f.temp_anomaly_c) AS DECIMAL(5,2))                AS avg_temp_anomaly_c
FROM gold.fact_crop_year f
JOIN gold.dim_crop cr ON cr.crop_key = f.crop_key
JOIN gold.dim_year y  ON y.year_key = f.year_key
GROUP BY CUBE (cr.crop_group, y.decade)
ORDER BY GROUPING(cr.crop_group), cr.crop_group, GROUPING(y.decade), y.decade;

-- ---------------------------------------------------------------------------
-- Q3. Pivot: shock rate (%) per region and five-year period
--     Question: how did each region's shock rate move over time?
--     Grain: one row per region, one column per five-year period.
-- ---------------------------------------------------------------------------
SELECT region, [1990-1994], [1995-1999], [2000-2004], [2005-2009], [2010-2014]
FROM (
    SELECT c.region, y.five_year_period, 100.0 * f.is_shock AS shock
    FROM gold.fact_crop_year f
    JOIN gold.dim_country c ON c.country_key = f.country_key
    JOIN gold.dim_year y    ON y.year_key = f.year_key
) src
PIVOT (AVG(shock) FOR five_year_period IN
       ([1990-1994], [1995-1999], [2000-2004], [2005-2009], [2010-2014])) p
ORDER BY region;

-- ---------------------------------------------------------------------------
-- Q4. Slice: climate band (country climate normal) vs. shock rate
--     Question: which climates have the most shocks?
--     Grain: one row per climate band.
-- ---------------------------------------------------------------------------
SELECT
    b.climate_band,
    COUNT(DISTINCT f.country_key)                              AS countries,
    COUNT(*)                                                   AS crop_years,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct,
    CAST(AVG(f.yield_dev_pct) AS DECIMAL(6,1))                 AS avg_yield_dev_pct
FROM gold.fact_crop_year f
JOIN gold.dim_climate_band b ON b.climate_band_key = f.climate_band_key
GROUP BY b.climate_band, b.climate_band_key
ORDER BY shock_rate_pct DESC;

-- ---------------------------------------------------------------------------
-- Q5. Dice: hot-anomaly years (> +1 C vs 1961-1990) for cereals in
--     Sub-Saharan Africa, compared with all other cereal-years there
--     Question: do hot years raise the shock rate of Sub-Saharan cereals?
--     Grain: one row per anomaly group (hot / other).
-- ---------------------------------------------------------------------------
SELECT
    CASE WHEN f.temp_anomaly_c > 1 THEN 'anomaly > +1 C' ELSE 'anomaly <= +1 C' END AS temperature,
    COUNT(*)                                                   AS crop_years,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct
FROM gold.fact_crop_year f
JOIN gold.dim_country c ON c.country_key = f.country_key
JOIN gold.dim_crop cr   ON cr.crop_key = f.crop_key
WHERE c.region = 'Sub-Saharan Africa'
  AND cr.crop_group = 'Cereals'
GROUP BY CASE WHEN f.temp_anomaly_c > 1 THEN 'anomaly > +1 C' ELSE 'anomaly <= +1 C' END;

-- ---------------------------------------------------------------------------
-- Q6. Drill-down: the 15 most shock-prone country x crop series
--     (at least 15 observed years)
--     Question: which individual country-crop series are most shock-prone?
--     Grain: one row per country x crop (top 15).
-- ---------------------------------------------------------------------------
SELECT TOP (15)
    c.country_name,
    cr.crop_name,
    COUNT(*)                                                   AS years,
    SUM(CAST(f.is_shock AS INT))                               AS shocks,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct,
    CAST(MIN(f.yield_dev_pct) AS DECIMAL(6,1))                 AS worst_dev_pct
FROM gold.fact_crop_year f
JOIN gold.dim_country c ON c.country_key = f.country_key
JOIN gold.dim_crop cr   ON cr.crop_key = f.crop_key
GROUP BY c.country_name, cr.crop_name
HAVING COUNT(*) >= 15
ORDER BY shock_rate_pct DESC, shocks DESC;

-- ---------------------------------------------------------------------------
-- Q7. Shock persistence: P(shock this year | shock last year)
--     Question: does a shock tend to follow a shock?
--     Grain: one row per value of last year's label.
-- ---------------------------------------------------------------------------
SELECT
    f.prev_is_shock,
    COUNT(*)                                                   AS crop_years,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct
FROM gold.fact_crop_year f
WHERE f.prev_is_shock IS NOT NULL
GROUP BY f.prev_is_shock;

-- ---------------------------------------------------------------------------
-- Q8. Worst global shock years: share of crop-years in shock, by year
--     Question: which years were worst worldwide?
--     Grain: one row per year.
-- ---------------------------------------------------------------------------
SELECT
    y.year,
    COUNT(*)                                                   AS crop_years,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct,
    CAST(AVG(f.temp_anomaly_c) AS DECIMAL(5,2))                AS avg_temp_anomaly_c
FROM gold.fact_crop_year f
JOIN gold.dim_year y ON y.year_key = f.year_key
GROUP BY y.year
ORDER BY y.year;

-- ---------------------------------------------------------------------------
-- Q9. Slice: weather condition of the year vs. shock rate
--     Question: do hot, dry or wet years have more shocks?
--     Grain: one row per weather condition (ERA5 temperature and precipitation
--     vs the country's previous 30 years).
-- ---------------------------------------------------------------------------
SELECT
    w.weather_condition,
    COUNT(*)                                                   AS crop_years,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct,
    CAST(AVG(f.precip_anomaly_pct) AS DECIMAL(6,1))            AS avg_precip_anomaly_pct,
    CAST(AVG(f.humidity_anomaly_pp) AS DECIMAL(5,2))           AS avg_humidity_anomaly_pp,
    CAST(AVG(f.temp_max_c) AS DECIMAL(5,1))                    AS avg_temp_max_c
FROM gold.fact_crop_year f
JOIN gold.dim_weather_condition w ON w.weather_condition_key = f.weather_condition_key
GROUP BY w.weather_condition, w.weather_condition_key
ORDER BY shock_rate_pct DESC;

-- ---------------------------------------------------------------------------
-- Q10. Pivot: shock rate (%) per moisture state (columns) and crop group
--      Question: which crops suffer most in dry years?
--      Grain: one row per crop group.
-- ---------------------------------------------------------------------------
SELECT crop_group,
       CAST([Dry] AS DECIMAL(5,1))    AS dry_pct,
       CAST([Normal] AS DECIMAL(5,1)) AS normal_pct,
       CAST([Wet] AS DECIMAL(5,1))    AS wet_pct
FROM (
    SELECT cr.crop_group, w.moisture_state, 100.0 * CAST(f.is_shock AS FLOAT) AS shock
    FROM gold.fact_crop_year f
    JOIN gold.dim_crop cr             ON cr.crop_key = f.crop_key
    JOIN gold.dim_weather_condition w ON w.weather_condition_key = f.weather_condition_key
) src
PIVOT (AVG(shock) FOR moisture_state IN ([Dry], [Normal], [Wet])) p
ORDER BY crop_group;

-- ---------------------------------------------------------------------------
-- Q11. Dice: dry years for cereals in Sub-Saharan Africa, compared with the
--      other cereal-years there
--      Question: does a dry year raise the shock rate of Sub-Saharan cereals?
--      Grain: one row per moisture group (dry / not dry).
-- ---------------------------------------------------------------------------
SELECT
    CASE WHEN f.precip_z <= -1 THEN 'dry year (z <= -1)' ELSE 'other years' END AS moisture,
    COUNT(*)                                                   AS crop_years,
    CAST(100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS DECIMAL(5,1)) AS shock_rate_pct,
    CAST(AVG(f.precip_anomaly_pct) AS DECIMAL(6,1))            AS avg_precip_anomaly_pct
FROM gold.fact_crop_year f
JOIN gold.dim_country c ON c.country_key = f.country_key
JOIN gold.dim_crop cr   ON cr.crop_key = f.crop_key
WHERE c.region = 'Sub-Saharan Africa'
  AND cr.crop_group = 'Cereals'
GROUP BY CASE WHEN f.precip_z <= -1 THEN 'dry year (z <= -1)' ELSE 'other years' END;
GO
