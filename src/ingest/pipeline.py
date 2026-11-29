"""Pandas implementation of the AgriPulse Medallion pipeline (ref + Bronze -> Silver -> Gold).

The reference implementation is the SQL Server warehouse in sql/. This module
applies the same rules step by step so the mining notebooks can run on any
machine, and so the two Gold layers can be compared row for row.

Run from the project root:
    python -m src.ingest.pipeline
"""

from __future__ import annotations

import numpy as np
import pandas as pd

from src import config as cfg


# ---------------------------------------------------------------------------
# Reference (master data written for the project) and Bronze (the six source
# files): raw files as text, nothing parsed (mirrors the NVARCHAR tables)
# ---------------------------------------------------------------------------

REFERENCE_FILES = {
    "country": cfg.REFERENCE_DIR / "country_reference.csv",
    "country_alias": cfg.REFERENCE_DIR / "country_aliases.csv",
}
REFERENCE_COLUMNS = {
    "country": ["country_name", "iso3", "region"],
    "country_alias": ["source_name", "country_name"],
}

BRONZE_FILES = {
    "fao_yield": cfg.SOURCE_DIR / "yield.csv",
    "wb_rainfall": cfg.SOURCE_DIR / "rainfall.csv",
    "wb_temperature": cfg.SOURCE_DIR / "temp.csv",
    "fao_pesticides": cfg.SOURCE_DIR / "pesticides.csv",
    "wb_climate": cfg.SOURCE_DIR / "climate_era5.csv",
    "nasa_power": cfg.SOURCE_DIR / "weather_nasa_power.csv",
}
BRONZE_COLUMNS = {
    "fao_yield": ["domain_code", "domain", "area_code", "area", "element_code", "element",
                  "item_code", "item", "year_code", "year", "unit", "value"],
    "wb_rainfall": ["area", "year", "average_rain_fall_mm_per_year"],
    "wb_temperature": ["year", "country", "avg_temp"],
    "fao_pesticides": ["domain", "area", "element", "item", "year", "unit", "value"],
    "wb_climate": ["iso3", "variable", "period", "value"],
    "nasa_power": ["iso3", "capital_city", "latitude", "longitude", "parameter", "year", "value"],
}


def _read_raw(files: dict, columns: dict) -> dict[str, pd.DataFrame]:
    out = {}
    ingested_at = pd.Timestamp.now()
    for name, path in files.items():
        df = pd.read_csv(path, dtype=str, keep_default_na=False, encoding="utf-8")
        df.columns = columns[name]
        df["source_file"] = str(path)
        df["ingested_at"] = ingested_at
        out[name] = df
    return out


def load_reference() -> dict[str, pd.DataFrame]:
    """The two seed files as text, plus source_file and ingested_at (schema ref)."""
    return _read_raw(REFERENCE_FILES, REFERENCE_COLUMNS)


def load_bronze() -> dict[str, pd.DataFrame]:
    """The six source files as text, plus source_file and ingested_at (schema bronze)."""
    return _read_raw(BRONZE_FILES, BRONZE_COLUMNS)


# ---------------------------------------------------------------------------
# Silver: typed, trimmed, conformed country names, de-duplicated
# ---------------------------------------------------------------------------

# Reasons written to the reject log, keyed by (source table, failed rule);
# the same texts as silver.reject_log in sql/02_silver.sql.
REJECT_REASONS = {
    ("ref.country", "missing"): "missing country_name",
    ("ref.country", "duplicate"): "duplicate country_name (first row kept)",
    ("ref.country_alias", "missing"): "missing source_name",
    ("ref.country_alias", "duplicate"): "duplicate source_name (first row kept)",
    ("bronze.fao_yield", "element"): "not a yield record (element / unit)",
    ("bronze.fao_yield", "year"): "missing or invalid year",
    ("bronze.fao_yield", "area_code"): "FAO China aggregate (area 351) double counts its parts",
    ("bronze.fao_yield", "value"): "missing or zero yield (FAO missing record)",
    ("bronze.fao_yield", "area"): "duplicate country x crop x year after name conforming (lowest area code kept)",
    ("bronze.wb_rainfall", "year"): "missing or invalid year",
    ("bronze.wb_rainfall", "average_rain_fall_mm_per_year"): "missing or non-numeric rainfall (blank or ..)",
    ("bronze.wb_rainfall", "negative"): "negative rainfall",
    ("bronze.wb_temperature", "year"): "missing or invalid year",
    ("bronze.wb_temperature", "avg_temp"): "missing or non-numeric temperature",
    ("bronze.fao_pesticides", "item"): "not Use / Pesticides (total)",
    ("bronze.fao_pesticides", "year"): "missing or invalid year",
    ("bronze.fao_pesticides", "value"): "missing or negative pesticide value",
    ("bronze.wb_climate", "iso3"): "ISO3 code not in the country reference (aggregate or territory)",
    ("bronze.wb_climate", "variable"): "unknown climate variable",
    ("bronze.wb_climate", "period"): "missing or invalid period",
    ("bronze.wb_climate", "value"): "missing, non-numeric or out-of-range climate value",
    ("bronze.wb_climate", "duplicate"): "duplicate country x variable x year (first row kept)",
    ("bronze.nasa_power", "iso3"): "ISO3 code not in the country reference",
    ("bronze.nasa_power", "parameter"): "unknown NASA POWER parameter",
    ("bronze.nasa_power", "year"): "missing or invalid year",
    ("bronze.nasa_power", "fill"): "NASA POWER fill value -999 (no data)",
    ("bronze.nasa_power", "value"): "missing, non-numeric or out-of-range weather value",
    ("bronze.nasa_power", "duplicate"): "duplicate country x parameter x year (first row kept)",
}
REJECT_COLUMNS = ["source_table", "business_key", "column_name", "raw_value", "reason"]


def _num(s: pd.Series) -> pd.Series:
    """TRY_CAST equivalent: blanks, '..' and 'NA' become NaN."""
    return pd.to_numeric(s.str.strip(), errors="coerce")


def _conform(names: pd.Series, aliases: dict[str, str]) -> pd.Series:
    trimmed = names.str.strip()
    return trimmed.map(aliases).fillna(trimmed)


def _text(layer: dict[str, pd.DataFrame], name: str, columns: dict) -> pd.DataFrame:
    """The CSV columns of a raw table, trimmed (provenance columns left out)."""
    return layer[name][columns[name]].apply(lambda c: c.str.strip())


def _rejects(source_table: str, rows: pd.DataFrame, key: pd.Series, column: pd.Series,
             raw: pd.Series, reason_key: pd.Series | None = None) -> pd.DataFrame:
    """Reject-log rows for `rows`; reason_key defaults to the failed column.

    An empty raw value is stored as missing (NaN), as silver.load_silver logs
    an empty value as NULL.
    """
    reason_key = column if reason_key is None else reason_key
    raw = pd.Series(np.asarray(raw, dtype=object), index=rows.index)
    out = pd.DataFrame({
        "source_table": source_table,
        "business_key": key,
        "column_name": column,
        "raw_value": raw.where(raw != ""),
        "reason": [REJECT_REASONS[(source_table, k)] for k in reason_key],
    }, index=rows.index)
    return out[REJECT_COLUMNS]


def _long_to_wide(raw: pd.DataFrame, typed: pd.DataFrame, failed: pd.Series, item_col: str,
                  key_cols: list[str], value_names: dict[str, str]) -> pd.DataFrame:
    """Pivot the accepted rows of a long weather table to one row per country-year."""
    ok = typed[failed == ""]
    wide = ok.pivot_table(index=key_cols, columns=item_col, values="value", aggfunc="max")
    wide = wide.reindex(columns=list(value_names)).rename(columns=value_names)
    return wide.reset_index().rename_axis(columns=None)


def build_silver(bronze: dict[str, pd.DataFrame],
                 reference: dict[str, pd.DataFrame] | None = None) -> dict[str, pd.DataFrame]:
    reference = load_reference() if reference is None else reference
    rejects = []

    # --- reference tables (first row wins on duplicates, blanks rejected) ---
    country = _text(reference, "country", REFERENCE_COLUMNS)
    blank, dup = country.country_name == "", country.country_name.duplicated() & (country.country_name != "")
    bad = country[blank | dup]
    rejects.append(_rejects("ref.country", bad, bad.country_name, pd.Series("country_name", bad.index),
                            bad.country_name, np.where(blank[bad.index], "missing", "duplicate")))
    country = country[~blank & ~dup].copy()
    country["iso3"] = country.iso3.str.upper()
    iso3_to_country = dict(zip(country.iso3, country.country_name))

    alias_df = _text(reference, "country_alias", REFERENCE_COLUMNS)
    blank, dup = alias_df.source_name == "", alias_df.source_name.duplicated() & (alias_df.source_name != "")
    bad = alias_df[blank | dup]
    rejects.append(_rejects("ref.country_alias", bad, bad.source_name, pd.Series("source_name", bad.index),
                            bad.source_name, np.where(blank[bad.index], "missing", "duplicate")))
    alias_df = alias_df[~blank & ~dup]
    aliases = dict(zip(alias_df.source_name, alias_df.country_name))

    # --- FAO yield -------------------------------------------------------
    raw = _text(bronze, "fao_yield", BRONZE_COLUMNS)
    y = bronze["fao_yield"][BRONZE_COLUMNS["fao_yield"]].copy()
    y["area_code"] = _num(y.area_code)
    y["item_code"] = _num(y.item_code)
    y["year"] = _num(y.year)
    y["yield_hg_ha"] = _num(y.value)
    failed = pd.Series(np.select(
        [(raw.element != "Yield") | (raw.unit != "hg/ha"),
         y.year.isna(),
         y.area_code == cfg.FAO_CHINA_AGGREGATE_CODE,
         ~(y.yield_hg_ha > 0)],  # 0 hg/ha in FAO data marks a missing record
        ["element", "year", "area_code", "value"], default=""), index=y.index)
    y["source_area"] = raw.area
    y["country_name"] = _conform(y.area, aliases)
    y["crop_name"] = raw.item
    y["crop_group"] = y.crop_name.map(cfg.CROP_GROUPS).fillna("Other")
    kept = y[failed == ""].sort_values(["country_name", "crop_name", "year", "area_code"])
    dup_idx = kept.index[kept.duplicated(["country_name", "crop_name", "year"])]
    failed[dup_idx] = "area"
    bad = raw[failed != ""]
    col = failed[bad.index]
    raw_value = np.select(
        [col == "element", col == "year", col == "area_code", col == "value"],
        [bad.element + " / " + bad.unit, bad.year, bad.area_code, bad.value], default=bad.area)
    rejects.append(_rejects("bronze.fao_yield", bad, bad.area + " | " + bad.item + " | " + bad.year,
                            col, raw_value))
    y = kept.drop(dup_idx)
    silver_yield = y[["country_name", "source_area", "area_code", "crop_name", "item_code",
                      "crop_group", "year", "yield_hg_ha"]].rename(
        columns={"area_code": "fao_area_code", "item_code": "fao_item_code"})
    silver_yield = silver_yield.astype({"fao_area_code": int, "fao_item_code": int, "year": int})

    # --- World Bank rainfall --------------------------------------------
    raw = _text(bronze, "wb_rainfall", BRONZE_COLUMNS)
    r = bronze["wb_rainfall"][BRONZE_COLUMNS["wb_rainfall"]].copy()
    r["country_name"] = _conform(r.area, aliases)
    r["year"] = _num(r.year)
    r["rainfall_mm"] = _num(r.average_rain_fall_mm_per_year)
    ok = r.year.notna() & (r.rainfall_mm >= 0)
    bad, rb = raw[~ok], r[~ok]
    col = np.where(rb.year.isna(), "year", "average_rain_fall_mm_per_year")
    reason = np.where(rb.year.isna(), "year",
                      np.where(rb.rainfall_mm.isna(), "average_rain_fall_mm_per_year", "negative"))
    rejects.append(_rejects("bronze.wb_rainfall", bad, bad.area + " | " + bad.year, col,
                            np.where(rb.year.isna(), bad.year, bad.average_rain_fall_mm_per_year), reason))
    r = r[ok]
    r = r.groupby(["country_name", "year"], as_index=False).rainfall_mm.mean()
    # Complete country x year grid; gaps (blank cells, and 1988/2003 which are
    # absent from the file) get the country's long-term mean.
    years = pd.DataFrame({"year": range(cfg.RAINFALL_START_YEAR, cfg.RAINFALL_END_YEAR + 1)})
    grid = pd.DataFrame({"country_name": r.country_name.unique()}).merge(years, how="cross")
    rain = grid.merge(r, on=["country_name", "year"], how="left")
    country_mean = rain.groupby("country_name").rainfall_mm.transform("mean")
    rain["is_imputed"] = rain.rainfall_mm.isna().astype(int)
    rain["rainfall_mm"] = rain.rainfall_mm.fillna(country_mean)
    silver_rain = rain.astype({"year": int})

    # --- Temperature (several city records per country-year) ------------
    raw = _text(bronze, "wb_temperature", BRONZE_COLUMNS)
    t = bronze["wb_temperature"][BRONZE_COLUMNS["wb_temperature"]].copy()
    t["country_name"] = _conform(t.country, aliases)
    t["year"] = _num(t.year)
    t["avg_temp"] = _num(t.avg_temp)
    ok = t.year.notna() & t.avg_temp.notna()
    bad, tb = raw[~ok], t[~ok]
    col = np.where(tb.year.isna(), "year", "avg_temp")
    rejects.append(_rejects("bronze.wb_temperature", bad, bad.country + " | " + bad.year, col,
                            np.where(tb.year.isna(), bad.year, bad.avg_temp)))
    t = t[ok]
    silver_temp = (t.groupby(["country_name", "year"])
                    .agg(avg_temp_c=("avg_temp", "mean"), n_records=("avg_temp", "size"))
                    .reset_index().astype({"year": int}))

    # --- FAO pesticides --------------------------------------------------
    raw = _text(bronze, "fao_pesticides", BRONZE_COLUMNS)
    p = bronze["fao_pesticides"][BRONZE_COLUMNS["fao_pesticides"]].copy()
    p["country_name"] = _conform(p.area, aliases)
    p["year"] = _num(p.year)
    p["pesticides_tonnes"] = _num(p.value)
    not_item = (raw.element != "Use") | (raw.item != "Pesticides (total)")
    ok = ~not_item & p.year.notna() & (p.pesticides_tonnes >= 0)
    bad = raw[~ok]
    col = np.select([not_item[~ok], p.year[~ok].isna()], ["item", "year"], default="value")
    raw_value = np.select([col == "item", col == "year"],
                          [bad.element + " / " + bad.item, bad.year], default=bad.value)
    rejects.append(_rejects("bronze.fao_pesticides", bad, bad.area + " | " + bad.year, col, raw_value))
    p = p[ok]
    silver_pest = (p.groupby(["country_name", "year"], as_index=False).pesticides_tonnes.mean()
                    .astype({"year": int}))

    # --- World Bank CCKP climate (ERA5 country averages), long -> wide ----
    raw = _text(bronze, "wb_climate", BRONZE_COLUMNS)
    c = raw.copy()
    c["iso3"] = c.iso3.str.upper()
    c["country_name"] = c.iso3.map(iso3_to_country)
    c["year"] = pd.to_numeric(c.period.str[:4], errors="coerce")
    c["value"] = _num(c.value)
    v = c.value
    failed = pd.Series(np.select(
        [c.country_name.isna(),
         ~c.variable.isin(list(cfg.CLIMATE_VARIABLES)),
         c.year.isna(),
         v.isna() | ((c.variable == "tas") & ~v.between(-60, 60))
         | ((c.variable == "hurs") & ~v.between(0, 100)) | ((c.variable == "pr") & (v < 0))],
        ["iso3", "variable", "period", "value"], default=""), index=c.index)
    ok_sorted = c[failed == ""].sort_values(["iso3", "variable", "year", "period"], kind="stable")
    failed[ok_sorted.index[ok_sorted.duplicated(["iso3", "variable", "year"])]] = "duplicate"
    bad = raw[failed != ""]
    col = failed[bad.index]
    raw_value = np.select([col == "iso3", col == "variable", col == "period", col == "value"],
                          [c.iso3[bad.index], bad.variable, bad.period, bad.value], default=bad.period)
    rejects.append(_rejects("bronze.wb_climate", bad,
                            c.iso3[bad.index] + " | " + bad.variable + " | " + bad.period,
                            col.where(col != "duplicate", "period"), raw_value, col))
    silver_climate = _long_to_wide(raw, c, failed, "variable", ["country_name", "iso3", "year"],
                                   cfg.CLIMATE_VARIABLES)
    silver_climate = silver_climate.astype({"year": int}).sort_values(["country_name", "year"])

    # --- NASA POWER weather at the capital city, long -> wide --------------
    raw = _text(bronze, "nasa_power", BRONZE_COLUMNS)
    w = raw.copy()
    w["iso3"] = w.iso3.str.upper()
    w["country_name"] = w.iso3.map(iso3_to_country)
    w["year"] = _num(w.year)
    w["latitude"] = _num(w.latitude)
    w["longitude"] = _num(w.longitude)
    w["value"] = _num(w.value)
    v = w.value
    is_temp = w.parameter.str.startswith("T2M")
    is_wind = w.parameter.str.startswith("WS2M")
    failed = pd.Series(np.select(
        [w.country_name.isna(),
         ~w.parameter.isin(list(cfg.POWER_PARAMETERS)),
         w.year.isna(),
         v == cfg.POWER_FILL_VALUE,
         v.isna() | (is_temp & ~v.between(-90, 60)) | (is_wind & (v < 0))],
        ["iso3", "parameter", "year", "fill", "value"], default=""), index=w.index)
    ok_sorted = w[failed == ""].sort_values(["iso3", "parameter", "year"], kind="stable")
    failed[ok_sorted.index[ok_sorted.duplicated(["iso3", "parameter", "year"])]] = "duplicate"
    bad = raw[failed != ""]
    col = failed[bad.index]
    raw_value = np.select([col == "iso3", col == "parameter", col == "year"],
                          [w.iso3[bad.index], bad.parameter, bad.year], default=bad.value)
    raw_value = np.where(col == "duplicate", bad.year, raw_value)
    log_col = col.replace({"fill": "value", "duplicate": "year"})
    rejects.append(_rejects("bronze.nasa_power", bad,
                            w.iso3[bad.index] + " | " + bad.parameter + " | " + bad.year,
                            log_col, raw_value, col))
    silver_power = _long_to_wide(raw, w, failed, "parameter", ["country_name", "iso3", "year"],
                                 cfg.POWER_PARAMETERS)
    place = (w[failed == ""].groupby(["country_name", "iso3", "year"])
             .agg(capital_city=("capital_city", "max"), latitude=("latitude", "max"),
                  longitude=("longitude", "max")).reset_index())
    silver_power = place.merge(silver_power, on=["country_name", "iso3", "year"])
    silver_power = silver_power.astype({"year": int}).sort_values(["country_name", "year"])

    return {
        "country": country.reset_index(drop=True),
        "country_alias": alias_df.reset_index(drop=True),
        "fao_yield": silver_yield.reset_index(drop=True),
        "wb_rainfall": silver_rain.reset_index(drop=True),
        "wb_temperature": silver_temp,
        "fao_pesticides": silver_pest,
        "wb_climate": silver_climate.reset_index(drop=True),
        "nasa_power": silver_power.reset_index(drop=True),
        "reject_log": pd.concat(rejects, ignore_index=True),
    }


# ---------------------------------------------------------------------------
# Gold: star schema (dimensions + crop-year fact) and the flat ML view
# ---------------------------------------------------------------------------

def _band(value: float, bands: list[tuple[str, float, float]]) -> str | None:
    if pd.isna(value):
        return None
    for label, low, high in bands:
        if low <= value < high:
            return label
    return None


def _yield_features(silver_yield: pd.DataFrame) -> pd.DataFrame:
    """LAG / moving-window features over the full yield history (1961+).

    Each country-crop series is first densified to one row per calendar year
    (missing years = NaN), so LAG means "the previous calendar year" and the
    5-row window means "the previous 5 calendar years", even across gaps.
    """
    keys = ["country_name", "crop_name"]
    spans = silver_yield.groupby(keys).year.agg(["min", "max"])
    dense = pd.DataFrame(
        [(c, k, yr) for (c, k), (lo, hi) in spans.iterrows() for yr in range(lo, hi + 1)],
        columns=keys + ["year"],
    )
    y = dense.merge(silver_yield, on=keys + ["year"], how="left")
    y = y.sort_values(keys + ["year"]).reset_index(drop=True)
    g = y.groupby(keys, sort=False)

    y["prev_yield_hg_ha"] = g.yield_hg_ha.shift(1)
    y["yoy_change_pct"] = (y.yield_hg_ha / y.prev_yield_hg_ha - 1) * 100

    # AVG / COUNT(...) OVER (ROWS BETWEEN 5 PRECEDING AND 1 PRECEDING)
    lagged = g.yield_hg_ha.shift(1)
    roll = lagged.groupby([y.country_name, y.crop_name], sort=False).rolling(
        cfg.BASELINE_YEARS, min_periods=1)
    y["baseline_n_years"] = roll.count().reset_index(level=[0, 1], drop=True).fillna(0).astype(int)
    y["baseline_yield_hg_ha"] = roll.mean().reset_index(level=[0, 1], drop=True)
    y.loc[y.baseline_n_years < cfg.MIN_BASELINE_YEARS, "baseline_yield_hg_ha"] = np.nan

    y["yield_dev_pct"] = (y.yield_hg_ha / y.baseline_yield_hg_ha - 1) * 100
    y["is_shock"] = np.where(y.yield_dev_pct.isna(), np.nan,
                             (y.yield_dev_pct <= cfg.SHOCK_THRESHOLD_PCT).astype(float))

    g = y.groupby(keys, sort=False)
    y["prev_yield_dev_pct"] = g.yield_dev_pct.shift(1)
    y["prev_is_shock"] = g.is_shock.shift(1)
    y = y[y.yield_hg_ha.notna()].copy()
    return y.astype({"fao_area_code": int, "fao_item_code": int})


def _state(z: pd.Series, low: str, high: str) -> pd.Series:
    t = cfg.WEATHER_Z_THRESHOLD
    out = pd.Series(np.select([z >= t, z <= -t, z.notna()], [high, low, "Normal"], default=""),
                    index=z.index, dtype=object)
    out[out == ""] = None
    return out


def _climate_features(climate: pd.DataFrame) -> pd.DataFrame:
    """ERA5 anomalies, z-scores and weather states per country-year (gold.load_gold step 1b)."""
    normal = climate[climate.year.between(cfg.TEMP_NORMAL_START, cfg.TEMP_NORMAL_END)]
    n = normal.groupby("country_name").agg(
        temp_mean=("temp_c", "mean"), temp_n=("temp_c", "count"),
        humidity_mean=("humidity_pct", "mean"), humidity_n=("humidity_pct", "count"),
        precip_mean=("precip_mm", "mean"), precip_n=("precip_mm", "count"))
    n = n[(n.temp_n >= 20) & (n.humidity_n >= 20) & (n.precip_n >= 20)]

    # moving normal: mean and standard deviation of the previous 30 years
    # (AVG / STDEV ... ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING; no gaps in Silver)
    c = climate.sort_values(["country_name", "year"]).copy()
    k = cfg.MOVING_NORMAL_YEARS
    for col in ["temp_c", "precip_mm"]:
        prev = c.groupby("country_name")[col].shift(1)
        roll = prev.groupby(c.country_name).rolling(k, min_periods=k)
        c[f"{col}_prev_mean"] = roll.mean().reset_index(level=0, drop=True)
        c[f"{col}_prev_sd"] = roll.std().reset_index(level=0, drop=True)
    c = c.merge(n, left_on="country_name", right_index=True)

    out = c[["country_name", "year"]].copy()
    out["era5_temp_c"] = c.temp_c
    out["era5_temp_anomaly_c"] = c.temp_c - c.temp_mean
    out["era5_temp_z"] = (c.temp_c - c.temp_c_prev_mean) / c.temp_c_prev_sd.replace(0, np.nan)
    out["humidity_pct"] = c.humidity_pct
    out["humidity_anomaly_pp"] = c.humidity_pct - c.humidity_mean
    out["precip_mm"] = c.precip_mm
    out["precip_anomaly_pct"] = np.where(c.precip_mean > 0, (c.precip_mm / c.precip_mean - 1) * 100,
                                         np.nan)
    out["precip_z"] = (c.precip_mm - c.precip_mm_prev_mean) / c.precip_mm_prev_sd.replace(0, np.nan)
    out["temp_state"] = _state(out.era5_temp_z, "Cool", "Hot")
    out["moisture_state"] = _state(out.precip_z, "Dry", "Wet")
    return out


def weather_condition_dimension() -> pd.DataFrame:
    """The 3 x 3 weather conditions (gold.dim_weather_condition)."""
    rows = []
    for t_label, t_rule in cfg.TEMP_STATES:
        for m_label, m_rule in cfg.MOISTURE_STATES:
            if t_label == "Normal" and m_label == "Normal":
                name = "Normal"
            elif t_label == "Normal":
                name = m_label
            elif m_label == "Normal":
                name = t_label
            else:
                name = f"{t_label} & {m_label.lower()}"
            rows.append((name, t_label, m_label, f"{t_rule}; {m_rule}"))
    dim = pd.DataFrame(rows, columns=["weather_condition", "temp_state", "moisture_state", "description"])
    dim.insert(0, "weather_condition_key", np.arange(1, len(dim) + 1))
    return dim


WEATHER_COLUMNS = [
    "era5_temp_c", "era5_temp_anomaly_c", "era5_temp_z",
    "humidity_pct", "humidity_anomaly_pp", "precip_mm", "precip_anomaly_pct", "precip_z",
    "temp_max_c", "temp_min_c", "wind_speed_ms", "wind_speed_max_ms",
]


def build_gold(silver: dict[str, pd.DataFrame]) -> dict[str, pd.DataFrame]:
    country = silver["country"]

    # Climate normals per country
    temp = silver["wb_temperature"]
    normal = temp[temp.year.between(cfg.TEMP_NORMAL_START, cfg.TEMP_NORMAL_END)]
    temp_normal = normal.groupby("country_name").avg_temp_c.agg(["mean", "count"])
    temp_normal = temp_normal[temp_normal["count"] >= 20]["mean"].rename("temp_normal_c")

    rain = silver["wb_rainfall"]
    rain_normal = (rain[rain.is_imputed == 0].groupby("country_name").rainfall_mm.mean()
                   .rename("rainfall_normal_mm"))

    temp_f = temp.merge(temp_normal, on="country_name")
    temp_f["temp_anomaly_c"] = temp_f.avg_temp_c - temp_f.temp_normal_c

    rain_f = rain.merge(rain_normal, on="country_name")
    rain_f["rain_dev_pct"] = (rain_f.rainfall_mm / rain_f.rainfall_normal_mm - 1) * 100
    rain_f.loc[rain_f.rainfall_normal_mm == 0, "rain_dev_pct"] = np.nan

    pest = silver["fao_pesticides"].sort_values(["country_name", "year"]).copy()
    pg = pest.groupby("country_name")
    prev_t = pg.pesticides_tonnes.shift(1).where(pest.year - pg.year.shift(1) == 1)
    pest["pesticide_intensity"] = np.log10(1 + pest.pesticides_tonnes)
    pest["pesticide_yoy_pct"] = np.where(prev_t > 0, (pest.pesticides_tonnes / prev_t - 1) * 100,
                                         np.nan)

    climate_f = _climate_features(silver["wb_climate"])
    power = silver["nasa_power"][["country_name", "year", "temp_max_c", "temp_min_c",
                                  "wind_speed_ms", "wind_speed_max_ms"]]

    y = _yield_features(silver["fao_yield"])

    fact = (
        y[y.year.between(cfg.ANALYSIS_START_YEAR, cfg.ANALYSIS_END_YEAR) & y.is_shock.notna()]
        .merge(country[["country_name"]], on="country_name")
        .merge(rain_f[["country_name", "year", "rainfall_mm", "is_imputed", "rain_dev_pct",
                       "rainfall_normal_mm"]], on=["country_name", "year"])
        .merge(temp_f[["country_name", "year", "avg_temp_c", "temp_anomaly_c", "temp_normal_c"]],
               on=["country_name", "year"])
        .merge(pest[["country_name", "year", "pesticides_tonnes", "pesticide_intensity",
                     "pesticide_yoy_pct"]], on=["country_name", "year"])
        # the weather sources add columns, never remove crop-years
        .merge(climate_f, on=["country_name", "year"], how="left")
        .merge(power, on=["country_name", "year"], how="left")
        .rename(columns={"is_imputed": "rain_is_imputed"})
    )

    # --- Dimensions ----------------------------------------------------
    dim_country = (country[country.country_name.isin(fact.country_name)]
                   .merge(temp_normal, left_on="country_name", right_index=True, how="left")
                   .merge(rain_normal, left_on="country_name", right_index=True, how="left")
                   .sort_values("country_name").reset_index(drop=True))
    dim_country.insert(0, "country_key", np.arange(1, len(dim_country) + 1))

    dim_crop = (fact[["crop_name", "fao_item_code", "crop_group"]].drop_duplicates()
                .sort_values("crop_name").reset_index(drop=True))
    dim_crop.insert(0, "crop_key", np.arange(1, len(dim_crop) + 1))

    years = np.arange(cfg.ANALYSIS_START_YEAR, cfg.ANALYSIS_END_YEAR + 1)
    dim_year = pd.DataFrame({
        "year_key": years,
        "year": years,
        "decade": [f"{yr // 10 * 10}s" for yr in years],
        "five_year_period": [f"{yr // 5 * 5}-{yr // 5 * 5 + 4}" for yr in years],
    })

    bands = []
    for t_label, t_low, t_high in cfg.TEMP_BANDS:
        for r_label, r_low, r_high in cfg.RAIN_BANDS:
            bands.append((f"{t_label} / {r_label}", t_label, r_label, t_low, t_high, r_low, r_high))
    dim_band = pd.DataFrame(bands, columns=["climate_band", "temp_band", "rain_band",
                                            "temp_min_c", "temp_max_c", "rain_min_mm", "rain_max_mm"])
    dim_band.insert(0, "climate_band_key", np.arange(1, len(dim_band) + 1))

    dim_weather = weather_condition_dimension()

    # --- Fact ------------------------------------------------------------
    fact["temp_band"] = fact.temp_normal_c.map(lambda v: _band(v, cfg.TEMP_BANDS))
    fact["rain_band"] = fact.rainfall_normal_mm.map(lambda v: _band(v, cfg.RAIN_BANDS))
    fact = (fact
            .merge(dim_country[["country_key", "country_name"]], on="country_name")
            .merge(dim_crop[["crop_key", "crop_name"]], on="crop_name")
            .merge(dim_band[["climate_band_key", "temp_band", "rain_band"]],
                   on=["temp_band", "rain_band"], how="left")
            .merge(dim_weather[["weather_condition_key", "temp_state", "moisture_state"]],
                   on=["temp_state", "moisture_state"], how="left"))
    fact["year_key"] = fact.year
    fact["is_shock"] = fact.is_shock.astype(int)
    fact["prev_is_shock"] = fact.prev_is_shock.astype("Int64")
    fact["weather_condition_key"] = fact.weather_condition_key.astype("Int64")

    fact_cols = [
        "country_key", "crop_key", "year_key", "climate_band_key", "weather_condition_key",
        "yield_hg_ha", "prev_yield_hg_ha", "yoy_change_pct",
        "baseline_yield_hg_ha", "baseline_n_years", "yield_dev_pct", "is_shock",
        "prev_yield_dev_pct", "prev_is_shock",
        "rainfall_mm", "rain_dev_pct", "rain_is_imputed",
        "avg_temp_c", "temp_anomaly_c",
        "pesticides_tonnes", "pesticide_intensity", "pesticide_yoy_pct",
    ] + WEATHER_COLUMNS
    fact = fact[fact_cols].sort_values(["country_key", "crop_key", "year_key"]).reset_index(drop=True)

    return {
        "dim_country": dim_country,
        "dim_crop": dim_crop,
        "dim_year": dim_year,
        "dim_climate_band": dim_band,
        "dim_weather_condition": dim_weather,
        "fact_crop_year": fact,
    }


def ml_dataset(gold: dict[str, pd.DataFrame]) -> pd.DataFrame:
    """Flat analytical table; same columns as the SQL view gold.vw_ml_dataset."""
    f = (gold["fact_crop_year"]
         .merge(gold["dim_country"], on="country_key")
         .merge(gold["dim_crop"], on="crop_key")
         .merge(gold["dim_year"], on="year_key")
         .merge(gold["dim_climate_band"][["climate_band_key", "climate_band", "temp_band", "rain_band"]],
                on="climate_band_key", how="left")
         .merge(gold["dim_weather_condition"][["weather_condition_key", "weather_condition",
                                               "temp_state", "moisture_state"]],
                on="weather_condition_key", how="left"))
    cols = [
        "country_name", "iso3", "region", "crop_name", "crop_group", "year", "decade",
        "climate_band", "temp_band", "rain_band", "weather_condition", "temp_state", "moisture_state",
        "yield_hg_ha", "prev_yield_hg_ha", "yoy_change_pct", "baseline_yield_hg_ha",
        "yield_dev_pct", "is_shock", "prev_yield_dev_pct", "prev_is_shock",
        "rainfall_mm", "rain_dev_pct", "rain_is_imputed", "avg_temp_c", "temp_anomaly_c",
        "pesticides_tonnes", "pesticide_intensity", "pesticide_yoy_pct",
    ] + WEATHER_COLUMNS
    return f[cols].sort_values(["country_name", "crop_name", "year"]).reset_index(drop=True)


def run(write: bool = True) -> dict[str, pd.DataFrame]:
    reference = load_reference()
    bronze = load_bronze()
    silver = build_silver(bronze, reference)
    gold = build_gold(silver)
    gold["ml_dataset"] = ml_dataset(gold)
    if write:
        cfg.GOLD_DIR.mkdir(parents=True, exist_ok=True)
        for name, df in gold.items():
            df.to_csv(cfg.GOLD_DIR / f"{name}.csv", index=False, encoding="utf-8")
    return {"reference": reference, "bronze": bronze, "silver": silver, "gold": gold}


if __name__ == "__main__":
    layers = run()
    for layer, tables in layers.items():
        for name, df in tables.items():
            print(f"{layer}.{name}: {len(df):,} rows")
    ml = layers["gold"]["ml_dataset"]
    print(f"shock rate: {ml.is_shock.mean():.1%}  ({ml.is_shock.sum():,} shocks)")
