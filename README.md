# Car Recovery — OSRM Routing Service

Self-hosted [OSRM](http://project-osrm.org/) instance used by
[car-recovery-backend](../car-recovery-backend) to compute driving ETAs for the live
location-sharing feature. Free/self-hosted by design — no metered third-party routing API
and no monthly bill beyond whatever this costs to host, which is $0 on Render's free tier at
the current scope.

## Coverage area

Not global, not even all of the UK — scoped to the business's actual daily coverage area, so
the preprocessed map data stays small enough to build and run on a free-tier host:

Huyton, Liverpool, Knowsley, St Helens, Prescot, Whiston, Kirkby, Bootle, Crosby, Ormskirk,
Maghull, Southport, Warrington, Widnes, Runcorn, Frodsham, Ellesmere Port, Chester,
Birkenhead, Wallasey, Stretford, Wigan, Skelmersdale, and all towns within 30 miles.

Implemented as a ~40-mile-radius bounding box centered on Huyton
(`-3.85,52.80,-1.85,54.00` in `left,bottom,right,top` lon/lat), cropped out of Geofabrik's
Great Britain extract at Docker build time (Geofabrik no longer publishes separate
England/Scotland/Wales files, only the combined GB extract — hence downloading the larger
~2.1GB file and cropping down, rather than starting from a smaller pre-split one). See the
comment block at the top of the `Dockerfile` for the full reasoning.

**Outside this area**, routing requests fail (no route found) and the backend's ETA
computation degrades gracefully — `eta_minutes` is simply omitted from that customer's
location updates. Live location tracking itself has no dependency on this service at all.

## How it works

Three-stage Docker build:
1. Download the Great Britain `.osm.pbf` extract (~2.1GB), crop it to the bounding box above
   (`osmium-tool`) — only the small cropped result carries into the next stage.
2. Run OSRM's `osrm-extract` → `osrm-partition` → `osrm-customize` against the cropped file
   (car profile, MLD algorithm) — all at **build time**, so the running container only ever
   has to serve, not preprocess.
3. Runtime image runs `osrm-routed --algorithm mld --mmap=1` on port 5000. `--mmap` memory-maps
   the preprocessed graph files instead of `osrm-routed`'s default of loading them fully into
   resident RAM — the OS pages in only what a given query touches. This is the main lever for
   keeping RAM usage down on a memory-constrained host (e.g. a DigitalOcean droplet sized for
   cost, not a Render free-tier instance); MLD vs. CH only affects the *preprocessed* data
   size, not whether `osrm-routed` loads it fully into RAM by default. Trade-off is a bit more
   latency on cold lookups, which is fine here since ETA is recomputed at most once per 15s per
   session, never on the hot path.

## API

Once running, the backend calls:
```
GET /route/v1/driving/{fromLng},{fromLat};{toLng},{toLat}?overview=full&geometries=geojson
```
and reads `routes[0].duration` (seconds) and `routes[0].geometry.coordinates` (the full path,
as `[lng, lat]` pairs per GeoJSON — the backend swaps these to `[lat, lng]` before relaying to
clients) from the response. Both ETA and the route line are pushed to drivers and customers
alike. See `car-recovery-backend`'s `internal/eta` package for the client.

## Deploying

Render Web Service, Docker runtime, pointed at this repo. No environment variables needed.
Once deployed, set `OSRM_BASE_URL` on the **backend's** Render service to this service's
public URL and redeploy the backend.

## Local testing

```
docker build -t car-recovery-osrm .
docker run -p 5000:5000 car-recovery-osrm
curl "http://localhost:5000/route/v1/driving/-2.8438,53.4083;-2.9916,53.4084?overview=false"
```
(second coordinate pair above is roughly Liverpool city centre, for a quick sanity check).

## Updating the coverage area

If the business's daily coverage area changes, update the bounding box in the `Dockerfile`'s
`osmium extract --bbox` line and redeploy - no other code changes needed.
