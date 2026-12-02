"""Download the two weather sources into data/source/ (run once; the files are committed).

    data/source/climate_era5.csv     World Bank Climate Change Knowledge Portal (CCKP):
                                     ERA5 reanalysis, annual country averages (area-weighted
                                     over the country), 1950-2022:
                                       tas  mean air temperature (deg C)
                                       hurs relative humidity (%)
                                       pr   precipitation (mm per year)
    data/source/weather_nasa_power.csv  NASA POWER (MERRA-2 reanalysis), annual values at the
                                     capital city of each country in the project's country
                                     reference, 1981-2016:
                                       T2M_MAX   highest air temperature of the year (deg C)
                                       T2M_MIN   lowest air temperature of the year (deg C)
                                       WS2M      mean wind speed at 2 m (m/s)
                                       WS2M_MAX  highest wind speed of the year at 2 m (m/s)
                                     Capital coordinates come from the World Bank country API.

Both files are long tables keyed by ISO3 code, written exactly as the APIs return the
values (UTF-8, LF line ends). src.ingest.build_temp_weather then merges them with the
temperature file into data/raw/temp.csv; typing and cleaning happen in Silver.

Run from the project root (needs internet):
    python -m src.ingest.fetch_weather
    python -m src.ingest.build_temp_weather
"""

from __future__ import annotations

import json
import time
import urllib.request

import pandas as pd

from src import config as cfg

USER_AGENT = "AgriPulse-course-project/1.0"

CCKP_URL = ("https://cckpapi.worldbank.org/cckp/v1/era5-x0.25_timeseries_{var}_timeseries_annual_"
            "1950-2022_mean_historical_era5_x0.25_mean/all_countries?_format=json")
CCKP_VARIABLES = ["tas", "hurs", "pr"]

WB_COUNTRY_URL = "https://api.worldbank.org/v2/country?format=json&per_page=400"

POWER_URL = ("https://power.larc.nasa.gov/api/temporal/monthly/point?parameters={params}"
             "&community=AG&longitude={lon}&latitude={lat}&start={start}&end={end}&format=JSON")
POWER_PARAMETERS = ["T2M_MAX", "T2M_MIN", "WS2M", "WS2M_MAX"]
POWER_START, POWER_END = 1981, 2016  # MERRA-2 starts in 1981

CLIMATE_FILE = cfg.DOWNLOAD_DIR / "climate_era5.csv"
WEATHER_FILE = cfg.DOWNLOAD_DIR / "weather_nasa_power.csv"


def _get_json(url: str, retries: int = 4, timeout: int = 120):
    for attempt in range(1, retries + 1):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception:  # network hiccup or rate limit: back off and retry
            if attempt == retries:
                raise
            time.sleep(5 * attempt)


def fetch_cckp(variables: list[str] = CCKP_VARIABLES) -> pd.DataFrame:
    """iso3, variable, period, value: one row per country x variable x year, as returned."""
    rows = []
    for var in variables:
        data = _get_json(CCKP_URL.format(var=var))["data"]
        for iso3, series in data.items():
            for period, value in series.items():
                rows.append((iso3, var, period, value))
    df = pd.DataFrame(rows, columns=["iso3", "variable", "period", "value"])
    return df.sort_values(["iso3", "variable", "period"]).reset_index(drop=True)


def fetch_capitals() -> pd.DataFrame:
    """iso3, capital_city, latitude, longitude for the countries in the project's reference."""
    data = _get_json(WB_COUNTRY_URL)[1]
    wb = pd.DataFrame([{"iso3": c["id"], "capital_city": c["capitalCity"],
                        "latitude": c["latitude"], "longitude": c["longitude"]}
                       for c in data if c["capitalCity"] and c["latitude"]])
    ref = pd.read_csv(cfg.REFERENCE_DIR / "country_reference.csv", encoding="utf-8")
    return wb[wb.iso3.isin(ref.iso3)].sort_values("iso3").reset_index(drop=True)


def fetch_nasa_power(capitals: pd.DataFrame) -> pd.DataFrame:
    """Annual values (POWER month 13) at each capital, one row per country x parameter x year."""
    rows = []
    for i, c in enumerate(capitals.itertuples(), start=1):
        url = POWER_URL.format(params=",".join(POWER_PARAMETERS), lat=c.latitude, lon=c.longitude,
                               start=POWER_START, end=POWER_END)
        params = _get_json(url)["properties"]["parameter"]
        for name in POWER_PARAMETERS:
            for period, value in params[name].items():
                if period.endswith("13"):  # YYYY13 = the annual value
                    rows.append((c.iso3, c.capital_city, c.latitude, c.longitude, name,
                                 int(period[:4]), value))
        if i % 25 == 0:
            print(f"  NASA POWER: {i}/{len(capitals)} capitals")
        time.sleep(0.5)  # be polite to the public API
    cols = ["iso3", "capital_city", "latitude", "longitude", "parameter", "year", "value"]
    return pd.DataFrame(rows, columns=cols).sort_values(["iso3", "parameter", "year"]).reset_index(drop=True)


def main() -> int:
    climate = fetch_cckp()
    climate.to_csv(CLIMATE_FILE, index=False, encoding="utf-8", lineterminator="\n")
    print(f"{CLIMATE_FILE.name}: {len(climate):,} rows, {climate.iso3.nunique()} countries")

    capitals = fetch_capitals()
    weather = fetch_nasa_power(capitals)
    weather.to_csv(WEATHER_FILE, index=False, encoding="utf-8", lineterminator="\n")
    print(f"{WEATHER_FILE.name}: {len(weather):,} rows, {weather.iso3.nunique()} countries")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
