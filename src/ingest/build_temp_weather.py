"""Merge the Kaggle temperature file with the weather downloads into data/raw/temp.csv.

Bronze has four tables, one per file in data/raw. The temperature table carries the
weather of the same country and year (humidity, wind speed, precipitation, ...), so
its file is built here from three downloads kept unchanged in data/source:

    data/source/temp.csv                Kaggle (patelris), unchanged: one row per city record x year
    data/source/climate_era5.csv        World Bank CCKP, ERA5 country averages, 1950-2022
    data/source/weather_nasa_power.csv  NASA POWER at the capital city, 1981-2016

Only year, country and avg_temp come from Kaggle; the humidity, wind, precipitation and
max/min temperature columns come from the two public APIs (src/ingest/fetch_weather.py), and
weather_condition is calculated (no source reports one).

Nothing is cleaned or rounded: every downloaded value is copied as text. Rows:

    record_type = temperature   every row of temp.csv, in its original order, with the
                                weather of its country-year repeated on each city record
    record_type = weather       country-years that only the weather sources have
                                (e.g. 2014-2022, or ISO3 codes outside the reference)

temp.csv names countries, the weather sources use ISO3 codes, so the two are matched
through data/reference. Typing, ranges and rejects are Silver's job. Silver also calculates
the weather condition again from the numbers, and the check weather_condition_matches_rule
proves that the label in the file, in Silver and in Gold is the same.

Run from the project root:
    python -m src.ingest.build_temp_weather
"""

from __future__ import annotations

import pandas as pd

from src import config as cfg
from src.ingest import pipeline

OUTPUT_FILE = cfg.SOURCE_DIR / "temp.csv"
COLUMNS = ["year", "country", "avg_temp", "humidity_pct", "wind_speed_ms", "weather_condition",
           "wind_speed_max_ms", "precip_mm", "era5_temp_c", "temp_max_c", "temp_min_c", "iso3",
           "capital_city", "latitude", "longitude", "record_type"]


def _read(path) -> pd.DataFrame:
    return pd.read_csv(path, dtype=str, keep_default_na=False, encoding="utf-8")


def _wide(long: pd.DataFrame, item: str, names: dict[str, str]) -> pd.DataFrame:
    """One row per iso3 x year; pivot() raises if a country-year has a value twice."""
    unknown = set(long[item]) - set(names)
    if unknown:
        raise ValueError(f"unknown {item}: {sorted(unknown)}")
    wide = long.pivot(index=["iso3", "year"], columns=item, values="value")
    return wide.rename(columns=names).rename_axis(columns=None).reset_index()


def _condition(weather: pd.DataFrame) -> pd.Series:
    """The label Silver derives: the year against the previous 30 years (pipeline.weather_condition)."""
    typed = weather[["iso3", "year"]].rename(columns={"iso3": "country_name"})
    typed["year"] = typed.year.astype(int)
    for col in cfg.CLIMATE_VARIABLES.values():
        typed[col] = pd.to_numeric(weather[col], errors="coerce")
    return pipeline.add_weather_condition(typed).weather_condition


def build() -> pd.DataFrame:
    temp = _read(cfg.DOWNLOAD_DIR / "temp.csv")
    climate = _read(cfg.DOWNLOAD_DIR / "climate_era5.csv")
    power = _read(cfg.DOWNLOAD_DIR / "weather_nasa_power.csv")
    country = _read(cfg.REFERENCE_DIR / "country_reference.csv")
    alias = _read(cfg.REFERENCE_DIR / "country_aliases.csv")

    climate["year"] = climate.period.str[:4]      # the API labels annual values '1990-07'
    climate = _wide(climate, "variable", cfg.CLIMATE_VARIABLES)
    place = power[["iso3", "year", "capital_city", "latitude", "longitude"]].drop_duplicates()
    power = place.merge(_wide(power, "parameter", cfg.POWER_PARAMETERS), on=["iso3", "year"],
                        validate="one_to_one")
    weather = climate.merge(power, on=["iso3", "year"], how="outer", validate="one_to_one")

    weather["weather_condition"] = _condition(weather)

    to_name = dict(zip(alias.iloc[:, 0].str.strip(), alias.iloc[:, 1].str.strip()))
    name_to_iso3 = dict(zip(country.iloc[:, 0].str.strip(), country.iloc[:, 1].str.strip().str.upper()))
    names = temp.country.str.strip()
    temp["iso3"] = names.map(to_name).fillna(names).map(name_to_iso3)

    records = temp.merge(weather, on=["iso3", "year"], how="left", validate="many_to_one")
    records["record_type"] = "temperature"

    used = pd.MultiIndex.from_frame(temp[["iso3", "year"]].dropna())
    only = weather[~pd.MultiIndex.from_frame(weather[["iso3", "year"]]).isin(used)].copy()
    only["country"] = only.iso3.map({v: k for k, v in name_to_iso3.items()})
    only["record_type"] = "weather"
    only = only.sort_values(["iso3", "year"])

    out = pd.concat([records, only], ignore_index=True)
    return out.reindex(columns=COLUMNS).fillna("")


def main() -> int:
    out = build()
    out.to_csv(OUTPUT_FILE, index=False, encoding="utf-8", lineterminator="\n")
    counts = out.record_type.value_counts()
    print(f"{OUTPUT_FILE.name}: {len(out):,} rows ({counts['temperature']:,} temperature records, "
          f"{counts['weather']:,} weather-only country-years)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
