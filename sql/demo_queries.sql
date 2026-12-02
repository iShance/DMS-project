/*
=============================================================================
AgriPulse - demo_queries.sql
=============================================================================
Queries to run in SSMS during the presentation, one layer at a time.
Select a block with the mouse and press F5 (Execute) to run only that block.
Never run a whole layer script (01_bronze.sql, 02_silver.sql, 03_gold.sql):
that drops and recreates its tables, so they are empty until the next load.
The same queries are at the end of each layer report in docs/.
=============================================================================
*/

USE AgriPulse;
GO

-- ===========================================================================
-- REF: master data written by the team (not a source, so not in Bronze)
-- ===========================================================================

-- 210 conformed countries (ISO3, World Bank region) and 41 name aliases
SELECT 'ref.country' AS table_name, COUNT(*) AS row_count FROM ref.country
UNION ALL SELECT 'ref.country_alias', COUNT(*) FROM ref.country_alias;

-- ===========================================================================
-- BRONZE: the four source files, every column as text (one table per source)
-- ===========================================================================

-- the four Bronze tables and their row counts
SELECT 'bronze.fao_yield' AS table_name, COUNT(*) AS row_count FROM bronze.fao_yield
UNION ALL SELECT 'bronze.wb_rainfall', COUNT(*) FROM bronze.wb_rainfall
UNION ALL SELECT 'bronze.wb_temperature', COUNT(*) FROM bronze.wb_temperature
UNION ALL SELECT 'bronze.fao_pesticides', COUNT(*) FROM bronze.fao_pesticides;

-- the raw yield file, every column is text
SELECT TOP 10 * FROM bronze.fao_yield;

-- the temperature table carries humidity, wind speed and the rest of the year's weather
SELECT year, country, avg_temp, humidity_pct, wind_speed_ms, precip_mm, temp_max_c, temp_min_c, record_type
FROM bronze.wb_temperature WHERE iso3 = 'MAR' AND year BETWEEN '2003' AND '2008' ORDER BY year;

-- every file load is logged
SELECT target_table, rows_loaded, status, end_time
FROM audit.load_log
WHERE procedure_name IN ('ref.load_reference', 'bronze.load_bronze')
ORDER BY load_id DESC;

-- blank rainfall cells: 774
SELECT COUNT(*) AS blank_cells FROM bronze.wb_rainfall
WHERE NULLIF(TRIM(REPLACE(average_rain_fall_mm_per_year, CHAR(13), '')), '') IS NULL;

-- ===========================================================================
-- SILVER: cleaned, typed, one name per country, nothing lost silently
-- ===========================================================================

-- every rejected row, by reason (6,849 rows in total)
SELECT source_table, reason, COUNT(*) AS row_count
FROM silver.reject_log GROUP BY source_table, reason;

-- 1988 is missing from the rainfall file: filled with Egypt's average and flagged
SELECT * FROM silver.wb_rainfall
WHERE country_name = 'Egypt' AND year BETWEEN 1986 AND 1990;

-- the most city records averaged into one country-year
SELECT TOP 5 country_name, year, avg_temp_c, n_records FROM silver.wb_temperature ORDER BY n_records DESC;

-- temperature with humidity, wind speed and the weather condition of the same year
SELECT country_name, year, avg_temp_c, humidity_pct, wind_speed_ms, weather_condition, precip_mm, temp_max_c, temp_min_c
FROM silver.wb_temperature WHERE country_name = 'Morocco' AND year BETWEEN 2003 AND 2008 ORDER BY year;

-- 41 spellings mapped to one official country name
SELECT * FROM silver.country_alias;

-- ===========================================================================
-- GOLD: the star schema
-- ===========================================================================

-- the star flattened into one table
SELECT TOP 10 * FROM gold.vw_ml_dataset ORDER BY country_name, crop_name, year;

-- 16,339 crop-years and 1,667 shocks
SELECT COUNT(*) AS crop_years, SUM(CAST(is_shock AS INT)) AS shocks
FROM gold.fact_crop_year;

-- the weather-condition dimension: 3 temperature states x 3 moisture states
SELECT * FROM gold.dim_weather_condition;

-- shock rate by region
SELECT c.region, 100.0 * AVG(CAST(f.is_shock AS FLOAT)) AS shock_rate_pct
FROM gold.fact_crop_year f
JOIN gold.dim_country c ON c.country_key = f.country_key
GROUP BY c.region ORDER BY shock_rate_pct DESC;

-- shock rate by weather condition: hot and dry years have the most shocks
SELECT weather_condition, SUM(crop_years) AS crop_years,
       CAST(100.0 * SUM(shocks) / SUM(crop_years) AS DECIMAL(5,1)) AS shock_rate_pct
FROM semantic.v_shock_rate_by_weather
GROUP BY weather_condition ORDER BY shock_rate_pct DESC;

-- the worked example: Morocco, wheat, 2002-2008 (2005 and 2007 were drought years)
SELECT country_name, crop_name, year, yield_hg_ha, baseline_yield_hg_ha, yield_dev_pct, is_shock,
       precip_mm, precip_anomaly_pct, precip_z, weather_condition
FROM gold.vw_ml_dataset
WHERE country_name = 'Morocco' AND crop_name = 'Wheat' AND year BETWEEN 2002 AND 2008
ORDER BY year;

-- more OLAP (ROLLUP, CUBE, PIVOT, slice, dice, drill-down): open sql/06_analytics.sql
-- all data-quality checks (each must return no rows): open src/quality/checks.sql
