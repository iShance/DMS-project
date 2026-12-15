/*
=============================================================================
AgriPulse - 05_feature_views.sql
=============================================================================
Feature views on the Gold star schema. Mining reads ONLY these documented views.

    gold.vw_ml_dataset    the star flattened into one table (EDA, notebooks,
                          src.mining.data.load_ml_dataset(source="sql"))
    gold.features_shock   keys + model features + label, read by the classifier
                          (python -m src.mining.score)
Run after 03_gold.sql.
=============================================================================
*/

USE AgriPulse;
GO

-- ---------------------------------------------------------------------------
-- Flat analytical view. GRAIN: one row per country x crop x year.
-- ---------------------------------------------------------------------------
CREATE OR ALTER VIEW gold.vw_ml_dataset AS
SELECT
    c.country_name,
    c.iso3,
    c.region,
    cr.crop_name,
    cr.crop_group,
    y.year,
    y.decade,
    b.climate_band,
    b.temp_band,
    b.rain_band,
    w.weather_condition,
    w.temp_state,
    w.moisture_state,
    f.yield_hg_ha,
    f.prev_yield_hg_ha,
    f.yoy_change_pct,
    f.baseline_yield_hg_ha,
    f.yield_dev_pct,
    f.is_shock,
    f.prev_yield_dev_pct,
    f.prev_is_shock,
    f.prev2_yield_dev_pct,
    f.hist_shock_rate_10y,
    f.hist_dev_sd_10y,
    f.yield_trend_pct,
    f.trend_gap_pct,
    f.rainfall_mm,
    f.rain_dev_pct,
    f.rain_is_imputed,
    f.avg_temp_c,
    f.temp_anomaly_c,
    f.pesticides_tonnes,
    f.pesticide_intensity,
    f.pesticide_yoy_pct,
    f.era5_temp_c,
    f.era5_temp_anomaly_c,
    f.era5_temp_z,
    f.humidity_pct,
    f.humidity_anomaly_pp,
    f.precip_mm,
    f.precip_anomaly_pct,
    f.precip_z,
    f.temp_max_c,
    f.temp_min_c,
    f.wind_speed_ms,
    f.wind_speed_max_ms,
    f.humidity_z,
    f.temp_max_z,
    f.temp_min_z,
    f.wind_speed_z,
    f.prev_precip_z,
    f.prev_humidity_z
FROM gold.fact_crop_year f
JOIN gold.dim_country c       ON c.country_key = f.country_key
JOIN gold.dim_crop cr         ON cr.crop_key = f.crop_key
JOIN gold.dim_year y          ON y.year_key = f.year_key
LEFT JOIN gold.dim_climate_band b ON b.climate_band_key = f.climate_band_key
LEFT JOIN gold.dim_weather_condition w ON w.weather_condition_key = f.weather_condition_key;
GO

-- ---------------------------------------------------------------------------
-- Feature view for shock classification.
-- GRAIN: one row per country x crop x year (= gold.fact_crop_year).
-- No feature uses the current year's yield: last year's outcome is known before
-- the season; climate, weather and input features are annual values of the
-- harvest's own calendar year (in-season detection, not a pre-season forecast).
--   climate   rain_dev_pct, temp_anomaly_c, pesticide_intensity
--   context   rainfall_mm (aridity level), crop_name, region
--   history   prev_yield_dev_pct, prev_is_shock (last year's outcome)
--   weather   era5_temp_anomaly_c, era5_temp_z, humidity_anomaly_pp,
--             precip_anomaly_pct, precip_z, temp_max_c, temp_min_c,
--             wind_speed_ms, wind_speed_max_ms, weather_condition
--             (annual values of the same calendar year as the harvest)
--   weather z humidity_z, temp_max_z, temp_min_z, wind_speed_z (the year
--             against the country's own past), prev_precip_z, prev_humidity_z
--             (last year's moisture)
--   series    prev2_yield_dev_pct, hist_shock_rate_10y, hist_dev_sd_10y,
--   history   yield_trend_pct, trend_gap_pct (the 10 years before the crop-year)
--   label     is_shock
-- Feature sets A-F in src/mining/helpers.py are subsets of these columns.
-- ---------------------------------------------------------------------------
CREATE OR ALTER VIEW gold.features_shock AS
SELECT
    f.country_key,
    f.crop_key,
    f.year_key,
    c.country_name,
    cr.crop_name,
    c.region,
    f.year_key           AS year,
    f.rain_dev_pct,
    f.temp_anomaly_c,
    f.pesticide_intensity,
    f.rainfall_mm,
    f.prev_yield_dev_pct,
    f.prev_is_shock,
    f.era5_temp_anomaly_c,
    f.era5_temp_z,
    f.humidity_anomaly_pp,
    f.precip_z,
    f.precip_anomaly_pct,
    f.temp_max_c,
    f.temp_min_c,
    f.wind_speed_ms,
    f.wind_speed_max_ms,
    w.weather_condition,
    f.humidity_z,
    f.temp_max_z,
    f.temp_min_z,
    f.wind_speed_z,
    f.prev_precip_z,
    f.prev_humidity_z,
    f.prev2_yield_dev_pct,
    f.hist_shock_rate_10y,
    f.hist_dev_sd_10y,
    f.yield_trend_pct,
    f.trend_gap_pct,
    f.is_shock
FROM gold.fact_crop_year f
JOIN gold.dim_country c ON c.country_key = f.country_key
JOIN gold.dim_crop cr   ON cr.crop_key = f.crop_key
LEFT JOIN gold.dim_weather_condition w ON w.weather_condition_key = f.weather_condition_key;
GO
