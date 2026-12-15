"""Pandas pipeline (ref + Bronze -> Silver -> Gold): schema, reconciliation, integrity, ranges.

No database needed. The same rules run in SQL Server; tests/test_sql.py checks
that both implementations agree.
"""

import io
import warnings
from pathlib import Path

import numpy as np
import pandas as pd

from src import config as cfg
from src.ingest import build_temp_weather, pipeline

KEYS = ["country_name", "crop_name", "year"]


# --- reproducibility --------------------------------------------------------

def test_gold_reproduces_committed_csv_files(layers):
    for name, df in layers["gold"].items():
        committed = pd.read_csv(cfg.GOLD_DIR / f"{name}.csv", encoding="utf-8")
        fresh = pd.read_csv(io.StringIO(df.to_csv(index=False)))
        pd.testing.assert_frame_equal(fresh, committed, check_exact=False, rtol=1e-9, atol=1e-9,
                                      obj=name)


def test_headline_numbers(ml):
    assert len(ml) == 16_339
    assert ml.is_shock.sum() == 1_667
    assert ml.country_name.nunique() == 119 and ml.crop_name.nunique() == 10


# --- ref and Bronze --------------------------------------------------------------

def test_bronze_holds_exactly_the_four_sources(layers):
    """Bronze = one table per source file in data/raw; the team's seed files are in ref."""
    assert set(layers["bronze"]) == set(pipeline.BRONZE_FILES)
    assert len(layers["bronze"]) == 4
    assert {p.parent for p in pipeline.BRONZE_FILES.values()} == {cfg.SOURCE_DIR}
    assert set(p.name for p in cfg.SOURCE_DIR.glob("*.csv")) == {p.name for p in pipeline.BRONZE_FILES.values()}
    assert {p.parent for p in pipeline.REFERENCE_FILES.values()} == {cfg.REFERENCE_DIR}


def test_raw_layers_keep_every_file_row_with_provenance(layers):
    for layer, columns in [("reference", pipeline.REFERENCE_COLUMNS), ("bronze", pipeline.BRONZE_COLUMNS)]:
        for name, df in layers[layer].items():
            path = Path(df.source_file.iloc[0])
            raw_rows = sum(1 for _ in path.open(encoding="utf-8")) - 1  # minus header
            assert len(df) == raw_rows, name
            assert df.source_file.notna().all() and df.ingested_at.notna().all(), name
            assert list(df.columns[:-2]) == columns[name], name


def test_temp_file_is_the_merge_of_the_three_downloads():
    """data/raw/temp.csv is reproducible and loses nothing from data/source."""
    read = lambda p: pd.read_csv(p, dtype=str, keep_default_na=False, encoding="utf-8")
    merged = read(pipeline.BRONZE_FILES["wb_temperature"])
    pd.testing.assert_frame_equal(merged, build_temp_weather.build())

    # every temperature record, unchanged and in the original order
    records = merged[merged.record_type == "temperature"].reset_index(drop=True)
    temp = read(cfg.DOWNLOAD_DIR / "temp.csv")
    pd.testing.assert_frame_equal(records[["year", "country", "avg_temp"]], temp)

    # every weather value, unchanged
    climate = read(cfg.DOWNLOAD_DIR / "climate_era5.csv")
    climate = climate.assign(year=climate.period.str[:4], column=climate.variable.map(cfg.CLIMATE_VARIABLES))
    power = read(cfg.DOWNLOAD_DIR / "weather_nasa_power.csv")
    power = power.assign(column=power.parameter.map(cfg.POWER_PARAMETERS))
    one = merged.drop_duplicates(["iso3", "year"])
    # the condition in the file is the one Silver derives
    assert (one.weather_condition != "").sum() > 8_000   # see test_raw_weather_condition_matches_silver
    long = one.melt(["iso3", "year"], list(cfg.WEATHER_RANGES), "column", "value")
    got = long[(long.value != "") & (long.iso3 != "")]
    want = pd.concat([climate, power])[["iso3", "year", "column", "value"]]
    sort = lambda df: df.sort_values(["iso3", "year", "column"]).reset_index(drop=True)
    pd.testing.assert_frame_equal(sort(got)[want.columns], sort(want))


# --- Silver -------------------------------------------------------------------

def test_raw_rows_equal_kept_rows_plus_rejects(layers):
    raw = {f"bronze.{k}": v for k, v in layers["bronze"].items()}
    raw.update({f"ref.{k}": v for k, v in layers["reference"].items()})
    silver = layers["silver"]
    rejected = silver["reject_log"].source_table.value_counts()
    kept = {
        "ref.country": len(silver["country"]),
        "ref.country_alias": len(silver["country_alias"]),
        "bronze.fao_yield": len(silver["fao_yield"]),
        "bronze.wb_rainfall": int((silver["wb_rainfall"].is_imputed == 0).sum()),  # observed cells
        # records averaged + weather-only rows
        "bronze.wb_temperature": int(silver["wb_temperature"][["n_records", "n_weather_rows"]].sum().sum()),
        "bronze.fao_pesticides": len(silver["fao_pesticides"]),
    }
    assert set(kept) == set(raw)
    for name, n_kept in kept.items():
        assert len(raw[name]) == n_kept + rejected.get(name, 0), name


def test_reject_log_documents_the_known_source_issues(layers):
    log = layers["silver"]["reject_log"]
    assert set(log.reason) <= set(pipeline.REJECT_REASONS.values())
    counts = log.groupby("reason").size().to_dict()
    assert counts == {
        "FAO China aggregate (area 351) double counts its parts": 448,
        "missing or zero yield (FAO missing record)": 8,
        "missing or non-numeric rainfall (blank or ..)": 780,
        "missing or non-numeric temperature": 2547,
        # 42 ERA5 codes x 73 years (one row each, all three variables)
        "ISO3 code not in the country reference (aggregate or territory)": 3066,
    }
    assert log.business_key.notna().all()
    # an empty raw value is logged as missing, never as an empty string
    assert not (log.raw_value == "").any()


def test_silver_natural_keys_unique(layers):
    s = layers["silver"]
    assert not s["fao_yield"].duplicated(KEYS).any()
    assert not s["wb_rainfall"].duplicated(["country_name", "year"]).any()
    assert not s["wb_temperature"].duplicated(["country_name", "year"]).any()
    assert not s["fao_pesticides"].duplicated(["country_name", "year"]).any()
    assert not s["country"].duplicated("country_name").any()
    assert not s["country"].duplicated("iso3").any()  # the weather columns are matched on ISO3


def test_silver_accepted_ranges(layers):
    s = layers["silver"]
    assert (s["fao_yield"].yield_hg_ha > 0).all()
    assert s["wb_temperature"].avg_temp_c.dropna().between(-30, 45).all()
    assert (s["fao_pesticides"].pesticides_tonnes >= 0).all()
    assert (s["wb_rainfall"].rainfall_mm >= 0).all()
    t = s["wb_temperature"]
    for col, (low, high) in cfg.WEATHER_RANGES.items():
        assert t[col].dropna().between(low, high).all(), col
    power = t[t.wind_speed_ms.notna()]
    assert len(power) == 6_876 and t.humidity_pct.notna().sum() == 14_892   # country-years of each source
    assert (power.wind_speed_max_ms >= power.wind_speed_ms).all()
    assert (power.temp_min_c <= power.temp_max_c).all()


def test_weather_only_years_carry_no_temperature(layers):
    t = layers["silver"]["wb_temperature"]
    assert (t.avg_temp_c.notna() == (t.n_records > 0)).all()
    assert t.avg_temp_c.notna().sum() == 27_479                    # same country-years as before the merge
    assert t.n_weather_rows.isin([0, 1]).all()
    assert (t[(t.n_records == 0)][["humidity_pct", "wind_speed_ms"]].notna().any(axis=1)).all()


def test_raw_weather_condition_matches_silver(layers):
    raw = layers["bronze"]["wb_temperature"]
    raw = raw[raw.iso3 != ""].assign(year=lambda d: d.year.astype(int))[["iso3", "year", "weather_condition"]]
    silver = layers["silver"]["wb_temperature"][["iso3", "year", "weather_condition"]]
    both = raw.merge(silver, on=["iso3", "year"], suffixes=("_raw", "_silver"))
    assert len(both) > 70_000
    assert (both.weather_condition_raw == both.weather_condition_silver.fillna("")).all()


def test_silver_weather_condition_matches_gold(layers, ml):
    silver = layers["silver"]["wb_temperature"][["country_name", "year", "weather_condition"]]
    both = ml[["country_name", "year", "weather_condition"]].merge(silver, on=["country_name", "year"])
    assert len(both) == len(ml) and (both.weather_condition_x == both.weather_condition_y).all()


def test_climate_series_have_no_gaps(layers):
    """The moving 30-year normal counts rows, so every series must be consecutive years."""
    t = layers["silver"]["wb_temperature"]
    span = t[t.era5_temp_c.notna()].groupby("country_name").year.agg(["min", "max", "size"])
    assert (span["size"] == span["max"] - span["min"] + 1).all()


def test_rainfall_grid_is_complete(layers):
    rain = layers["silver"]["wb_rainfall"]
    n_years = cfg.RAINFALL_END_YEAR - cfg.RAINFALL_START_YEAR + 1
    assert (rain.groupby("country_name").size() == n_years).all()


def test_yield_countries_are_in_the_reference(layers):
    s = layers["silver"]
    assert set(s["fao_yield"].country_name) <= set(s["country"].country_name)


# --- Gold ---------------------------------------------------------------------

def test_fact_grain_is_unique(layers):
    fact = layers["gold"]["fact_crop_year"]
    assert not fact.duplicated(["country_key", "crop_key", "year_key"]).any()


def test_fact_keys_exist_in_dimensions(layers):
    g = layers["gold"]
    fact = g["fact_crop_year"]
    assert fact.country_key.isin(g["dim_country"].country_key).all()
    assert fact.crop_key.isin(g["dim_crop"].crop_key).all()
    assert fact.year_key.isin(g["dim_year"].year_key).all()
    assert fact.climate_band_key.notna().all()
    assert fact.climate_band_key.isin(g["dim_climate_band"].climate_band_key).all()
    assert fact.weather_condition_key.notna().all()
    assert fact.weather_condition_key.isin(g["dim_weather_condition"].weather_condition_key).all()


# --- Gold: weather ---------------------------------------------------------------

def test_weather_sources_cover_every_crop_year(ml):
    """The weather features are LEFT JOINed: they must not leave a crop-year empty."""
    cols = pipeline.WEATHER_COLUMNS + pipeline.WEATHER_Z_COLUMNS + ["weather_condition"]
    assert ml[cols].notna().all().all()


def test_weather_condition_dimension_is_the_3x3_grid(layers):
    dim = layers["gold"]["dim_weather_condition"]
    assert len(dim) == 9 and dim.weather_condition.is_unique
    assert not dim.duplicated(["temp_state", "moisture_state"]).any()


def test_weather_condition_matches_the_z_scores(ml):
    t = cfg.WEATHER_Z_THRESHOLD
    temp = np.select([ml.era5_temp_z >= t, ml.era5_temp_z <= -t], ["Hot", "Cool"], "Normal")
    moist = np.select([ml.precip_z <= -t, ml.precip_z >= t], ["Dry", "Wet"], "Normal")
    assert (ml.temp_state == temp).all() and (ml.moisture_state == moist).all()


def test_moving_normal_uses_only_the_previous_30_years(layers, ml):
    """Recompute the temperature and precipitation z-scores from Silver for every crop-year."""
    c = layers["silver"]["wb_temperature"].set_index(["country_name", "year"])
    k = cfg.MOVING_NORMAL_YEARS
    years = ml[["country_name", "year"]].drop_duplicates()
    for col, z_col in [("era5_temp_c", "era5_temp_z"), ("precip_mm", "precip_z")]:
        window = np.vstack([
            c[col].reindex(pd.MultiIndex.from_arrays([years.country_name, years.year - lag])).to_numpy()
            for lag in range(1, k + 1)])
        now = c[col].reindex(pd.MultiIndex.from_arrays([years.country_name, years.year])).to_numpy()
        z = (now - window.mean(axis=0)) / window.std(axis=0, ddof=1)
        got = years.merge(ml[["country_name", "year", z_col]].drop_duplicates(), on=["country_name", "year"])
        np.testing.assert_allclose(z, got[z_col], rtol=1e-9, atol=1e-9)


def _window(series: pd.Series, keys: list[pd.Series], year: pd.Series, k: int) -> np.ndarray:
    """(rows x k) matrix of the series in the k years before each row (NaN where absent)."""
    return np.column_stack([
        series.reindex(pd.MultiIndex.from_arrays(keys + [year - lag])).to_numpy()
        for lag in range(1, k + 1)])


def test_new_weather_z_scores_use_only_past_years(layers, ml):
    """humidity_z (30 years) and the NASA z-scores (10 years, at least 5) recomputed from Silver."""
    c = layers["silver"]["wb_temperature"].set_index(["country_name", "year"])
    years = ml[["country_name", "year"]].drop_duplicates()
    got = years.merge(ml[["country_name", "year"] + pipeline.WEATHER_Z_COLUMNS].drop_duplicates(),
                      on=["country_name", "year"])
    assert len(got) == len(years)
    for col, z_col, k, min_years in [
            ("humidity_pct", "humidity_z", cfg.MOVING_NORMAL_YEARS, cfg.MOVING_NORMAL_YEARS),
            ("temp_max_c", "temp_max_z", cfg.NASA_NORMAL_YEARS, cfg.MIN_HISTORY_YEARS),
            ("temp_min_c", "temp_min_z", cfg.NASA_NORMAL_YEARS, cfg.MIN_HISTORY_YEARS),
            ("wind_speed_ms", "wind_speed_z", cfg.NASA_NORMAL_YEARS, cfg.MIN_HISTORY_YEARS)]:
        window = _window(c[col], [got.country_name], got.year, k)
        now = c[col].reindex(pd.MultiIndex.from_arrays([got.country_name, got.year])).to_numpy()
        assert (np.isfinite(window).sum(axis=1) >= min_years).all(), z_col
        z = (now - np.nanmean(window, axis=1)) / np.nanstd(window, axis=1, ddof=1)
        np.testing.assert_allclose(got[z_col], z, rtol=1e-9, atol=cfg.ZERO_SNAP, err_msg=z_col)
    # last year's moisture is last year's z-score
    for z_col, prev_col in [("precip_z", "prev_precip_z"), ("humidity_z", "prev_humidity_z")]:
        last = (ml[["country_name", "year", z_col]].drop_duplicates()
                .assign(year=lambda d: d.year + 1).rename(columns={z_col: "last_year"}))
        both = got.merge(last, on=["country_name", "year"])
        assert len(both) > 2_000
        np.testing.assert_allclose(both[prev_col], both["last_year"], rtol=1e-12, err_msg=prev_col)


def test_series_history_uses_only_the_ten_previous_years(layers, ml):
    """Recompute every series-history feature from the full yield history, previous years only."""
    full = pipeline._yield_features(layers["silver"]["fao_yield"]).set_index(KEYS)
    keys, year, k = [ml.country_name, ml.crop_name], ml.year, cfg.HISTORY_YEARS

    dev2 = full.yield_dev_pct.reindex(pd.MultiIndex.from_arrays(keys + [year - 2])).to_numpy()
    np.testing.assert_allclose(ml.prev2_yield_dev_pct, dev2, rtol=1e-12)

    shocks, devs = _window(full.is_shock, keys, year, k), _window(full.yield_dev_pct, keys, year, k)
    enough = np.isfinite(shocks).sum(axis=1) >= cfg.MIN_HISTORY_YEARS
    with np.errstate(all="ignore"), warnings.catch_warnings():   # rows with an empty window
        warnings.simplefilter("ignore", RuntimeWarning)
        rate = np.where(enough, np.nanmean(shocks, axis=1), np.nan)
        sd = np.where(enough, np.nanstd(devs, axis=1, ddof=1), np.nan)
    np.testing.assert_allclose(ml.hist_shock_rate_10y, rate, rtol=1e-9)
    np.testing.assert_allclose(ml.hist_dev_sd_10y, sd, rtol=1e-9, atol=cfg.ZERO_SNAP)

    # least-squares line of log(yield) on the year, fitted on the previous 10 years only
    ly = np.log(_window(full.yield_hg_ha, keys, year, k))
    t = np.where(np.isfinite(ly), (year.to_numpy()[:, None] - np.arange(1, k + 1)) - 2000.0, np.nan)
    enough = np.isfinite(ly).sum(axis=1) >= cfg.MIN_HISTORY_YEARS
    with np.errstate(all="ignore"), warnings.catch_warnings():   # rows with an empty window
        warnings.simplefilter("ignore", RuntimeWarning)
        mt, my = np.nanmean(t, axis=1), np.nanmean(ly, axis=1)
        slope = np.nansum((t - mt[:, None]) * (ly - my[:, None]), axis=1) / np.nansum((t - mt[:, None]) ** 2, axis=1)
        slope = np.where(enough, slope, np.nan)
        gap = (np.exp(my + slope * (year.to_numpy() - 2000 - mt)) / ml.baseline_yield_hg_ha - 1) * 100
    np.testing.assert_allclose(ml.yield_trend_pct, (np.exp(slope) - 1) * 100, rtol=1e-6, atol=cfg.ZERO_SNAP)
    np.testing.assert_allclose(ml.trend_gap_pct, gap, rtol=1e-6, atol=cfg.ZERO_SNAP)


def test_series_history_coverage_and_ranges(ml):
    h = ml[pipeline.HISTORY_COLUMNS]
    assert h.notna().mean().min() > 0.95          # a few series start too late for 5 previous years
    assert ml.hist_shock_rate_10y.dropna().between(0, 1).all()
    assert (ml.hist_dev_sd_10y.dropna() >= 0).all()
    # near-zero values are stored as exactly 0, so SQL and pandas give the same tree splits
    for col in pipeline.HISTORY_COLUMNS[2:] + pipeline.WEATHER_Z_COLUMNS:
        v = ml[col].dropna().abs()
        assert not ((v > 0) & (v < cfg.ZERO_SNAP)).any(), col


def test_label_matches_threshold(ml):
    expected = (ml.yield_dev_pct <= cfg.SHOCK_THRESHOLD_PCT).astype(int)
    assert (ml.is_shock == expected).all()


def test_gold_accepted_ranges(layers, ml):
    fact = layers["gold"]["fact_crop_year"]
    assert ml.year.between(cfg.ANALYSIS_START_YEAR, cfg.ANALYSIS_END_YEAR).all()
    assert fact.baseline_n_years.between(cfg.MIN_BASELINE_YEARS, cfg.BASELINE_YEARS).all()
    assert set(ml.is_shock.unique()) <= {0, 1}
    assert set(ml.prev_is_shock.dropna().unique()) <= {0, 1}
    assert (ml.pesticide_intensity >= 0).all()


def test_baseline_uses_only_the_five_previous_years(layers, ml):
    """Recompute every baseline from Silver yields: no information from the same or later years."""
    y = layers["silver"]["fao_yield"].set_index(KEYS).yield_hg_ha
    lagged = []
    for k in range(1, cfg.BASELINE_YEARS + 1):
        idx = pd.MultiIndex.from_arrays([ml.country_name, ml.crop_name, ml.year - k])
        lagged.append(y.reindex(idx).to_numpy())
    baseline = np.nanmean(np.vstack(lagged), axis=0)
    np.testing.assert_allclose(baseline, ml.baseline_yield_hg_ha, rtol=1e-9)


def test_previous_year_features_come_from_the_previous_year(ml):
    prev = ml[KEYS + ["yield_dev_pct", "is_shock"]].assign(year=ml.year + 1)
    both = ml.merge(prev, on=KEYS, suffixes=("", "_last_year"))
    assert len(both) > 10_000
    np.testing.assert_allclose(both.prev_yield_dev_pct, both.yield_dev_pct_last_year, rtol=1e-9)
    assert (both.prev_is_shock == both.is_shock_last_year).all()
