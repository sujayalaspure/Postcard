# Feature backlog: Travel Location Extractor

Ideas for after the v1 map app. ⭐ marks recommended next steps. Size is a rough guide:
*small* ≈ a few hours, *medium* ≈ a day or two, *large* ≈ several days.

Status: 🚧 in progress · ✅ done · ❌ won't do · (blank) not started

## Already planned (see [plan.md](plan.md))

| Status | Feature | Notes | Size |
| --- | --- | --- | --- |
| ❌ | ~~**Insta360 support** (phase 3)~~ | Won't do: Insta360 `.insv` / `.insp` files carry no usable GPS. They are hidden from the place gallery. | — |
| ✅ | **MCP for AI agents** (phase 5) | `tle mcp` in the app bundle; Settings → AI Agents has the config snippets and the opt-in rename switch. | Small |
| | **Release polish** (phase 4) | Notarized build, About window, version/update checks. | Small |

## Reliving trips

| Status | Feature | Notes | Size |
| --- | --- | --- | --- |
| ✅ | ⭐ **Trip playback** | Press Play on a trip: the map flies stop to stop in order, showing that stop's photos as it goes. | Medium |
| | ⭐ **Photos on the map** | When zoomed in, markers become photo thumbnails; a photo strip along the bottom for the focused trip. | Medium |
| | **Day-by-day timeline** | A scrubber under the map: drag through dates and see where you were each day. | Medium |
| ✅ | **Trip journal** | Notes per trip and per stop ("best dosa here"), stored with the library. | Small |
| ✅ | **Cover photo** | Pick a cover photo per place and trip; used in the panel and on markers. | Small |

## Sharing the recap

| Status | Feature | Notes | Size |
| --- | --- | --- | --- |
| ✅ | ⭐ **Year recap poster** | One-page image of the year: map with routes, top places, km, countries, busiest month, a few photos. Export PNG/PDF. | Medium |
| | **Export a trip** | GPX/KML track for Google Earth, or a self-contained HTML map. | Small |
| | **Trip video** | Render playback as a short MP4: route animating, photos fading in. | Large |

## Map and organisation

| Status | Feature | Notes | Size |
| --- | --- | --- | --- |
| | **Heatmap mode** | Where you spend time, as an alternative to markers. | Small |
| | **Map styles** | Satellite / hybrid, plus a "visited states/countries" shading layer. | Small |
| | **Favourites and tags** | Tag places ("home", "work", "to revisit"); excluding "home" from routes cleans up trips further. | Small |
| | **Merge / split places, tune trips** | Manual place merging/splitting; expose the trip-break rule (36 h gap, 25 km minimum) in Settings. | Small–Medium |
| | **Fix a location** | Drag a wrongly placed photo or set a location for photos without GPS. Stored in the app only, never written to the files. | Medium |

## Library health

| Status | Feature | Notes | Size |
| --- | --- | --- | --- |
| | **Duplicate finder** | Same photo across drives, or edited copies (`IMG_E1596`). | Medium |
| | **Missing-GPS report** | Which folders/cameras have no location, with "set location for this folder". | Small |
| | **Auto-rescan on drive connect** | When a library drive is plugged in, scan it and show only the new photos. | Small |

## Search

| Status | Feature | Notes | Size |
| --- | --- | --- | --- |
| ✅ | **Search everything** (⌘F) | Places, trips, dates ("Dec 2024") and folder names from one box. | Small |
| | **Search by what's in a photo** | "beach", "temple", "snow" using Apple's on-device Vision framework. | Large |
