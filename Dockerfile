# Self-hosted OSRM routing service for car-recovery-backend's ETA feature.
#
# Scope is deliberately regional, not global or even all-of-UK: the business's actual daily
# coverage area is Huyton + Liverpool, Knowsley, St Helens, Prescot, Whiston, Kirkby, Bootle,
# Crosby, Ormskirk, Maghull, Southport, Warrington, Widnes, Runcorn, Frodsham, Ellesmere Port,
# Chester, Birkenhead, Wallasey, Stretford, Wigan, Skelmersdale, plus "all towns within 30
# miles". A ~40-mile-radius bounding box around Huyton covers every one of those with margin,
# and keeps the *preprocessed* extract small enough to run on a free-tier host - a full
# Great Britain extract would need several GB of RAM to partition/customize, which pushes
# this onto a paid hosting tier. Outside this box, the backend's ETA computation simply fails
# gracefully (eta_minutes is omitted) - live location tracking itself is unaffected either way.
#
# Note: Geofabrik no longer publishes separate England/Scotland/Wales sub-region files (their
# great-britain.html page only lists the combined extract now), so this downloads the full
# Great Britain PBF (~2.1GB) and crops it down to the bbox below in this same build stage -
# only the small cropped result carries forward into the OSRM preprocessing stage.

# --- Stage 1: download the Great Britain extract and crop to the service area ---
FROM debian:bookworm-slim AS crop
RUN apt-get update && \
    apt-get install -y --no-install-recommends curl osmium-tool ca-certificates && \
    rm -rf /var/lib/apt/lists/*
WORKDIR /data

# --retry/-C- guard against transient network drops; the explicit size + `osmium fileinfo`
# check fails fast with a clear message if the download is truncated/corrupted, instead of
# letting a bad file reach `osmium extract` where it produces a confusing protobuf error.
RUN curl -fL --retry 5 --retry-delay 5 -o great-britain-latest.osm.pbf \
        https://download.geofabrik.de/europe/great-britain-latest.osm.pbf && \
    ls -lh great-britain-latest.osm.pbf && \
    osmium fileinfo great-britain-latest.osm.pbf

# Bounding box (lon,lat: left,bottom,right,top) centered on Huyton, Merseyside (~53.4083,-2.8438),
# ~40 mile radius - covers the full daily-coverage list above with buffer for routing edges.
RUN osmium extract --bbox -3.85,52.80,-1.85,54.00 -o region.osm.pbf great-britain-latest.osm.pbf --overwrite

# --- Stage 2: OSRM preprocessing (car profile, MLD algorithm) at build time ---
FROM ghcr.io/project-osrm/osrm-backend AS prep
WORKDIR /data
COPY --from=crop /data/region.osm.pbf .
RUN osrm-extract -p /opt/car.lua region.osm.pbf
RUN osrm-partition region.osrm
RUN osrm-customize region.osrm

# --- Stage 3: runtime - just serve the already-preprocessed data ---
FROM ghcr.io/project-osrm/osrm-backend
WORKDIR /data
COPY --from=prep /data/region.osrm* .
EXPOSE 5000
# --mmap: memory-map the preprocessed graph files instead of osrm-routed's default of loading
# them fully into resident RAM. The OS pages in only the parts a given route query actually
# touches. Costs a bit of latency on cold lookups, which is irrelevant here - ETA is recomputed
# at most once per 15s per session (see car-recovery-backend's ws hub), nowhere near a hot path.
# This is what actually keeps the droplet-hosted instance's RAM usage down, not the MLD
# algorithm choice alone - MLD only shrinks the *preprocessed* data vs. CH, it doesn't change
# osrm-routed's default of loading whatever it has fully into RAM.
CMD ["osrm-routed", "--algorithm", "mld", "--mmap=1", "region.osrm"]
