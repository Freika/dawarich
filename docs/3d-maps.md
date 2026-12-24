# 3D maps

## Satellite imagery

Open **Settings → Appearance → Map Style** and choose an imagery source. Both options work without an API key. The choice is saved with your other map settings. To see the imagery over terrain, choose **Map view → 3D · Terrain and buildings**.

- **Worldwide aerial** automatically adds public aerial photography as you zoom in. Coverage, dates and resolution vary. Where detailed imagery is missing or still loading, the global satellite map remains visible.
- **Satellite · Mapterhorn** uses only the global imagery layer. Zooming closer than level 13 enlarges the imagery, while street labels, tracks and building outlines stay sharp.

These styles request [Mapterhorn imagery](https://mapterhorn.com/attribution/) for the visible area and use the map's vector tiles for labels and roads. If you have configured a full style URL or a raster URL without fallback, these styles display imagery alone beneath your Dawarich layers. Switch back to another style to restore the custom basemap.

### Worldwide coverage

| Area | Imagery added at close zoom |
| --- | --- |
| Belgium | [NGI/IGN national aerial survey](https://www.geo.be/catalog/details/29238f19-ac79-4a4a-a797-5490226381ec) from zoom 13, © NGI/IGN Belgium, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| Spain, including the Canary Islands | [PNOA MA](https://pnoa.ign.es/pnoa-imagen/ortofotos-pnoa-maxima-actualidad) from [scne.es](https://www.scne.es/productos.php), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |
| Parts of Europe, including France, Germany, the Netherlands and Luxembourg | [VersaTiles orthophotos](https://versatiles.org/sources/) from national mapping agencies |
| United States, including Alaska, Hawaii and Puerto Rico | [USDA and USGS The National Map](https://www.usgs.gov/faqs/what-are-urls-imagery-services-national-map-and-are-they-cached-or-dynamic) |
| Japan | [GSI Japan · 国土地理院](https://maps.gsi.go.jp/development/ichiran.html), including GRUS imagery © Axelspace |
| Other areas worldwide | [OpenAerialMap](https://openaerialmap.org/about/) where available, © Open Imagery Network contributors, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) |

Regional sources start at zoom 13 or 14 and take priority over community imagery. Requests are limited to rectangular regions, so a view near a border may contact more than one provider. From zoom 14 the browser checks the [OpenAerialMap footprint index](https://docs.imagery.hotosm.org/decisions/0002-global-mosaic/) on Amazon S3 before requesting community photos. If the index is unavailable, the browser checks the imagery service directly. Choose **Satellite · Mapterhorn** to avoid those additional requests.

## 3D controls

On the main map, press **3D** beside the zoom controls. Press **2D** to return to a top-down view. Right-drag to tilt and rotate, or use two fingers on a touchscreen. The compass resets the view to north. The selection follows date changes in the same browser tab and is scoped to the signed-in user.

Choose **2D** or a 3D mode in **Settings → Appearance → Map view**. This keeps your **Map Style** selection. For example, pair **Worldwide aerial** with **3D · Terrain and buildings** for photos over terrain. Switch to **2D** for the same photos from above.

| Mode | What it shows | Extra requests |
| --- | --- | --- |
| Buildings | Raised footprints from visible Protomaps building layers at zoom 15 and above | None |
| Terrain and buildings | Buildings on an elevation surface | [Mapterhorn elevation tiles](https://mapterhorn.com/attribution/) unless the style already has terrain |

The toolbar starts with buildings only. Select terrain explicitly to load elevation data. A raster basemap has no building footprints of its own. Buildings without a recorded height use a six-metre estimate. **Globe View** controls the map projection separately.

External providers can see the requested map area and the browser's IP address. To avoid additional providers, choose a map style without imagery and leave 3D off or choose **Buildings**.

## Instance controls and provider terms

Set `EXTERNAL_MAP_LAYERS=false` and restart the web app to hide the built-in satellite, aerial and terrain options. Existing imagery selections display the default map while the setting is off. Buildings still use the current vector map. This setting applies only to these built-in layers. The normal basemap and user-configured tile URLs have their own network behavior.

The browser requests tiles for the visible area. Requests reveal the browser's IP address and approximate viewport, including when a saved style is loaded on a trip preview. The imagery layers do not upload tracks or Dawarich credentials. Attribution links are available from the map's information button.

The sources above provide interactive map access with different coverage and service limits. Review [Mapterhorn’s source credits and endpoint policy](https://mapterhorn.com/faq/), [VersaTiles’ hosting terms](https://versatiles.org/terms/) and the linked national services before enabling these layers on a busy instance. VersaTiles is a community demo service without an uptime guarantee. Avoid bulk downloads, proxying or prefetching. [OpenAerialMap](https://docs.imagery.hotosm.org/usage/using-imagery/) aggregates contributor imagery and returns empty tiles where coverage is missing.
