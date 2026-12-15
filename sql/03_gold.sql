/*
=============================================================================
AgriPulse - 03_gold.sql
=============================================================================
Gold layer: star schema at the grain  country x crop x year  (1990-2013).
Run after 02_silver.sql.
    Part 1  dimensions and the fact table
    Part 2  gold.load_gold: yield history features, shock label, weather
            anomalies, star schema load
Load with:  EXEC gold.load_gold;

WARNING: executing this whole script drops and recreates the Gold tables,
so they are EMPTY until gold.load_gold runs again. In a presentation, select
one query and run only that; to rebuild everything run build_database.bat.
=============================================================================
*/

USE AgriPulse;
GO

/*
=============================================================================
Part 1: star schema tables
=============================================================================
Gold layer: star schema at the grain  country x crop x year  (1990-2013).

                         gold.dim_year
                               |
    gold.dim_country --- gold.fact_crop_year --- gold.dim_crop
                          |              |
            gold.dim_climate_band   gold.dim_weather_condition

The views that read this star schema for EDA and mining (gold.vw_ml_dataset,
gold.features_shock) are in sql/05_feature_views.sql.

Surrogate keys are assigned by gold.load_gold (ROW_NUMBER over the natural
key), so they are stable for a given Silver load. Foreign keys are not
declared, so every table can be TRUNCATEd on reload; referential integrity is
verified by src/quality/checks.sql instead.
=============================================================================
*/

IF OBJECT_ID('gold.fact_crop_year', 'U') IS NOT NULL DROP TABLE gold.fact_crop_year;
IF OBJECT_ID('gold.dim_country', 'U') IS NOT NULL DROP TABLE gold.dim_country;
IF OBJECT_ID('gold.dim_crop', 'U') IS NOT NULL DROP TABLE gold.dim_crop;
IF OBJECT_ID('gold.dim_year', 'U') IS NOT NULL DROP TABLE gold.dim_year;
IF OBJECT_ID('gold.dim_climate_band', 'U') IS NOT NULL DROP TABLE gold.dim_climate_band;
IF OBJECT_ID('gold.dim_weather_condition', 'U') IS NOT NULL DROP TABLE gold.dim_weather_condition;
GO

CREATE TABLE gold.dim_country (
    country_key         INT           NOT NULL PRIMARY KEY,
    country_name        NVARCHAR(100) NOT NULL,
    iso3                NVARCHAR(10),
    region              NVARCHAR(50),
    temp_normal_c       FLOAT,        -- mean annual temperature 1961-1990
    rainfall_normal_mm  FLOAT         -- long-term mean annual rainfall
);
GO

CREATE TABLE gold.dim_crop (
    crop_key       INT           NOT NULL PRIMARY KEY,
    crop_name      NVARCHAR(100) NOT NULL,
    fao_item_code  INT           NOT NULL,
    crop_group     NVARCHAR(30)  NOT NULL
);
GO

CREATE TABLE gold.dim_year (
    year_key          INT          NOT NULL PRIMARY KEY,   -- = calendar year
    year              INT          NOT NULL,
    decade            NVARCHAR(10) NOT NULL,               -- e.g. '1990s'
    five_year_period  NVARCHAR(10) NOT NULL                -- e.g. '1990-1994'
);
GO

CREATE TABLE gold.dim_climate_band (
    climate_band_key  INT          NOT NULL PRIMARY KEY,
    climate_band      NVARCHAR(40) NOT NULL,   -- e.g. 'Hot / Semi-arid'
    temp_band         NVARCHAR(20) NOT NULL,
    rain_band         NVARCHAR(20) NOT NULL,
    temp_min_c        FLOAT        NOT NULL,   -- inclusive
    temp_max_c        FLOAT        NOT NULL,   -- exclusive
    rain_min_mm       FLOAT        NOT NULL,   -- inclusive
    rain_max_mm       FLOAT        NOT NULL    -- exclusive
);
GO

-- Weather condition of a country-year: how the year's temperature and
-- precipitation (ERA5 country averages) compare with the country's climate of
-- the previous 30 years (a moving normal), in standard deviations (z): |z| >= 1
-- marks an unusual year. The states are derived in silver.load_silver and
-- stored in silver.wb_temperature; Gold only looks up their key here.
--   temp_state      Cool (z <= -1), Normal, Hot (z >= +1)
--   moisture_state  Dry  (z <= -1), Normal, Wet (z >= +1)
CREATE TABLE gold.dim_weather_condition (
    weather_condition_key  INT          NOT NULL PRIMARY KEY,
    weather_condition      NVARCHAR(20) NOT NULL,   -- e.g. 'Hot & dry'
    temp_state             NVARCHAR(10) NOT NULL,
    moisture_state         NVARCHAR(10) NOT NULL,
    description            NVARCHAR(200) NOT NULL
);
GO

CREATE TABLE gold.fact_crop_year (
    country_key           INT     NOT NULL,
    crop_key              INT     NOT NULL,
    year_key              INT     NOT NULL,
    climate_band_key      INT,
    weather_condition_key INT,
    -- yield measures (hg/ha)
    yield_hg_ha           FLOAT   NOT NULL,
    prev_yield_hg_ha      FLOAT,            -- LAG 1 year
    yoy_change_pct        FLOAT,            -- year-over-year change
    baseline_yield_hg_ha  FLOAT   NOT NULL, -- mean of previous 5 years
    baseline_n_years      INT     NOT NULL, -- years present in that window
    yield_dev_pct         FLOAT   NOT NULL, -- % deviation from baseline
    is_shock              TINYINT NOT NULL, -- 1 = yield_dev_pct <= threshold
    prev_yield_dev_pct    FLOAT,            -- last year's deviation (known in advance)
    prev_is_shock         TINYINT,          -- last year's label (known in advance)
    -- series history: the 10 calendar years before the crop-year (at least 5 present), known in advance
    prev2_yield_dev_pct   FLOAT,            -- deviation two years ago (LAG 2)
    hist_shock_rate_10y   FLOAT,            -- share of shock years
    hist_dev_sd_10y       FLOAT,            -- standard deviation of yield_dev_pct (volatility)
    yield_trend_pct       FLOAT,            -- log-linear yield trend, % per year
    trend_gap_pct         FLOAT,            -- that trend extrapolated to this year vs the baseline, %
    -- climate and input features
    rainfall_mm           FLOAT   NOT NULL,
    rain_dev_pct          FLOAT,            -- % deviation from country long-term mean
    rain_is_imputed       TINYINT NOT NULL,
    avg_temp_c            FLOAT   NOT NULL,
    temp_anomaly_c        FLOAT   NOT NULL, -- vs 1961-1990 normal
    pesticides_tonnes     FLOAT   NOT NULL,
    pesticide_intensity   FLOAT   NOT NULL, -- LOG10(1 + tonnes)
    pesticide_yoy_pct     FLOAT,
    -- weather features from silver.wb_temperature (ERA5 country averages, NASA POWER at the capital)
    era5_temp_c             FLOAT,          -- mean temperature (ERA5, country average)
    era5_temp_anomaly_c     FLOAT,          -- vs the country's 1961-1990 mean
    era5_temp_z             FLOAT,          -- vs the previous 30 years, in standard deviations
    humidity_pct            FLOAT,          -- relative humidity (ERA5)
    humidity_anomaly_pp     FLOAT,          -- vs the 1961-1990 mean, percentage points
    precip_mm               FLOAT,          -- precipitation (ERA5), mm per year
    precip_anomaly_pct      FLOAT,          -- vs the 1961-1990 mean, %
    precip_z                FLOAT,          -- vs the previous 30 years, in standard deviations
    temp_max_c              FLOAT,          -- highest temperature of the year (NASA, capital)
    temp_min_c              FLOAT,          -- lowest temperature of the year (NASA, capital)
    wind_speed_ms           FLOAT,          -- mean wind speed at 2 m (NASA, capital)
    wind_speed_max_ms       FLOAT,          -- highest wind speed of the year (NASA, capital)
    -- the year's weather against the country's own past, and last year's moisture
    humidity_z              FLOAT,          -- ERA5 humidity vs the previous 30 years, standard deviations
    temp_max_z              FLOAT,          -- NASA highest temperature vs the previous 10 years
    temp_min_z              FLOAT,          -- NASA lowest temperature vs the previous 10 years
    wind_speed_z            FLOAT,          -- NASA mean wind speed vs the previous 10 years
    prev_precip_z           FLOAT,          -- last year's precip_z
    prev_humidity_z         FLOAT,          -- last year's humidity_z
    CONSTRAINT pk_gold_fact_crop_year PRIMARY KEY (country_key, crop_key, year_key)
);
GO

/*
=============================================================================
Part 2: load procedure gold.load_gold
=============================================================================
Stored procedure gold.load_gold

Builds the star schema from Silver (full refresh).

Feature engineering
    yield history   Each country x crop series is densified to one row per
                    calendar year (gap years = NULL) so that window functions
                    work in calendar years, not rows:
                      prev_yield_hg_ha     = LAG(yield)
                      yoy_change_pct       = yield / prev_yield - 1
                      baseline_yield_hg_ha = AVG(yield) over the 5 previous
                                             years (needs >= @min_baseline_years)
                      yield_dev_pct        = yield / baseline - 1
                      is_shock             = yield_dev_pct <= @shock_threshold_pct
                      prev_yield_dev_pct, prev_is_shock = LAG of the two above
                    The history starts in 1961, so 1990 rows have a baseline.
    series history  over the 10 previous calendar years (ROWS BETWEEN 10
                    PRECEDING AND 1 PRECEDING), kept when >= @min_history_years
                    of them have a value:
                      prev2_yield_dev_pct  = LAG(yield_dev_pct, 2)
                      hist_shock_rate_10y  = AVG(is_shock)
                      hist_dev_sd_10y      = STDEV(yield_dev_pct)
                      yield_trend_pct      = least-squares slope of LOG(yield) on
                                             the year, from window averages
                      trend_gap_pct        = that trend line at this year vs the
                                             baseline (where the trend expects
                                             the yield, relative to the label's
                                             reference)
    rainfall        rain_dev_pct   = rainfall / country long-term mean - 1
    temperature     temp_anomaly_c = avg_temp - country mean of 1961-1990
                    (WMO normal period, before the analysis window)
    pesticides      pesticide_intensity = LOG10(1 + tonnes)
                    pesticide_yoy_pct   = tonnes / LAG(tonnes) - 1
    climate band    country temperature normal x rainfall normal
    weather         anomalies of ERA5 temperature, humidity and precipitation
                    against the country's 1961-1990 mean; the z-scores, states,
                    max/min temperature and wind speed are read as they are
                    from silver.wb_temperature
    weather z       the year against the country's own past, over the gap-free
                    ERA5 years: humidity_z vs the previous 30 years; temp_max_z,
                    temp_min_z, wind_speed_z vs the previous 10 years (NASA
                    starts in 1981; >= @min_history_years present);
                    prev_precip_z, prev_humidity_z = LAG of the z-scores
    weather cond.   temp_state x moisture_state, see dim_weather_condition

A fact row is kept only when the yield label and the four sources (yield,
rainfall, temperature, pesticides) exist. A missing weather value never removes
a crop-year; the check fact_weather_complete proves that every row has them all.
Each Gold table writes one row to audit.load_log.

Usage
    EXEC gold.load_gold;                                  -- defaults
    EXEC gold.load_gold @shock_threshold_pct = -20.0;     -- stricter shocks
=============================================================================
*/

CREATE OR ALTER PROCEDURE gold.load_gold
    @shock_threshold_pct FLOAT = -15.0,
    @min_baseline_years  INT   = 3,
    @min_history_years   INT   = 5,      -- = src/config.py MIN_HISTORY_YEARS
    @start_year          INT   = 1990,
    @end_year            INT   = 2013
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @batch_id UNIQUEIDENTIFIER = NEWID();
    DECLARE @start_time DATETIME2, @batch_start DATETIME2, @rows BIGINT, @target NVARCHAR(200);
    DECLARE @min_year INT, @max_year INT;

    -- one transaction per load: if a step fails, the layer stays as it was before the call
    -- (a caller that already opened a transaction keeps control of it)
    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;

    BEGIN TRY
        IF @own_tran = 1 BEGIN TRANSACTION;
        SET @batch_start = SYSDATETIME();
        PRINT '================================================';
        PRINT 'Loading Gold layer';
        PRINT '================================================';

        ---------------------------------------------------------------
        -- 1. Climate normals
        ---------------------------------------------------------------
        DROP TABLE IF EXISTS #temp_normal, #rain_normal, #yield_features, #pest_features, #stage,
                             #climate_normal, #climate_features, #weather_z;

        SELECT country_name, AVG(avg_temp_c) AS temp_normal_c
        INTO #temp_normal
        FROM silver.wb_temperature
        WHERE year BETWEEN 1961 AND 1990
        GROUP BY country_name
        HAVING COUNT(avg_temp_c) >= 20;

        SELECT country_name, AVG(rainfall_mm) AS rainfall_normal_mm
        INTO #rain_normal
        FROM silver.wb_rainfall
        WHERE is_imputed = 0
        GROUP BY country_name;

        -- ERA5 1961-1990 climate normals (fixed baseline of the anomalies)
        SELECT
            country_name,
            AVG(era5_temp_c)   AS temp_mean,
            AVG(humidity_pct)  AS humidity_mean,
            AVG(precip_mm)     AS precip_mean
        INTO #climate_normal
        FROM silver.wb_temperature
        WHERE year BETWEEN 1961 AND 1990
        GROUP BY country_name
        HAVING COUNT(era5_temp_c) >= 20 AND COUNT(humidity_pct) >= 20 AND COUNT(precip_mm) >= 20;

        ---------------------------------------------------------------
        -- 1a. The year's weather against the country's own past, over the gap-free
        --     ERA5 years (the same rows as the Silver z-scores): humidity vs the
        --     previous 30 years, NASA extremes and wind vs the previous 10 years
        --     (window sizes = src/config.py MOVING_NORMAL_YEARS, NASA_NORMAL_YEARS)
        ---------------------------------------------------------------
        WITH trailing AS (
            SELECT
                country_name, year, humidity_pct, precip_z, temp_max_c, temp_min_c, wind_speed_ms,
                AVG(humidity_pct)    OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS hum_mean,
                STDEV(humidity_pct)  OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS hum_sd,
                COUNT(humidity_pct)  OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS hum_n,
                AVG(temp_max_c)      OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS tmax_mean,
                STDEV(temp_max_c)    OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS tmax_sd,
                COUNT(temp_max_c)    OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS tmax_n,
                AVG(temp_min_c)      OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS tmin_mean,
                STDEV(temp_min_c)    OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS tmin_sd,
                COUNT(temp_min_c)    OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS tmin_n,
                AVG(wind_speed_ms)   OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS wind_mean,
                STDEV(wind_speed_ms) OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS wind_sd,
                COUNT(wind_speed_ms) OVER (PARTITION BY country_name ORDER BY year
                                           ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING) AS wind_n
            FROM silver.wb_temperature
            WHERE era5_temp_c IS NOT NULL OR humidity_pct IS NOT NULL OR precip_mm IS NOT NULL
        ),
        scored AS (
            SELECT
                country_name, year, precip_z,
                CASE WHEN hum_n = 30
                     THEN (humidity_pct - hum_mean) / NULLIF(hum_sd, 0) END      AS humidity_z,
                CASE WHEN tmax_n >= @min_history_years
                     THEN (temp_max_c - tmax_mean) / NULLIF(tmax_sd, 0) END      AS temp_max_z,
                CASE WHEN tmin_n >= @min_history_years
                     THEN (temp_min_c - tmin_mean) / NULLIF(tmin_sd, 0) END      AS temp_min_z,
                CASE WHEN wind_n >= @min_history_years
                     THEN (wind_speed_ms - wind_mean) / NULLIF(wind_sd, 0) END   AS wind_speed_z
            FROM trailing
        ),
        -- |z| < 1e-6 is stored as exactly 0 (= src/config.py ZERO_SNAP): a year equal to its
        -- mean is a true 0 that SQL and pandas otherwise round differently (0 vs 1e-14)
        snapped AS (
            SELECT
                country_name, year, precip_z,
                CASE WHEN ABS(humidity_z)   < 1e-6 THEN 0.0E0 ELSE humidity_z END   AS humidity_z,
                CASE WHEN ABS(temp_max_z)   < 1e-6 THEN 0.0E0 ELSE temp_max_z END   AS temp_max_z,
                CASE WHEN ABS(temp_min_z)   < 1e-6 THEN 0.0E0 ELSE temp_min_z END   AS temp_min_z,
                CASE WHEN ABS(wind_speed_z) < 1e-6 THEN 0.0E0 ELSE wind_speed_z END AS wind_speed_z
            FROM scored
        )
        SELECT
            country_name, year, humidity_z, temp_max_z, temp_min_z, wind_speed_z,
            LAG(precip_z)   OVER (PARTITION BY country_name ORDER BY year) AS prev_precip_z,
            LAG(humidity_z) OVER (PARTITION BY country_name ORDER BY year) AS prev_humidity_z
        INTO #weather_z
        FROM snapped;

        ---------------------------------------------------------------
        -- 1b. ERA5 anomalies per country-year (z-scores and states come from Silver)
        ---------------------------------------------------------------
        SELECT
            t.country_name,
            t.year,
            t.era5_temp_c,
            t.era5_temp_c - n.temp_mean                              AS era5_temp_anomaly_c,
            t.era5_temp_z,
            t.humidity_pct,
            t.humidity_pct - n.humidity_mean                         AS humidity_anomaly_pp,
            t.precip_mm,
            CASE WHEN n.precip_mean > 0
                 THEN (t.precip_mm / n.precip_mean - 1) * 100 END    AS precip_anomaly_pct,
            t.precip_z,
            t.temp_state,
            t.moisture_state,
            wz.humidity_z, wz.temp_max_z, wz.temp_min_z, wz.wind_speed_z,
            wz.prev_precip_z, wz.prev_humidity_z
        INTO #climate_features
        FROM silver.wb_temperature t
        JOIN #climate_normal n ON n.country_name = t.country_name
        LEFT JOIN #weather_z wz ON wz.country_name = t.country_name AND wz.year = t.year;

        ---------------------------------------------------------------
        -- 2. Yield history features (densified series + window functions)
        ---------------------------------------------------------------
        SET @start_time = SYSDATETIME();
        SELECT @min_year = MIN(year), @max_year = MAX(year) FROM silver.fao_yield;

        WITH spans AS (
            SELECT country_name, crop_name, MIN(year) AS first_year, MAX(year) AS last_year
            FROM silver.fao_yield
            GROUP BY country_name, crop_name
        ),
        calendar AS (
            SELECT TOP (@max_year - @min_year + 1)
                @min_year - 1 + ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS year
            FROM sys.all_objects
        ),
        dense AS (
            SELECT
                s.country_name,
                s.crop_name,
                c.year,
                CAST(y.yield_hg_ha AS FLOAT) AS yield_hg_ha
            FROM spans s
            JOIN calendar c
                ON c.year BETWEEN s.first_year AND s.last_year
            LEFT JOIN silver.fao_yield y
                ON  y.country_name = s.country_name
                AND y.crop_name    = s.crop_name
                AND y.year         = c.year
        ),
        w1 AS (
            SELECT
                *,
                LAG(yield_hg_ha) OVER (
                    PARTITION BY country_name, crop_name ORDER BY year) AS prev_yield_hg_ha,
                AVG(yield_hg_ha) OVER (
                    PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 5 PRECEDING AND 1 PRECEDING)          AS baseline_raw,
                COUNT(yield_hg_ha) OVER (
                    PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 5 PRECEDING AND 1 PRECEDING)          AS baseline_n_years
            FROM dense
        ),
        w2 AS (
            SELECT
                *,
                CASE WHEN baseline_n_years >= @min_baseline_years THEN baseline_raw END AS baseline_yield_hg_ha
            FROM w1
        ),
        w3 AS (
            SELECT
                *,
                (yield_hg_ha / NULLIF(prev_yield_hg_ha, 0) - 1) * 100      AS yoy_change_pct,
                (yield_hg_ha / NULLIF(baseline_yield_hg_ha, 0) - 1) * 100  AS yield_dev_pct
            FROM w2
        ),
        w4 AS (
            SELECT
                *,
                CASE
                    WHEN yield_dev_pct IS NULL                 THEN NULL
                    WHEN yield_dev_pct <= @shock_threshold_pct THEN 1
                    ELSE 0
                END AS is_shock
            FROM w3
        ),
        w5 AS (
            SELECT
                *,
                LAG(yield_dev_pct) OVER (PARTITION BY country_name, crop_name ORDER BY year) AS prev_yield_dev_pct,
                LAG(is_shock)      OVER (PARTITION BY country_name, crop_name ORDER BY year) AS prev_is_shock
            FROM w4
        ),
        -- series history over the 10 previous calendar years (= src/config.py HISTORY_YEARS);
        -- the trend is the least-squares line of LOG(yield) on (year - 2000)
        w6 AS (
            SELECT
                *,
                LAG(yield_dev_pct, 2) OVER (PARTITION BY country_name, crop_name ORDER BY year) AS prev2_yield_dev_pct,
                AVG(CAST(is_shock AS FLOAT)) OVER (PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING)                    AS hist_shock_rate_raw,
                COUNT(is_shock) OVER (PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING)                    AS hist_n,
                STDEV(yield_dev_pct) OVER (PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING)                    AS hist_dev_sd_raw,
                COUNT(yield_hg_ha) OVER (PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING)                    AS trend_n,
                AVG(CASE WHEN yield_hg_ha IS NOT NULL THEN CAST(year - 2000 AS FLOAT) END)
                    OVER (PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING)                    AS trend_t,
                AVG(LOG(yield_hg_ha)) OVER (PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING)                    AS trend_ly,
                AVG(CAST(year - 2000 AS FLOAT) * LOG(yield_hg_ha))
                    OVER (PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING)                    AS trend_tly,
                AVG(CASE WHEN yield_hg_ha IS NOT NULL
                         THEN CAST(year - 2000 AS FLOAT) * CAST(year - 2000 AS FLOAT) END)
                    OVER (PARTITION BY country_name, crop_name ORDER BY year
                    ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING)                    AS trend_tt
            FROM w5
        ),
        w7 AS (
            SELECT
                *,
                CASE WHEN trend_n >= @min_history_years
                     THEN (trend_tly - trend_t * trend_ly) / NULLIF(trend_tt - trend_t * trend_t, 0)
                END AS trend_slope
            FROM w6
        ),
        w8 AS (
            SELECT
                *,
                CASE WHEN hist_n >= @min_history_years THEN hist_dev_sd_raw END   AS hist_dev_sd_calc,
                (EXP(trend_slope) - 1) * 100                                     AS yield_trend_calc,
                (EXP(trend_ly + trend_slope * (year - 2000 - trend_t))
                    / NULLIF(baseline_yield_hg_ha, 0) - 1) * 100                 AS trend_gap_calc
            FROM w7
        )
        SELECT
            country_name, crop_name, year,
            yield_hg_ha, prev_yield_hg_ha, yoy_change_pct,
            baseline_yield_hg_ha, baseline_n_years, yield_dev_pct, is_shock,
            prev_yield_dev_pct, prev_is_shock,
            prev2_yield_dev_pct,
            CASE WHEN hist_n >= @min_history_years THEN hist_shock_rate_raw END   AS hist_shock_rate_10y,
            -- |value| < 1e-6 stored as exactly 0 (= src/config.py ZERO_SNAP): flat windows
            CASE WHEN ABS(hist_dev_sd_calc) < 1e-6 THEN 0.0E0 ELSE hist_dev_sd_calc END AS hist_dev_sd_10y,
            CASE WHEN ABS(yield_trend_calc) < 1e-6 THEN 0.0E0 ELSE yield_trend_calc END AS yield_trend_pct,
            CASE WHEN ABS(trend_gap_calc)   < 1e-6 THEN 0.0E0 ELSE trend_gap_calc END   AS trend_gap_pct
        INTO #yield_features
        FROM w8
        WHERE yield_hg_ha IS NOT NULL;

        PRINT '>> yield features: ' + CAST(@@ROWCOUNT AS NVARCHAR(20)) + ' rows ('
            + CAST(DATEDIFF(MILLISECOND, @start_time, SYSDATETIME()) AS NVARCHAR(20)) + ' ms)';

        ---------------------------------------------------------------
        -- 3. Pesticide features
        ---------------------------------------------------------------
        WITH lagged AS (
            SELECT
                country_name,
                year,
                pesticides_tonnes,
                LAG(year)              OVER (PARTITION BY country_name ORDER BY year) AS prev_year,
                LAG(pesticides_tonnes) OVER (PARTITION BY country_name ORDER BY year) AS prev_tonnes
            FROM silver.fao_pesticides
        )
        SELECT
            country_name,
            year,
            pesticides_tonnes,
            LOG10(1 + pesticides_tonnes) AS pesticide_intensity,
            CASE
                WHEN year - prev_year = 1 AND prev_tonnes > 0
                THEN (pesticides_tonnes / prev_tonnes - 1) * 100
            END AS pesticide_yoy_pct
        INTO #pest_features
        FROM lagged;

        ---------------------------------------------------------------
        -- 4. Integrate the four sources: inner joins (complete rows only),
        --    LEFT JOIN on the weather features
        ---------------------------------------------------------------
        SELECT
            yf.*,
            r.rainfall_mm,
            r.is_imputed                                        AS rain_is_imputed,
            rn.rainfall_normal_mm,
            CASE WHEN rn.rainfall_normal_mm > 0
                 THEN (r.rainfall_mm / rn.rainfall_normal_mm - 1) * 100
            END                                                 AS rain_dev_pct,
            t.avg_temp_c,
            tn.temp_normal_c,
            t.avg_temp_c - tn.temp_normal_c                     AS temp_anomaly_c,
            p.pesticides_tonnes,
            p.pesticide_intensity,
            p.pesticide_yoy_pct,
            cf.era5_temp_c, cf.era5_temp_anomaly_c, cf.era5_temp_z,
            cf.humidity_pct, cf.humidity_anomaly_pp,
            cf.precip_mm, cf.precip_anomaly_pct, cf.precip_z,
            cf.temp_state, cf.moisture_state,
            t.temp_max_c, t.temp_min_c, t.wind_speed_ms, t.wind_speed_max_ms,
            cf.humidity_z, cf.temp_max_z, cf.temp_min_z, cf.wind_speed_z,
            cf.prev_precip_z, cf.prev_humidity_z
        INTO #stage
        FROM #yield_features yf
        JOIN silver.country c         ON c.country_name = yf.country_name
        JOIN silver.wb_rainfall r     ON r.country_name = yf.country_name AND r.year = yf.year
        JOIN #rain_normal rn          ON rn.country_name = yf.country_name
        JOIN silver.wb_temperature t  ON t.country_name = yf.country_name AND t.year = yf.year
                                     AND t.avg_temp_c IS NOT NULL   -- not a weather-only year
        JOIN #temp_normal tn          ON tn.country_name = yf.country_name
        JOIN #pest_features p         ON p.country_name = yf.country_name AND p.year = yf.year
        -- the weather features add columns, never remove crop-years
        LEFT JOIN #climate_features cf ON cf.country_name = yf.country_name AND cf.year = yf.year
        WHERE yf.year BETWEEN @start_year AND @end_year
          AND yf.is_shock IS NOT NULL;

        ---------------------------------------------------------------
        -- 5. Dimensions
        ---------------------------------------------------------------
        SET @start_time = SYSDATETIME();
        TRUNCATE TABLE gold.fact_crop_year;
        TRUNCATE TABLE gold.dim_country;
        TRUNCATE TABLE gold.dim_crop;
        TRUNCATE TABLE gold.dim_year;
        TRUNCATE TABLE gold.dim_climate_band;
        TRUNCATE TABLE gold.dim_weather_condition;

        INSERT INTO gold.dim_country (country_key, country_name, iso3, region, temp_normal_c, rainfall_normal_mm)
        SELECT
            ROW_NUMBER() OVER (ORDER BY c.country_name),
            c.country_name,
            c.iso3,
            c.region,
            tn.temp_normal_c,
            rn.rainfall_normal_mm
        FROM silver.country c
        LEFT JOIN #temp_normal tn ON tn.country_name = c.country_name
        LEFT JOIN #rain_normal rn ON rn.country_name = c.country_name
        WHERE c.country_name IN (SELECT country_name FROM #stage);
        SET @rows = @@ROWCOUNT;
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, status)
        VALUES (@batch_id, 'gold.load_gold', 'silver.country, #stage', 'gold.dim_country',
                @start_time, SYSDATETIME(), @rows, 'SUCCESS');
        PRINT '>> gold.dim_country: ' + CAST(@rows AS NVARCHAR(20)) + ' rows';

        INSERT INTO gold.dim_crop (crop_key, crop_name, fao_item_code, crop_group)
        SELECT
            ROW_NUMBER() OVER (ORDER BY crop_name),
            crop_name,
            fao_item_code,
            crop_group
        FROM (
            SELECT DISTINCT y.crop_name, y.fao_item_code, y.crop_group
            FROM silver.fao_yield y
            WHERE y.crop_name IN (SELECT crop_name FROM #stage)
        ) crops;
        SET @rows = @@ROWCOUNT;
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, status)
        VALUES (@batch_id, 'gold.load_gold', 'silver.fao_yield, #stage', 'gold.dim_crop',
                @start_time, SYSDATETIME(), @rows, 'SUCCESS');
        PRINT '>> gold.dim_crop: ' + CAST(@rows AS NVARCHAR(20)) + ' rows';

        INSERT INTO gold.dim_year (year_key, year, decade, five_year_period)
        SELECT
            year,
            year,
            CAST(year / 10 * 10 AS NVARCHAR(4)) + 's',
            CAST(year / 5 * 5 AS NVARCHAR(4)) + '-' + CAST(year / 5 * 5 + 4 AS NVARCHAR(4))
        FROM (
            SELECT TOP (@end_year - @start_year + 1)
                @start_year - 1 + ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS year
            FROM sys.all_objects
        ) yrs;
        SET @rows = @@ROWCOUNT;
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, status)
        VALUES (@batch_id, 'gold.load_gold', 'generated calendar years', 'gold.dim_year',
                @start_time, SYSDATETIME(), @rows, 'SUCCESS');
        PRINT '>> gold.dim_year: ' + CAST(@rows AS NVARCHAR(20)) + ' rows';

        INSERT INTO gold.dim_climate_band (
            climate_band_key, climate_band, temp_band, rain_band,
            temp_min_c, temp_max_c, rain_min_mm, rain_max_mm
        )
        SELECT
            ROW_NUMBER() OVER (ORDER BY t.ord, r.ord),
            t.label + ' / ' + r.label,
            t.label,
            r.label,
            t.lo, t.hi, r.lo, r.hi
        FROM (VALUES
            (1, 'Cold',      -100.0,  10.0),
            (2, 'Temperate',   10.0,  20.0),
            (3, 'Warm',        20.0,  25.0),
            (4, 'Hot',         25.0, 100.0)
        ) t (ord, label, lo, hi)
        CROSS JOIN (VALUES
            (1, 'Arid',           0.0,    250.0),
            (2, 'Semi-arid',    250.0,    500.0),
            (3, 'Sub-humid',    500.0,   1000.0),
            (4, 'Humid',       1000.0,   2000.0),
            (5, 'Very humid',  2000.0, 100000.0)
        ) r (ord, label, lo, hi);
        SET @rows = @@ROWCOUNT;
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, status)
        VALUES (@batch_id, 'gold.load_gold', 'band definitions (static)', 'gold.dim_climate_band',
                @start_time, SYSDATETIME(), @rows, 'SUCCESS');
        PRINT '>> gold.dim_climate_band: ' + CAST(@rows AS NVARCHAR(20)) + ' rows';

        INSERT INTO gold.dim_weather_condition (
            weather_condition_key, weather_condition, temp_state, moisture_state, description
        )
        SELECT
            ROW_NUMBER() OVER (ORDER BY t.ord, m.ord),
            CASE WHEN t.label = 'Normal' AND m.label = 'Normal' THEN 'Normal'
                 WHEN t.label = 'Normal' THEN m.label
                 WHEN m.label = 'Normal' THEN t.label
                 ELSE t.label + ' & ' + LOWER(m.label) END,
            t.label,
            m.label,
            t.rule_text + '; ' + m.rule_text
        FROM (VALUES
            (1, 'Cool',   'temperature z <= -1 vs the previous 30 years'),
            (2, 'Normal', '-1 < temperature z < +1'),
            (3, 'Hot',    'temperature z >= +1 vs the previous 30 years')
        ) t (ord, label, rule_text)
        CROSS JOIN (VALUES
            (1, 'Dry',    'precipitation z <= -1 vs the previous 30 years'),
            (2, 'Normal', '-1 < precipitation z < +1'),
            (3, 'Wet',    'precipitation z >= +1 vs the previous 30 years')
        ) m (ord, label, rule_text);
        SET @rows = @@ROWCOUNT;
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, status)
        VALUES (@batch_id, 'gold.load_gold', 'condition definitions (static)', 'gold.dim_weather_condition',
                @start_time, SYSDATETIME(), @rows, 'SUCCESS');
        PRINT '>> gold.dim_weather_condition: ' + CAST(@rows AS NVARCHAR(20)) + ' rows';

        ---------------------------------------------------------------
        -- 6. Fact
        ---------------------------------------------------------------
        SET @start_time = SYSDATETIME();
        INSERT INTO gold.fact_crop_year (
            country_key, crop_key, year_key, climate_band_key, weather_condition_key,
            yield_hg_ha, prev_yield_hg_ha, yoy_change_pct,
            baseline_yield_hg_ha, baseline_n_years, yield_dev_pct, is_shock,
            prev_yield_dev_pct, prev_is_shock,
            prev2_yield_dev_pct, hist_shock_rate_10y, hist_dev_sd_10y, yield_trend_pct, trend_gap_pct,
            rainfall_mm, rain_dev_pct, rain_is_imputed,
            avg_temp_c, temp_anomaly_c,
            pesticides_tonnes, pesticide_intensity, pesticide_yoy_pct,
            era5_temp_c, era5_temp_anomaly_c, era5_temp_z,
            humidity_pct, humidity_anomaly_pp,
            precip_mm, precip_anomaly_pct, precip_z,
            temp_max_c, temp_min_c, wind_speed_ms, wind_speed_max_ms,
            humidity_z, temp_max_z, temp_min_z, wind_speed_z, prev_precip_z, prev_humidity_z
        )
        SELECT
            dc.country_key,
            dr.crop_key,
            dy.year_key,
            b.climate_band_key,
            w.weather_condition_key,
            s.yield_hg_ha, s.prev_yield_hg_ha, s.yoy_change_pct,
            s.baseline_yield_hg_ha, s.baseline_n_years, s.yield_dev_pct, s.is_shock,
            s.prev_yield_dev_pct, s.prev_is_shock,
            s.prev2_yield_dev_pct, s.hist_shock_rate_10y, s.hist_dev_sd_10y, s.yield_trend_pct, s.trend_gap_pct,
            s.rainfall_mm, s.rain_dev_pct, s.rain_is_imputed,
            s.avg_temp_c, s.temp_anomaly_c,
            s.pesticides_tonnes, s.pesticide_intensity, s.pesticide_yoy_pct,
            s.era5_temp_c, s.era5_temp_anomaly_c, s.era5_temp_z,
            s.humidity_pct, s.humidity_anomaly_pp,
            s.precip_mm, s.precip_anomaly_pct, s.precip_z,
            s.temp_max_c, s.temp_min_c, s.wind_speed_ms, s.wind_speed_max_ms,
            s.humidity_z, s.temp_max_z, s.temp_min_z, s.wind_speed_z, s.prev_precip_z, s.prev_humidity_z
        FROM #stage s
        JOIN gold.dim_country dc ON dc.country_name = s.country_name
        JOIN gold.dim_crop dr    ON dr.crop_name = s.crop_name
        JOIN gold.dim_year dy    ON dy.year = s.year
        LEFT JOIN gold.dim_climate_band b
            ON  s.temp_normal_c      >= b.temp_min_c  AND s.temp_normal_c      < b.temp_max_c
            AND s.rainfall_normal_mm >= b.rain_min_mm AND s.rainfall_normal_mm < b.rain_max_mm
        LEFT JOIN gold.dim_weather_condition w
            ON  w.temp_state = s.temp_state AND w.moisture_state = s.moisture_state;
        SET @rows = @@ROWCOUNT;
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, status, message)
        VALUES (@batch_id, 'gold.load_gold', 'silver.* (yield, rainfall, temperature, pesticides)',
                'gold.fact_crop_year', @start_time, SYSDATETIME(), @rows, 'SUCCESS',
                CONCAT('shock threshold ', @shock_threshold_pct, ' %, years ', @start_year, '-', @end_year));
        PRINT '>> gold.fact_crop_year: ' + CAST(@rows AS NVARCHAR(20)) + ' rows ('
            + CAST(DATEDIFF(MILLISECOND, @start_time, SYSDATETIME()) AS NVARCHAR(20)) + ' ms)';

        IF @own_tran = 1 COMMIT TRANSACTION;
        PRINT '================================================';
        PRINT 'Gold load completed in '
            + CAST(DATEDIFF(SECOND, @batch_start, SYSDATETIME()) AS NVARCHAR(20)) + ' s';
        PRINT '================================================';
    END TRY
    BEGIN CATCH
        IF @own_tran = 1 AND @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF XACT_STATE() <> -1   -- a doomed outer transaction cannot write the log row
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, status, message)
        VALUES (@batch_id, 'gold.load_gold', 'silver.*', 'gold.*',
                ISNULL(@start_time, SYSDATETIME()), SYSDATETIME(), 'FAILED', ERROR_MESSAGE());
        PRINT '================================================';
        PRINT 'ERROR while loading Gold layer';
        PRINT 'Message: ' + ERROR_MESSAGE();
        PRINT 'Number : ' + CAST(ERROR_NUMBER() AS NVARCHAR(20));
        PRINT '================================================';
        THROW;
    END CATCH;
END;
GO
