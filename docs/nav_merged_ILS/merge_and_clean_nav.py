#!/usr/bin/env python3
import gzip
import os
import re
import sys

# ==============================================================================
# CONFIGURATION
# ==============================================================================

SOURCE_AIRAC_FILE = "nav_AIRAC.dat"
OUTPUT_DIR = "/mnt/data/games/Flightgear/NavData_Override/NavData/nav"
OUTPUT_FILE = os.path.join(OUTPUT_DIR, "nav.dat")

FG_ROOT = os.environ.get("FG_ROOT", "/usr/share/flightgear")
SYSTEM_APT_GZ = os.path.join(FG_ROOT, "Airports", "apt.dat.gz")

# Only approach/marker row codes (4..9) call findAirportRunway in FlightGear:
# 4=ILS, 5=LOC, 6=GS, 7=OM, 8=MM, 9=IM. (12/13 DME and 3 VOR do not.)
RUNWAY_ROW_CODES = {"4", "5", "6", "7", "8", "9"}

# Set True to remove rows 4..9 whose airport or runway is absent from stock apt.dat
# (silences warnings with identical runtime navdb behavior).
DROP_UNMATCHED_APPROACH_ROWS = True


def open_system_gz(path):
    if os.path.exists(path):
        return gzip.open(path, "rt", encoding="latin1", errors="ignore")
    uncompressed = path.replace(".gz", "")
    if os.path.exists(uncompressed):
        return open(uncompressed, "r", encoding="latin1", errors="ignore")
    return None


def clean_runway_no(rwy_str):
    """Mirrors FlightGear cleanRunwayNo: 2-digit zero-padded + optional suffix (trims X)."""
    if not rwy_str:
        return ""
    s = rwy_str.strip()
    if not s or s.startswith("x"):
        return ""
    m = re.match(r"^(\d{1,2})([A-Za-z]?)[Xx]?$", s)
    if not m:
        return ""
    num = int(m.group(1))
    suffix = m.group(2).upper()
    if suffix == "X":
        suffix = ""
    return f"{num:02d}{suffix}"


def build_stock_runway_map():
    """Builds { 'ICAO': {'02R', '20L', ...} } from stock apt.dat row 100s."""
    f = open_system_gz(SYSTEM_APT_GZ)
    if not f:
        print(f"Error: Could not open stock apt.dat at '{SYSTEM_APT_GZ}'!")
        sys.exit(1)

    stock_runways = {}
    current_icao = None

    with f:
        for line in f:
            tokens = line.strip().split()
            if not tokens:
                continue

            code = tokens[0]
            if code in ("1", "16", "17") and len(tokens) >= 5:
                current_icao = tokens[4]
                stock_runways.setdefault(current_icao, set())
            elif code == "100" and current_icao and len(tokens) >= 18:
                for raw_rwy in (tokens[8], tokens[17]):
                    cleaned = clean_runway_no(raw_rwy)
                    if cleaned:
                        stock_runways[current_icao].add(cleaned)

    print(f"Loaded stock runway definitions for {len(stock_runways)} airports.")
    return stock_runways


def get_rwy_num(rwy_str):
    cleaned = clean_runway_no(rwy_str)
    m = re.match(r"^(\d{2})[A-Z]?$", cleaned)
    return int(m.group(1)) if m else None


def find_best_stock_runway(airac_rwy, stock_set):
    """
    Finds canonical runway ID in stock_set for airac_rwy:
    1. Exact match after cleanRunwayNo ('2L' -> '02L')
    2. Number + suffix match or stripped suffix ('28C' -> '28')
    3. Nearest runway heading within +/- 2 numbers (~20 deg)
    """
    cleaned = clean_runway_no(airac_rwy)
    if not cleaned:
        return None
    if cleaned in stock_set:
        return cleaned

    stripped = re.sub(r"[A-Z]$", "", cleaned)
    if stripped in stock_set:
        return stripped

    airac_num = get_rwy_num(cleaned)
    if airac_num is None:
        return None

    best_candidate = None
    min_diff = 999

    for stock_rwy in stock_set:
        stock_num = get_rwy_num(stock_rwy)
        if stock_num is not None:
            diff = abs(airac_num - stock_num)
            if diff > 18:
                diff = 36 - diff
            if diff <= 2 and diff < min_diff:
                min_diff = diff
                best_candidate = stock_rwy

    return best_candidate


def replace_token_in_line(line, target_idx, new_value):
    """Replaces the nth whitespace-delimited token while keeping spacing."""
    parts = re.split(r"(\s+)", line)
    token_count = 0
    for i, part in enumerate(parts):
        if part and not part.isspace():
            if token_count == target_idx:
                parts[i] = new_value
                break
            token_count += 1
    return "".join(parts)


def detect_navdat_version(lines):
    """Reads version from the first token of line 2 (index 1), matching navdb.cxx."""
    if len(lines) >= 2:
        tokens = lines[1].strip().split()
        if tokens and tokens[0].isdigit():
            return int(tokens[0])
    return 810


def patch_airac_ils():
    stock_runways = build_stock_runway_map()

    abs_source = os.path.abspath(SOURCE_AIRAC_FILE)
    abs_output = os.path.abspath(OUTPUT_FILE)

    if not os.path.exists(abs_source):
        print(f"Error: Source AIRAC file '{abs_source}' not found!")
        sys.exit(1)

    with open(abs_source, "r", encoding="latin1", errors="ignore") as f:
        raw_lines = f.readlines()

    version = detect_navdat_version(raw_lines)
    print(f"Reading AIRAC ({version} format): {abs_source}")
    print(f"Writing output to: {abs_output}\n")

    patched_lines = []
    modified_count = 0
    dropped_count = 0

    for line in raw_lines:
        tokens = line.strip().split()
        if not tokens or tokens[0] not in RUNWAY_ROW_CODES:
            patched_lines.append(line)
            continue

        if version >= 1100:
            # In XP1100+ nav.dat: fields[8] is ICAO, fields[10] starts with runway
            if len(tokens) <= 10:
                if DROP_UNMATCHED_APPROACH_ROWS:
                    dropped_count += 1
                    continue
                patched_lines.append(line)
                continue

            icao = tokens[8]
            rwy_idx = 10
            rwy_token = tokens[rwy_idx]
        else:
            # In 810 nav.dat: fields[8] is name ("ICAO RWY ..."), so tokens[8] is ICAO
            # and tokens[9] is the runway identifier immediately after it.
            if len(tokens) <= 9:
                if DROP_UNMATCHED_APPROACH_ROWS:
                    dropped_count += 1
                    continue
                patched_lines.append(line)
                continue

            icao = tokens[8]
            rwy_idx = 9
            rwy_token = tokens[rwy_idx]

        if icao not in stock_runways:
            if DROP_UNMATCHED_APPROACH_ROWS:
                dropped_count += 1
                continue
            patched_lines.append(line)
            continue

        stock_set = stock_runways[icao]
        best_match = find_best_stock_runway(rwy_token, stock_set)

        if best_match:
            if best_match != rwy_token:
                print(f"  Fixing {icao}: '{rwy_token}' -> '{best_match}'")
                line = replace_token_in_line(line, rwy_idx, best_match)
                modified_count += 1
            patched_lines.append(line)
        else:
            if DROP_UNMATCHED_APPROACH_ROWS:
                dropped_count += 1
                continue
            patched_lines.append(line)

    os.makedirs(os.path.dirname(abs_output), exist_ok=True)
    with open(abs_output, "w", encoding="latin1") as out:
        out.writelines(patched_lines)

    print("\n--- Summary ---")
    print(f"Successfully modified {modified_count} runway records.")
    if DROP_UNMATCHED_APPROACH_ROWS:
        print(f"Dropped {dropped_count} unresolvable approach/marker rows (4..9).")
    print(f"Saved directly to: {abs_output}")


if __name__ == "__main__":
    patch_airac_ils()
