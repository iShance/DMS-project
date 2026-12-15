# AgriPulse: results summary

*AgriPulse: A Lakehouse-Driven Data Mining Framework for Early Detection of Climate-Induced Crop Yield
Shocks*. These are the numbers and findings for the paper. Every value comes from the executed
notebooks (`notebooks/01-03`); the tables are in `reports/tables/` and the figures in `reports/figures/`.

## 1. Data and label

| item | value |
|---|---|
| sources (Bronze) | FAO yield (56,717 rows), World Bank rainfall (6,727), FAO pesticides (4,349), temperature + weather (80,501: 71,311 Kaggle temperature records with **World Bank CCKP ERA5 climate** (temperature, humidity, precipitation, country averages 1950-2022) and **NASA POWER weather** (max/min temperature and wind speed at the capital, 1981-2016)) |
| reference data (schema `ref`) | country list (210) and name aliases (41), written by the team |
| Gold grain | country x crop x year, 1990-2013 |
| Gold rows | **16,339** crop-years, 119 countries, 10 crops; every row has the weather data |
| label | `is_shock = 1` if yield ≤ 85 % of the mean of the previous 5 years (same country and crop) |
| class balance | 1,667 shocks = **10.2 %** (train 10.5 %, test 9.3 %) |
| weather condition | 9 classes (Hot & dry, Dry, Normal, Wet, ...): the year's ERA5 temperature and precipitation against the country's previous 30 years, ±1 standard deviation |

Data-quality findings that shape every result (details in `docs/data_quality.md`):

1. **The Kaggle rainfall source is static.** 188 of 192 countries repeat one value every year, so its
   rainfall deviation is zero for 97.7 % of rows. ERA5 precipitation replaces it for year-to-year
   variation (73 distinct values per country; level correlation with the Kaggle file 0.89). The Kaggle
   rainfall is kept as a static aridity level and for the climate band.
2. The temperature file has up to 52 records per country-year. They are averaged in Silver; the Kaggle
   `yield_df.csv` does not do this and duplicates rows. ERA5 temperature agrees with it year by year
   (within-country correlation 0.84).
3. FAO's "China" aggregate double-counts its parts and is dropped. Zero yields are treated as missing.
4. 90 of 209 yield entities drop out for lack of Kaggle climate or pesticide data, including Ethiopia,
   Nigeria, Chad, Yemen and Somalia. The two weather sources cover all remaining crop-years.
5. Weather condition uses a **moving** 30-year normal. Against the fixed 1961-1990 normal the mean
   temperature anomaly rises from +0.55 °C in the training years to +0.83 °C in the test years, which
   would make most test years "Hot"; against the previous 30 years the share of hot years stays at
   48 % and 41 %.

## 2. EDA and OLAP (notebook 01, `sql/06_analytics.sql`)

* Shock rate **by crop**: sorghum 18.3 %, soybeans 12.6 %, wheat 11.6 %, maize 10.7 % … sweet potatoes
  7.1 %, potatoes 6.8 %, plantains 6.1 %, yams 5.0 %.
* **By region**: Sub-Saharan Africa 14.5 %, Europe & Central Asia 11.5 %, Middle East & North Africa
  11.5 %, Latin America 7.3 %, North America 5.7 %, East Asia & Pacific 4.3 %, South Asia 2.6 %.
  Highest cell: Sub-Saharan cereals at 18.7 %.
* **By climate band (aridity)**: semi-arid 17.2 %, arid 12.1 %, sub-humid 10.8 %, humid 9.0 %, very
  humid 6.9 %.
* **By weather condition of the year** (new): Hot & dry 14.4 % (lift 1.41), Dry 12.7 %, Normal 9.3 %,
  Wet 7.8 %, Hot & wet 5.1 %. Dry years 13.7 %, normal 9.5 %, wet 7.1 %.
* **Precipitation and humidity** (new): the driest precipitation-anomaly quintile has 15.7 % shocks
  against 8.1-8.3 % in the three wettest; the driest humidity quintile 15.5 % against 7.9 %. In dry years
  cereals have 16.9 % shocks against 6.7 % in wet years (`sql/06_analytics.sql` Q10); Sub-Saharan
  cereals 21.1 % against 17.5 % (Q11).
* **Temperature**: the hottest anomaly quintile has 12.5 % shocks against 9.0-10.0 % in the others.
  For Sub-Saharan cereals, years more than +1 °C above the 1961-1990 normal have 28.4 % shocks against
  18.0 %.
* **Pesticides**: 12.5 % shocks in the lowest-use tercile against 7.2 % in the highest, probably a proxy
  for low-input farming systems.
* **Persistence**: P(shock | shock last year) = 38.6 % against 6.9 %.
* Shocks became slightly less frequent over time (1990s 11.0 %, 2000s 9.8 %, 2010s 9.4 %). The worst
  year was 1992 (15.6 %).

## 3. Classification (notebook 02)

Protocol: train 1990-2007 and test 2008-2013. Forward-chaining CV inside the training years (four
two-year validation blocks). The decision threshold is chosen on the out-of-fold CV predictions
(maximum F1). No feature uses the current year's yield. Last year's outcome is known before the season;
the climate, weather and input features are annual values of the same calendar year, so this is in-season
detection (before national statistics are published), not a pre-season forecast.

### 3.1 Ablation: test ROC-AUC

A-C reproduce the original study exactly; D and E add the two weather sources on top of A and C; F adds
the weather z-scores (humidity against the previous 30 years, NASA extremes and wind against the previous
10, last year's moisture) and the series history of the 10 previous years (shock rate, volatility, trend,
trend vs baseline) to E.

| model | A. climate only | B. + crop, region, rainfall level | C. + last year's yield | D. A + weather data | E. C + weather data | F. E + weather z + series history |
|---|---|---|---|---|---|---|
| Decision Tree | 0.521 | 0.625 | 0.738 | 0.569 | 0.734 | 0.764 |
| Naive Bayes | 0.565 | 0.654 | 0.722 | 0.583 | 0.711 | 0.724 |
| k-NN | 0.541 | 0.614 | 0.738 | 0.586 | 0.736 | 0.746 |
| Bagging | 0.550 | 0.656 | 0.764 | 0.629 | 0.784 | 0.795 |
| AdaBoost | 0.551 | 0.661 | 0.765 | 0.621 | 0.777 | 0.793 |
| Random Forest | 0.553 | 0.666 | 0.776 | 0.623 | 0.782 | **0.801** |
| Gradient Boosting | 0.533 | 0.660 | 0.771 | 0.616 | 0.775 | 0.797 |

Every classifier improves from E to F.

**Why F helps (the logic gap it closes).** The label compares the yield with the mean of the previous 5
years. Whether a 15 % drop happens therefore depends on how volatile and shock-prone the series is and on
where its trend stands against that mean; with only last year's outcome (sets C and E) the models could not
tell a volatile Sahel sorghum series from a stable, rising one. The history features use only the 10 years
before the crop-year (`tests/test_pipeline.py` recomputes them from Silver). The weather z-scores fix an
inconsistency: humidity was measured against a fixed 1961-1990 normal that drifts with warming, and the NASA
extremes and wind entered only as levels, which describe where a country is rather than what the year was
like (the old rule "lowest temperature > 6.8 °C" was a tropics flag). A random forest beats plain Bagging
because it offers each split a random subset of features, so last year's deviation cannot dominate every tree.

### 3.2 Full feature set F

| model | threshold | CV ROC-AUC | Accuracy | Precision | Recall | F1 | ROC-AUC | PR-AUC |
|---|---|---|---|---|---|---|---|---|
| Decision Tree | 0.62 | 0.763 | 0.828 | 0.285 | 0.566 | 0.379 | 0.764 | 0.281 |
| Naive Bayes | 0.96 | 0.732 | 0.824 | 0.253 | 0.457 | 0.325 | 0.724 | 0.253 |
| k-NN | 0.21 | 0.782 | 0.876 | 0.356 | 0.411 | 0.382 | 0.746 | 0.347 |
| Bagging | 0.41 | 0.813 | 0.849 | 0.312 | 0.520 | 0.390 | 0.795 | 0.365 |
| AdaBoost | 0.36 | 0.803 | 0.871 | 0.342 | 0.419 | 0.377 | 0.793 | 0.344 |
| **Random Forest** (best CV) | 0.42 | **0.821** | 0.847 | 0.312 | **0.538** | 0.395 | **0.801** | 0.380 |
| Gradient Boosting | 0.22 | 0.810 | 0.870 | 0.353 | 0.482 | 0.407 | 0.797 | 0.389 |
| Rule: "shock if last year was a shock" | – | – | 0.880 | 0.360 | 0.378 | 0.369 | 0.655 | 0.194 |

Accuracy, precision, recall, F1, ROC-AUC and PR-AUC are on the test years 2008-2013. The Random Forest on
set F has the best CV ROC-AUC of all 42 model x feature-set combinations, so it is the production model
(`python -m src.mining.score`, `ml.model_run` version 3.0). In the test years it detects **212 of 394
shocks (54 %)** and raises 467 false alarms out of 3,851 normal crop-years (12.1 %). The previous
production model, Bagging on set E, detected 206 (52 %) at 12.4 % false alarms with ROC-AUC 0.784, PR-AUC
0.337 and F1 0.383: set F improves every metric, PR-AUC by 13 %.

Honest ceiling: national annual data limit this task to about 0.80 ROC-AUC under a strict time split. A
detrended label (15 % below the 10-year trend) was also tried: its PR-AUC is higher only because its base
rate is higher (13.7 %), the lift over the base rate does not improve, so the label was kept.

### 3.3 IF-THEN rules (shallow Decision Tree)

| rule | train shock rate | lift | test shock rate |
|---|---|---|---|
| last year's deviation ≤ −19.7 % AND two years ago ≤ −14.6 % AND rainfall level > 689 mm | 63.8 % | 6.1 | 61.0 % |
| last year's deviation ≤ −19.7 % AND two years ago > −14.6 % AND lowest temperature > 6.8 °C | 44.8 % | 4.3 | 40.0 % |
| −19.7 % < last year's deviation ≤ −8.6 % AND humidity anomaly ≤ −1.41 pp AND 10-year volatility > 11.9 pp | 36.0 % | 3.4 | 20.0 % |
| *weather only (set D):* humidity anomaly ≤ −3.24 pp AND highest temperature > 33.1 °C | 24.9 % | 2.4 | **15.2 %** |
| *climate only (set A):* 0.91 < temperature anomaly ≤ 1.26 °C AND pesticide intensity ≤ 4.15 | 19.5 % | 1.8 | **10.3 %** |

The weather rule (dry air in a hot year) still holds in the test years (15.2 % against a 9.3 % test base
rate). The old climate-only rule does not: warming shifts the whole anomaly distribution, so a fixed
cut-off learned in the 1990s marks many ordinary years in the 2010s.

### 3.4 Drivers and subgroups

* Permutation importance of the production model (drop in test ROC-AUC): last year's deviation 0.044,
  **10-year volatility of the series 0.029**, last year's label 0.010, humidity anomaly 0.008, crop 0.004,
  rainfall level 0.003, deviation two years ago 0.003, highest-temperature z 0.002. The random forest
  spreads the signal over correlated features, so each single drop is smaller than for Bagging (whose
  last-year deviation alone was worth 0.169).
* Test ROC-AUC by crop runs from 0.72 (wheat) to 0.86 (plantains); by region from 0.73 (Europe & Central
  Asia) to 0.81 (Latin America), Sub-Saharan Africa 0.80; South Asia's 0.98 and North America's 0.80 rest
  on 7 and 3 shocks.

### 3.5 Regression baseline (linear regression on `yield_dev_pct`, winsorised)

| features | R² | MAE (pp) | RMSE (pp) | ROC-AUC as shock score |
|---|---|---|---|---|
| A. climate only | −0.009 | 13.31 | 20.34 | 0.526 |
| B. + crop, region, rainfall | −0.005 | 13.24 | 20.29 | 0.550 |
| C. + last year's yield | 0.143 | 11.89 | 18.73 | 0.678 |
| D. A + weather data | −0.009 | 13.42 | 20.33 | 0.529 |
| E. C + weather data | 0.147 | 12.01 | 18.69 | 0.685 |
| naive (training mean) | −0.001 | 13.24 | 20.25 | 0.500 |

In set E, a year one standard deviation warmer than the previous 30 years has a yield deviation 1.8
percentage points lower, and one standard deviation of extra humidity 1.5 points higher. Thresholded at
−15 %, the regression detects only 6.1 % of shocks, so classification is the better framing.

## 4. Association rules: shock recipes (notebook 03)

Apriori and FP-growth return the same 6,158 frequent itemsets (minimum support 0.5 %, 42 items including
the weather condition). There are 294 rules with consequent SHOCK and lift > 1.

* The **strongest rules all contain `last_year=shock`** (lift 4.5-4.9, confidence 46-50 %), with low
  pesticide use, Sub-Saharan Africa, humid climate, roots & tubers, or a hot or hot-and-dry year
  (`last_year=shock AND weather=Hot & dry` → 47 %, lift 4.6).
* **Climate, weather and input recipes**: medium pesticide use + a hot & dry year → 22.2 % shocks (lift
  2.18); semi-arid + low pesticide use → 20-22 % (2.0-2.2); anomaly above +1 °C + a hot & dry year →
  20.4 % (2.0); sub-humid + a hot & dry year → 17.2 % (1.68); low pesticide use + a dry year → 15.8 %
  (1.55); arid + low pesticide use → 17.8 % (1.75).
* **The recipe differs by crop**: cereals respond to aridity with low inputs (lift 2.9) and to hot & dry
  years in semi-arid climates (2.5); oilseeds to heat above +1 °C (1.7-2.1); roots & tubers to hot & dry
  years with medium inputs (2.3), a recipe the static rainfall could not show.
* **The recipe differs by region**: Europe & Central Asia, hot & dry years (lift 2.0-2.6); Sub-Saharan
  Africa, hot & dry years with high pesticide use, or sub-humid with a jump in pesticide use (2.1-2.3); the Middle East & North Africa,
  semi-arid (1.9); Latin America, pesticide cuts (2.1); East Asia & Pacific, no recipe (1.06).

## 5. Answer to the research questions

1. **Can a yield shock be detected early, in the season it happens, from rainfall, temperature and pesticide intensity?**
   Not from the three original national annual features alone: test ROC-AUC 0.52-0.57. The new weather
   data (ERA5 precipitation and humidity, NASA temperature extremes and wind) makes the season's weather
   measurable and raises that to 0.57-0.63. With crop, region, aridity, last year's yield outcome and
   each series' own 10-year history (shock rate, volatility, trend), a random forest ranks risk usefully
   (ROC-AUC 0.80, PR-AUC 0.38 against a 9 % base rate) and catches 54 % of shocks at a 12 % false-alarm
   rate. Most of the skill comes from persistence and structural vulnerability (how volatile and
   shock-prone the series is); the season's weather adds a modest, consistent gain, mainly through dryness.
2. **Which combinations of climate stress produce shocks?** Dry years, above all dry and hot years: the
   driest fifth of years has twice the shock rate of the wettest (15.7 % vs 8.3 %), "Hot & dry" years have
   14.4 %, and low humidity with a high maximum temperature is the one weather-only rule that holds in the
   test years. Aridity combined with low input use remains the most consistent structural recipe (lift ~2).
3. **Do the patterns differ by crop and region?** Yes. Shock rates range from 5 % (yams) to 18 %
   (sorghum) and from 2.6 % (South Asia) to 14.5 % (Sub-Saharan Africa). Dry years hit cereals and oilseeds
   (17 % shocks) far more than roots & tubers (9 %), and the best recipe changes by crop group and by
   region (section 4).

## 6. Comparison with recent studies

| study | data and task | reported result | relation to AgriPulse |
|---|---|---|---|
| Gupta et al., *Innovations in Agricultural Forecasting: A Multivariate Regression Study on Global Crop Yield Prediction*, arXiv:2312.02254 (2023, v2 2024) | FAO yields + World Bank climate data, 196 countries; regression of the yield *level* (six models) | Random Forest R² = 0.94 | Predicting the level is easy because levels differ by crop and country (5th-95th percentile 7,001-229,245 hg/ha in our data). Our target is the deviation from each series' own baseline, where linear R² is 0.15. The abstract does not state the split; a random split would let future years inform the past. |
| Anderson et al., *Preseason maize and wheat yield forecasts for early warning of crop failure*, Nature Communications 15 (2024), doi:10.1038/s41467-024-51555-8 | gridded, sub-national climate forecasts | skilful up to a year ahead for 15 % (maize) and 30 % (wheat) of harvested areas | Even with gridded seasonal data, skill is limited to part of the cropland. This supports our finding that national annual means carry only a modest shock signal. |
| Hobbs & Anttila-Hughes, *Scalable Country-Level Crop Yield Modeling for Food Security and Risk Mitigation*, NeurIPS 2025 Workshop on Tackling Climate Change with ML | country-level models from coarse data (LSMS-ISA countries) | proposal stage, no metrics reported | Same motivation (country-scale early warning from coarse data). |

> **To do before submission:** these three references were checked against their abstract pages only.
> Read the full papers before quoting them, and add more 2024-2026 studies from Scopus or Google Scholar
> (search terms: "crop yield anomaly", "crop failure early warning", "yield shock machine learning").

## 7. Limitations

* National annual averages hide growing-season and sub-national extremes. ERA5 country averages are
  area-weighted over the whole country, not over its cropland, and the annual mean mixes the growing
  season with the rest of the year.
* NASA POWER values (max/min temperature, wind) describe one point per country, the capital city. For
  large countries they describe one region only.
* The climate and weather features are calendar-year values, which for some crops include months after
  the harvest. The models detect a shock in the season it happens; a true early warning would need
  growing-season (monthly) or forecast weather, which ERA5 and NASA POWER both provide monthly.
* The weather condition is derived (|z| ≥ 1 against the previous 30 years); neither source reports an
  observed condition.
* The Kaggle rainfall deviation is empty (section 1); it is kept only for comparability with the original
  feature sets.
* Pesticide use is a country total in tonnes. Without cropland area it measures the scale of input use,
  not the rate per hectare.
* The temperature file's provenance should be verified (station-like records back to 1743); ERA5
  temperature, which agrees with it year by year, can replace it in a follow-up.
* Food-insecure countries without pesticide or Kaggle temperature data are missing from Gold.
* The label is relative to a moving 5-year baseline, so last year's yield enters both the feature
  `prev_yield_dev_pct` and this year's baseline. The history features therefore partly capture how the
  label is built (a bumper year raises next year's baseline, for example), not only real persistence.
