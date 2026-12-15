# Data catalog

The analytical tables and views. Every column of every layer, with type, nullability, source and quality
rule, is also listed in [`data_dictionary.csv`](data_dictionary.csv).

The Gold layer exists in SQL Server (`gold.*`) and as CSV files in `data/exports/` (written by
`src.ingest.pipeline`). `ml_dataset.csv` / `gold.vw_ml_dataset` is the flat table used for mining.

## gold.fact_crop_year: one row per country x crop x year (1990-2013)

| column | type | description |
|---|---|---|
| country_key | INT | → dim_country |
| crop_key | INT | → dim_crop |
| year_key | INT | → dim_year (= calendar year) |
| climate_band_key | INT | → dim_climate_band (from the country's climate normals) |
| weather_condition_key | INT | → dim_weather_condition (the year's ERA5 temperature and precipitation vs the previous 30 years) |
| yield_hg_ha | FLOAT | yield, hectograms per hectare (10 hg/ha = 1 kg/ha) |
| prev_yield_hg_ha | FLOAT | yield of the previous calendar year (NULL if that year is missing) |
| yoy_change_pct | FLOAT | yield / previous yield - 1, in % |
| baseline_yield_hg_ha | FLOAT | mean yield of the previous 5 calendar years (at least 3 present) |
| baseline_n_years | INT | number of years present in that window (3-5) |
| yield_dev_pct | FLOAT | yield / baseline - 1, in % |
| **is_shock** | TINYINT | **label**: 1 if yield_dev_pct ≤ −15 |
| prev_yield_dev_pct | FLOAT | last year's yield_dev_pct |
| prev_is_shock | TINYINT | last year's label |
| prev2_yield_dev_pct | FLOAT | yield_dev_pct two years ago |
| hist_shock_rate_10y | FLOAT | share of shock years among the 10 previous years (at least 5 labelled) |
| hist_dev_sd_10y | FLOAT | standard deviation of yield_dev_pct over the 10 previous years: volatility (pp) |
| yield_trend_pct | FLOAT | least-squares trend of log(yield) over the 10 previous years, % per year |
| trend_gap_pct | FLOAT | that trend at this year against baseline_yield_hg_ha, in % |
| rainfall_mm | FLOAT | annual rainfall (static long-term value in this source, see data_quality.md; used as the aridity level) |
| rain_dev_pct | FLOAT | rainfall / country long-term mean - 1, in % |
| rain_is_imputed | TINYINT | 1 if the rainfall value was filled with the country mean |
| avg_temp_c | FLOAT | annual mean temperature (°C), mean of the source records |
| temp_anomaly_c | FLOAT | avg_temp_c minus the country's 1961-1990 mean |
| pesticides_tonnes | FLOAT | pesticide use, tonnes of active ingredients (country total) |
| pesticide_intensity | FLOAT | log10(1 + pesticides_tonnes) |
| pesticide_yoy_pct | FLOAT | pesticide use / last year's use - 1, in % |
| era5_temp_c | FLOAT | mean annual temperature, ERA5 country average (°C) |
| era5_temp_anomaly_c | FLOAT | era5_temp_c minus the country's 1961-1990 mean (°C) |
| era5_temp_z | FLOAT | (era5_temp_c - mean of the previous 30 years) / their standard deviation |
| humidity_pct | FLOAT | mean relative humidity, ERA5 country average (%) |
| humidity_anomaly_pp | FLOAT | humidity minus the 1961-1990 mean (percentage points) |
| precip_mm | FLOAT | annual precipitation, ERA5 country average (mm); changes every year, unlike rainfall_mm |
| precip_anomaly_pct | FLOAT | precip_mm / the 1961-1990 mean - 1, in % |
| precip_z | FLOAT | (precip_mm - mean of the previous 30 years) / their standard deviation |
| temp_max_c | FLOAT | highest temperature of the year at the capital city (NASA POWER, °C) |
| temp_min_c | FLOAT | lowest temperature of the year at the capital city (NASA POWER, °C) |
| wind_speed_ms | FLOAT | mean wind speed at 2 m at the capital city (NASA POWER, m/s) |
| wind_speed_max_ms | FLOAT | highest wind speed of the year at 2 m at the capital city (NASA POWER, m/s) |
| humidity_z | FLOAT | (humidity_pct - mean of the previous 30 years) / their standard deviation |
| temp_max_z | FLOAT | (temp_max_c - mean of the previous 10 years) / their standard deviation |
| temp_min_z | FLOAT | (temp_min_c - mean of the previous 10 years) / their standard deviation |
| wind_speed_z | FLOAT | (wind_speed_ms - mean of the previous 10 years) / their standard deviation |
| prev_precip_z | FLOAT | last year's precip_z |
| prev_humidity_z | FLOAT | last year's humidity_z |

The weather features come from `silver.wb_temperature` and are attached with LEFT JOIN, so they never remove a crop-year; the quality check
`fact_weather_complete` proves that every row has them. The series-history columns (`prev2_*`, `hist_*`,
`yield_trend_pct`, `trend_gap_pct`) use only the 10 calendar years before the crop-year and are NULL for
the few series with fewer than 5 of them (1-3.4 % of rows). Computed z-scores, spreads and trends with
|value| < 10⁻⁶ are stored as exactly 0.

## gold.dim_country

| column | description |
|---|---|
| country_key | surrogate key (ROW_NUMBER over the name) |
| country_name | conformed name (`data/reference/country_reference.csv`) |
| iso3 | ISO 3166-1 alpha-3 (historical codes for former states, e.g. SUN, YUG) |
| region | World Bank region (7 regions) |
| temp_normal_c | mean annual temperature 1961-1990 |
| rainfall_normal_mm | long-term mean annual rainfall |

## gold.dim_crop

| column | description |
|---|---|
| crop_key | surrogate key |
| crop_name | FAO item name (Cassava, Maize, Plantains and others, Potatoes, Rice paddy, Sorghum, Soybeans, Sweet potatoes, Wheat, Yams) |
| fao_item_code | FAO item code |
| crop_group | Cereals, Roots & Tubers, Oilseeds, Starchy Fruits |

## gold.dim_year

| column | description |
|---|---|
| year_key / year | calendar year 1990-2013 |
| decade | 1990s, 2000s, 2010s |
| five_year_period | 1990-1994 ... 2010-2014 |

## gold.dim_climate_band

Temperature band (from `temp_normal_c`) x rainfall band (from `rainfall_normal_mm`); the lower bound is
inclusive and the upper bound exclusive.

| temperature band | range (°C) | | rainfall band | range (mm/yr) |
|---|---|---|---|---|
| Cold | < 10 | | Arid | < 250 |
| Temperate | 10-20 | | Semi-arid | 250-500 |
| Warm | 20-25 | | Sub-humid | 500-1,000 |
| Hot | ≥ 25 | | Humid | 1,000-2,000 |
| | | | Very humid | ≥ 2,000 |

## gold.dim_weather_condition

The weather condition of a country-year is derived, because neither weather source reports one: the
year's ERA5 temperature and precipitation are compared with the country's previous 30 years (a moving
normal, so the warming trend does not turn every recent year into "Hot"), in standard deviations (z).

| temp_state \ moisture_state | Dry (precip z ≤ −1) | Normal | Wet (precip z ≥ +1) |
|---|---|---|---|
| **Cool** (temp z ≤ −1) | Cool & dry | Cool | Cool & wet |
| **Normal** | Dry | Normal | Wet |
| **Hot** (temp z ≥ +1) | Hot & dry | Hot | Hot & wet |

Columns: weather_condition_key, weather_condition, temp_state, moisture_state, description (the rule).

## gold.vw_ml_dataset / data/exports/ml_dataset.csv

All fact measures plus the descriptive attributes `country_name, iso3, region, crop_name, crop_group,
year, decade, climate_band, temp_band, rain_band, weather_condition, temp_state, moisture_state`.
16,339 rows, 10.2 % shocks.

## gold.features_shock: one row per country x crop x year

The documented feature view the classifier reads (`python -m src.mining.score`): the keys
`country_key, crop_key, year_key`, the descriptive `country_name, crop_name, region, year`, the
features `rain_dev_pct, temp_anomaly_c, pesticide_intensity, rainfall_mm, prev_yield_dev_pct,
prev_is_shock`, the weather features `era5_temp_anomaly_c, era5_temp_z, humidity_anomaly_pp,
precip_anomaly_pct, precip_z, temp_max_c, temp_min_c, wind_speed_ms, wind_speed_max_ms,
weather_condition`, the weather z-scores `humidity_z, temp_max_z, temp_min_z, wind_speed_z,
prev_precip_z, prev_humidity_z`, the series history `prev2_yield_dev_pct, hist_shock_rate_10y,
hist_dev_sd_10y, yield_trend_pct, trend_gap_pct`, and the label `is_shock`. Feature sets A-F in
`src/mining/helpers.py` are subsets of these columns; the production model (Random Forest) uses F (all of
them).

## Semantic metric views

| view | grain | columns |
|---|---|---|
| `semantic.v_shock_rate_by_crop_region` | region x crop | region, crop_group, crop_name, crop_years, shocks, shock_rate_pct, avg_yield_dev_pct |
| `semantic.v_shock_rate_by_climate` | climate band x pesticide use | climate_band, temp_band, rain_band, pesticide_use (low/medium/high tercile), countries, crop_years, shocks, shock_rate_pct, avg_temp_anomaly_c, avg_pesticide_intensity |
| `semantic.v_shock_rate_by_weather` | weather condition x crop group | weather_condition, temp_state, moisture_state, crop_group, crop_years, shocks, shock_rate_pct, avg_precip_anomaly_pct, avg_temp_anomaly_c, avg_humidity_anomaly_pp |
| `semantic.v_shock_rate_by_year` | year | year, decade, crop_years, shocks, shock_rate_pct, avg_temp_anomaly_c, anomaly_above_1c_pct |
| `semantic.v_shock_detection` | run x model | model, role, threshold, scored_crop_years, actual_shocks, predicted_shocks, true_alarms, false_alarms, detection_rate_pct, precision_pct, false_alarm_rate_pct, test_roc_auc, test_pr_auc, is_latest_run |

`semantic.metric_catalog` holds the definitions from `semantic/metrics.yml` and the result of the last
validation (`metric_value`, `validation_value`, `validation_status`).

## ml.shock_prediction: one row per run x model x test crop-year

| column | description |
|---|---|
| run_id, model_name, model_version | which run and model produced the row |
| country_key, crop_key, year_key | → Gold dimensions |
| shock_probability | predicted probability of a shock |
| predicted_shock | 1 if shock_probability ≥ the run's threshold |
| generated_at | when the run was scored |

`ml.model_run` has one row per run x model: role (baseline / improved), feature view and features,
train and test years, threshold (chosen on CV predictions), CV ROC-AUC and the test ROC-AUC, PR-AUC,
precision, recall and F1.

## silver.reject_log and audit.load_log

`silver.reject_log` has one row per ref or Bronze row that did not reach Silver: source_table,
business_key (the source's own key), column_name, raw_value (NULL when the cell was empty) and reason. `audit.load_log` has one row per table per
load: batch_id, procedure_name, source_name, target_table, start and end time, rows_loaded,
rows_rejected, status and message.
