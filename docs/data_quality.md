# Data quality findings

Everything below was found while profiling the source files (`src/quality/checks.sql` and
notebook 01 reproduce the numbers). These findings belong in the limitations section of the paper.

## 1. The rainfall file is a static long-term average (critical)

`rainfall.csv` repeats one value per country for every year from 1985 to 2017. **188 of 192 countries
never change.** The other four change exactly once, which looks like a revision rather than weather: India
(1,940 → 1,083 mm) and Paraguay (3,142 → 1,130 mm) in 1986, Argentina (591 → 562 mm) and Barbados
(1,422 → 618 mm) in 2017. As a result
`rain_dev_pct` is zero for 97.7 % of Gold rows, and no model or association rule can learn
anything from rainfall *deviation*.

Rainfall still works as a static aridity attribute (`rainfall_mm`, rain band of `dim_climate_band`),
and that version is informative: semi-arid countries have 17.2 % shocks against 6.9 % in very humid ones.

**Fixed with a new source.** ERA5 precipitation from the World Bank Climate Change Knowledge Portal
(`data/source/climate_era5.csv`, section 9) is a real annual series: 73 distinct values per country, a level
that agrees with the Kaggle file (correlation 0.89), and an anomaly beyond ±5 % in 71 % of Gold rows. The
models and rules use it (`precip_anomaly_pct`, `precip_z`, the weather condition); `rain_dev_pct` is kept
only so the original feature sets reproduce.

**The normal of `rain_dev_pct` is the mean of 1985-2017**, so it includes years after the predicted one. It is harmless
because the file is static: `rain_dev_pct` is one constant per country in 1990-2013 (0 except +0.2 % for Argentina and
−2.5 % for India, checked), so it carries no information about any particular year.

## 2. Temperature has many records per country-year

The Kaggle `temp.csv` (`data/source/temp.csv`) has 71,311 rows but only 27,479 country-years: up to 52 records for one country-year
(United States). The records look like city or station series (the file goes back to 1743). Silver averages
them. The Kaggle file `yield_df.csv`, which many published notebooks use, joins without averaging, so its
rows are duplicated. The record count per country-year also changes over time, which adds noise to the
anomaly. The proposal credits the World Bank, as the Kaggle page does; the record structure suggests a
station-based source, so the provenance should be checked before publication.

## 3. FAO double counting and missing values

* `China` (FAO area 351) is the sum of mainland China, Hong Kong, Macao and Taiwan, which are also
  listed separately. The aggregate was dropped (448 rows) and `China, mainland` became `China`.
* 8 yield values are 0 hg/ha. In FAO data that marks a missing record, so they were dropped.
* 50 country-crop series skip one or more years. The Gold window functions run on a densified
  calendar, so a gap never shifts LAG or the five-year baseline.

## 4. Country names differ across sources

41 spellings were mapped to one conformed name (`data/reference/country_aliases.csv`). Examples:

| FAO | World Bank rainfall | temperature file | conformed |
|---|---|---|---|
| Viet Nam | Vietnam | Vietnam | Vietnam |
| Democratic Republic of the Congo | Congo, Dem. Rep. | Congo (Democratic Republic Of The) | DR Congo |
| Côte d'Ivoire | Cote d'Ivoire | Côte D'Ivoire | Côte d'Ivoire |
| Iran (Islamic Republic of) | Iran | Iran | Iran |
| Republic of Korea | South Korea␠ (trailing space) | South Korea | South Korea |
| United States of America | United States | United States | United States |

## 5. Missing values

| source | issue | handling |
|---|---|---|
| rainfall | 774 blank cells and 6 `..` markers; years 1988 and 2003 absent from the file | the 780 cells go to `silver.reject_log`; complete 1985-2017 grid, gaps filled with the country mean, `is_imputed = 1` (389 country-years; 703 Gold rows) |
| rainfall | some territories have no value at all (e.g. American Samoa) | country dropped |
| temperature | 2,547 blank cells | written to `silver.reject_log` and left out of the city average; no country-year in 1990-2013 is left empty |
| pesticides | first year (1990) has no previous year | `pesticide_yoy_pct` is NULL (610 Gold rows: every 1990 row); models impute the training median |
| yield history | first year of a series has no LAG | `prev_*` NULL (118 Gold rows); models impute the training median |

## 6. Coverage: who drops out of Gold

Of the 209 FAO entities with yields in 1990-2013, **119 countries remain** in Gold. The 90 that drop out
lack at least one source:

* **no pesticide data:** Afghanistan, Bosnia and Herzegovina, DR Congo, Gabon, Georgia, Liberia, Mongolia,
  Nigeria, Philippines, Serbia, Sierra Leone, Somalia, United Arab Emirates, Uzbekistan, among others
* **no temperature data:** Chad, Costa Rica, Ethiopia, Israel, Myanmar, Panama, Paraguay, Togo, Yemen,
  many small island states, among others
* **no rainfall data:** Hong Kong, Taiwan
* **historical entities:** USSR, Yugoslav SFR, Czechoslovakia, Serbia and Montenegro, Belgium-Luxembourg

Several food-insecure countries (Ethiopia, Nigeria, Chad, Yemen, Somalia) are therefore missing, which
limits how far the results generalise to the places where an early warning matters most.

## 7. Heavy tails

`yield_dev_pct` reaches +678 % and `pesticide_yoy_pct` +36,571 %, because of tiny starting values and
series revisions. The classifiers are tree-based or scaled, so they tolerate this. The linear
regression target is winsorised at the 1st and 99th training percentiles.

## 8. Rejected rows and reconciliation

Silver keeps every ref or Bronze row it does not use in `silver.reject_log`, with the source table, the
source's own key, the failing column, the raw value (NULL when the cell was empty) and the rule. The
pandas pipeline builds the same log (`pipeline.build_silver()["reject_log"]`) and `tests/test_sql.py`
checks that the two match row for row.

| source | rule | rows |
|---|---|---|
| `bronze.fao_yield` | FAO China aggregate (area 351) double counts its parts | 448 |
| `bronze.fao_yield` | missing or zero yield (FAO missing record) | 8 |
| `bronze.wb_rainfall` | missing or non-numeric rainfall (blank or `..`) | 780 |
| `bronze.wb_temperature` | missing or non-numeric temperature | 2,547 |
| `bronze.wb_temperature` | weather-only row: ISO3 code not in the country reference (aggregate or territory) | 3,066 |
| pesticides, weather cells, country reference, aliases | – | 0 |
| **total** | | **6,849** |

The check `raw_rows_equal_kept_rows_plus_rejects` (`src/quality/checks.sql`) proves that no row
is lost silently: for every source, raw rows = rows kept in Silver + rejected rows. For rainfall the
kept rows are the observed (not imputed) cells; for temperature they are the city records that were
averaged plus the weather-only rows. A bad weather cell would not reject its row; it is logged under
`bronze.wb_temperature (weather cell)` (there are none).
Every load also writes one row per table to `audit.load_log` (rows loaded, rows rejected, SUCCESS or
FAILED).

**Bug fixed (empty raw values).** `rainfall.csv` and `yield.csv` end their lines with CRLF. Bronze splits
rows on LF, so an empty last cell reaches Silver as a lone carriage return. Silver stripped it but logged
the result as an empty string, while the pandas pipeline logged NULL, so on SQL Server for Windows the
two reject logs disagreed on the 774 blank rainfall cells (the Codespaces build converts the files to LF
first and never showed it). Every raw value is now `NULLIF(..., '')`, and the logs match on every platform.

**Bug fixed (unknown counted as stable).** The association rules turned a missing pesticide change (all 610 crop-years of
1990, which have no previous year) into "stable". It is now its own item, `pesticide_change=unknown`.

**Bug fixed (half-loaded layer).** A load that failed halfway left truncated tables behind. Every load procedure now runs
in one transaction and leaves the layer as it was.

**Check added (stored predictions).** Predictions use Gold surrogate keys, which can change when Gold is reloaded from
other data. `predictions_match_gold` recomputes the latest run's recall and precision from the stored predictions and
fails when they no longer agree.

**Check added (empty warehouse).** Every other check looks for bad rows, and an empty table has none, so
an unloaded warehouse used to pass all of them. `every_table_is_loaded` fails when any ref, Bronze,
Silver or Gold table is empty. Running a whole layer script in SSMS (for example `01_bronze.sql`) drops
and recreates its tables empty; each script now starts with that warning.

## 9. The weather sources (ERA5 country averages, NASA POWER)

Added to measure the season's weather properly (temperature, humidity, precipitation, wind speed and a
weather condition), mainly because the Kaggle rainfall is static (section 1). They are columns of the
temperature table: `data/raw/temp.csv` merges the Kaggle `temp.csv` with the two weather downloads
(all three in `data/source/`), so the same values sit on every city record of a country-year in Bronze and once per
country-year in `silver.wb_temperature`.

| check | result |
|---|---|
| coverage | all 119 Gold countries in both downloads; every Gold crop-year has every weather value (check `fact_weather_complete`) |
| completeness | ERA5: 246 codes x 3 variables x 1950-2022, no gaps (check `climate_series_without_gaps`), no missing values; NASA: 191 capitals x 4 parameters x 1981-2016, no `-999` fill values |
| codes outside the reference | 42 ERA5 codes are aggregates or territories (Aruba, Greenland, ...): 42 x 73 years = 3,066 rows rejected in Silver |
| ERA5 vs Kaggle temperature | level correlation 0.94; year-to-year correlation within countries 0.84-0.87 |
| ERA5 vs Kaggle rainfall level | correlation 0.89, but ERA5 changes every year |
| NASA vs ERA5 | the highest temperature of the year is above the ERA5 annual mean in every country-year, the lowest below |
| ranges | humidity 0-100 %, precipitation ≥ 0, wind ≥ 0, lowest ≤ highest temperature (check `weather_in_physical_range`) |

Known limits:

* **ERA5 country averages** (World Bank Climate Change Knowledge Portal) are area-weighted over the whole
  country, including deserts and mountains with no crops.
* **NASA POWER** is queried at one point per country, the capital city (coordinates from the World Bank
  country API). For large countries (United States, Russia, Brazil, China, India, Australia) it describes
  one region only. The portal has no wind speed, which is why NASA is used.
* The portal's maximum and minimum temperature endpoints (`tasmax`, `tasmin`) returned the same values as
  the mean temperature, and its annual extremes (`txx`, `tnn`) were implausible (27 °C as Indonesia's
  hottest day), so they were not used; NASA provides the year's highest and lowest temperature instead.
* **Humidity and wind speed are not from Kaggle.** The closest Kaggle dataset found (Global City Climate Panel
  1981-2026, https://www.kaggle.com/datasets/zhenruiweng/a-climate-panel) covers 95 of the 119 Gold countries
  (13,698 of 16,339 crop-years) and measures wind at 10 m, so using it would leave 24 countries empty.
* **The weather condition is derived**, not observed: the year's ERA5 temperature and precipitation are
  compared with the mean and standard deviation of the country's previous 30 years, and |z| ≥ 1 counts as
  unusual. A fixed 1961-1990 normal was tried first and rejected: warming would make 84 % of the
  2008-2013 crop-years "Hot", so the label would drift between the training and test years.
