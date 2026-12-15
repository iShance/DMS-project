"""Shared constants for the AgriPulse pipeline and mining notebooks.

Every value here has a twin in the SQL scripts (sql/02_silver.sql and
sql/03_gold.sql). Change both together, otherwise the SQL Gold layer
and the pandas Gold layer stop matching.
"""

from pathlib import Path

PROJECT_ROOT = Path(__file__).resolve().parents[1]
DATA_DIR = PROJECT_ROOT / "data"
SOURCE_DIR = DATA_DIR / "raw"            # the four source files Bronze loads
DOWNLOAD_DIR = DATA_DIR / "source"      # downloads merged into raw/temp.csv
REFERENCE_DIR = DATA_DIR / "reference"  # seed tables written for the project
GOLD_DIR = DATA_DIR / "exports"         # Gold layer exported by src.ingest.pipeline
FIGURES_DIR = PROJECT_ROOT / "reports" / "figures"

# Gold fact window: the years where the four sources overlap
# (temperature ends in 2013, pesticides start in 1990).
ANALYSIS_START_YEAR = 1990
ANALYSIS_END_YEAR = 2013

# Yield shock label: yield at least SHOCK_THRESHOLD_PCT below the mean of the
# previous BASELINE_YEARS years of the same country and crop.
BASELINE_YEARS = 5
MIN_BASELINE_YEARS = 3
SHOCK_THRESHOLD_PCT = -15.0

# Temperature anomaly is measured against the WMO 1961-1990 climate normal.
TEMP_NORMAL_START = 1961
TEMP_NORMAL_END = 1990

# Rainfall grid built in Silver (missing years are imputed with the country mean).
RAINFALL_START_YEAR = 1985
RAINFALL_END_YEAR = 2017

# FAO area code of the "China" aggregate (mainland + Hong Kong + Macao + Taiwan),
# dropped so that China is not counted twice.
FAO_CHINA_AGGREGATE_CODE = 351

CROP_GROUPS = {
    "Maize": "Cereals",
    "Wheat": "Cereals",
    "Rice, paddy": "Cereals",
    "Sorghum": "Cereals",
    "Potatoes": "Roots & Tubers",
    "Sweet potatoes": "Roots & Tubers",
    "Cassava": "Roots & Tubers",
    "Yams": "Roots & Tubers",
    "Soybeans": "Oilseeds",
    "Plantains and others": "Starchy Fruits",
}

# Climate bands: (label, lower bound inclusive, upper bound exclusive).
TEMP_BANDS = [
    ("Cold", -100.0, 10.0),
    ("Temperate", 10.0, 20.0),
    ("Warm", 20.0, 25.0),
    ("Hot", 25.0, 100.0),
]
RAIN_BANDS = [
    ("Arid", 0.0, 250.0),
    ("Semi-arid", 250.0, 500.0),
    ("Sub-humid", 500.0, 1000.0),
    ("Humid", 1000.0, 2000.0),
    ("Very humid", 2000.0, 100000.0),
]

# Weather downloads (data/source/climate_era5.csv and data/source/weather_nasa_power.csv,
# by src.ingest.fetch_weather), merged into data/raw/temp.csv by
# src.ingest.build_temp_weather. Source variable -> column.
CLIMATE_VARIABLES = {"tas": "era5_temp_c", "hurs": "humidity_pct", "pr": "precip_mm"}
POWER_PARAMETERS = {"T2M_MAX": "temp_max_c", "T2M_MIN": "temp_min_c",
                    "WS2M": "wind_speed_ms", "WS2M_MAX": "wind_speed_max_ms"}
# Accepted range of each weather column; anything else (e.g. the NASA fill value -999) is
# not kept in Silver.
WEATHER_RANGES = {
    "humidity_pct": (0, 100),
    "wind_speed_ms": (0, float("inf")),
    "wind_speed_max_ms": (0, float("inf")),
    "precip_mm": (0, float("inf")),
    "era5_temp_c": (-60, 60),
    "temp_max_c": (-90, 60),
    "temp_min_c": (-90, 60),
}

# ERA5 anomalies use the same fixed 1961-1990 normal as the temperature anomaly.
# The z-scores (and so the weather condition) use a moving normal instead: the
# mean and standard deviation of the previous MOVING_NORMAL_YEARS years, which
# keeps the warming trend out of the label.
MOVING_NORMAL_YEARS = 30

# Weather condition: a year is Hot/Cool (temperature) or Dry/Wet (precipitation)
# when its z-score is at least this many standard deviations.
WEATHER_Z_THRESHOLD = 1.0
TEMP_STATES = [("Cool", "temperature z <= -1 vs the previous 30 years"),
               ("Normal", "-1 < temperature z < +1"),
               ("Hot", "temperature z >= +1 vs the previous 30 years")]
MOISTURE_STATES = [("Dry", "precipitation z <= -1 vs the previous 30 years"),
                   ("Normal", "-1 < precipitation z < +1"),
                   ("Wet", "precipitation z >= +1 vs the previous 30 years")]

# Series history features (gold.load_gold step 2): the HISTORY_YEARS calendar years before the
# crop-year, used only when at least MIN_HISTORY_YEARS of them have a value. They describe how
# volatile, shock-prone and trending a country-crop series has been, all known before the season.
HISTORY_YEARS = 10
MIN_HISTORY_YEARS = 5

# NASA POWER z-scores (max/min temperature, wind speed) use the previous NASA_NORMAL_YEARS years,
# because the NASA series start in 1981; ERA5 humidity uses MOVING_NORMAL_YEARS like temperature
# and precipitation.
NASA_NORMAL_YEARS = 10

# Computed z-scores, trends and spreads with |value| < ZERO_SNAP are stored as exactly 0 (in SQL
# and pandas). A flat window gives a true 0 that the two engines otherwise round differently
# (0 vs 1e-14); tree models read features as float32 and would treat those as distinct values.
ZERO_SNAP = 1e-6

# Time-ordered evaluation split used by the notebooks.
TRAIN_END_YEAR = 2007  # train 1990-2007, test 2008-2013
RANDOM_STATE = 42
