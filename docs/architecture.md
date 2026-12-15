# AgriPulse warehouse architecture

## Data flow

```
 data/reference/*.csv ──► REF (master data written by the team)   ref.load_reference
                          country  country_alias (NVARCHAR + provenance)
 data/raw/*.csv ──┐
                  ▼   (raw/temp.csv: built from data/source by src/ingest/build_temp_weather.py)
 ┌──────────────── BRONZE (four sources, raw, NVARCHAR) ──┐
 │ fao_yield  wb_rainfall  fao_pesticides                 │  bronze.load_bronze
 │ wb_temperature (temperature + humidity, wind speed,    │  TRUNCATE + BULK INSERT
 │                 precipitation, max/min temperature)    │  through bronze.v_*_load
 │ + source_file, ingested_at (provenance)                │
 └────────────────────────────────────────────────────────┘
                         ▼
 ┌──────────────── SILVER (typed, clean) ─────────────────┐
 │ country  country_alias      (from ref)                 │  silver.load_silver
 │ fao_yield       country x crop x year                  │  trim, TRY_CAST, conform
 │ wb_rainfall     country x year (complete 1985-2017)    │  names, de-duplicate,
 │ wb_temperature  country x year (city records averaged, │  impute rainfall gaps,
 │                 weather attached, weather condition)   │  derive the weather
 │ fao_pesticides  country x year                         │  condition
 │ reject_log      every ref/Bronze row not kept + reason │
 └────────────────────────────────────────────────────────┘
                         ▼
 ┌──────────────── GOLD (star schema) ────────────────────┐
 │ dim_country  dim_crop  dim_year  dim_climate_band      │  gold.load_gold
 │ dim_weather_condition                                  │  LAG / moving-window
 │ fact_crop_year   country x crop x year, 1990-2013      │  features, shock label,
 │ vw_ml_dataset    flat view for EDA and mining          │  weather anomalies
 │ features_shock   feature view read by the model        │
 └────────────────────────────────────────────────────────┘
          ▼                                    ▼
 ┌──── SEMANTIC ───────────────┐     notebooks/01-03 (EDA, OLAP, classification,
 │ metric_catalog (metrics.yml)│     association rules)
 │ v_shock_rate_by_crop_region │     python -m src.mining.score
 │ v_shock_rate_by_climate     │       reads gold.features_shock ──┐
 │ v_shock_rate_by_year        │                                   ▼
 │ v_shock_detection  <────────┼──── ┌──── ML ──────────────────────────┐
 └─────────────────────────────┘     │ model_run  shock_prediction      │
                                     └──────────────────────────────────┘
 AUDIT: audit.load_log, one row per table per load (rows loaded, rows rejected, SUCCESS/FAILED)
```

The same rules are implemented twice:

| layer | SQL Server (reference) | pandas mirror |
|---|---|---|
| ref | `sql/00_reference.sql` | `pipeline.load_reference()` |
| Bronze | `sql/01_bronze.sql` | `pipeline.load_bronze()` |
| Silver | `sql/02_silver.sql` | `pipeline.build_silver()` |
| Gold | `sql/03_gold.sql`, `sql/05_feature_views.sql` | `pipeline.build_gold()`, `pipeline.ml_dataset()` |

`src.mining.data.compare_with_sql()` compares the two Gold outputs column by column.

## ref and Bronze

**Bronze holds exactly the four files of `data/raw/`**, one table each. `raw/temp.csv` is the Kaggle
temperature file with the weather of the same country and year added (World Bank CCKP: ERA5 temperature,
humidity, precipitation; NASA POWER: max/min temperature, wind speed). `src/ingest/build_temp_weather.py` builds
it from the three downloads in `data/source/` without changing a value, and a test proves that nothing is lost.
It is therefore a merged file, not an unchanged download (that one is `data/source/temp.csv`). Its
`weather_condition` is calculated when the file is built; Silver calculates it again and a check compares the two. The two files in `data/reference/` (the
conformed country list and the 41 name aliases) are written by the team, so they are master data, not
sources, and they live in their own schema `ref` (`sql/00_reference.sql`, `ref.load_reference`), loaded
the same way.

One table per file, with columns in the same order as the CSV header and every column `NVARCHAR`, so
a malformed value can never stop the load. `bronze.load_bronze @data_path` truncates each table and
`BULK INSERT`s the file with `FORMAT = 'CSV'` (quoted fields such as `"Rice, paddy"`),
`CODEPAGE = '65001'` (UTF-8 names such as Côte d'Ivoire) and `ROWTERMINATOR = '0x0a'` (works for both LF
and CRLF files).

Each table ends with two provenance columns, `source_file` (the file path) and `ingested_at` (load
time). `BULK INSERT` loads through a view per table (`bronze.v_<table>_load`) that lists only the CSV
columns, so the provenance columns are filled by the procedure and by their default. Each file loaded
writes a row to `audit.load_log`.

## Silver rules

| table | rule |
|---|---|
| all | `TRIM`; trailing `CHAR(13)` removed; `TRY_CAST(NULLIF(x, ''))`, so blanks, `..` and `NA` become NULL |
| all | source country spelling → conformed name via `silver.country_alias` (41 aliases) |
| `fao_yield` | keep `Element = 'Yield'`, `Unit = 'hg/ha'`; drop FAO area 351 (the "China" aggregate); drop yield ≤ 0; one row per country x crop x year |
| `wb_rainfall` | build a complete country x year grid for 1985-2017; fill gaps with the country mean and set `is_imputed = 1` |
| `wb_temperature` | average all city records of a country-year; keep the count in `n_records`. Weather columns (equal on every record of a country-year) attached once; weather-only rows matched on ISO3 through `silver.country`, codes outside the reference (aggregates, territories) rejected; weather values out of range (incl. the NASA fill value −999) become NULL and are logged |
| `wb_temperature` | **weather condition**: z-scores of ERA5 temperature and precipitation against the previous 30 years; \|z\| ≥ `@weather_z_threshold` gives Cool/Normal/Hot x Dry/Normal/Wet (`temp_state`, `moisture_state`, `weather_condition`) |
| `fao_pesticides` | keep `Use / Pesticides (total)`; drop negative values |
| all | every ref or Bronze row that fails a rule is written to `silver.reject_log` (source table, source key, column, raw value or NULL if empty, reason) |

Two successor-state aliases keep long series continuous: `Sudan (former)` → `Sudan` (the split is in
2011/12) and `Ethiopia PDR` → `Ethiopia` (1992/93). The other historical entities (USSR, Yugoslav SFR,
Czechoslovakia, Serbia and Montenegro, Belgium-Luxembourg) stay separate and drop out of Gold because no
climate source covers them.

## Gold

### Grain and label

`gold.fact_crop_year` has one row per **country x crop x year**, for 1990-2013, the years where the four
sources overlap. A row is kept only when the label and the four sources are present; the weather features are joined with LEFT JOIN and cover every row.

```
baseline_yield = AVG(yield) over the 5 previous calendar years   (at least 3 present)
yield_dev_pct  = (yield / baseline_yield - 1) * 100
is_shock       = 1 if yield_dev_pct <= -15 else 0
```

Before the window functions run, each country-crop series is **densified** to one row per calendar
year (gap years are NULL). `LAG` then always means "previous calendar year", and
`ROWS BETWEEN 5 PRECEDING AND 1 PRECEDING` always means "previous five calendar years", even across the
50 gaps in the FAO series. The history starts in 1961, so 1990 rows have a full baseline.

### Features

| column | definition | when is it known? |
|---|---|---|
| `rain_dev_pct` | rainfall / country long-term mean - 1 (%) | same calendar year (annual value) |
| `temp_anomaly_c` | annual mean temperature - country 1961-1990 mean (WMO normal) | same calendar year (annual value) |
| `pesticide_intensity` | log10(1 + tonnes of active ingredients) | same year (inputs applied in season) |
| `pesticide_yoy_pct` | tonnes / last year's tonnes - 1 (%) | same year |
| `prev_yield_dev_pct`, `prev_is_shock` | last year's deviation and label (`LAG`) | **yes**: last year, before the season |
| `era5_temp_anomaly_c`, `humidity_anomaly_pp`, `precip_anomaly_pct` | ERA5 country averages vs the country's 1961-1990 mean | same calendar year (annual value) |
| `era5_temp_z`, `precip_z` | (value − mean of the previous 30 years) / their standard deviation (`AVG`/`STDEV ... ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING`) | same calendar year; the normal itself is known before the season |
| `temp_max_c`, `temp_min_c`, `wind_speed_ms`, `wind_speed_max_ms` | NASA POWER at the capital city | same calendar year (annual value) |
| `weather_condition` (`dim_weather_condition`) | temperature state (Cool/Normal/Hot) x moisture state (Dry/Normal/Wet), \|z\| ≥ 1 | same calendar year |
| `humidity_z` | ERA5 humidity against the previous 30 years, like `precip_z` (the fixed-normal `humidity_anomaly_pp` drifts with warming) | same calendar year |
| `temp_max_z`, `temp_min_z`, `wind_speed_z` | NASA extremes and wind against the previous 10 years (at least 5; NASA starts in 1981). The levels describe where a country is, the z-scores what the year was like | same calendar year |
| `prev_precip_z`, `prev_humidity_z` | last year's moisture z-scores (`LAG`): drought carried over in the soil | **yes**: last year |
| `prev2_yield_dev_pct` | deviation two years ago (`LAG 2`) | **yes** |
| `hist_shock_rate_10y`, `hist_dev_sd_10y` | share of shock years and standard deviation of the deviation over the 10 previous years (at least 5): how shock-prone and volatile the series is | **yes** |
| `yield_trend_pct`, `trend_gap_pct` | least-squares trend of log(yield) over the 10 previous years (% per year), and that trend at this year against the 5-year baseline (%) | **yes** |
| `yoy_change_pct`, `yield_dev_pct` | current-year yield measures | **no**: label side only, never a feature |

**Why the series history.** The label compares the yield with the mean of the previous five years, so
whether a 15 % drop happens depends on how volatile the series is, how often it fell before and where its
trend stands against that mean. With only last year's outcome a model cannot tell a volatile, shock-prone
series from a stable, rising one. The history features give it that information from past years only
(`tests/test_pipeline.py` recomputes them from Silver). Computed z-scores, spreads and trends with
\|value\| < 10⁻⁶ are stored as exactly 0 in both SQL and pandas (`ZERO_SNAP`): a flat window is a true
zero that the two engines otherwise round differently, and tree models would split on the difference.

Last year's outcome, the series history and last year's moisture (`prev_*`, `hist_*`, trends) are known before the season. The climate, weather and input features
are annual values of the harvest's own calendar year, which for some crops include months after the
harvest; the models therefore detect a shock in the season it happens (before national yield statistics
are published), they do not forecast it before planting. No feature uses the current year's yield.

The weather features are attached with `LEFT JOIN`, so they never remove a crop-year; `fact_weather_complete`
proves they cover every row. The z-scores use a moving 30-year normal so the warming trend does not turn every recent year
into "Hot" and shift the label between the training and test years.

### Dimensions

* `dim_country`: conformed name, ISO3, World Bank region, temperature normal, rainfall normal
* `dim_crop`: FAO item code, crop group (Cereals, Roots & Tubers, Oilseeds, Starchy Fruits)
* `dim_year`: year, decade, five-year period
* `dim_climate_band`: 4 temperature bands x 5 rainfall bands = 20 bands with inclusive/exclusive bounds,
  assigned from each country's normals
* `dim_weather_condition`: 3 temperature states x 3 moisture states = 9 conditions (Hot & dry, Dry,
  Normal, Wet, ...), looked up from the states of `silver.wb_temperature`

Foreign keys are not declared, so every table can be truncated on reload. Integrity is checked in
`src/quality/checks.sql` (duplicate grain, orphan keys, label consistency).

### Parameters

`gold.load_gold` accepts `@shock_threshold_pct` (default −15), `@min_baseline_years` (3), `@min_history_years` (5), `@start_year`
(1990) and `@end_year` (2013); `silver.load_silver` accepts `@weather_z_threshold` (1.0). The pandas constants are in `src/config.py`; change both
together.

## Semantic layer

`semantic/metrics.yml` defines nine metrics (crop-years, shocks, shock rate, average yield deviation,
shock persistence, average temperature anomaly, average pesticide intensity, average precipitation
anomaly, shock rate in dry years), each with a definition,
owner, grain, SQL expression, dimensions, null policy and an **independent validation query**: a query
that rebuilds the number from Silver by a different route (correlated subqueries instead of the Gold
window functions, for example). `python -m src.semantic.sync_metrics` copies the file into
`semantic.metric_catalog`, computes every metric both ways and stores the two values and PASS/FAIL.

The metric views (`sql/04_semantic.sql`, one per business question) use these definitions:

| view | grain | question |
|---|---|---|
| `semantic.v_shock_rate_by_crop_region` | region x crop | RQ3: differences by crop and region |
| `semantic.v_shock_rate_by_climate` | climate band x pesticide-use tercile | RQ2: climate and input recipes |
| `semantic.v_shock_rate_by_weather` | weather condition x crop group | RQ2: hot, dry and wet years |
| `semantic.v_shock_rate_by_year` | year | trend |
| `semantic.v_shock_detection` | scoring run x model | RQ1: detection and false-alarm rates |

## ML outputs (SQL -> Python -> SQL)

`python -m src.mining.score` reads `gold.features_shock`, trains the baseline ("last year's label") and
the improved model (Random Forest on feature set F, full + weather data + weather z-scores + series
history: the best of 42 model x feature-set combinations by CV in notebook 02) with the evaluation protocol of
`src.mining.helpers`, and appends to:

* `ml.model_run`: one row per model and run (version, features, train and test years, threshold, CV and
  test metrics)
* `ml.shock_prediction`: one row per model and test crop-year, keyed on `country_key, crop_key,
  year_key`, with `shock_probability`, `predicted_shock`, `model_name`, `model_version`, `run_id` and
  `generated_at`

`semantic.v_shock_detection` recomputes detection and false-alarm rates in SQL from the stored
predictions, and `tests/test_sql.py` checks that they match the metrics in `ml.model_run` and in
`reports/tables/classification_results.csv`.

## Audit

Every load procedure writes one row per target table to `audit.load_log`: a `batch_id` per call,
source, target, start and end time, rows loaded, rows rejected (Silver) and `SUCCESS`, or `FAILED` with
the error message (written in the `CATCH` block before the error is re-thrown). Each procedure runs in one
transaction: if a step fails, the layer stays as it was before the call, so a failed load never leaves an empty
or half-loaded layer.
