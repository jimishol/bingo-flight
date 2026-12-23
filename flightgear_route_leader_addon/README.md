# Route Leader — FlightGear Add-on

An independent [FlightGear](https://www.flightgear.org/) add-on (part of the [bingo-flight](https://github.com/jimishol/bingo-flight) project) that renders a low-poly pace-car leader aircraft ahead of you along the active Route Manager flight plan via `FGModelMgr`.

It uses a circle–segment intersection at a configurable lead radius, an adjustable relative offset slider, leg-altitude interpolation, and waypoint-corner bank cues to give you a live visual reference on corridor routes.

- **Add-on ID:** `com.cholidis.flightgear.route-leader`
- **Version:** `0.1.0`
- **Minimum FlightGear Version:** `2020.3.0`
- **License:** GNU GPL v3 (`LICENSE`)

---

## Demo

https://github.com/user-attachments/assets/f4f38c6b-2748-46c3-850c-be5e5e49bb72

*Route Leader in action at 3,500 ft along a mountain corridor through the Peloponnese (`LG55` → `LGBL`).*

---

## Features

- **Circle–Segment Lead Placement:** Evaluates all intersections between a circle of radius `lead-radius-nm` centered on your aircraft and the active Route Manager polyline, placing the leader at the farthest along-track crossing.
- **Adjustable Relative Offset:** Scrub the leader closer or farther along the route around the lead radius using the normalized `offset-frac` slider (`-1.0` to `+1.0`, scaled by `offset-factor`).
- **Leg-Altitude Interpolation:** Smoothly interpolates the leader's elevation from route-manager waypoint altitude constraints (`alt_cstr` / `altitude_ft`), with departure ground-elevation seeding when the first leg has no altitude.
- **Pitch & Corner-Bank Cues:** Computes a gentle look-ahead pitch from the interpolated altitude gradient and banks smoothly approaching waypoint turns (within `0.25 NM` of each corner).
- **Live Status & Clock Bearing:** Displays the leader's relative clock position and percentage of the route covered inside the settings dialog.
- **Zero External Dependencies:** Pure Nasal + FlightGear PropertyList XML using `FGModelMgr` (`/models/model`).

---

## Directory Structure

```text
flightgear_route_leader_addon/
├── addon-config.xml
├── addon-main.nas
├── addon-menubar-items.xml
├── addon-metadata.xml
├── gui/
│   └── dialogs/
│       └── route-leader.xml
├── LICENSE
└── README.md

```

---

## Installation & Launch

Pass the add-on directory to FlightGear using `--addon` (or add it under **Add-ons → Add-on Module Folders** in the FlightGear Launcher):

```bash
fgfs --addon=/path/to/bingo-flight/flightgear_route_leader_addon

```

---

## Usage

1. Load a flight plan with at least 2 waypoints in FlightGear's Route Manager (**Autopilot → Route Manager**).
2. Open **Route Leader → Settings** from the FlightGear menu bar.
3. Click **Toggle Leader** to activate (`ACTIVE`) or deactivate (`OFF`) the leader model.
4. Adjust **Lead radius (nm)** (minimum `0.01 NM`, default `0.75 NM`) to set the search circle around your aircraft.
5. Scrub the **Lead offset (nm)** slider (`closer .. farther`) to fine-tune the leader's along-track position.

> **Note on Offset Behavior:** Turning the leader on (`active = true`) or triggering an FDM init/reset automatically resets `offset-frac` and `offset-nm` to `0.0`. Changing `lead-radius-nm` or `offset-factor` rescales `offset-nm` from the current `offset-frac`.

---

## Configuration Properties

All properties live under `/addons/by-id/com.cholidis.flightgear.route-leader/`.

| Property | Type | Default (`addon-config.xml`) | Description |
| --- | --- | --- | --- |
| `active` | bool | `false` | Master toggle for placing/updating the leader (`ACTIVE` / `OFF`). |
| `lead-radius-nm` | double | `0.75` | Radius (NM) of the circle used to intersect the active route polyline. |
| `min-lead-radius-nm` | double | `0.01` | Minimum allowed lead radius (NM). |
| `offset-frac` | double | `0.0` | Normalized offset slider value (`-1.0` to `+1.0`). |
| `offset-factor` | double | `2.0`* | Multiplier scaling `offset-frac * lead-radius-nm` into `offset-nm`. |
| `default-model-prop` | string | `/sim/multiplay/default-model` | Property checked first for the leader 3D model path. |
| `fallback-model-path` | string | `Models/Geometry/glider.ac` | Fallback 3D model path if `default-model-prop` is empty. |
| `model-node-name` | string | `route-leader` | Name assigned to the `/models/model` node. |
| `polyline-dedup-ft` | double | `1.6` | Minimum step distance (ft) when caching route polyline points. |
| `pitch-window-ft` | double | `656.0` | Look-back / look-ahead distance (ft) for pitch angle estimation. |
| `update-hz` | double | `10.0` | Timer update rate in Hz (clamped by `min-update-hz` / `max-update-hz`). |
| `min-update-hz` | double | `1.0` | Minimum allowed timer update rate (Hz). |
| `max-update-hz` | double | `30.0` | Maximum allowed timer update rate (Hz). |
| `corner-full-angle-deg` | double | `60.0` | Waypoint course change (deg) corresponding to full `max-bank-deg`. |
| `max-bank-deg` | double | `30.0` | Maximum leader bank angle (deg) at route corners. |
| `max-pitch-deg` | double | `5.0` | Maximum leader pitch angle (deg) for climbs and descents. |
| `climb-angle-deg` | double | `4.5` | Fixed climb flight-path angle (deg) used for TOC-aware altitude profiling. |
| `descent-angle-deg` | double | `3.0` | Fixed descent flight-path angle (deg) used for TOD-aware altitude profiling. |
| `alt-band-ft` | double | `250.0` | Altitude deadband (ft); within `±alt-band-ft` is level, `1x–2x` is `above`/`below`, and beyond `2x` is `a lot above`/`below`. |

*In `addon-main.nas`, the code fallback for `offset-factor` is `1.0` if the property is absent; `addon-config.xml` sets `2.0`.*

---

## Known Quirks & Field Notes

* **Departure tip (Route Manager):** When launching directly on a runway, activating the leader right away can place it from the middle of the airport. Opening and closing **Autopilot → Route Manager** once before takeoff lets FlightGear assign the departure runway and generate a clean curved turn toward WP1; for this, avoid locking the departure runway in an external planner beforehand.
* **Self-intersecting / loop routes:** By design, Route Leader does not track loops or tightly intersecting routes reliably because `find_lead_cum_m()` takes the farthest along-track intersection rather than disambiguating overlapping branches.
* **Radius & corridor proximity:** If the active route is farther than `lead-radius-nm` from the aircraft, no leader is placed—staying near the planned corridor is part of normal operation.

---

## License

Licensed under the [GNU General Public License v3.0](LICENSE).
