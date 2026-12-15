# Project Specification: AgriPulse

*AgriPulse: A Lakehouse-Driven Data Mining Framework for Early Detection of Climate-Induced Crop Yield
Shocks*

## Problem statement

Food-security planners (national agriculture ministries, early-warning systems such as FEWS NET or
FAO GIEWS, humanitarian agencies) usually see a harvest collapse only after it happens. AgriPulse asks
whether a **yield shock**, a sharp drop in a country's crop yield against its own recent baseline, can
be flagged early (in the season it happens) from the season's weather (rainfall and precipitation, temperature, humidity, wind
speed, weather condition) and pesticide intensity, and which combinations of climate stress go with
shocks. It supports two decisions: where to look first (which
crops and regions are most shock-prone) and whether a given country-crop deserves an early alert this
year.

## Business questions

1. **RQ1.** Can a yield shock be detected early, in the season it happens, from rainfall deviation, temperature anomaly and
   pesticide intensity? How much do the weather data (humidity, precipitation, temperature extremes, wind),
   crop, region and last year's outcome add?
   (notebook 02, `ml.*`, `semantic.v_shock_detection`)
2. **RQ2.** Which combinations of climate stress and input use produce shocks?
   (notebook 03, `semantic.v_shock_rate_by_climate`, `semantic.v_shock_rate_by_weather`)
3. **RQ3.** Do the patterns differ by crop and by region?
   (notebooks 01 and 03, `semantic.v_shock_rate_by_crop_region`)
4. **Trend.** Are shocks becoming more or less frequent as temperatures rise?
   (`semantic.v_shock_rate_by_year`, `sql/06_analytics.sql` Q3 and Q8)

Answers: `reports/findings.md` §5.

## Source contract

All sources are listed in [`data_source_register.csv`](data_source_register.csv) with URI, owner,
licence, modality, native grain, natural keys, timestamps, volume, refresh, missing values and
sensitive fields. Summary:

| source | native grain | rows |
|---|---|---|
| FAO crop yield | country x crop x year, 1961-2016 | 56,717 |
| World Bank rainfall | country x year, 1985-2017 | 6,727 |
| temperature + weather (`raw/temp.csv`: Kaggle temperature; World Bank ERA5 temperature, humidity, precipitation; NASA POWER max/min temperature, wind speed) | city/station record x year, plus weather-only country-years | 80,501 |
| FAO pesticide use | country x year, 1990-2016 | 4,349 |
| country reference + aliases (master data written by the team, schema `ref`, not sources) | country / source spelling | 210 + 41 |

No source contains personal data. All four sources are static snapshots. `raw/temp.csv` is merged by
`python -m src.ingest.build_temp_weather` from `data/source/`: `temp.csv` (Kaggle, 71,311 rows) and the two weather
files downloaded by `python -m src.ingest.fetch_weather` on 2026-11-29 (53,874 and 27,504 rows).

## Target entities

Country (with ISO3 code, World Bank region and climate normals), crop (with crop group), year, climate
band, weather condition, and the crop-year: one country x crop x year with its yield, baseline, shock
label, weather and input features.

## Layers

- **ref** (`sql/00_reference.sql`): the two master-data files written by the team (country list, name
  aliases), NVARCHAR plus provenance. They are not sources, so they are kept out of Bronze.
- **Bronze** (`sql/01_bronze.sql`): exact copy of each of the **four source files** (four tables), every
  column NVARCHAR, plus provenance (`source_file`, `ingested_at`). No cleaning.
- **Silver** (`sql/02_silver.sql`): typed, trimmed, country names conformed, de-duplicated; rainfall grid
  completed; temperature records averaged, humidity, wind speed and the other weather columns attached and
  the weather condition derived (`silver.wb_temperature`). Every row not kept is
  written to `silver.reject_log` with its reason.
- **Gold** (`sql/03_gold.sql`, `sql/05_feature_views.sql`): star schema. **Grain of `gold.fact_crop_year`: one row per country x crop
  x year, 1990-2013**, kept only when the shock label and the four sources exist; the weather
  features are attached by LEFT JOIN and cover every row. Dimensions `dim_country`, `dim_crop`,
  `dim_year`, `dim_climate_band`, `dim_weather_condition`. Feature view `gold.features_shock`, flat view
  `gold.vw_ml_dataset`.
- **Semantic** (`sql/04_semantic.sql`, `semantic/metrics.yml`): nine metrics, each with name, label, definition,
  owner, grain, SQL expression, dimensions, null policy and an independent validation query;
  `python -m src.semantic.sync_metrics` loads them into `semantic.metric_catalog` and validates them.
- **ML** (`sql/07_ml_outputs.sql`, `src/mining/score.py`): model runs and predictions written back to SQL.
- **Audit:** every load procedure writes one row per table to `audit.load_log`.

The pandas module `src/ingest/pipeline.py` applies the same Bronze/Silver/Gold rules, so the
analysis runs without SQL Server; `src.mining.data.compare_with_sql()` and `tests/test_sql.py` check
that both give identical results.

## Integration challenges solved

| challenge | solution | where |
|---|---|---|
| key reconciliation across sources | 41 country-name aliases map every source spelling to one conformed name | `country_aliases.csv`, `silver.country_alias` |
| double counting | FAO "China" aggregate (area 351) rejected | `silver.load_silver` |
| type and category normalisation | TRY_CAST of text, crop groups, climate bands | Silver, Gold |
| time alignment | analysis window 1990-2013 where the four sources overlap (the weather columns cover it fully); yield history from 1961 for the baseline; series densified to calendar years before LAG / moving windows | `gold.load_gold` |
| duplicates | one row per country x crop x year (lowest FAO area code wins); city temperature records averaged | Silver |
| missing values | rainfall gaps imputed with the country mean and flagged; zero yields treated as missing; rejected rows logged | Silver, `docs/data_quality.md` |
| provenance | `source_file`, `ingested_at` in ref and Bronze; `audit.load_log` per load | ref, Bronze, audit |
| keys from a different system | the weather downloads use ISO3 codes, matched through the country reference; 42 aggregate or territory codes rejected | `src/ingest/build_temp_weather.py`, `silver.load_silver` |
| long vs wide layout | the weather files have one row per country x variable x year; pivoted to one row per country-year | `src/ingest/build_temp_weather.py` |
| spatial support | ERA5 values are country averages, NASA values are at the capital city; documented per column | `docs/data_quality.md` §9 |
| trend drift | weather condition against a moving 30-year normal, not a fixed one | `gold.load_gold` |

## SQL checklist

| item | where |
|---|---|
| joins across sources | `gold.load_gold` step 4 (yield + rainfall + temperature + pesticides) |
| CTEs | `silver.load_silver`, `gold.load_gold`, `semantic.v_shock_rate_by_climate` |
| window functions | LAG and `AVG ... ROWS BETWEEN 5 PRECEDING AND 1 PRECEDING` in `gold.load_gold`; `AVG`/`STDEV ... ROWS BETWEEN 30 PRECEDING AND 1 PRECEDING` for the weather z-scores; `AVG`/`STDEV ... ROWS BETWEEN 10 PRECEDING AND 1 PRECEDING` for the series history and its least-squares trend; ROW_NUMBER de-duplication in Silver |
| conditional aggregation | the long -> wide pivot of the weather sources in Silver, `src/quality/profiling.sql`, `semantic.v_shock_detection`, `sql/06_analytics.sql` |
| data-quality queries | `src/quality/checks.sql` (20 zero-row checks, including one that fails on an empty warehouse) |
| temporal analysis | baseline windows, `semantic.v_shock_rate_by_year`, `sql/06_analytics.sql` Q3, Q8 |
| dimensional loading | `gold.load_gold` (surrogate keys by ROW_NUMBER) |
| OLAP | `sql/06_analytics.sql`: ROLLUP, CUBE, PIVOT, slice, dice, drill-down |
| feature views | `gold.features_shock` |
| semantic metric views | `semantic.v_*` |
| metric reconciled independently | every metric in `semantic/metrics.yml` has a validation query rebuilt from Silver by a different route; the whole Gold layer is also reconciled against the pandas implementation |

## Mining checklist

- Feature view: `gold.features_shock` (keys, features, label).
- Baselines vs improved methods: the "last year's label" rule and linear regression vs Decision Tree,
  Naive Bayes, k-NN, Bagging, AdaBoost, Random Forest and Gradient Boosting, each on six feature sets
  (A climate only, B + context, C + history, D = A + weather data, E = C + weather data, F = E + weather
  z-scores + 10-year series history). Forward-chaining CV on 1990-2007, test 2008-2013, threshold chosen
  on CV only. The production model is the best of the 42 combinations by CV (Random Forest on F).
- Outputs written to SQL: `ml.shock_prediction` (keys, `shock_probability`, `predicted_shock`,
  `model_name`, `model_version`, `run_id`, `generated_at`) and `ml.model_run` (one row per model with
  threshold and metrics).
- Association rules (Apriori and FP-growth) for shock recipes: `notebooks/03`, `reports/tables/`.

## Testing

`pytest` from the project root (`tests/`):

| type | tests |
|---|---|
| schema and type | Bronze holds exactly the four sources and keeps the CSV columns; data dictionary generated from the live schema (`python -m src.quality.data_dictionary`) |
| uniqueness | Silver natural keys, Gold fact grain |
| referential integrity | fact keys exist in every dimension; yield countries in the reference |
| accepted ranges | yields > 0, temperatures -30..45 °C, humidity 0-100 %, precipitation and wind ≥ 0, baseline 3-5 years, 0/1 flags |
| completeness | every load-pipeline table is non-empty; the weather sources cover every Gold crop-year |
| source-to-target reconciliation | Bronze rows = kept + rejected rows; SQL Gold = pandas Gold; SQL reject log = pandas reject log |
| metric tests | every metric's validation query matches; metric views match pandas |
| model-output completeness | one prediction per model and test crop-year, keys exist in Gold, reported metrics reproduced |
| leakage | baselines use only the 5 previous years; the weather z-scores use only the 30 (ERA5) or 10 (NASA) previous years; the series history uses only the 10 previous years; CV folds never train on later years |

The SQL tests run when `AGRIPULSE_SQL_CONN` is set and are skipped otherwise.

## Milestones

| milestone | status |
|---|---|
| M1 problem and sources | done: README, this file, source register |
| M2 Bronze and profiling | done: `sql/01_bronze.sql`, `docs/bronze_report.docx`, `docs/data_quality.md` |
| M3 Silver and quality | done: `sql/02_silver.sql`, reject log, `src/quality/checks.sql`, `docs/silver_report.docx` |
| M4 Gold and semantic layer | done: `sql/03_gold.sql`, `sql/04_semantic.sql`, `semantic/metrics.yml`, `docs/gold_report.docx` |
| M5 mining | done: notebooks 02-03, `src.mining.score`, `ml.*` |
| M6 dashboard or app | not built: the semantic views are ready to connect to Power BI or a similar tool |
| M7 report and demo | `reports/findings.md`; the notebooks are the reproducible demo |
| M8 weather sources | done: ERA5 country averages (World Bank CCKP) and NASA POWER, weather condition, feature sets D-E, reference data moved to schema `ref` |

## Marking (set by the instructor)

[Criterion: marks]
