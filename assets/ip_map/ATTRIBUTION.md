# Offline IP map data

IP geolocation comes from the [DB-IP City Lite November 2026 database](https://db-ip.com/db/download/ip-to-city-lite), available under [Creative Commons Attribution 4.0 International](https://creativecommons.org/licenses/by/4.0/). Raah retains the country code alongside each city estimate, removes unused fields, omits records without a city, rounds coordinates to hundredths of a degree, and packages the ranges into a local lookup table. Coordinates approximate public IP locations.

Land, boundaries, water, roads, and place names come from [Natural Earth 5.1.2 at 1:10m](https://github.com/nvkelso/natural-earth-vector/tree/v5.1.2/geojson), which is [public domain](https://www.naturalearthdata.com/about/terms-of-use/). Geometries are simplified, clipped, rounded, and compressed for local rendering. A coarser overview provides geographic context during transitions.

Run `python3 scripts/build_ip_map_assets.py INPUT_DIRECTORY assets/ip_map` with Shapely 2.x installed in the Python environment to rebuild the assets. The input directory needs the DB-IP CSV gzip file named `dbip.csv.gz` and the six Natural Earth GeoJSON files named in the generator. The pinned DB-IP source archive is available below.

- [dbip-city-lite-2026-11.csv.gz](https://download.db-ip.com/free/dbip-city-lite-2026-11.csv.gz) (SHA-256 `f796ba4f3e999259080cc90fb695633bc22c524b1e72e804c96029a79dc1f637`)
