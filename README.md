# AgriPulse: Climate-Shock Early Detection Lakehouse for Global Crop Yields

> *AgriPulse: A Lakehouse-Driven Data Mining Framework for Early Detection of Climate-Induced Crop Yield
> Shocks*

Food-security planners usually see a harvest collapse only after it happens. AgriPulse asks whether a
**yield shock**, a sharp drop in a country's crop yield against its own recent baseline, can be
detected early from the season's weather, before national yield statistics are published, (rainfall and precipitation, temperature, humidity, wind
speed, weather condition) and pesticide intensity. It also asks which combinations of climate stress
produce shocks and whether the patterns differ by crop and region.

It integrates **four sources** into a **Bronze → Silver → Gold** warehouse (SQL Server) with a
semantic metric layer, mines the Gold dataset with EDA, OLAP, five classifiers, a regression baseline
and association rules, and writes the model's predictions back to SQL (`ml.*`).

```
Sources -> Bronze -> Silver -> Gold -> Semantic layer -> Mining / ML -> ml.* tables -> reports / BI
(4 files)  (+ provenance) (+ reject log)  (star schema,     (metric catalog,   (SQL -> Python -> SQL)
ref data ----^                            feature view)    metric views)
```

## Results at a glance

| | |
|---|---|
| Gold dataset | 16,339 crop-years · 119 countries · 10 crops · 1990-2013 · 10.2 % shocks; every row has the weather data |
| Original climate features alone (test ROC-AUC) | 0.52-0.57: barely above chance |
| + weather data (ERA5 precipitation and humidity, NASA temperature extremes and wind) | 0.57-0.63: weak, but real signal |
| Production model, best of 42 by CV: Random Forest on set F = full features + weather + weather z-scores + 10-year series history (test 2008-2013) | ROC-AUC 0.801 · PR-AUC 0.380 · recall 0.54 · precision 0.31 · F1 0.395 · catches 212 of 394 shocks at a 12.1 % false-alarm rate (Bagging on set E, before the series history: 0.784 · 0.337 · F1 0.383) |
| Why set F helps | the label is relative to a 5-year baseline, so how volatile, shock-prone and trending a series was (from earlier years only) decides how easily a 15 % drop happens; with only last year's outcome the models could not see it. Every classifier improves from E to F |
| Dry years | driest fifth of years 15.7 % shocks vs 8.3 % in the wettest; "Hot & dry" years 14.4 % |
| Strongest rule | last year's yield > 19.7 % below baseline AND lowest temperature > 6.8 °C AND humidity not above normal → 57 % shocks (5.4x the base rate); 51 % in the test years |
| Strongest climate recipe | medium pesticide use AND a hot & dry year → 22 % shocks (lift 2.2); semi-arid AND low pesticide use → 20-22 % |
| Key data issue (fixed) | the Kaggle rainfall file is a static long-term average (deviation zero for 97.7 % of rows); ERA5 precipitation replaces it |

Full write-up: [`reports/findings.md`](reports/findings.md). Data issues:
[`docs/data_quality.md`](docs/data_quality.md).

## Data sources

Four files in `data/raw/`, one Bronze table each. Yield, rainfall, temperature and pesticides come from the
Kaggle dataset [Crop Yield Prediction Dataset](https://www.kaggle.com/datasets/patelris/crop-yield-prediction-dataset).
The temperature file also carries the **weather of the same country and year**, which is *not* from Kaggle:
humidity and precipitation come from the World Bank and wind speed and max/min temperature from NASA.

| file | content | original source | rows |
|---|---|---|---|
| `yield.csv` | crop yield (hg/ha) by country, crop, year 1961-2016 | [FAO](https://www.fao.org/home/en/) | 56,717 |
| `rainfall.csv` | average annual rainfall (mm) by country, 1985-2017 | [World Bank](https://data.worldbank.org/) | 6,727 |
| `temp.csv` | average temperature (°C) by country and year **+ humidity (%), wind speed (m/s), weather condition, precipitation (mm), max/min temperature (°C)** | Kaggle temperature + World Bank CCKP + NASA POWER (below) | 80,501 |
| `pesticides.csv` | pesticide use (tonnes of active ingredients), 1990-2016 | [FAO](https://www.fao.org/home/en/) | 4,349 |

`data/raw/temp.csv` is built by `python -m src.ingest.build_temp_weather` from three downloads kept unchanged in
`data/source/`. Every value is copied as text: 71,311 rows are the rows of the Kaggle file with the weather of their
country-year attached, 9,190 are country-years that only the weather downloads have.

| download in `data/source/` | content | source | rows |
|---|---|---|---|
| `temp.csv` | average temperature (°C) by city record and year | Kaggle, World Bank per the Kaggle page | 71,311 |
| `climate_era5.csv` | **temperature (°C), relative humidity (%), precipitation (mm)**: ERA5 reanalysis averaged over each country, 1950-2022 | [World Bank Climate Change Knowledge Portal](https://climateknowledgeportal.worldbank.org/) | 53,874 |
| `weather_nasa_power.csv` | **highest and lowest temperature of the year (°C), mean and highest wind speed (m/s)** at the capital city, 1981-2016 | [NASA POWER](https://power.larc.nasa.gov/) | 27,504 |

No Kaggle dataset we found has humidity and wind speed for all 119 countries in 1990-2013. The closest,
[Global City Climate Panel 1981-2026 (NASA POWER)](https://www.kaggle.com/datasets/zhenruiweng/a-climate-panel),
covers 95 of them (13,698 of 16,339 crop-years), so it is not used.

The **weather condition** (Hot & dry, Dry, Normal, Wet, Hot & wet, ...) is calculated from the ERA5
temperature and precipitation of the year against the country's previous 30 years (±1 standard deviation),
because no source reports one.

`data/reference/` holds two master-data files written by the team: the conformed country list with ISO3
codes and World Bank regions, and 41 country-name aliases that reconcile the sources. They are not
sources, so they are loaded into their own schema `ref`, not into Bronze.

## Gold Layer evaluation checklist

What to have open on grading day, in the order of the instructor's list:

| required | open this |
|---|---|
| Sources links and datasets | `docs/data_source_register.csv` (links, owner, grain, keys), the data files in `data/raw/` and `data/reference/`, the "Data sources" section above |
| Idea, question | `docs/PROJECT_SPEC.md` (problem statement and business questions) |
| Bronze SQL script | `sql/01_bronze.sql` (+ `sql/00_init.sql`, `sql/00_reference.sql` for the reference data) |
| Bronze database | SSMS: `AgriPulse` → `bronze.*` tables (4 tables = 4 sources; the 2 reference tables are in `ref.*`) |
| Bronze report | `docs/bronze_report.docx` (PDF copy: `docs/bronze_report.pdf`) |
| Silver SQL script | `sql/02_silver.sql` |
| Silver database | SSMS: `silver.*` tables, incl. `silver.reject_log`; `silver.wb_temperature` has humidity, wind speed and weather condition |
| Silver report | `docs/silver_report.docx` (PDF copy: `docs/silver_report.pdf`) |
| Gold script | `sql/03_gold.sql` (+ `sql/05_feature_views.sql`) |
| Gold database | SSMS: `gold.*` star schema (5 dimensions + `fact_crop_year`) |
| Gold report | `docs/gold_report.docx` (PDF copy: `docs/gold_report.pdf`) |

**On the lab PC, double-click `START_HERE.bat`.** It checks for SQL Server and SSMS (and offers to
install them if missing), builds and loads the database, runs the 20 quality checks, fills the metric
catalog and the model predictions when Python is available, and opens SSMS
with the scripts and `sql/demo_queries.sql`, plus the three reports. Study guides for the team:
`docs/AgriPulse_Study_Guide.pdf` (English) and `docs/AgriPulse_Study_Guide_AR.pdf` (Arabic). The reports and the
study guides were updated on 2026-12-02 to the current layout (four Bronze tables, 20 quality checks).

### No laptop? Run everything in the browser (tablet)

Open **https://codespaces.new/iShance/DMS-project** in the browser (sign in to GitHub) and create the
codespace. A real SQL Server 2022 starts next to VS Code in the browser and the warehouse builds itself
in about a minute; the SQL Server panel on the left browses the tables like SSMS. Every file for the
presentation opens as a tab, and the three reports are also available as PDF (`docs/*_report.pdf`), which
both the codespace and GitHub display. Steps: [`docs/CODESPACES.md`](docs/CODESPACES.md).

## Repository layout

The folders follow the course skeleton (`DM_DW_Project_Skeleton_SQLServer`).

```
data/
  raw/           the four source CSV files Bronze loads: yield, rainfall, pesticides (Kaggle, unchanged) and
                 temp.csv (Kaggle temperature + World Bank and NASA weather + weather condition)
  source/        the three downloads merged into raw/temp.csv, unchanged
  reference/     country reference + name aliases (master data written by the team, schema ref)
  exports/       Gold layer exported by the pandas pipeline (fact, dimensions, ml_dataset.csv)
sql/
  00_init.sql            database + ref/bronze/silver/gold/semantic/ml/audit schemas, audit.load_log
  00_reference.sql       ref tables (country list, aliases) + ref.load_reference
  01_bronze.sql          Bronze tables, one per source (provenance columns, load views) + bronze.load_bronze
  02_silver.sql          Silver tables + silver.reject_log + silver.load_silver
  03_gold.sql            star schema (5 dimensions + fact_crop_year) + gold.load_gold
  04_semantic.sql        semantic.metric_catalog + metric views
  05_feature_views.sql   gold.vw_ml_dataset, gold.features_shock
  06_analytics.sql       OLAP: ROLLUP, CUBE, PIVOT, slice, dice, drill-down (incl. weather condition)
  07_ml_outputs.sql      ml.model_run, ml.shock_prediction, semantic.v_shock_detection
  run_all.sql            builds and loads everything (SQLCMD mode)
  demo_queries.sql       the queries to run during the presentation
semantic/
  metrics.yml            the 9 business metrics: definition, owner, grain, SQL, validation query
src/
  config.py              shared constants (threshold, windows, years, paths)
  db.py                  SQL Server connection (AGRIPULSE_SQL_CONN or .env)
  ingest/fetch_weather.py    downloads the two weather files (World Bank CCKP API, NASA POWER API)
  ingest/build_temp_weather.py   merges source/temp.csv and the weather files into data/raw/temp.csv
  ingest/pipeline.py     the same ref/Bronze/Silver/Gold rules in pandas (incl. the reject log)
  ingest/load_warehouse.py   EXEC the four load procedures from Python
  quality/checks.sql     20 zero-row data-quality checks ("-- check:")
  quality/data_dictionary.py regenerates docs/data_dictionary.csv from the live schema
  quality/profiling.sql  row counts and known source issues
  quality/run_checks.py  PASS / FAIL for every check
  semantic/sync_metrics.py   load metrics.yml into SQL and validate every metric
  mining/helpers.py      models, forward-chaining CV, rule extraction, transactions
  mining/score.py        SQL -> Python -> SQL: read gold.features_shock, write predictions to ml.*
  mining/deep_model.py   deep learning comparison: neural network (MLP) with the same protocol
  mining/data.py         loads the Gold table from CSV or from SQL Server
  mining/plotting.py     figure style
notebooks/
  00_smoke_test.ipynb                 runs the whole pipeline end to end (needs the database)
  01_warehouse_eda_olap.ipynb         layers, data quality, EDA, OLAP
  02_shock_classification.ipynb       DT / NB / k-NN / Bagging / AdaBoost / RF / GB on feature sets A-F, rules, regression
  03_shock_recipes_association.ipynb  Apriori / FP-growth shock recipes
  04_deep_learning_and_paper_tables.ipynb  neural network vs the production model; the paper's results tables
models/          (saved models; empty, the scoring step retrains in about 30 s)
tests/           pytest: pipeline, mining, metrics.yml, and the SQL warehouse (when connected)
reports/
  findings.md    results summary for the paper
  figures/       18 figures (PNG)
  tables/        result tables (CSV)
docs/
  bronze_report.docx, silver_report.docx, gold_report.docx   one report per layer
  AgriPulse_Study_Guide.pdf     the whole project explained for the team (concepts, layers, demo, Q&A)
  AgriPulse_Study_Guide_AR.pdf  the same guide in Arabic, in simple words
  PROJECT_SPEC.md           problem, questions, layers, checklists, milestones
  architecture.md           layers, rules, star schema
  data_catalog.md           Gold, semantic and ml columns
  data_dictionary.csv       every column of every layer (type, definition, source, rule)
  data_source_register.csv  sources: links, owner, licence, grain, keys, volume, missing values
  data_quality.md           source issues, how they were handled, rejected rows
  naming_conventions.md     schema, table, key and column names
START_HERE.bat       one click: checks/installs what is needed, builds the database, opens everything
setup/START_HERE.ps1 the code behind START_HERE.bat
build_database.bat   builds only the SQL Server database (needs sqlcmd)
```

## How to run

Run every command from the project root (the folder with this README).

### Option A: Python only (no database needed)

```bash
python -m venv .venv
.venv\Scripts\activate            # macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt
jupyter lab                       # open notebooks/ and run 01, 02, 03, 04 in order
pytest                            # SQL tests are skipped without a database
```

Notebook 01 rebuilds `data/exports/` from the raw files. Without Jupyter:

```bash
python -m src.ingest.pipeline
python -m src.mining.score --dry-run   # train and evaluate the scoring model, write nothing
python -m src.mining.deep_model        # neural network vs the production model, 6 feature sets x 5 seeds (~8 min)
```

### Option B: SQL Server warehouse (SQL Server 2017+ on Windows)

**Easiest: double-click `START_HERE.bat`.** It runs eight steps and asks before installing anything:

1. find SQL Server; install SQL Server 2022 Express with winget if there is none
2. find SSMS; install it if it is missing
3. copy `data\` to `C:\AgriPulse\data` and let the SQL Server service read it
4. build and load the database (talks to SQL Server from PowerShell, so sqlcmd is not needed)
5. run the 20 data-quality checks
6. optional: Python and `requirements.txt` for the notebooks
7. with Python: validate the 9 semantic metrics and write the model's predictions (fills
   `semantic.metric_catalog` and `ml.*`; also saves the connection in `.env`)
8. open SSMS with `01_bronze.sql`, `02_silver.sql`, `03_gold.sql`, `demo_queries.sql`, the three
   reports, `PROJECT_SPEC.md`, the source register and the project folder

Options: `-Server .\SQLEXPRESS`, `-DataTarget D:\AgriPulse\data`, `-NoInstall`, `-NoOpen`, `-Yes`.
Everything it prints is saved in `setup_log.txt`.

**Only the database, with sqlcmd:** double-click `build_database.bat`, or run it from a terminal in the project root:

```bat
build_database.bat                 :: default instance (localhost)
build_database.bat .\SQLEXPRESS    :: SQL Server Express
```

It copies `data\` to `C:\AgriPulse\data` (a folder the SQL Server service can read; folders under
your user profile or OneDrive usually are not) and runs `sql\run_all.sql` with `sqlcmd`, which
creates the database, loads ref, Bronze, Silver and Gold and runs the quality checks. It takes about 15
seconds. Rehearse it on the lab PC before grading day.

> **During the demo, never execute a whole layer script** (`01_bronze.sql`, `02_silver.sql`,
> `03_gold.sql`): it drops and recreates that layer's tables, which then stay empty until the next
> load. Select one query in `sql/demo_queries.sql` and run only that. If it happens, run
> `build_database.bat` again; the check `every_table_is_loaded` reports any empty table.

**In SSMS, by hand:** copy the `data` folder to `C:\AgriPulse\data`, then open and execute, in
order, `sql/00_init.sql`, `00_reference.sql`, `01_bronze.sql`, `02_silver.sql`, `03_gold.sql`,
`04_semantic.sql`, `05_feature_views.sql` and `07_ml_outputs.sql`, and run:

```sql
USE AgriPulse;
EXEC ref.load_reference @data_path = 'C:\AgriPulse\data';
EXEC bronze.load_bronze @data_path = 'C:\AgriPulse\data';
EXEC silver.load_silver;
EXEC gold.load_gold;            -- optional: @shock_threshold_pct = -20.0
```

Then execute `src/quality/checks.sql` (every `-- check:` query must return no rows),
`src/quality/profiling.sql` and `sql/06_analytics.sql`.

**Connect Python to the warehouse:** install the Microsoft ODBC Driver 18 for SQL Server, copy
`.env.example` to `.env` and check `AGRIPULSE_SQL_CONN` (for SQL Server Express use
`Server=.\SQLEXPRESS`). Then:

```bash
python -m src.quality.run_checks       # PASS / FAIL for the 20 quality checks
python -m src.semantic.sync_metrics    # fill semantic.metric_catalog and validate the 9 metrics
python -m src.mining.score             # read gold.features_shock, write predictions to ml.*
pytest                                 # now also runs tests/test_sql.py against the warehouse
```

`python -m src.ingest.load_warehouse --data-path C:\AgriPulse\data` reloads ref, Bronze, Silver and
Gold from Python. `python -m src.quality.data_dictionary` regenerates `docs/data_dictionary.csv` from the
live schema. `python -m src.ingest.fetch_weather` downloads the two weather files again and
`python -m src.ingest.build_temp_weather` rebuilds `data/raw/temp.csv` (not needed: they are committed). `load_ml_dataset(source="sql")` reads the Gold view from the warehouse, and
`src.mining.data.compare_with_sql()` checks that the SQL Gold layer matches the pandas one row by row.

The Bronze load uses `BULK INSERT ... CODEPAGE = '65001'`, which SQL Server on Linux (and so Docker on
a Mac) does not support; run the warehouse on SQL Server for Windows.

## Deliverables (course skeleton)

| deliverable | where |
|---|---|
| architecture diagram | `docs/architecture.md`, the diagram above |
| source register, data dictionary | `docs/data_source_register.csv`, `docs/data_dictionary.csv` |
| Bronze, Silver, Gold layers | `sql/00_reference.sql`, `01_bronze.sql`, `02_silver.sql`, `03_gold.sql` (SQL Server) and `src/ingest/pipeline.py` (pandas) |
| layer reports | `docs/bronze_report.docx`, `docs/silver_report.docx`, `docs/gold_report.docx` |
| data-quality report | `docs/data_quality.md`, `src/quality/checks.sql`, `silver.reject_log`, `audit.load_log` |
| semantic metrics with validation queries | `semantic/metrics.yml`, `sql/04_semantic.sql`, `python -m src.semantic.sync_metrics` |
| mining task with a baseline | notebooks 02-03; `python -m src.mining.score` writes baseline + model to `ml.*` |
| tests | `tests/` (`pytest`), `notebooks/00_smoke_test.ipynb` |
| final report, reproducible demo | `reports/findings.md`, the notebooks |
| project specification | `docs/PROJECT_SPEC.md` |

## Method

* **Label:** `is_shock = 1` when the yield is at least 15 % below the mean of the previous five
  calendar years for the same country and crop (`AVG ... OVER (ROWS BETWEEN 5 PRECEDING AND 1
  PRECEDING)` on a gap-free calendar; the history from 1961 supplies the baseline for 1990).
* **Features:** rainfall deviation from the country's long-term mean, temperature anomaly against the
  1961-1990 normal, pesticide intensity log10(1 + tonnes), and, added in the ablation, crop, region,
  rainfall level, last year's yield outcome and the **weather data**: ERA5 temperature, humidity and
  precipitation anomalies (vs 1961-1990) and z-scores (vs the previous 30 years), NASA POWER highest and
  lowest temperature and wind speed, and the weather condition. Set F adds the **weather z-scores**
  (humidity against the previous 30 years, NASA extremes and wind against the previous 10, last year's
  moisture) and the **series history** of the 10 previous years (shock rate, volatility, log-linear trend
  and where that trend stands against the 5-year baseline). The label is relative to a 5-year baseline,
  so how volatile, shock-prone and trending a series is decides how easily a 15 % drop happens; with only
  last year's outcome the models could not see that. None of the features uses the current yield:
  last year's outcome is known before the season, the climate, weather and input features are annual
  values of the harvest's own calendar year. So the models detect a shock in the season it happens,
  before national yield statistics are published; they are not a pre-season forecast.
* **Feature sets:** A climate only, B + crop/region/rainfall level, C + last year's yield (the original
  study), D = A + weather data, E = C + weather data, F = E + weather z-scores + series history.
* **Evaluation:** time-ordered hold-out (train 1990-2007, test 2008-2013) plus forward-chaining CV
  inside the training years. Each model's decision threshold is chosen on the CV predictions, never on
  the test years. Metrics: Accuracy, Precision, Recall, F1, ROC-AUC, PR-AUC.
* **Models:** Decision Tree (with IF-THEN rule extraction), Naive Bayes, k-NN, Bagging, AdaBoost,
  Random Forest, Gradient Boosting (histogram-based), and linear regression as the baseline for the
  continuous yield change. The production model is the best of the 42 model x feature-set combinations
  by CV ROC-AUC (Random Forest on F). A random forest offers each split a random subset of features, so
  the strong last-year feature cannot dominate every tree as it does in plain Bagging.
* **Association rules:** Apriori, cross-checked with FP-growth, on discretised climate, weather, input,
  history, crop and region items, ranked by support, confidence and lift.

## Limitations

National annual averages hide growing-season extremes (ERA5 values are averaged over the whole country,
not its cropland), the NASA values describe one point per country (the capital), the weather condition
is derived rather than observed, the Kaggle rainfall has no year-to-year variation (replaced by ERA5
precipitation), pesticide use is a country total without cropland area, and several food-insecure
countries lack pesticide or temperature data. See `reports/findings.md` §7.
