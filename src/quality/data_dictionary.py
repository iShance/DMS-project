"""Regenerate docs/data_dictionary.csv from the live warehouse schema.

Every column of every table and view in the ref, bronze, silver, gold, semantic,
ml and audit schemas is listed with its SQL type and nullability as SQL Server
reports them. Definitions, sources, PII flags and quality rules are kept from the
current docs/data_dictionary.csv; columns that are not in it yet take their text
from NEW_COLUMNS below, so a column without a definition is reported, not hidden.

Run from the project root (needs AGRIPULSE_SQL_CONN, see .env.example):
    python -m src.quality.data_dictionary
"""

from __future__ import annotations

import pandas as pd

from src import config as cfg

DICTIONARY = cfg.PROJECT_ROOT / "docs" / "data_dictionary.csv"
COLUMNS = ["layer", "table", "column", "data_type", "definition", "source", "pii_flag", "nullable",
           "quality_rule"]
SCHEMAS = ["ref", "bronze", "silver", "gold", "semantic", "ml", "audit"]

WEATHER_GOLD = {
    "weather_condition_key": ("Surrogate key of the weather condition (gold.dim_weather_condition)",
                              "matches the two z-scores (check weather_condition_matches_rule)"),
    "era5_temp_c": ("Mean annual temperature, ERA5 country average (deg C)", "not NULL (check fact_weather_complete)"),
    "era5_temp_anomaly_c": ("ERA5 temperature minus the country's 1961-1990 mean (deg C)",
                            "not NULL (check fact_weather_complete)"),
    "era5_temp_z": ("ERA5 temperature minus the mean of the previous 30 years, divided by their standard "
                    "deviation (moving normal)", "not NULL (check fact_weather_complete)"),
    "humidity_pct": ("Mean relative humidity, ERA5 country average (%)", "not NULL (check fact_weather_complete)"),
    "humidity_anomaly_pp": ("Relative humidity minus the country's 1961-1990 mean (percentage points)",
                            "not NULL (check fact_weather_complete)"),
    "precip_mm": ("Annual precipitation, ERA5 country average (mm)", "not NULL (check fact_weather_complete)"),
    "precip_anomaly_pct": ("Precipitation / the country's 1961-1990 mean - 1 (%)",
                           "not NULL (check fact_weather_complete)"),
    "precip_z": ("Precipitation minus the mean of the previous 30 years, divided by their standard deviation "
                 "(moving normal)", "not NULL (check fact_weather_complete)"),
    "temp_max_c": ("Highest temperature of the year at the capital city (NASA POWER T2M_MAX, deg C)",
                   "not NULL (check fact_weather_complete)"),
    "temp_min_c": ("Lowest temperature of the year at the capital city (NASA POWER T2M_MIN, deg C)",
                   "not NULL (check fact_weather_complete)"),
    "wind_speed_ms": ("Mean wind speed at 2 m at the capital city (NASA POWER WS2M, m/s)",
                      "not NULL (check fact_weather_complete)"),
    "wind_speed_max_ms": ("Highest wind speed of the year at 2 m at the capital city (NASA POWER WS2M_MAX, m/s)",
                          "not NULL (check fact_weather_complete)"),
    "weather_condition": ("Weather condition of the year: temperature state x moisture state, e.g. 'Hot & dry'",
                          ""),
    "temp_state": ("Cool / Normal / Hot: ERA5 temperature z <= -1, between, >= +1 (vs the previous 30 years)", ""),
    "moisture_state": ("Dry / Normal / Wet: precipitation z <= -1, between, >= +1 (vs the previous 30 years)", ""),
    "humidity_z": ("Relative humidity minus the mean of the previous 30 years, divided by their standard deviation "
                   "(moving normal, like precip_z)", "not NULL (check fact_weather_complete)"),
    "temp_max_z": ("Highest temperature of the year minus the mean of the previous 10 years, divided by their "
                   "standard deviation (NASA POWER, at least 5 years)", "not NULL (check fact_weather_complete)"),
    "temp_min_z": ("Lowest temperature of the year minus the mean of the previous 10 years, divided by their "
                   "standard deviation (NASA POWER, at least 5 years)", "not NULL (check fact_weather_complete)"),
    "wind_speed_z": ("Mean wind speed minus the mean of the previous 10 years, divided by their standard "
                     "deviation (NASA POWER, at least 5 years)", "not NULL (check fact_weather_complete)"),
    "prev_precip_z": ("Last year's precip_z (moisture carried over into the season)",
                      "not NULL (check fact_weather_complete)"),
    "prev_humidity_z": ("Last year's humidity_z", "not NULL (check fact_weather_complete)"),
}
CLIMATE_SOURCE = "silver.wb_temperature (ERA5)"
POWER_SOURCE = "silver.wb_temperature (NASA POWER)"

# Series-history features of gold.fact_crop_year (gold.load_gold w6/w7): the 10 calendar years
# before the crop-year, NULL when fewer than 5 of them have a value. Known before the season.
HISTORY_SOURCE = "silver.fao_yield (densified series, 10 previous years)"
HISTORY_GOLD = {
    "prev2_yield_dev_pct": ("Deviation from baseline two years before (LAG 2 of yield_dev_pct, %)",
                            "previous years only (tests/test_pipeline.py)"),
    "hist_shock_rate_10y": ("Share of shock years among the 10 previous years (at least 5 labelled)",
                            "between 0 and 1; previous years only"),
    "hist_dev_sd_10y": ("Standard deviation of yield_dev_pct over the 10 previous years: how volatile the "
                        "series is (percentage points)", ">= 0; previous years only"),
    "yield_trend_pct": ("Slope of the least-squares line of LOG(yield) on the year over the 10 previous years, "
                        "as % per year", "previous years only"),
    "trend_gap_pct": ("That trend line extrapolated to this year, against baseline_yield_hg_ha (%): where the "
                      "trend expects the yield relative to the label's reference", "previous years only"),
}

RAW_TEMP = "data/raw/temp.csv"

# columns whose meaning changed when the weather joined the temperature table: the text
# below replaces the one in the current dictionary
CHANGED = {("bronze.wb_temperature", "country"), ("bronze.wb_temperature", "avg_temp"),
           ("silver.wb_temperature", "avg_temp_c"), ("silver.wb_temperature", "n_records")}

# (table, column) -> (definition, source, quality_rule)
NEW_COLUMNS = {
    ("bronze.wb_temperature", "country"): (
        "Country name; several city/station records per country-year (blank for weather-only rows of codes "
        "outside the reference)", RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "avg_temp"): (
        "Annual average temperature (\u00b0C) as received from Kaggle; blank when missing and on weather-only rows",
        RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "humidity_pct"): ("Relative humidity, ERA5 country average (%), as received",
                                                RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "wind_speed_ms"): ("Mean wind speed at 2 m at the capital (NASA WS2M, m/s), as received",
                                                 RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "weather_condition"): (
        "Weather condition of the year, e.g. 'Hot & dry'; calculated when the file is built, from ERA5 temperature "
        "and precipitation against the previous 30 years", RAW_TEMP,
        "equals silver.wb_temperature (check weather_condition_matches_rule)"),
    ("bronze.wb_temperature", "wind_speed_max_ms"): ("Highest wind speed of the year at the capital (NASA WS2M_MAX, "
                                                     "m/s), as received", RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "precip_mm"): ("Precipitation, ERA5 country average (mm per year), as received",
                                             RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "era5_temp_c"): ("Mean air temperature, ERA5 country average (deg C), as received",
                                               RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "temp_max_c"): ("Highest temperature of the year at the capital (NASA T2M_MAX, deg C), "
                                              "as received; -999 means no data", RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "temp_min_c"): ("Lowest temperature of the year at the capital (NASA T2M_MIN, deg C), "
                                              "as received; -999 means no data", RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "iso3"): ("ISO3 code the weather columns were matched on", RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "capital_city"): ("Capital city whose coordinates NASA POWER was queried at",
                                                RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "latitude"): ("Latitude of the capital (decimal degrees), as received",
                                            RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "longitude"): ("Longitude of the capital (decimal degrees), as received",
                                             RAW_TEMP, "none (raw text)"),
    ("bronze.wb_temperature", "record_type"): ("temperature = a row of temp.csv; weather = a country-year only the "
                                               "weather downloads have", RAW_TEMP, "none (raw text)"),
    ("silver.wb_temperature", "iso3"): ("ISO 3166-1 alpha-3 country code", "silver.country", ""),
    ("silver.wb_temperature", "avg_temp_c"): (
        "Mean annual temperature (\u00b0C) of the country's city records; NULL in a weather-only year",
        "bronze.wb_temperature", "records without a temperature rejected; between -30 and 45"),
    ("silver.wb_temperature", "n_records"): ("Number of city/station records averaged (0 in a weather-only year)",
                                             "bronze.wb_temperature", ""),
    ("silver.wb_temperature", "n_weather_rows"): ("1 when Bronze has a weather-only row for this country-year, else 0",
                                                  "bronze.wb_temperature",
                                                  "n_records + n_weather_rows + rejects = raw rows"),
    ("silver.wb_temperature", "humidity_pct"): ("Mean relative humidity, ERA5 country average (%)",
                                                "bronze.wb_temperature", "between 0 and 100 (else NULL and logged)"),
    ("silver.wb_temperature", "wind_speed_ms"): ("Mean wind speed at 2 m at the capital (NASA WS2M, m/s)",
                                                 "bronze.wb_temperature", ">= 0 (else NULL and logged)"),
    ("silver.wb_temperature", "wind_speed_max_ms"): ("Highest wind speed of the year at the capital (NASA WS2M_MAX, m/s)",
                                                     "bronze.wb_temperature", ">= wind_speed_ms"),
    ("silver.wb_temperature", "weather_condition"): ("Weather condition of the year: temperature state x moisture "
                                                     "state, e.g. 'Hot & dry'", "derived in silver.load_silver",
                                                     "same label as Gold (check weather_condition_matches_rule)"),
    ("silver.wb_temperature", "temp_state"): ("Cool / Normal / Hot: era5_temp_z <= -1, between, >= +1",
                                              "derived in silver.load_silver", ""),
    ("silver.wb_temperature", "moisture_state"): ("Dry / Normal / Wet: precip_z <= -1, between, >= +1",
                                                  "derived in silver.load_silver", ""),
    ("silver.wb_temperature", "era5_temp_c"): ("Mean annual temperature, ERA5 country average (deg C)",
                                               "bronze.wb_temperature", "between -60 and 60; no gaps per country "
                                               "(check climate_series_without_gaps)"),
    ("silver.wb_temperature", "era5_temp_z"): ("era5_temp_c minus the mean of the previous 30 years, divided by their "
                                               "standard deviation", "derived in silver.load_silver", ""),
    ("silver.wb_temperature", "precip_mm"): ("Annual precipitation, ERA5 country average (mm)",
                                             "bronze.wb_temperature", ">= 0 (else NULL and logged)"),
    ("silver.wb_temperature", "precip_z"): ("precip_mm minus the mean of the previous 30 years, divided by their "
                                            "standard deviation", "derived in silver.load_silver", ""),
    ("silver.wb_temperature", "temp_max_c"): ("Highest temperature of the year at the capital (NASA T2M_MAX, deg C)",
                                              "bronze.wb_temperature", "-999 fill value not kept; >= temp_min_c"),
    ("silver.wb_temperature", "temp_min_c"): ("Lowest temperature of the year at the capital (NASA T2M_MIN, deg C)",
                                              "bronze.wb_temperature", "-999 fill value not kept"),
    ("silver.wb_temperature", "capital_city"): ("Capital city the NASA values describe", "bronze.wb_temperature", ""),
    ("silver.wb_temperature", "latitude"): ("Latitude of the capital (decimal degrees)", "bronze.wb_temperature", ""),
    ("silver.wb_temperature", "longitude"): ("Longitude of the capital (decimal degrees)", "bronze.wb_temperature", ""),
    ("gold.dim_weather_condition", "weather_condition_key"): ("Surrogate key of the weather condition",
                                                              "condition definitions (static)", "primary key"),
    ("gold.dim_weather_condition", "weather_condition"): ("Condition label, e.g. 'Hot & dry' (9 conditions)",
                                                          "condition definitions (static)", "unique"),
    ("gold.dim_weather_condition", "temp_state"): ("Cool / Normal / Hot (ERA5 temperature z vs the previous "
                                                   "30 years)", "condition definitions (static)", ""),
    ("gold.dim_weather_condition", "moisture_state"): ("Dry / Normal / Wet (ERA5 precipitation z vs the "
                                                       "previous 30 years)", "condition definitions (static)", ""),
    ("gold.dim_weather_condition", "description"): ("The rule that defines the condition",
                                                    "condition definitions (static)", ""),
    ("semantic.v_shock_rate_by_weather", "avg_precip_anomaly_pct"): (
        "Mean precipitation anomaly vs 1961-1990 (%)", "gold.fact_crop_year", ""),
    ("semantic.v_shock_rate_by_weather", "avg_humidity_anomaly_pp"): (
        "Mean humidity anomaly vs 1961-1990 (percentage points)", "gold.fact_crop_year", ""),
    ("semantic.v_shock_rate_by_weather", "avg_temp_anomaly_c"): (
        "Mean ERA5 temperature anomaly vs 1961-1990 (deg C)", "gold.fact_crop_year", ""),
}

# tables renamed when the seed tables moved from Bronze to the ref schema, and renamed checks
RENAMED = {"bronze.ref_country": "ref.country", "bronze.ref_country_alias": "ref.country_alias"}
RENAMED_TEXT = {
    "bronze_rows_equal_kept_rows_plus_rejects": "raw_rows_equal_kept_rows_plus_rejects",
    "bronze_rows_have_provenance": "raw_rows_have_provenance",
    "data/raw/temp.csv": "data/raw/temp.csv",
    "silver.wb_climate (ERA5)": "silver.wb_temperature (ERA5)",
    "silver.nasa_power (NASA POWER)": "silver.wb_temperature (NASA POWER)",
    "bronze rows = kept rows + rejected rows": "raw rows = kept rows + rejected rows",
    "all bronze tables (silver.load_silver)": "all ref and Bronze tables (silver.load_silver)",
}


def _sql_type(r) -> str:
    t = r.DATA_TYPE.upper()
    if t in ("NVARCHAR", "VARCHAR", "NCHAR", "CHAR"):
        n = int(r.CHARACTER_MAXIMUM_LENGTH)
        return f"{t}({'MAX' if n == -1 else n})"
    if t in ("DECIMAL", "NUMERIC"):
        return f"{t}({int(r.NUMERIC_PRECISION)},{int(r.NUMERIC_SCALE)})"
    return t


def live_schema(engine) -> pd.DataFrame:
    q = f"""
        SELECT TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, DATA_TYPE, CHARACTER_MAXIMUM_LENGTH,
               NUMERIC_PRECISION, NUMERIC_SCALE, IS_NULLABLE, ORDINAL_POSITION
        FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA IN ({", ".join(f"'{s}'" for s in SCHEMAS)})
          AND TABLE_NAME NOT LIKE 'v[_]%[_]load'          -- BULK INSERT helper views
        """
    df = pd.read_sql(q, engine)
    df["order"] = df.TABLE_SCHEMA.map({s: i for i, s in enumerate(SCHEMAS)})
    return df.sort_values(["order", "TABLE_NAME", "ORDINAL_POSITION"])


def build(engine) -> tuple[pd.DataFrame, list[str]]:
    old = pd.read_csv(DICTIONARY, dtype=str, keep_default_na=False)
    old["table"] = old.table.replace(RENAMED)
    for col in ("source", "definition"):
        old[col] = (old[col].str.replace("bronze.ref_country_alias", "ref.country_alias", regex=False)
                            .str.replace("bronze.ref_country", "ref.country", regex=False))
    for col in ("source", "definition", "quality_rule"):
        for a, b in RENAMED_TEXT.items():
            old[col] = old[col].str.replace(a, b, regex=False)
    old.loc[old.layer.eq("bronze") & old.table.str.startswith("ref."), "layer"] = "ref"
    old.loc[old.table.str.startswith("ref."), "definition"] = old.definition.str.replace(
        "bronze.load_bronze", "ref.load_reference", regex=False)
    known = {(r.table, r.column): r for r in old.itertuples()}
    by_column = {}
    for r in old.itertuples():
        by_column.setdefault((r.layer, r.column), r)

    rows, missing = [], []
    for r in live_schema(engine).itertuples():
        table, column = f"{r.TABLE_SCHEMA}.{r.TABLE_NAME}", r.COLUMN_NAME
        entry = {"layer": r.TABLE_SCHEMA, "table": table, "column": column, "data_type": _sql_type(r),
                 "pii_flag": "no", "nullable": "yes" if r.IS_NULLABLE == "YES" else "no"}
        if (table, column) in known and (table, column) not in CHANGED:
            k = known[(table, column)]
            entry.update(definition=k.definition, source=k.source, pii_flag=k.pii_flag, quality_rule=k.quality_rule)
        elif (table, column) in NEW_COLUMNS:
            d, s, q = NEW_COLUMNS[(table, column)]
            entry.update(definition=d, source=s, quality_rule=q)
        elif r.TABLE_SCHEMA in ("gold", "semantic") and column in WEATHER_GOLD:
            d, q = WEATHER_GOLD[column]
            src = POWER_SOURCE if column.startswith(("temp_m", "wind")) else CLIMATE_SOURCE
            if table != "gold.fact_crop_year":
                src, q = ("gold.fact_crop_year + dims", "")
            entry.update(definition=d, source=src, quality_rule=q)
        elif r.TABLE_SCHEMA == "gold" and column in HISTORY_GOLD:
            d, q = HISTORY_GOLD[column]
            src = HISTORY_SOURCE if table == "gold.fact_crop_year" else "gold.fact_crop_year"
            entry.update(definition=d, source=src, quality_rule=q if table == "gold.fact_crop_year" else "")
        elif column in ("source_file", "ingested_at") and (r.TABLE_SCHEMA, column) in by_column:
            k = by_column[(r.TABLE_SCHEMA if r.TABLE_SCHEMA != "ref" else "bronze", column)]
            entry.update(definition=k.definition, source=k.source, quality_rule=k.quality_rule)
        elif (r.TABLE_SCHEMA, column) in by_column:   # same column elsewhere in the layer
            k = by_column[(r.TABLE_SCHEMA, column)]
            entry.update(definition=k.definition, source=k.source if r.TABLE_SCHEMA != "gold" else table,
                         quality_rule="")
        else:
            entry.update(definition="TODO: describe this column", source="", quality_rule="")
            missing.append(f"{table}.{column}")
        rows.append(entry)
    return pd.DataFrame(rows)[COLUMNS], missing


def main() -> int:
    from src.db import get_engine

    dictionary, missing = build(get_engine())
    dictionary.to_csv(DICTIONARY, index=False, encoding="utf-8", lineterminator="\n")
    print(f"{DICTIONARY.name}: {len(dictionary)} columns in {dictionary.table.nunique()} tables and views")
    for m in missing:
        print("  no definition yet:", m)
    return 1 if missing else 0


if __name__ == "__main__":
    raise SystemExit(main())
