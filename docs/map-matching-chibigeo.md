# Map matching through ChibiGeo

The `feat/map-matching` branch supports two explicit providers. `atlas` remains
the default and uses the existing `ATLAS_URL` private-service contract.
`chibigeo` uses the fixed HTTPS origin `https://app.chibigeo.com` and the public
`POST /v1/map-match` endpoint. ChibiGeo passes requests to its Valhalla backend.
No deployment or push is implied by local configuration.

## Configure

On self-hosted Dawarich, in Instance settings → Map matching, choose **ChibiGeo**, save its API key, and
enable matching. An Atlas URL is unnecessary for this provider and is ignored.
The key field stays empty on subsequent page loads; leave it blank to keep a
saved key, or use its explicit clear checkbox. Stored keys use InstanceSetting's
encrypted column. Production must have the normal encryption keys configured.

Environment configuration is also supported:

```dotenv
MAP_MATCHING_PROVIDER=chibigeo
MAP_MATCHING_API_KEY=your-chibigeo-api-key
MAP_MATCHING_ENABLED=true
MAP_MATCHING_CONCURRENCY=2
```

**Dawarich Cloud uses environment variables only.** Geocoding and map matching
settings, links and connection-test actions are unavailable in the UI, including
for administrators. Direct requests to those admin actions are denied. Saved
Instance settings and legacy per-user geocoding settings are ignored in Cloud;
missing or blank variables use the normal defaults. The settings backfill skips
Cloud and does not copy environment values or old user settings into the database.
Existing rows are retained, not deleted. The same rule covers geocoding hosts,
keys, language, HTTPS and request limits, plus `STORE_GEODATA`.

Do not commit an actual key. Environment values pin the corresponding UI
settings; remove those values to edit settings in the UI. Compose passes the
provider through as blank by default so the registry's `atlas` default remains
editable, and a blank key does not override a saved encrypted key.

To use a private Atlas instead, choose `atlas`, configure `ATLAS_URL`, and leave
the ChibiGeo key unused. Existing private endpoints, including Docker/LAN URLs,
continue to work without ChibiGeo authentication.

## Track controls

An accepted Track has a **Route on map** selector in its timeline card:
**Recorded**, **Along roads**, and **Compare**. Compare shows a dashed gray
Recorded line and a solid Along roads line in the Track's map color, with a
visible legend. Accepted matches use a thin static stroke instead of the ordinary
animated selection. Recorded comparison dashes sit above that stroke and its
narrow outline, so small differences remain visible. Ordinary unmatched tracks
keep their selection animation. Partial matches keep a visible note that some sections use GPS.
Pending matches do not offer these controls yet.

A switch shows loading feedback and selects the new mode only after its geometry
has been displayed. Failures keep the previous view and offer a retry. Reopening
a loaded card restores its selected view; reloading the page starts with Along
roads. Mobile buttons have a minimum 44-pixel height.

These controls display an existing result. They neither change recorded data nor
start another matching request. Cloud customers can use these display controls;
provider configuration remains environment-only in Cloud.

## Test connection

The public `/v1/health` endpoint is only liveness, so it is insufficient to claim
matching readiness. ChibiGeo's **Test connection** submits a fixed two-point
Berlin pedestrian sample to the actual authenticated matching endpoint, checks
nonempty valid geometry and matched observations, and reads the public upstream
version. A successful test consumes **one matching request**. Its POST form is
separate from the settings PATCH form, so testing does not save edited settings.

The main matching pipeline also reads `/v1/version`; this version identifies the
upstream Atlas release, not the Dawarich or ChibiGeo application release.

## Processing and failures

The existing enqueuer, `Tracks::MapMatchJob`, mode mapping, quality policy and
Original/Matched/Compare interface work with either provider. ChibiGeo is selected
only on the server. Requests preserve original timestamps and accuracy where
present, use `geojson`/`map_snap`, and do not request narrative directions.

A successful API call consumes one quota unit **per eligible portion**, not
necessarily one per entire mixed-mode Track. Multiple geometry parts in a single
response are preserved and do not cause additional API calls. Retries retain
the existing whole-Track behavior: if a later portion fails, an earlier successful
portion can be requested again and consumes another quota unit. The current
10,000-point per-portion limit remains; oversized portions fall back rather than
being silently truncated or resampled. This change adds no backfill or new
point/geometry schema.

- `429` capacity/rate failures retain delay-seconds or HTTP-date `Retry-After`.
- Gateway `500/502/503/504` failures are retryable; provided `Retry-After` is
  honored. Other retryable errors keep the existing polynomial wait.
- Retries stop after five failed executions and publish a sanitized failure.
- `401/403` are terminal authentication failures. A `429 limit_exceeded`
  account-quota response is terminal, distinct from temporary matching capacity.
- Recorded points, Original Path, track statistics and editor revision stay
  canonical. Provider diagnostics identify `chibigeo` and the upstream version;
  neither credentials nor full response/request payloads are retained there.

The API key is sent only in `X-Api-Key` to the fixed ChibiGeo HTTPS origin, never
in a query, body, public map, browser request or `ATLAS_URL`. The client pins a
validated public DNS answer, retains hostname/TLS certificate verification, rejects
private answers even on self-hosted Dawarich, and does not follow redirects.
Private-Atlas URL handling retains its separate existing rules.

## Local recorded-track verification — 2026-10-28

On the isolated local preview at `http://127.0.0.1:13098`, a published GPSBabel
recording was loaded with its original 5,109 coordinates/timestamps and a cycling
segment, then processed asynchronously through the normal enqueuer and Sidekiq
matching queue. No HTTP mocks, seeded matched geometry, timestamp shifting or
resampling were used for this recorded-track check.

Source: GPSBabel commit `6cdf816c2bf67ff0f1a6b7940b1be11e1cada6fe`,
`reference/track/gtrnctr_power.gpx`, SHA256
`5255968a72062d676525c34990c68356ed0ffae00c9afe65877111cac919d390`.

- Status `matched`, provider `chibigeo`, upstream `0.6.1` / `64c1a63`.
- 2,888 matched + 2,220 interpolated = **5,108 / 5,109 (99.98%)**; one unmatched.
- Two response geometry parts preserved in a MultiLineString with 1,040 vertices.
- Original geometry length 39.695 km; matched geometry length 39.615 km, both
  measured through PostGIS geography. These differ slightly from spherical or
  provider summary lengths.
- Original Path hash and complete input fingerprint unchanged; `lock_version`
  and `updated_at` unchanged. These are retained/displayed alternatives, not
  changes to recorded history.
- Browser connection test returned ready; the actual recorded Track displayed
  Matched to roads and the real Compare control was exercised.

Live map: `/map/v2?date=2010-05-28&panel=timeline`, Track #2 in this isolated DB.
The 2010 date is the recording's original date. The earlier Berlin UI preview on
2026-10-28 remains a separate cached demonstration fixture.

Aggregate report and screenshots: `/tmp/dawarich-chibigeo-integration-20261028/`.
Raw GPX/request data and credentials stay outside the repository and AFFiNE.
Local preview services are left running for owner inspection; isolated regression
test services are removed when verification finishes.

Final local validation: 471 targeted RSpec examples passed, plus 269 Swagger
**dry-run** examples; 749 JavaScript tests passed; RuboCop checked all 18 changed
Ruby files without offenses; Compose configuration and `git diff --check` passed.
The full repository Rails suite was not run. The live browser checks exercised
connection testing and the actual recorded Track's Compare control, not a full
browser regression suite.
