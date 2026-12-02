/*
=============================================================================
AgriPulse - 00_reference.sql
=============================================================================
Reference (master) data. Run after 00_init.sql.
    Part 1  ref tables (all NVARCHAR) + provenance columns + load views
    Part 2  ref.load_reference: TRUNCATE + BULK INSERT the two seed files
Load with:  EXEC ref.load_reference @data_path = 'C:\AgriPulse\data';

WARNING: executing this whole script drops and recreates the ref tables, so
they are EMPTY until ref.load_reference runs again. In a presentation, select
one query and run only that; to rebuild everything run build_database.bat.
=============================================================================
*/

USE AgriPulse;
GO

/*
=============================================================================
Part 1: tables
=============================================================================
The two files in data/reference/ were written by the team to reconcile the
sources. They are master data, not data sources, so they live in their own
schema instead of Bronze (Bronze holds exactly the four source files).

    ref.country        <- data/reference/country_reference.csv
                          conformed country name, ISO3 code, World Bank region
    ref.country_alias  <- data/reference/country_aliases.csv
                          source spelling -> conformed country name

Like Bronze, the columns are NVARCHAR and every row carries source_file and
ingested_at; silver.load_silver types and checks them into silver.country and
silver.country_alias.
=============================================================================
*/

IF OBJECT_ID('ref.country', 'U') IS NOT NULL DROP TABLE ref.country;
GO
CREATE TABLE ref.country (
    country_name  NVARCHAR(100),
    iso3          NVARCHAR(10),
    region        NVARCHAR(50),
    source_file   NVARCHAR(500),
    ingested_at   DATETIME2 NOT NULL DEFAULT SYSDATETIME()
);
GO
CREATE OR ALTER VIEW ref.v_country_load AS
SELECT country_name, iso3, region
FROM ref.country;
GO

IF OBJECT_ID('ref.country_alias', 'U') IS NOT NULL DROP TABLE ref.country_alias;
GO
CREATE TABLE ref.country_alias (
    source_name   NVARCHAR(100),
    country_name  NVARCHAR(100),
    source_file   NVARCHAR(500),
    ingested_at   DATETIME2 NOT NULL DEFAULT SYSDATETIME()
);
GO
CREATE OR ALTER VIEW ref.v_country_alias_load AS
SELECT source_name, country_name
FROM ref.country_alias;
GO

/*
=============================================================================
Part 2: load procedure ref.load_reference
=============================================================================
Full refresh of the two reference files, with the same BULK INSERT options
as bronze.load_bronze. Each file writes one row to audit.load_log.

Parameter
    @data_path  the project's "data" folder as seen by the SQL Server service,
                e.g. 'C:\AgriPulse\data' (trailing backslash optional)

Usage
    EXEC ref.load_reference @data_path = 'C:\AgriPulse\data';
=============================================================================
*/

CREATE OR ALTER PROCEDURE ref.load_reference
    @data_path NVARCHAR(400)
AS
BEGIN
    SET NOCOUNT ON;

    DECLARE @batch_id UNIQUEIDENTIFIER = NEWID();
    DECLARE @start_time DATETIME2, @sql NVARCHAR(MAX);
    DECLARE @files TABLE (
        load_order  INT,
        table_name  SYSNAME,
        view_name   SYSNAME,
        file_name   NVARCHAR(200)
    );

    INSERT INTO @files VALUES
        (1, 'ref.country',       'ref.v_country_load',       'reference\country_reference.csv'),
        (2, 'ref.country_alias', 'ref.v_country_alias_load', 'reference\country_aliases.csv');

    DECLARE @table SYSNAME, @view SYSNAME, @file NVARCHAR(200), @full_path NVARCHAR(600), @rows INT;

    IF RIGHT(@data_path, 1) NOT IN ('\', '/')
        SET @data_path = @data_path + CASE WHEN CHARINDEX('/', @data_path) > 0 THEN '/' ELSE '\' END;

    -- one transaction per load: if a step fails, the layer stays as it was before the call
    -- (a caller that already opened a transaction keeps control of it)
    DECLARE @own_tran BIT = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;

    BEGIN TRY
        IF @own_tran = 1 BEGIN TRANSACTION;
        PRINT '================================================';
        PRINT 'Loading reference data from ' + @data_path;
        PRINT '================================================';

        DECLARE file_cursor CURSOR LOCAL FAST_FORWARD FOR
            SELECT table_name, view_name, file_name FROM @files ORDER BY load_order;

        OPEN file_cursor;
        FETCH NEXT FROM file_cursor INTO @table, @view, @file;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @start_time = SYSDATETIME();
            -- the data folder may use / (SQL Server on Linux): follow its separator
            SET @full_path = @data_path + CASE WHEN CHARINDEX('/', @data_path) > 0
                                               THEN REPLACE(@file, '\', '/') ELSE @file END;

            SET @sql = N'TRUNCATE TABLE ' + @table + N';
                BULK INSERT ' + @view + N'
                FROM N''' + REPLACE(@full_path, '''', '''''') + N'''
                WITH (
                    FORMAT          = ''CSV'',
                    FIRSTROW        = 2,
                    FIELDQUOTE      = ''"'',
                    FIELDTERMINATOR = '','',
                    ROWTERMINATOR   = ''0x0a'',
                    CODEPAGE        = ''65001'',
                    TABLOCK
                );
                UPDATE ' + @table + N' SET source_file = @path;';
            EXEC sp_executesql @sql, N'@path NVARCHAR(600)', @path = @full_path;

            SET @sql = N'SELECT @n = COUNT(*) FROM ' + @table + N';';
            EXEC sp_executesql @sql, N'@n INT OUTPUT', @n = @rows OUTPUT;

            INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                        start_time, end_time, rows_loaded, status)
            VALUES (@batch_id, 'ref.load_reference', @full_path, @table,
                    @start_time, SYSDATETIME(), @rows, 'SUCCESS');

            PRINT '>> ' + @table + ': ' + CAST(@rows AS NVARCHAR(20)) + ' rows';

            FETCH NEXT FROM file_cursor INTO @table, @view, @file;
        END;
        CLOSE file_cursor;
        DEALLOCATE file_cursor;
        IF @own_tran = 1 COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @own_tran = 1 AND @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        IF XACT_STATE() <> -1   -- a doomed outer transaction cannot write the log row
        INSERT INTO audit.load_log (batch_id, procedure_name, source_name, target_table,
                                    start_time, end_time, status, message)
        VALUES (@batch_id, 'ref.load_reference', ISNULL(@full_path, @data_path), ISNULL(@table, '(none)'),
                ISNULL(@start_time, SYSDATETIME()), SYSDATETIME(), 'FAILED', ERROR_MESSAGE());
        PRINT 'ERROR while loading reference data: ' + ERROR_MESSAGE();
        THROW;
    END CATCH;
END;
GO
