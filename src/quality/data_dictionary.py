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
}
CLIMATE_SOURCE = "silver.wb_climate (ERA5)"
POWER_SOURCE = "silver.nasa_power (NASA POWER)"

# (table, column) -> (definition, source, quality_rule); "*" matches any table
NEW_COLUMNS = {
    ("bronze.wb_climate", "iso3"): ("ISO3 code of the country, aggregate or territory, as received",
                                    "data/raw/climate_era5.csv", "none (raw text)"),
    ("bronze.wb_climate", "variable"): ("Climate variable: tas (mean temperature, deg C), hurs (relative "
                                        "humidity, %), pr (precipitation, mm per year)",
                                        "data/raw/climate_era5.csv", "none (raw text)"),
    ("bronze.wb_climate", "period"): ("Year of the annual value, as received (labelled by mid-year, "
                                      "e.g. 1990-07)", "data/raw/climate_era5.csv", "none (raw text)"),
    ("bronze.wb_climate", "value"): ("Annual value of the variable, as received",
                                     "data/raw/climate_era5.csv", "none (raw text)"),
    ("bronze.nasa_power", "iso3"): ("ISO3 code of the country, as received", "data/raw/weather_nasa_power.csv",
                                    "none (raw text)"),
    ("bronze.nasa_power", "capital_city"): ("Capital city whose coordinates were queried (World Bank country API)",
                                            "data/raw/weather_nasa_power.csv", "none (raw text)"),
    ("bronze.nasa_power", "latitude"): ("Latitude of the capital (decimal degrees), as received",
                                        "data/raw/weather_nasa_power.csv", "none (raw text)"),
    ("bronze.nasa_power", "longitude"): ("Longitude of the capital (decimal degrees), as received",
                                         "data/raw/weather_nasa_power.csv", "none (raw text)"),
    ("bronze.nasa_power", "parameter"): ("NASA POWER parameter: T2M_MAX, T2M_MIN, WS2M, WS2M_MAX",
                                         "data/raw/weather_nasa_power.csv", "none (raw text)"),
    ("bronze.nasa_power", "year"): ("Calendar year, as received", "data/raw/weather_nasa_power.csv",
                                    "none (raw text)"),
    ("bronze.nasa_power", "value"): ("Annual value (POWER month 13), as received; -999 means no data",
                                     "data/raw/weather_nasa_power.csv", "none (raw text)"),
    ("silver.wb_climate", "country_name"): ("Conformed country name (ISO3 matched to silver.country)",
                                            "bronze.wb_climate", "ISO3 in silver.country (else rejected)"),
    ("silver.wb_climate", "iso3"): ("ISO 3166-1 alpha-3 country code", "bronze.wb_climate", ""),
    ("silver.wb_climate", "year"): ("Calendar year", "bronze.wb_climate",
                                    "no gaps per country (check climate_series_without_gaps)"),
    ("silver.wb_climate", "temp_c"): ("Mean annual temperature, ERA5 country average (deg C)",
                                      "bronze.wb_climate (variable tas)", "between -60 and 60 (else rejected)"),
    ("silver.wb_climate", "humidity_pct"): ("Mean relative humidity, ERA5 country average (%)",
                                            "bronze.wb_climate (variable hurs)", "between 0 and 100 (else rejected)"),
    ("silver.wb_climate", "precip_mm"): ("Annual precipitation, ERA5 country average (mm)",
                                         "bronze.wb_climate (variable pr)", ">= 0 (else rejected)"),
    ("silver.nasa_power", "country_name"): ("Conformed country name (ISO3 matched to silver.country)",
                                            "bronze.nasa_power", "ISO3 in silver.country (else rejected)"),
    ("silver.nasa_power", "iso3"): ("ISO 3166-1 alpha-3 country code", "bronze.nasa_power", ""),
    ("silver.nasa_power", "year"): ("Calendar year", "bronze.nasa_power", ""),
    ("silver.nasa_power", "capital_city"): ("Capital city the values describe", "bronze.nasa_power", ""),
    ("silver.nasa_power", "latitude"): ("Latitude of the capital (decimal degrees)", "bronze.nasa_power", ""),
    ("silver.nasa_power", "longitude"): ("Longitude of the capital (decimal degrees)", "bronze.nasa_power", ""),
    ("silver.nasa_power", "temp_max_c"): ("Highest temperature of the year at the capital (deg C)",
                                          "bronze.nasa_power (T2M_MAX)", "-999 fill value rejected; >= temp_min_c"),
    ("silver.nasa_power", "temp_min_c"): ("Lowest temperature of the year at the capital (deg C)",
                                          "bronze.nasa_power (T2M_MIN)", "-999 fill value rejected"),
    ("silver.nasa_power", "wind_speed_ms"): ("Mean wind speed at 2 m at the capital (m/s)",
                                             "bronze.nasa_power (WS2M)", ">= 0 (else rejected)"),
    ("silver.nasa_power", "wind_speed_max_ms"): ("Highest wind speed of the year at 2 m at the capital (m/s)",
                                                 "bronze.nasa_power (WS2M_MAX)", ">= wind_speed_ms"),
    ("silver.wb_climate", "dwh_create_date"): ("When the pipeline wrote the row", "bronze.wb_climate", ""),
    ("silver.nasa_power", "dwh_create_date"): ("When the pipeline wrote the row", "bronze.nasa_power", ""),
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
        if (table, column) in known:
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
        elif column in ("source_file", "ingested_at") and (r.TABLE_SCHEMA, column) in by_column:
            k = by_column[(r.TABLE_SCHEMA if r.TABLE_SCHEMA != "ref" else "bronze", column)]
            file = {"bronze.wb_climate": "data/raw/climate_era5.csv",
                    "bronze.nasa_power": "data/raw/weather_nasa_power.csv"}.get(table, k.source)
            entry.update(definition=k.definition, source=file, quality_rule=k.quality_rule)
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
