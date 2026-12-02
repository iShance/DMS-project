/*
=============================================================================
AgriPulse - 02_silver.sql
=============================================================================
Silver layer. Run after 01_bronze.sql.
    Part 1  typed tables + silver.reject_log
    Part 2  silver.load_silver: clean, conform, de-duplicate, impute, log rejects
Load with:  EXEC silver.load_silver;

WARNING: executing this whole script drops and recreates the Silver tables,
so they are EMPTY until silver.load_silver runs again. In a presentation,
select one query and run only that; to rebuild everything run
build_database.bat.
=============================================================================
*/

USE AgriPulse;
GO

/*
=============================================================================
Part 1: tables
=============================================================================
Silver layer tables: typed, trimmed, conformed country names, one row per
natural key. dwh_create_date records when the row was loaded.

    silver.country         conformed country list with ISO3 + World Bank region (from ref.country)
    silver.country_alias   source spelling -> conformed country name (from ref.country_alias)
    silver.fao_yield       country x crop x year   (yield in hg/ha)
    silver.wb_rainfall     country x year          (complete 1985-2017 grid)
    silver.wb_temperature  country x year          (mean of city records, plus humidity, wind
                                                    speed, precipitation, max/min temperature
                                                    and the weather condition of the year)
    silver.fao_pesticides  country x year          (tonnes of active ingredients)
    silver.reject_log      one row per Bronze/ref row that did not reach Silver, with the reason
=============================================================================
*/

IF OBJECT_ID('silver.country', 'U') IS NOT NULL DROP TABLE silver.country;
GO
CREATE TABLE silver.country (
    country_name     NVARCHAR(100) NOT NULL PRIMARY KEY,
    iso3             NVARCHAR(10),
    region           NVARCHAR(50),
    dwh_create_date  DATETIME2 NOT NULL DEFAULT SYSDATETIME()
);
GO

IF OBJECT_ID('silver.country_alias', 'U') IS NOT NULL DROP TABLE silver.country_alias;
GO
CREATE TABLE silver.country_alias (
    source_name      NVARCHAR(100) NOT NULL PRIMARY KEY,
    country_name     NVARCHAR(100) NOT NULL,
    dwh_create_date  DATETIME2 NOT NULL DEFAULT SYSDATETIME()
);
GO

IF OBJECT_ID('silver.fao_yield', 'U') IS NOT NULL DROP TABLE silver.fao_yield;
GO
CREATE TABLE silver.fao_yield (
    country_name     NVARCHAR(100) NOT NULL,
    source_area      NVARCHAR(100) NOT NULL,   -- name as written by FAO
    fao_area_code    INT           NOT NULL,
    crop_name        NVARCHAR(100) NOT NULL,
    fao_item_code    INT           NOT NULL,
    crop_group       NVARCHAR(30)  NOT NULL,
    year             INT           NOT NULL,
    yield_hg_ha      DECIMAL(18,2) NOT NULL,   -- hectograms per hectare
    dwh_create_date  DATETIME2     NOT NULL DEFAULT SYSDATETIME(),
    CONSTRAINT pk_silver_fao_yield PRIMARY KEY (country_name, crop_name, year)
);
GO

IF OBJECT_ID('silver.wb_rainfall', 'U') IS NOT NULL DROP TABLE silver.wb_rainfall;
GO
CREATE TABLE silver.wb_rainfall (
    country_name     NVARCHAR(100) NOT NULL,
    year             INT           NOT NULL,
    rainfall_mm      FLOAT         NOT NULL,
    is_imputed       BIT           NOT NULL,   -- 1 = filled with the country mean
    dwh_create_date  DATETIME2     NOT NULL DEFAULT SYSDATETIME(),
    CONSTRAINT pk_silver_wb_rainfall PRIMARY KEY (country_name, year)
);
GO

IF OBJECT_ID('silver.wb_temperature', 'U') IS NOT NULL DROP TABLE silver.wb_temperature;
GO
CREATE TABLE silver.wb_temperature (
    country_name       NVARCHAR(100) NOT NULL,
    iso3               NVARCHAR(10)  NULL,
    year               INT           NOT NULL,
    avg_temp_c         FLOAT         NULL,      -- mean of the city records; NULL in a weather-only year
    n_records          INT           NOT NULL,  -- city records averaged (0 in a weather-only year)
    n_weather_rows     INT           NOT NULL,  -- 1 = Bronze has a weather-only row for this year
    -- weather of the same country and year
    humidity_pct       FLOAT         NULL,      -- ERA5 country average: relative humidity (%)
    wind_speed_ms      FLOAT         NULL,      -- NASA, capital city: mean wind speed at 2 m (m/s)
    wind_speed_max_ms  FLOAT         NULL,      -- NASA, capital city: highest wind speed of the year
    weather_condition  NVARCHAR(20)  NULL,      -- derived, e.g. 'Hot & dry' (temp_state x moisture_state)
    temp_state         NVARCHAR(10)  NULL,      -- Cool / Normal / Hot
    moisture_state     NVARCHAR(10)  NULL,      -- Dry / Normal / Wet
    era5_temp_c        FLOAT         NULL,      -- ERA5 country average: mean air temperature (deg C)
    era5_temp_z        FLOAT         NULL,      -- vs the previous 30 years, in standard deviations
    precip_mm          FLOAT         NULL,      -- ERA5 country average: precipitation (mm per year)
    precip_z           FLOAT         NULL,      -- vs the previous 30 years, in standard deviations
    temp_max_c         FLOAT         NULL,      -- NASA, capital city: highest temperature of the year
    temp_min_c         FLOAT         NULL,      -- NASA, capital city: lowest temperature of the year
    capital_city       NVARCHAR(100) NULL,      -- the point the NASA values describe
    latitude           FLOAT         NULL,
    longitude          FLOAT         NULL,
    dwh_create_date    DATETIME2     NOT NULL DEFAULT SYSDATETIME(),
    CONSTRAINT pk_silver_wb_temperature PRIMARY KEY (country_name, year)
);
GO

IF OBJECT_ID('silver.fao_pesticides', 'U') IS NOT NULL DROP TABLE silver.fao_pesticides;
GO
CREATE TABLE silver.fao_pesticides (
    country_name       NVARCHAR(100) NOT NULL,
    year               INT           NOT NULL,
    pesticides_tonnes  FLOAT         NOT NULL,
    dwh_create_date    DATETIME2     NOT NULL DEFAULT SYSDATETIME(),
    CONSTRAINT pk_silver_fao_pesticides PRIMARY KEY (country_name, year)
);
GO

-- Tables of the earlier six-table layout, now columns of silver.wb_temperature
DROP TABLE IF EXISTS silver.wb_climate;
DROP TABLE IF EXISTS silver.nasa_power;
GO

-- Every Bronze row that silver.load_silver does not keep is written here with
-- the rule it failed, so Bronze rows = accepted rows + rejected rows.
-- (Rows that are averaged, e.g. several city temperatures for one
-- country-year, are aggregated, not rejected.)
IF OBJECT_ID('silver.reject_log', 'U') IS NOT NULL DROP TABLE silver.reject_log;
GO
CREATE TABLE silver.reject_log (
    reject_id        BIGINT IDENTITY(1,1) PRIMARY KEY,
    source_table     NVARCHAR(100) NOT NULL,   -- Bronze table the row came from
    business_key     NVARCHAR(400) NULL,       -- natural key as written in the source
    column_name      NVARCHAR(100) NULL,       -- column that failed the rule
    raw_value        NVARCHAR(100) NULL,       -- that column's value as received (NULL if empty)
    reason           NVARCHAR(200) NOT NULL,
    dwh_create_date  DATETIME2     NOT NULL DEFAULT SYSDATETIME()
);
GO

/*
=============================================================================
Part 2: load procedure silver.load_silver
=============================================================================
Stored procedure silver.load_silver

Full refresh Bronze -> Silver. For every table: TRUNCATE, then INSERT the
cleaned rows. Cleaning rules (the pandas mirror is src/ingest/pipeline.py):

    all text      TRIM, and CHAR(13) removed from the last CSV column
    numbers       TRY_CAST(NULLIF(TRIM(x), '')): blanks, '..' and 'NA' -> NULL
    countries     source spelling mapped through silver.country_alias,
                  unmapped names kept as written
    fao_yield     only Element = 'Yield' and Unit = 'hg/ha'; FAO area 351
                  ("China" aggregate = mainland + HK + Macao + Taiwan) dropped
                  to avoid double counting; yield <= 0 treated as missing;
                  one row per country x crop x year (lowest FAO area code wins)
    wb_rainfall   complete country x year grid 1985-2017; missing years
                  (blank cells, and 1988/2003 which are absent from the file)
                  filled with the country mean and flagged is_imputed = 1
    temperature   several city records per country-year -> averaged; the weather
                  columns (equal on every record of a country-year) attached once;
                  weather-only rows matched on ISO3 through silver.country, unknown
                  codes (aggregates, territories outside the reference) rejected;
                  weather values that are not numbers or out of range (including the
                  NASA fill value -999) become NULL and are logged
    weather cond. recalculated here: temperature and precipitation z-scores against the previous 30
                  years (AVG / STDEV ... ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING),
                  |z| >= @weather_z_threshold marks an unusual year:
                  Cool/Normal/Hot x Dry/Normal/Wet, e.g. 'Hot & dry'. Derived,
                  because no source reports a condition
    pesticides    only Use / Pesticides (total); negative values dropped

Every Bronze (and ref) row that is not kept goes to silver.reject_log with
the rule it failed, so for each source  Bronze rows = rows kept + rows
rejected  (rows that are averaged into one country-year are kept, not
rejected). A bad weather cell does not reject its row, so it is logged under
source_table 'bronze.wb_temperature (weather cell)' and is not part of that sum.
An empty raw value is logged as NULL. Each Silver table writes one
row to audit.load_log.

Usage
    EXEC silver.load_silver;
    EXEC silver.load_silver @weather_z_threshold = 1.5;   -- only more extreme years are Hot/Dry/...
=============================================================================
*/

CREATE OR ALTER PROCEDURE silver.load_silver
    @weather_z_threshold FLOAT = 1.0
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @batch_id UNIQUEIDENTIFIER = NEWID();
    DECLARE @start_time DATETIME2, @batch_start DATETIME2;
    DECLARE @rows BIGINT, @rejected BIGINT, @target NVARCHAR(200), @source NVARCHAR(200);

    -- one transaction per load: if a step fails, the layer stays as it was before the call
    -- (a caller that already opened a transaction keeps control of it)
    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;

    BEGIN TRY
        IF @own_tran = 1 BEGIN TRANSACTION;
        SET @batch_start = SYSDATETIME();
        PRINT '================================================';
        PRINT 'Loading Silver layer';
        PRINT '================================================';

        TRUNCATE TABLE silver.reject_log;

        ---------------------------------------------------------------
        -- silver.country
        ---------------------------------------------------------------
        SELECT @start_time = SYSDATETIME(), @target = 'silver.country', @source = 'ref.country';
        TRUNCATE TABLE silver.country;
        DROP TABLE IF EXISTS #country;

        SELECT
            TRIM(country_name)                                AS country_name,
            UPPER(TRIM(iso3))                                 AS iso3,
            NULLIF(TRIM(REPLACE(region, CHAR(13), '')), '')   AS region,
            ROW_NUMBER() OVER (PARTITION BY TRIM(country_name) ORDER BY (SELECT NULL)) AS rn
        INTO #country
        FROM ref.country;

        INSERT INTO silver.country (country_name, iso3, region)
        SELECT country_name, iso3, region
        FROM #country
        WHERE NULLIF(country_name, '') IS NOT NULL AND rn = 1;
        SET @rows = @@ROWCOUNT;

        INSERT INTO silver.reject_log (source_table, business_key, column_name, raw_value, reason)
        SELECT @source, country_name, 'country_name', country_name,
               CASE WHEN NULLIF(country_name, '') IS NULL THEN 'missing country_name'
                    ELSE 'duplicate country_name (first row kept)' END
        FROM #country
        WHERE NULLIF(country_name, '') IS NULL OR rn > 1;
        SET @rejected = @@ROWCOUNT;

        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, rows_rejected, status)
        VALUES (@batch_id, 'silver.load_silver', @source, @target,
                @start_time, SYSDATETIME(), @rows, @rejected, 'SUCCESS');
        PRINT '>> silver.country: ' + CAST(@rows AS NVARCHAR(20)) + ' rows, '
            + CAST(@rejected AS NVARCHAR(20)) + ' rejected';

        ---------------------------------------------------------------
        -- silver.country_alias
        ---------------------------------------------------------------
        SELECT @start_time = SYSDATETIME(), @target = 'silver.country_alias', @source = 'ref.country_alias';
        TRUNCATE TABLE silver.country_alias;
        DROP TABLE IF EXISTS #alias;

        SELECT
            TRIM(source_name)                          AS source_name,
            TRIM(REPLACE(country_name, CHAR(13), ''))  AS country_name,
            ROW_NUMBER() OVER (PARTITION BY TRIM(source_name) ORDER BY (SELECT NULL)) AS rn
        INTO #alias
        FROM ref.country_alias;

        INSERT INTO silver.country_alias (source_name, country_name)
        SELECT source_name, country_name
        FROM #alias
        WHERE NULLIF(source_name, '') IS NOT NULL AND rn = 1;
        SET @rows = @@ROWCOUNT;

        INSERT INTO silver.reject_log (source_table, business_key, column_name, raw_value, reason)
        SELECT @source, source_name, 'source_name', source_name,
               CASE WHEN NULLIF(source_name, '') IS NULL THEN 'missing source_name'
                    ELSE 'duplicate source_name (first row kept)' END
        FROM #alias
        WHERE NULLIF(source_name, '') IS NULL OR rn > 1;
        SET @rejected = @@ROWCOUNT;

        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, rows_rejected, status)
        VALUES (@batch_id, 'silver.load_silver', @source, @target,
                @start_time, SYSDATETIME(), @rows, @rejected, 'SUCCESS');
        PRINT '>> silver.country_alias: ' + CAST(@rows AS NVARCHAR(20)) + ' rows, '
            + CAST(@rejected AS NVARCHAR(20)) + ' rejected';

        ---------------------------------------------------------------
        -- silver.fao_yield
        ---------------------------------------------------------------
        SELECT @start_time = SYSDATETIME(), @target = 'silver.fao_yield', @source = 'bronze.fao_yield';
        TRUNCATE TABLE silver.fao_yield;
        DROP TABLE IF EXISTS #yield;

        WITH typed AS (
            SELECT
                TRIM(area)                                                       AS source_area,
                TRY_CAST(NULLIF(TRIM(area_code), '') AS INT)                     AS fao_area_code,
                TRIM(item)                                                       AS crop_name,
                TRY_CAST(NULLIF(TRIM(item_code), '') AS INT)                     AS fao_item_code,
                TRY_CAST(NULLIF(TRIM(year), '') AS INT)                          AS year,
                TRY_CAST(NULLIF(TRIM(REPLACE(value, CHAR(13), '')), '') AS DECIMAL(18,2)) AS yield_hg_ha,
                TRIM(element)                                                    AS element,
                TRIM(unit)                                                       AS unit,
                TRIM(area_code)                                                  AS raw_area_code,
                TRIM(year)                                                       AS raw_year,
                NULLIF(TRIM(REPLACE(value, CHAR(13), '')), '')                   AS raw_value
            FROM bronze.fao_yield
        ),
        classified AS (
            SELECT
                COALESCE(a.country_name, t.source_area) AS country_name,
                t.*,
                CASE
                    WHEN ISNULL(t.element, '') <> 'Yield' OR ISNULL(t.unit, '') <> 'hg/ha'
                                                        THEN 'element'
                    WHEN t.year IS NULL                 THEN 'year'
                    WHEN t.fao_area_code = 351          THEN 'area_code'   -- FAO "China" aggregate
                    WHEN ISNULL(t.yield_hg_ha, 0) <= 0  THEN 'value'
                END AS failed_column
            FROM typed t
            LEFT JOIN silver.country_alias a ON a.source_name = t.source_area
        )
        SELECT
            *,
            -- de-duplication only among rows that passed the rules above
            CASE WHEN failed_column IS NULL THEN
                ROW_NUMBER() OVER (
                    PARTITION BY failed_column, country_name, crop_name, year
                    ORDER BY fao_area_code)
            END AS rn
        INTO #yield
        FROM classified;

        INSERT INTO silver.fao_yield (
            country_name, source_area, fao_area_code, crop_name, fao_item_code,
            crop_group, year, yield_hg_ha
        )
        SELECT
            country_name,
            source_area,
            fao_area_code,
            crop_name,
            fao_item_code,
            CASE
                WHEN crop_name IN ('Maize', 'Wheat', 'Rice, paddy', 'Sorghum')              THEN 'Cereals'
                WHEN crop_name IN ('Potatoes', 'Sweet potatoes', 'Cassava', 'Yams')          THEN 'Roots & Tubers'
                WHEN crop_name = 'Soybeans'                                                  THEN 'Oilseeds'
                WHEN crop_name = 'Plantains and others'                                      THEN 'Starchy Fruits'
                ELSE 'Other'
            END AS crop_group,
            year,
            yield_hg_ha
        FROM #yield
        WHERE failed_column IS NULL AND rn = 1;
        SET @rows = @@ROWCOUNT;

        INSERT INTO silver.reject_log (source_table, business_key, column_name, raw_value, reason)
        SELECT
            @source,
            CONCAT(source_area, ' | ', crop_name, ' | ', raw_year),
            ISNULL(failed_column, 'area'),
            CASE failed_column
                WHEN 'element'   THEN CONCAT(element, ' / ', unit)
                WHEN 'year'      THEN raw_year
                WHEN 'area_code' THEN raw_area_code
                WHEN 'value'     THEN raw_value
                ELSE source_area
            END,
            CASE failed_column
                WHEN 'element'   THEN 'not a yield record (element / unit)'
                WHEN 'year'      THEN 'missing or invalid year'
                WHEN 'area_code' THEN 'FAO China aggregate (area 351) double counts its parts'
                WHEN 'value'     THEN 'missing or zero yield (FAO missing record)'
                ELSE 'duplicate country x crop x year after name conforming (lowest area code kept)'
            END
        FROM #yield
        WHERE failed_column IS NOT NULL OR rn > 1;
        SET @rejected = @@ROWCOUNT;

        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, rows_rejected, status)
        VALUES (@batch_id, 'silver.load_silver', @source, @target,
                @start_time, SYSDATETIME(), @rows, @rejected, 'SUCCESS');
        PRINT '>> silver.fao_yield: ' + CAST(@rows AS NVARCHAR(20)) + ' rows, '
            + CAST(@rejected AS NVARCHAR(20)) + ' rejected ('
            + CAST(DATEDIFF(MILLISECOND, @start_time, SYSDATETIME()) AS NVARCHAR(20)) + ' ms)';

        ---------------------------------------------------------------
        -- silver.wb_rainfall
        ---------------------------------------------------------------
        SELECT @start_time = SYSDATETIME(), @target = 'silver.wb_rainfall', @source = 'bronze.wb_rainfall';
        TRUNCATE TABLE silver.wb_rainfall;
        WITH typed AS (
            SELECT
                COALESCE(a.country_name, TRIM(r.area))                                        AS country_name,
                TRY_CAST(NULLIF(TRIM(r.year), '') AS INT)                                     AS year,
                TRY_CAST(NULLIF(TRIM(REPLACE(r.average_rain_fall_mm_per_year, CHAR(13), '')), '') AS FLOAT) AS rainfall_mm
            FROM bronze.wb_rainfall r
            LEFT JOIN silver.country_alias a ON a.source_name = TRIM(r.area)
        ),
        valid AS (
            SELECT country_name, year, AVG(rainfall_mm) AS rainfall_mm
            FROM typed
            WHERE year IS NOT NULL AND rainfall_mm >= 0
            GROUP BY country_name, year
        ),
        years AS (   -- 1985 .. 2017
            SELECT TOP (2017 - 1985 + 1)
                1984 + ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS year
            FROM sys.all_objects
        ),
        grid AS (
            SELECT c.country_name, y.year
            FROM (SELECT DISTINCT country_name FROM valid) c
            CROSS JOIN years y
        ),
        filled AS (
            SELECT
                g.country_name,
                g.year,
                v.rainfall_mm,
                AVG(v.rainfall_mm) OVER (PARTITION BY g.country_name) AS country_mean
            FROM grid g
            LEFT JOIN valid v
                ON v.country_name = g.country_name AND v.year = g.year
        )
        INSERT INTO silver.wb_rainfall (country_name, year, rainfall_mm, is_imputed)
        SELECT
            country_name,
            year,
            COALESCE(rainfall_mm, country_mean),
            CASE WHEN rainfall_mm IS NULL THEN 1 ELSE 0 END
        FROM filled;
        SET @rows = @@ROWCOUNT;

        -- rejected cells; their country-year is then filled with the country mean above
        INSERT INTO silver.reject_log (source_table, business_key, column_name, raw_value, reason)
        SELECT
            @source,
            CONCAT(area, ' | ', raw_year),
            CASE WHEN year IS NULL THEN 'year' ELSE 'average_rain_fall_mm_per_year' END,
            CASE WHEN year IS NULL THEN raw_year ELSE raw_value END,
            CASE WHEN year IS NULL        THEN 'missing or invalid year'
                 WHEN rainfall_mm IS NULL THEN 'missing or non-numeric rainfall (blank or ..)'
                 ELSE 'negative rainfall'
            END
        FROM (
            SELECT
                TRIM(area)                                                           AS area,
                TRIM(year)                                                           AS raw_year,
                NULLIF(TRIM(REPLACE(average_rain_fall_mm_per_year, CHAR(13), '')), '') AS raw_value,
                TRY_CAST(NULLIF(TRIM(year), '') AS INT)                              AS year,
                TRY_CAST(NULLIF(TRIM(REPLACE(average_rain_fall_mm_per_year, CHAR(13), '')), '') AS FLOAT) AS rainfall_mm
            FROM bronze.wb_rainfall
        ) r
        WHERE year IS NULL OR rainfall_mm IS NULL OR rainfall_mm < 0;
        SET @rejected = @@ROWCOUNT;

        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, rows_rejected, status, message)
        VALUES (@batch_id, 'silver.load_silver', @source, @target,
                @start_time, SYSDATETIME(), @rows, @rejected, 'SUCCESS',
                'rows_loaded = complete country x year grid, including imputed years');
        PRINT '>> silver.wb_rainfall: ' + CAST(@rows AS NVARCHAR(20)) + ' rows, '
            + CAST(@rejected AS NVARCHAR(20)) + ' rejected ('
            + CAST(DATEDIFF(MILLISECOND, @start_time, SYSDATETIME()) AS NVARCHAR(20)) + ' ms)';

        ---------------------------------------------------------------
        -- silver.wb_temperature  (temperature records + weather columns)
        ---------------------------------------------------------------
        SELECT @start_time = SYSDATETIME(), @target = 'silver.wb_temperature', @source = 'bronze.wb_temperature';
        TRUNCATE TABLE silver.wb_temperature;
        DROP TABLE IF EXISTS #temp;

        WITH typed AS (
            SELECT
                TRIM(REPLACE(t.record_type, CHAR(13), ''))                             AS record_type,
                TRIM(t.country)                                                        AS country,
                NULLIF(UPPER(TRIM(t.iso3)), '')                                        AS iso3,
                TRIM(t.year)                                                           AS raw_year,
                TRY_CAST(NULLIF(TRIM(t.year), '') AS INT)                              AS year,
                NULLIF(TRIM(t.avg_temp), '')                                           AS raw_avg_temp,
                TRY_CAST(NULLIF(TRIM(t.avg_temp), '') AS FLOAT)                        AS avg_temp,
                NULLIF(TRIM(t.humidity_pct), '')                                       AS raw_humidity,
                NULLIF(TRIM(t.wind_speed_ms), '')                                      AS raw_wind,
                NULLIF(TRIM(t.wind_speed_max_ms), '')                                  AS raw_wind_max,
                NULLIF(TRIM(t.precip_mm), '')                                          AS raw_precip,
                NULLIF(TRIM(t.era5_temp_c), '')                                        AS raw_era5_temp,
                NULLIF(TRIM(t.temp_max_c), '')                                         AS raw_temp_max,
                NULLIF(TRIM(t.temp_min_c), '')                                         AS raw_temp_min,
                NULLIF(TRIM(t.capital_city), '')                                       AS capital_city,
                TRY_CAST(NULLIF(TRIM(t.latitude), '') AS FLOAT)                        AS latitude,
                TRY_CAST(NULLIF(TRIM(t.longitude), '') AS FLOAT)                       AS longitude
            FROM bronze.wb_temperature t
        ),
        conformed AS (
            -- temp.csv names the country, the weather sources use its ISO3 code
            SELECT
                CASE WHEN t.record_type = 'weather' THEN c.country_name
                     ELSE COALESCE(a.country_name, t.country) END                      AS country_name,
                t.*
            FROM typed t
            LEFT JOIN silver.country_alias a ON a.source_name = t.country
            LEFT JOIN silver.country c       ON c.iso3 = t.iso3
        )
        SELECT
            *,
            -- a value outside its physical range (or the NASA fill value -999) is not kept
            CASE WHEN TRY_CAST(raw_humidity  AS FLOAT) BETWEEN   0 AND 100 THEN TRY_CAST(raw_humidity  AS FLOAT) END AS humidity_pct,
            CASE WHEN TRY_CAST(raw_wind      AS FLOAT) >= 0                THEN TRY_CAST(raw_wind      AS FLOAT) END AS wind_speed_ms,
            CASE WHEN TRY_CAST(raw_wind_max  AS FLOAT) >= 0                THEN TRY_CAST(raw_wind_max  AS FLOAT) END AS wind_speed_max_ms,
            CASE WHEN TRY_CAST(raw_precip    AS FLOAT) >= 0                THEN TRY_CAST(raw_precip    AS FLOAT) END AS precip_mm,
            CASE WHEN TRY_CAST(raw_era5_temp AS FLOAT) BETWEEN -60 AND  60 THEN TRY_CAST(raw_era5_temp AS FLOAT) END AS era5_temp_c,
            CASE WHEN TRY_CAST(raw_temp_max  AS FLOAT) BETWEEN -90 AND  60 THEN TRY_CAST(raw_temp_max  AS FLOAT) END AS temp_max_c,
            CASE WHEN TRY_CAST(raw_temp_min  AS FLOAT) BETWEEN -90 AND  60 THEN TRY_CAST(raw_temp_min  AS FLOAT) END AS temp_min_c,
            CASE
                WHEN ISNULL(record_type, '') NOT IN ('temperature', 'weather')  THEN 'record_type'
                WHEN year IS NULL                                               THEN 'year'
                WHEN record_type = 'temperature' AND avg_temp IS NULL           THEN 'avg_temp'
                WHEN record_type = 'weather'     AND country_name IS NULL       THEN 'iso3'
            END AS failed_column
        INTO #temp
        FROM conformed;

        -- a record without a temperature is rejected, but the weather on its row is still used
        INSERT INTO silver.wb_temperature (
            country_name, iso3, year, avg_temp_c, n_records, n_weather_rows,
            humidity_pct, wind_speed_ms, wind_speed_max_ms, era5_temp_c, precip_mm,
            temp_max_c, temp_min_c, capital_city, latitude, longitude
        )
        SELECT
            t.country_name,
            MAX(c.iso3),
            t.year,
            AVG(t.avg_temp),
            COUNT(t.avg_temp),
            SUM(CASE WHEN t.record_type = 'weather' THEN 1 ELSE 0 END),
            MAX(t.humidity_pct), MAX(t.wind_speed_ms), MAX(t.wind_speed_max_ms),
            MAX(t.era5_temp_c), MAX(t.precip_mm), MAX(t.temp_max_c), MAX(t.temp_min_c),
            MAX(t.capital_city), MAX(t.latitude), MAX(t.longitude)
        FROM #temp t
        LEFT JOIN silver.country c ON c.country_name = t.country_name
        WHERE t.failed_column IS NULL OR t.failed_column = 'avg_temp'
        GROUP BY t.country_name, t.year
        HAVING COUNT(t.avg_temp) > 0
            OR COUNT(t.humidity_pct) + COUNT(t.wind_speed_ms) + COUNT(t.wind_speed_max_ms)
             + COUNT(t.precip_mm) + COUNT(t.era5_temp_c) + COUNT(t.temp_max_c) + COUNT(t.temp_min_c) > 0;
        SET @rows = @@ROWCOUNT;

        -- weather condition: the year against the country's previous 30 years. A moving
        -- normal keeps the warming trend out of the label (against the fixed 1961-1990
        -- normal 84 % of the 2008-2013 crop-years would be 'Hot').
        WITH trailing AS (   -- only years of the ERA5 series, which has no gaps
            SELECT
                country_name, year, era5_temp_c, precip_mm,
                AVG(era5_temp_c)   OVER (PARTITION BY country_name ORDER BY year
                                         ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS temp_prev30_mean,
                STDEV(era5_temp_c) OVER (PARTITION BY country_name ORDER BY year
                                         ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS temp_prev30_sd,
                COUNT(era5_temp_c) OVER (PARTITION BY country_name ORDER BY year
                                         ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS temp_prev30_n,
                AVG(precip_mm)     OVER (PARTITION BY country_name ORDER BY year
                                         ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS precip_prev30_mean,
                STDEV(precip_mm)   OVER (PARTITION BY country_name ORDER BY year
                                         ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS precip_prev30_sd,
                COUNT(precip_mm)   OVER (PARTITION BY country_name ORDER BY year
                                         ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING) AS precip_prev30_n
            FROM silver.wb_temperature
            WHERE era5_temp_c IS NOT NULL OR humidity_pct IS NOT NULL OR precip_mm IS NOT NULL
        ),
        scored AS (
            SELECT
                country_name, year,
                CASE WHEN temp_prev30_n = 30
                     THEN (era5_temp_c - temp_prev30_mean) / NULLIF(temp_prev30_sd, 0) END   AS temp_z,
                CASE WHEN precip_prev30_n = 30
                     THEN (precip_mm - precip_prev30_mean) / NULLIF(precip_prev30_sd, 0) END AS precip_z
            FROM trailing
        ),
        states AS (
            SELECT
                *,
                CASE WHEN temp_z >=  @weather_z_threshold THEN 'Hot'
                     WHEN temp_z <= -@weather_z_threshold THEN 'Cool'
                     WHEN temp_z IS NOT NULL              THEN 'Normal' END   AS temp_state,
                CASE WHEN precip_z <= -@weather_z_threshold THEN 'Dry'
                     WHEN precip_z >=  @weather_z_threshold THEN 'Wet'
                     WHEN precip_z IS NOT NULL              THEN 'Normal' END AS moisture_state
            FROM scored
        )
        UPDATE t
        SET era5_temp_z       = s.temp_z,
            precip_z          = s.precip_z,
            temp_state        = s.temp_state,
            moisture_state    = s.moisture_state,
            weather_condition = CASE WHEN s.temp_state IS NULL OR s.moisture_state IS NULL THEN NULL
                                     WHEN s.temp_state = 'Normal' THEN s.moisture_state
                                     WHEN s.moisture_state = 'Normal' THEN s.temp_state
                                     ELSE s.temp_state + ' & ' + LOWER(s.moisture_state) END
        FROM silver.wb_temperature t
        JOIN states s ON s.country_name = t.country_name AND s.year = t.year;

        INSERT INTO silver.reject_log (source_table, business_key, column_name, raw_value, reason)
        SELECT
            @source,
            CONCAT(CASE WHEN record_type = 'weather' THEN iso3 ELSE country END, ' | ', raw_year),
            failed_column,
            CASE failed_column
                WHEN 'record_type' THEN record_type
                WHEN 'year'        THEN raw_year
                WHEN 'avg_temp'    THEN raw_avg_temp
                WHEN 'iso3'        THEN iso3
            END,
            CASE failed_column
                WHEN 'record_type' THEN 'unknown record_type'
                WHEN 'year'        THEN 'missing or invalid year'
                WHEN 'avg_temp'    THEN 'missing or non-numeric temperature'
                WHEN 'iso3'        THEN 'ISO3 code not in the country reference (aggregate or territory)'
            END
        FROM #temp
        WHERE failed_column IS NOT NULL;
        SET @rejected = @@ROWCOUNT;

        -- bad weather cells (the row itself is kept); one entry per country-year and column
        INSERT INTO silver.reject_log (source_table, business_key, column_name, raw_value, reason)
        SELECT DISTINCT
            'bronze.wb_temperature (weather cell)',
            CONCAT(t.iso3, ' | ', t.raw_year),
            v.column_name,
            v.raw_value,
            'missing, non-numeric or out-of-range weather value'
        FROM #temp t
        CROSS APPLY (VALUES
            ('humidity_pct',      t.raw_humidity,  t.humidity_pct),
            ('wind_speed_ms',     t.raw_wind,      t.wind_speed_ms),
            ('wind_speed_max_ms', t.raw_wind_max,  t.wind_speed_max_ms),
            ('precip_mm',         t.raw_precip,    t.precip_mm),
            ('era5_temp_c',       t.raw_era5_temp, t.era5_temp_c),
            ('temp_max_c',        t.raw_temp_max,  t.temp_max_c),
            ('temp_min_c',        t.raw_temp_min,  t.temp_min_c)
        ) v (column_name, raw_value, kept_value)
        WHERE v.raw_value IS NOT NULL AND v.kept_value IS NULL
          AND (t.failed_column IS NULL OR t.failed_column = 'avg_temp');

        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, rows_rejected, status, message)
        VALUES (@batch_id, 'silver.load_silver', @source, @target,
                @start_time, SYSDATETIME(), @rows, @rejected, 'SUCCESS',
                CONCAT('rows_loaded = country-years (city records averaged, weather attached), weather z threshold ',
                       @weather_z_threshold));
        PRINT '>> silver.wb_temperature: ' + CAST(@rows AS NVARCHAR(20)) + ' rows, '
            + CAST(@rejected AS NVARCHAR(20)) + ' rejected ('
            + CAST(DATEDIFF(MILLISECOND, @start_time, SYSDATETIME()) AS NVARCHAR(20)) + ' ms)';

        ---------------------------------------------------------------
        -- silver.fao_pesticides
        ---------------------------------------------------------------
        SELECT @start_time = SYSDATETIME(), @target = 'silver.fao_pesticides', @source = 'bronze.fao_pesticides';
        TRUNCATE TABLE silver.fao_pesticides;
        WITH typed AS (
            SELECT
                COALESCE(a.country_name, TRIM(p.area))                               AS country_name,
                TRY_CAST(NULLIF(TRIM(p.year), '') AS INT)                            AS year,
                TRY_CAST(NULLIF(TRIM(REPLACE(p.value, CHAR(13), '')), '') AS FLOAT)  AS pesticides_tonnes,
                TRIM(p.element)                                                      AS element,
                TRIM(p.item)                                                         AS item
            FROM bronze.fao_pesticides p
            LEFT JOIN silver.country_alias a ON a.source_name = TRIM(p.area)
        )
        INSERT INTO silver.fao_pesticides (country_name, year, pesticides_tonnes)
        SELECT country_name, year, AVG(pesticides_tonnes)
        FROM typed
        WHERE element = 'Use'
          AND item = 'Pesticides (total)'
          AND year IS NOT NULL
          AND pesticides_tonnes >= 0
        GROUP BY country_name, year;
        SET @rows = @@ROWCOUNT;

        INSERT INTO silver.reject_log (source_table, business_key, column_name, raw_value, reason)
        SELECT
            @source,
            CONCAT(area, ' | ', raw_year),
            CASE WHEN ISNULL(element, '') <> 'Use' OR ISNULL(item, '') <> 'Pesticides (total)' THEN 'item'
                 WHEN year IS NULL THEN 'year'
                 ELSE 'value' END,
            CASE WHEN ISNULL(element, '') <> 'Use' OR ISNULL(item, '') <> 'Pesticides (total)'
                      THEN CONCAT(element, ' / ', item)
                 WHEN year IS NULL THEN raw_year
                 ELSE raw_value END,
            CASE WHEN ISNULL(element, '') <> 'Use' OR ISNULL(item, '') <> 'Pesticides (total)'
                      THEN 'not Use / Pesticides (total)'
                 WHEN year IS NULL THEN 'missing or invalid year'
                 ELSE 'missing or negative pesticide value' END
        FROM (
            SELECT
                TRIM(area)                                                        AS area,
                TRIM(element)                                                     AS element,
                TRIM(item)                                                        AS item,
                TRIM(year)                                                        AS raw_year,
                NULLIF(TRIM(REPLACE(value, CHAR(13), '')), '')                    AS raw_value,
                TRY_CAST(NULLIF(TRIM(year), '') AS INT)                           AS year,
                TRY_CAST(NULLIF(TRIM(REPLACE(value, CHAR(13), '')), '') AS FLOAT) AS pesticides_tonnes
            FROM bronze.fao_pesticides
        ) p
        WHERE ISNULL(element, '') <> 'Use'
           OR ISNULL(item, '') <> 'Pesticides (total)'
           OR year IS NULL
           OR pesticides_tonnes IS NULL
           OR pesticides_tonnes < 0;
        SET @rejected = @@ROWCOUNT;

        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, rows_loaded, rows_rejected, status)
        VALUES (@batch_id, 'silver.load_silver', @source, @target,
                @start_time, SYSDATETIME(), @rows, @rejected, 'SUCCESS');
        PRINT '>> silver.fao_pesticides: ' + CAST(@rows AS NVARCHAR(20)) + ' rows, '
            + CAST(@rejected AS NVARCHAR(20)) + ' rejected ('
            + CAST(DATEDIFF(MILLISECOND, @start_time, SYSDATETIME()) AS NVARCHAR(20)) + ' ms)';

        IF @own_tran = 1 COMMIT TRANSACTION;
        PRINT '================================================';
        PRINT 'Silver load completed in '
            + CAST(DATEDIFF(SECOND, @batch_start, SYSDATETIME()) AS NVARCHAR(20)) + ' s';
        PRINT '================================================';
    END TRY
    BEGIN CATCH
        IF @own_tran = 1 AND @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF XACT_STATE() <> -1   -- a doomed outer transaction cannot write the log row
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, status, message)
        VALUES (@batch_id, 'silver.load_silver', ISNULL(@source, '(none)'), ISNULL(@target, '(none)'),
                ISNULL(@start_time, SYSDATETIME()), SYSDATETIME(), 'FAILED', ERROR_MESSAGE());
        PRINT '================================================';
        PRINT 'ERROR while loading Silver layer';
        PRINT 'Message: ' + ERROR_MESSAGE();
        PRINT 'Number : ' + CAST(ERROR_NUMBER() AS NVARCHAR(20));
        PRINT '================================================';
        THROW;
    END CATCH;
END;
GO
