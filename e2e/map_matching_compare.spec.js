import { expect, test } from "@playwright/test"

const TRACK_ID = 900002
const original = {
  type: "LineString",
  coordinates: [
    [13.4, 52.5],
    [13.41, 52.51],
  ],
}
const matched = {
  type: "MultiLineString",
  coordinates: [
    [
      [13.4, 52.5],
      [13.405, 52.506],
      [13.41, 52.51],
    ],
  ],
}

function trackResponse(geometry) {
  const properties = {
    id: TRACK_ID,
    color: "#6366F1",
    map_matching_status: "matched",
    map_matching_available: true,
  }
  if (geometry === "compare") {
    properties.original_geometry = original
    properties.matched_geometry = matched
  }
  return {
    type: "Feature",
    geometry: geometry === "display" ? matched : original,
    properties,
  }
}

async function selectedState(page) {
  return page.evaluate(() => {
    const map = window.Stimulus.getControllerForElementAndIdentifier(
      document.querySelector("#maps-maplibre-container"),
      "maps--maplibre",
    ).map
    const data = (id) => map.getSource(id).serialize().data
    return {
      selectedType: data("tracks-selection-source").features[0]?.geometry.type,
      underlay: data("tracks-compare-original-source").features.length,
    }
  })
}

test("switches the selected track between original, matched and compare", async ({
  page,
}) => {
  const requested = []
  await page.route(
    (url) => url.pathname === `/api/v1/tracks/${TRACK_ID}`,
    (route) => {
      const geometry = new URL(route.request().url()).searchParams.get(
        "geometry",
      )
      requested.push(geometry)
      route.fulfill({
        json: {
          type: "FeatureCollection",
          features: [trackResponse(geometry)],
        },
      })
    },
  )

  await page.goto("/map/v2")
  await page.waitForFunction(() => {
    const controller = window.Stimulus?.getControllerForElementAndIdentifier(
      document.querySelector("#maps-maplibre-container"),
      "maps--maplibre",
    )
    return (
      controller?.map?.loaded() && controller?.layerManager?.getLayer("tracks")
    )
  })

  await page.evaluate(
    ({ trackId, feature }) => {
      const container = document.querySelector("#maps-maplibre-container")
      const controller = window.Stimulus.getControllerForElementAndIdentifier(
        container,
        "maps--maplibre",
      )
      controller.layerManager.getLayer("tracks").setSelectedTrack(feature)
      const switcher = document.createElement("div")
      switcher.className = "join"
      switcher.innerHTML = ["original", "matched", "compare"]
        .map(
          (mode) =>
            `<button type="button" class="btn btn-xs join-item" aria-pressed="${mode === "matched"}" data-track-id="${trackId}" data-mode="${mode}" data-action="click->maps--maplibre#setTrackGeometryMode">${mode}</button>`,
        )
        .join("")
      switcher.style.cssText =
        "position:absolute;top:80px;left:50%;z-index:1000"
      container.appendChild(switcher)
    },
    { trackId: TRACK_ID, feature: trackResponse("display") },
  )

  await page.evaluate(() => document.querySelector("#getting_started")?.close())

  await page.locator('[data-mode="compare"]').click()
  await expect
    .poll(() => selectedState(page))
    .toEqual({
      selectedType: "MultiLineString",
      underlay: 1,
    })
  await expect(page.locator('[data-mode="compare"]')).toHaveAttribute(
    "aria-pressed",
    "true",
  )
  await expect(page.locator('[data-mode="matched"]')).toHaveAttribute(
    "aria-pressed",
    "false",
  )

  await page.locator('[data-mode="original"]').click()
  await expect
    .poll(() => selectedState(page))
    .toEqual({
      selectedType: "LineString",
      underlay: 0,
    })

  await page.locator('[data-mode="matched"]').click()
  await expect
    .poll(() => selectedState(page))
    .toEqual({
      selectedType: "MultiLineString",
      underlay: 0,
    })

  expect(requested).toEqual(["compare", "original", "display"])
})
