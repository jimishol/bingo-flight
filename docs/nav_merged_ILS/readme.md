# FlightGear AIRAC Runway Merger & Navaid Sanitizer

Patches AIRAC `nav_AIRAC.dat` files (both `1100+` and `810` `nav.dat` formats) against FlightGear's stock `apt.dat.gz` runway definitions.

It aligns runway designators (such as parallel suffixes or minor magnetic heading drift) and optionally removes unresolvable approach/marker rows so FlightGear binds valid navaids cleanly without `findAirportRunway` warnings.

---

## Technical Overview

1. **Scenery Inspection:** Reads system `apt.dat.gz` to collect canonicalized runway identifiers per airport ICAO from row code `100` (indices `8` and `17`).
2. **Format-Aware Navaid Reconciliation:** Evaluates approach and marker row codes `4` (ILS), `5` (LOC), `6` (GS), `7` (OM), `8` (MM), and `9` (IM) while leaving non-runway navaids such as VOR (`3`) and DME (`12`/`13`) untouched:
   - **Canonicalization & Suffix Fallback:** Normalizes runway designators (e.g., zero-padding single digits, trimming `X`) and falls back to stripping parallel runway letters (`28C` -> `28`) when needed.
   - **Magnetic Drift Alignment:** Matches nearby runway numbers within +/- 2 (~20 deg), accounting for 36/01 wrap-around.
   - **Unmatched Row Filtering:** When `DROP_UNMATCHED_APPROACH_ROWS` is enabled, drops approach/marker rows (`4`–`9`) for airports or runways absent from stock `apt.dat` (matching FlightGear's runtime skip behavior while silencing warnings).
3. **Format Preservation:** Uses `re.split(r'(\s+)', line)` to replace runway tokens in place without disturbing surrounding whitespace.

---

## Usage Instructions

### 1. File Placement
Place your source navigation file (e.g., `earth_nav.dat`) in `docs/nav_merged_ILS/` and rename it to:
`nav_AIRAC.dat`

### 2. Run the Patch Script
```bash
cd docs/nav_merged_ILS/
python3 merge_and_clean_nav.py
```

### 3. Target Output

The patched file is written to `OUTPUT_FILE` (configured inside the script):
`/mnt/data/games/Flightgear/NavData_Override/NavData/nav/nav.dat`

Edit `OUTPUT_DIR` or `SOURCE_AIRAC_FILE` at the top of the script if your paths differ.

---

## Environment Variables

* `FG_ROOT`: FlightGear base data directory containing `Airports/apt.dat.gz` (Default: `/usr/share/flightgear`).
