/*
=============================================================================
AgriPulse - src/quality/checks.sql
=============================================================================
Data-quality checks after a full load. Every query marked "-- check: <name>"
must return ZERO rows.

    python -m src.quality.run_checks    runs each check and prints PASS / FAIL
    pytest tests/test_sql.py            runs them as tests
    SSMS                                run this file against the AgriPulse database

The first check fails on an empty warehouse: the other checks look for bad
rows, and an empty table has none, so without it an unloaded warehouse would
pass every check.

Profiling queries (row counts, known source issues) are in profiling.sql.
=============================================================================
*/

USE AgriPulse;
GO

-- ===========================================================================
-- Load completeness: expect 0 rows
-- ===========================================================================

-- check: every_table_is_loaded
-- Tables of the load pipeline that are empty (run build_database.bat, or the
-- load procedures, to fill them)
SELECT s.name + '.' + t.name AS empty_table
FROM sys.tables t
JOIN sys.schemas s ON s.schema_id = t.schema_id
WHERE s.name IN ('ref', 'bronze', 'silver', 'gold')
  AND NOT (s.name = 'silver' AND t.name = 'reject_log')   -- may legitimately be empty
  AND NOT EXISTS (SELECT 1 FROM sys.partitions p
                  WHERE p.object_id = t.object_id AND p.index_id IN (0, 1) AND p.rows > 0);

-- ===========================================================================
-- ref, Bronze and Silver: expect 0 rows
-- ===========================================================================

-- check: raw_rows_have_provenance
SELECT 'ref.country' AS table_name FROM ref.country WHERE source_file IS NULL
UNION ALL SELECT 'ref.country_alias' FROM ref.country_alias WHERE source_file IS NULL
UNION ALL SELECT 'bronze.fao_yield' FROM bronze.fao_yield WHERE source_file IS NULL
UNION ALL SELECT 'bronze.wb_rainfall' FROM bronze.wb_rainfall WHERE source_file IS NULL
UNION ALL SELECT 'bronze.wb_temperature' FROM bronze.wb_temperature WHERE source_file IS NULL
UNION ALL SELECT 'bronze.fao_pesticides' FROM bronze.fao_pesticides WHERE source_file IS NULL;

-- check: raw_rows_equal_kept_rows_plus_rejects
-- Every ref and Bronze row is either kept in Silver or written to
-- silver.reject_log. Kept rows: rainfall counts observed cells (not imputed
-- ones), temperature counts the city records that were averaged plus the
-- weather-only rows.
WITH counts AS (
              SELECT 'ref.country' AS source_table,
                     (SELECT COUNT(*) FROM ref.country) AS raw_rows,
                     (SELECT COUNT(*) FROM silver.country) AS kept_rows
    UNION ALL SELECT 'ref.country_alias', (SELECT COUNT(*) FROM ref.country_alias),
                     (SELECT COUNT(*) FROM silver.country_alias)
    UNION ALL SELECT 'bronze.fao_yield', (SELECT COUNT(*) FROM bronze.fao_yield),
                     (SELECT COUNT(*) FROM silver.fao_yield)
    UNION ALL SELECT 'bronze.wb_rainfall', (SELECT COUNT(*) FROM bronze.wb_rainfall),
                     (SELECT COUNT(*) FROM silver.wb_rainfall WHERE is_imputed = 0)
    UNION ALL SELECT 'bronze.wb_temperature', (SELECT COUNT(*) FROM bronze.wb_temperature),
                     (SELECT SUM(n_records + n_weather_rows) FROM silver.wb_temperature)
    UNION ALL SELECT 'bronze.fao_pesticides', (SELECT COUNT(*) FROM bronze.fao_pesticides),
                     (SELECT COUNT(*) FROM silver.fao_pesticides)
)
SELECT c.source_table, c.raw_rows, c.kept_rows, r.rejected_rows
FROM counts c
CROSS APPLY (SELECT COUNT(*) AS rejected_rows FROM silver.reject_log l
             WHERE l.source_table = c.source_table) r
WHERE c.raw_rows <> c.kept_rows + r.rejected_rows;

-- check: country_iso3_unique
-- The weather columns are matched on ISO3, so it must identify one country
SELECT iso3, COUNT(*) AS n
FROM silver.country
GROUP BY iso3
HAVING COUNT(*) > 1;

-- check: yield_countries_in_reference
-- Yield countries that are missing from the country reference
SELECT DISTINCT y.country_name
FROM silver.fao_yield y
LEFT JOIN silver.country c ON c.country_name = y.country_name
WHERE c.country_name IS NULL;

-- check: aliases_point_to_reference
-- Aliases that point to a name not in the reference
SELECT a.*
FROM silver.country_alias a
LEFT JOIN silver.country c ON c.country_name = a.country_name
WHERE c.country_name IS NULL;

-- check: yield_positive
SELECT * FROM silver.fao_yield WHERE yield_hg_ha <= 0;

-- check: temperature_in_physical_range
SELECT * FROM silver.wb_temperature WHERE avg_temp_c NOT BETWEEN -30 AND 45;

-- check: rainfall_grid_complete
-- 33 years (1985-2017) for every rainfall country
SELECT country_name, COUNT(*) AS years
FROM silver.wb_rainfall
GROUP BY country_name
HAVING COUNT(*) <> 2017 - 1985 + 1;

-- check: climate_series_without_gaps
-- The moving 30-year normal in Silver counts rows, so every ERA5 series must
-- be a run of consecutive years
SELECT country_name, MIN(year) AS first_year, MAX(year) AS last_year, COUNT(*) AS years
FROM silver.wb_temperature
WHERE era5_temp_c IS NOT NULL
GROUP BY country_name
HAVING COUNT(*) <> MAX(year) - MIN(year) + 1;

-- check: weather_in_physical_range
SELECT country_name, year
FROM silver.wb_temperature
WHERE humidity_pct NOT BETWEEN 0 AND 100 OR precip_mm < 0 OR era5_temp_c NOT BETWEEN -60 AND 60
   OR wind_speed_ms < 0 OR wind_speed_max_ms < wind_speed_ms OR temp_min_c > temp_max_c;

-- ===========================================================================
-- Gold: expect 0 rows
-- ===========================================================================

-- check: fact_grain_unique
SELECT country_key, crop_key, year_key, COUNT(*) AS n
FROM gold.fact_crop_year
GROUP BY country_key, crop_key, year_key
HAVING COUNT(*) > 1;

-- check: fact_no_orphan_keys
SELECT f.*
FROM gold.fact_crop_year f
LEFT JOIN gold.dim_country c ON c.country_key = f.country_key
LEFT JOIN gold.dim_crop cr ON cr.crop_key = f.crop_key
LEFT JOIN gold.dim_year y ON y.year_key = f.year_key
LEFT JOIN gold.dim_climate_band b ON b.climate_band_key = f.climate_band_key
LEFT JOIN gold.dim_weather_condition w ON w.weather_condition_key = f.weather_condition_key
WHERE c.country_key IS NULL OR cr.crop_key IS NULL OR y.year_key IS NULL
   OR (f.climate_band_key IS NOT NULL AND b.climate_band_key IS NULL)
   OR (f.weather_condition_key IS NOT NULL AND w.weather_condition_key IS NULL);

-- check: fact_has_climate_band
SELECT * FROM gold.fact_crop_year WHERE climate_band_key IS NULL;

-- check: fact_weather_complete
-- The weather features are LEFT JOINed: prove that no crop-year lacks them
SELECT country_key, crop_key, year_key
FROM gold.fact_crop_year
WHERE weather_condition_key IS NULL
   OR era5_temp_c IS NULL OR era5_temp_anomaly_c IS NULL OR era5_temp_z IS NULL
   OR humidity_pct IS NULL OR humidity_anomaly_pp IS NULL
   OR precip_mm IS NULL OR precip_anomaly_pct IS NULL OR precip_z IS NULL
   OR temp_max_c IS NULL OR temp_min_c IS NULL
   OR wind_speed_ms IS NULL OR wind_speed_max_ms IS NULL
   OR humidity_z IS NULL OR temp_max_z IS NULL OR temp_min_z IS NULL OR wind_speed_z IS NULL
   OR prev_precip_z IS NULL OR prev_humidity_z IS NULL;

-- check: weather_condition_matches_rule
-- The condition agrees with the two z-scores (threshold 1 standard deviation), and
-- the raw file, Silver and Gold use the same label for the same country-year
SELECT c.country_name, f.year_key, f.era5_temp_z, f.precip_z, w.weather_condition
FROM gold.fact_crop_year f
JOIN gold.dim_country c ON c.country_key = f.country_key
JOIN silver.wb_temperature t ON t.country_name = c.country_name AND t.year = f.year_key
JOIN gold.dim_weather_condition w ON w.weather_condition_key = f.weather_condition_key
WHERE w.temp_state <> CASE WHEN f.era5_temp_z >= 1 THEN 'Hot'
                           WHEN f.era5_temp_z <= -1 THEN 'Cool' ELSE 'Normal' END
   OR w.moisture_state <> CASE WHEN f.precip_z <= -1 THEN 'Dry'
                               WHEN f.precip_z >= 1 THEN 'Wet' ELSE 'Normal' END
   OR ISNULL(t.weather_condition, '') <> w.weather_condition
UNION ALL
SELECT t.country_name, t.year, t.era5_temp_z, t.precip_z, b.weather_condition
FROM bronze.wb_temperature b
JOIN silver.wb_temperature t ON t.iso3 = b.iso3 AND t.year = TRY_CAST(b.year AS INT)
WHERE ISNULL(TRIM(b.weather_condition), '') <> ISNULL(t.weather_condition, '');

-- check: label_matches_threshold
-- Label consistent with the deviation (threshold -15 %)
SELECT *
FROM gold.fact_crop_year
WHERE (is_shock = 1 AND yield_dev_pct > -15)
   OR (is_shock = 0 AND yield_dev_pct <= -15);

-- check: feature_view_covers_fact
SELECT 'row count differs' AS problem
WHERE (SELECT COUNT(*) FROM gold.features_shock) <> (SELECT COUNT(*) FROM gold.fact_crop_year);

-- ===========================================================================
-- ml: expect 0 rows (also when nothing has been scored yet)
-- ===========================================================================

-- check: predictions_match_gold
-- Predictions are stored with Gold surrogate keys. If Gold was reloaded from other
-- data, the keys can point to other rows: then the latest run's predictions have no
-- fact row, or no longer reproduce the metrics stored with the run. Re-run
-- python -m src.mining.score
SELECT r.run_id, r.model_name
FROM ml.model_run r
CROSS APPLY (SELECT COUNT(*) AS n, COUNT(f.country_key) AS matched,
                    SUM(CASE WHEN p.predicted_shock = 1 AND f.is_shock = 1 THEN 1E0 ELSE 0E0 END) AS hits,
                    SUM(CASE WHEN f.is_shock = 1 THEN 1E0 ELSE 0E0 END) AS shocks,
                    SUM(CASE WHEN p.predicted_shock = 1 THEN 1E0 ELSE 0E0 END) AS alarms
             FROM ml.shock_prediction p
             LEFT JOIN gold.fact_crop_year f ON f.country_key = p.country_key
                  AND f.crop_key = p.crop_key AND f.year_key = p.year_key
             WHERE p.run_id = r.run_id AND p.model_name = r.model_name) x
WHERE r.generated_at = (SELECT MAX(generated_at) FROM ml.model_run)
  AND (x.n <> x.matched
       OR ABS(x.hits / NULLIF(x.shocks, 0) - r.test_recall) > 1e-9
       OR ABS(x.hits / NULLIF(x.alarms, 0) - r.test_precision) > 1e-9);

-- ===========================================================================
-- Audit: expect 0 rows
-- ===========================================================================

-- check: latest_run_of_each_procedure_succeeded
SELECT l.procedure_name, l.target_table, l.message
FROM audit.load_log l
WHERE l.status <> 'SUCCESS'
  AND l.batch_id IN (
      SELECT batch_id
      FROM (SELECT batch_id,
                   ROW_NUMBER() OVER (PARTITION BY procedure_name ORDER BY MAX(load_id) DESC) AS rn
            FROM audit.load_log
            GROUP BY procedure_name, batch_id) b
      WHERE rn = 1);
GO
