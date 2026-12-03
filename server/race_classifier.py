"""Shared race classification, city inference, run titling, and PB recomputation."""
from __future__ import annotations

import argparse
import math
import re
from datetime import datetime
from zoneinfo import ZoneInfo

from sqlalchemy.orm import Session

from .database import SessionLocal, engine
from .models import Race, Route, RunRecord

LOCAL_TZ = ZoneInfo("Asia/Shanghai")

CITY_POINTS: list[tuple[str, float, float]] = [
    ("南京", 118.7969, 32.0603),
    ("马鞍山", 118.5067, 31.6705),
    ("芜湖", 118.3765, 31.3263),
    ("合肥", 117.2272, 31.8206),
    ("宿迁", 118.2755, 33.9632),
    ("徐州", 117.2841, 34.2058),
    ("淮安", 119.0153, 33.6104),
    ("盐城", 120.1636, 33.3474),
    ("扬州", 119.4127, 32.3942),
    ("镇江", 119.4250, 32.1878),
    ("常州", 119.9741, 31.8112),
    ("无锡", 120.3119, 31.4912),
    ("苏州", 120.5853, 31.2989),
    ("常熟", 120.7524, 31.6537),
    ("南通", 120.8943, 31.9802),
    ("上海", 121.4737, 31.2304),
    ("杭州", 120.1551, 30.2741),
    ("嘉兴", 120.7555, 30.7461),
    ("绍兴", 120.5802, 30.0303),
    ("宁波", 121.5504, 29.8746),
    ("温州", 120.6994, 27.9943),
    ("北京", 116.4074, 39.9042),
    ("天津", 117.2010, 39.0842),
    ("武汉", 114.3054, 30.5931),
    ("长沙", 112.9388, 28.2282),
    ("南昌", 115.8582, 28.6829),
    ("福州", 119.2965, 26.0745),
    ("厦门", 118.0894, 24.4798),
    ("广州", 113.2644, 23.1291),
    ("深圳", 114.0579, 22.5431),
    ("重庆", 106.5516, 29.5630),
    ("成都", 104.0665, 30.5728),
    ("眉山", 103.8485, 30.0756),
    ("西安", 108.9398, 34.3416),
    ("郑州", 113.6253, 34.7466),
    ("青岛", 120.3826, 36.0671),
    ("大连", 121.6147, 38.9140),
    ("沈阳", 123.4315, 41.8057),
    ("哈尔滨", 126.5350, 45.8038),
    ("太原", 112.5489, 37.8706),
    ("兰州", 103.8343, 36.0611),
]

APPLE_ID_RE = re.compile(r"^apple-(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})$")
GENERIC_RUN_NAMES = {"", "户外跑步", "跑步"}


def haversine_km(lon1: float, lat1: float, lon2: float, lat2: float) -> float:
    r_lat1, r_lon1 = math.radians(lat1), math.radians(lon1)
    r_lat2, r_lon2 = math.radians(lat2), math.radians(lon2)
    dlat = r_lat2 - r_lat1
    dlon = r_lon2 - r_lon1
    h = math.sin(dlat / 2) ** 2 + math.cos(r_lat1) * math.cos(r_lat2) * math.sin(dlon / 2) ** 2
    return 6371.0 * 2.0 * math.asin(math.sqrt(h))


def infer_city(coordinates: list[list[float]] | None, max_km: float = 85.0) -> str:
    if not coordinates:
        return ""
    valid = [
        (float(p[0]), float(p[1]))
        for p in coordinates
        if isinstance(p, (list, tuple)) and len(p) >= 2
    ]
    if not valid:
        return ""
    avg_lon = sum(p[0] for p in valid) / len(valid)
    avg_lat = sum(p[1] for p in valid) / len(valid)
    city, distance = min(
        ((name, haversine_km(avg_lon, avg_lat, city_lon, city_lat)) for name, city_lon, city_lat in CITY_POINTS),
        key=lambda item: item[1],
    )
    return city if distance <= max_km else ""


def extract_local_datetime(run_id: str, start_date: datetime | None = None) -> datetime | None:
    match = APPLE_ID_RE.match((run_id or "").strip())
    if match:
        y, m, d, hh, mm, ss = map(int, match.groups())
        try:
            return datetime(y, m, d, hh, mm, ss, tzinfo=LOCAL_TZ)
        except ValueError:
            pass
    if start_date is not None:
        if start_date.tzinfo is not None:
            return start_date.astimezone(LOCAL_TZ)
        return start_date
    return None


def run_time_label(start: datetime | None, distance_km: float) -> str:
    if distance_km >= 20:
        return "长距离"
    if start is None:
        return "跑步"
    hour = start.hour
    if 5 <= hour < 11:
        return "晨跑"
    if 11 <= hour < 15:
        return "午跑"
    if 15 <= hour < 19:
        return "下午跑"
    if 19 <= hour < 24:
        return "夜跑"
    return "跑步"


def build_run_title(start: datetime | None, city: str, distance_km: float) -> str:
    place = city or "户外"
    return f"{place}{run_time_label(start, distance_km)} {distance_km:.1f}km"


def route_name_for(start: datetime | None, city: str, distance_km: float, date_str: str) -> str:
    place = city or "户外"
    return f"{place}{run_time_label(start, distance_km)}路线 {date_str}"


def classify_race(run_id: str, start_date: datetime | None, distance_km: float) -> tuple[str, str] | None:
    """Return (race_type, label) for morning marathon/half-marathon workouts."""
    distance = float(distance_km or 0)
    if 41.0 <= distance <= 44.0:
        race_type, label = "marathon", "全马"
    elif 20.0 <= distance <= 23.0:
        race_type, label = "half_marathon", "半马"
    else:
        return None

    local_dt = extract_local_datetime(run_id, start_date)
    if local_dt is None or local_dt.hour >= 12:
        return None
    return race_type, label


def suggest_race_type(distance_km: float) -> str:
    distance = float(distance_km or 0)
    if distance >= 40.0:
        return "marathon"
    if distance >= 19.0:
        return "half_marathon"
    if 9.0 <= distance <= 11.5:
        return "10k"
    return "other"


def default_race_name(race_type: str, date_str: str, city: str = "") -> str:
    label_map = {
        "marathon": "全马",
        "half_marathon": "半马",
        "10k": "10K",
        "other": "比赛",
    }
    label = label_map.get(race_type, "比赛")
    place = (city or "").strip()
    if place == "户外":
        place = ""
    return f"{place}{label} {date_str}" if place else f"{label} {date_str}"


def parse_time_to_seconds(value: str | None) -> float:
    if not value:
        return float("inf")
    parts = value.strip().split(":")
    try:
        if len(parts) == 3:
            return int(parts[0]) * 3600 + int(parts[1]) * 60 + int(parts[2])
        if len(parts) == 2:
            return int(parts[0]) * 60 + int(parts[1])
    except ValueError:
        return float("inf")
    return float("inf")


def compute_elevation_gain(elevations: list[float | None] | None, threshold: float = 2.0) -> float:
    """Compute cumulative elevation gain after spike filtering, smoothing, and hysteresis."""
    valid = [float(e) for e in (elevations or []) if e is not None and math.isfinite(float(e))]
    n = len(valid)
    if n < 2:
        return 0.0

    if n >= 200:
        med_w, mean_w = 5, 7
    elif n >= 20:
        med_w, mean_w = 3, 3
    else:
        med_w, mean_w = 1, 1

    vals = valid
    if med_w > 1:
        half = med_w // 2
        vals = [
            sorted(vals[max(0, i - half) : min(n, i + half + 1)])[
                len(vals[max(0, i - half) : min(n, i + half + 1)]) // 2
            ]
            for i in range(n)
        ]
    if mean_w > 1:
        half = mean_w // 2
        vals = [
            sum(vals[max(0, i - half) : min(n, i + half + 1)])
            / len(vals[max(0, i - half) : min(n, i + half + 1)])
            for i in range(n)
        ]

    ref = vals[0]
    gain = 0.0
    for val in vals[1:]:
        if val - ref >= threshold:
            gain += val - ref
            ref = val
        elif ref - val >= threshold:
            ref = val
    return round(gain, 1)


def recompute_route_elevations(db: Session) -> int:
    """Recalculate elevation_gain for all routes that store elevation samples."""
    updated = 0
    for route in db.query(Route).all():
        elevs = route.elevations or []
        if not elevs and isinstance(route.time_series, dict):
            elevs = route.time_series.get("elevation") or []
        if not elevs:
            continue
        new_gain = compute_elevation_gain(elevs)
        if route.elevation_gain != new_gain:
            route.elevation_gain = new_gain
            updated += 1
    return updated


def recompute_race_pbs(db: Session) -> None:
    races = db.query(Race).all()
    for race in races:
        race.is_pb = False
    for race_type in ("marathon", "half_marathon"):
        candidates = [
            race for race in races
            if race.type == race_type and math.isfinite(parse_time_to_seconds(race.finish_time))
        ]
        if candidates:
            best = min(
                candidates,
                key=lambda r: (parse_time_to_seconds(r.finish_time), str(r.date or "")),
            )
            best.is_pb = True


def _is_generic_route_name(name: str | None) -> bool:
    text = (name or "").strip()
    return text in GENERIC_RUN_NAMES or text.endswith("路线") or "路线 " in text


def classify_existing_runs(db: Session, *, dry_run: bool = False) -> dict:
    """Backfill missing cities/titles on existing runs and promote morning races."""
    existing_races = db.query(Race).all()
    existing_source_ids = {r.source_run_id for r in existing_races if r.source_run_id}
    existing_route_ids = {r.route_id for r in existing_races if r.route_id}

    promoted: list[dict] = []
    updated_runs = 0
    updated_routes = 0

    runs = db.query(RunRecord).order_by(RunRecord.date.desc()).all()
    for run in runs:
        route = db.get(Route, run.route_id) if run.route_id else None
        local_dt = extract_local_datetime(run.id)
        coords = None
        if route is not None:
            coords = route.coordinates or route.preview_coordinates

        city = (run.city or "").strip()
        if not city and route is not None:
            city = (route.city or "").strip()
        if not city and coords:
            city = infer_city(coords)

        if city and not (run.city or "").strip():
            run.city = city
            updated_runs += 1
        if route is not None and city and not (route.city or "").strip():
            route.city = city
            updated_routes += 1

        if (run.name or "").strip() in GENERIC_RUN_NAMES:
            run.name = build_run_title(local_dt, city, run.distance_km or 0)
            updated_runs += 1

        if (
            not getattr(run, "race_excluded", False)
            and run.id not in existing_source_ids
            and not (run.route_id and run.route_id in existing_route_ids)
        ):
            classified = classify_race(run.id, None, run.distance_km or 0)
            if classified:
                race_type, _ = classified
                date_str = run.date.isoformat() if run.date else ""
                race_name = default_race_name(race_type, date_str, city)
                race = Race(
                    id=f"race-{run.id}",
                    source_run_id=run.id,
                    name=race_name,
                    type=race_type,
                    date=run.date,
                    city=city,
                    country="",
                    distance_km=run.distance_km or 0,
                    finish_time=run.finish_time or run.duration or "",
                    pace=run.pace or "",
                    bib_number="",
                    is_pb=False,
                    route_id=run.route_id,
                    notes="",
                    photos=[],
                    avg_heart_rate=run.avg_heart_rate,
                    max_heart_rate=run.max_heart_rate,
                    avg_cadence=run.avg_cadence,
                    avg_power=run.avg_power,
                    customized=False,
                )
                if not dry_run:
                    db.add(race)
                    db.delete(run)
                if route is not None and _is_generic_route_name(route.name):
                    route.name = race_name
                    updated_routes += 1
                existing_source_ids.add(run.id)
                if run.route_id:
                    existing_route_ids.add(run.route_id)
                promoted.append({
                    "id": race.id,
                    "source_run_id": run.id,
                    "name": race_name,
                    "type": race_type,
                    "date": date_str,
                    "city": city,
                    "distance_km": run.distance_km,
                    "finish_time": race.finish_time,
                })
                continue

        if route is not None and (route.name or "").strip() in GENERIC_RUN_NAMES:
            route.name = route_name_for(local_dt, city, run.distance_km or 0, run.date.isoformat() if run.date else "")
            updated_routes += 1

    if not dry_run:
        db.flush()
        recompute_race_pbs(db)

    return {
        "promoted": promoted,
        "updated_runs": updated_runs,
        "updated_routes": updated_routes,
    }


def ensure_schema_columns(target_engine=engine) -> None:
    """Add new nullable/defaulted columns on existing SQLite tables without data loss."""
    with target_engine.begin() as conn:
        for table, column, ddl in (
            ("routes", "intervals", "ALTER TABLE routes ADD COLUMN intervals JSON"),
            ("run_records", "race_excluded", "ALTER TABLE run_records ADD COLUMN race_excluded BOOLEAN DEFAULT 0"),
            ("races", "customized", "ALTER TABLE races ADD COLUMN customized BOOLEAN DEFAULT 0"),
        ):
            cols = {row[1] for row in conn.exec_driver_sql(f"PRAGMA table_info({table})")}
            if not cols or column in cols:
                continue
            try:
                conn.exec_driver_sql(ddl)
            except Exception:
                # Multiple API workers may race between the check and the ALTER.
                # Accept the column only when another worker has actually added it.
                cols = {row[1] for row in conn.exec_driver_sql(f"PRAGMA table_info({table})")}
                if column not in cols:
                    raise


def main() -> None:
    parser = argparse.ArgumentParser(description="Backfill cities/titles, classify morning races, and recompute elevation gain.")
    parser.add_argument("--dry-run", action="store_true", help="Print proposed changes without writing.")
    parser.add_argument("--recompute-elevation", action="store_true", help="Recalculate route elevation_gain using smoothed hysteresis.")
    args = parser.parse_args()

    ensure_schema_columns()
    db = SessionLocal()
    try:
        summary = classify_existing_runs(db, dry_run=args.dry_run)
        elev_updated = recompute_route_elevations(db) if args.recompute_elevation else 0
        if args.dry_run:
            db.rollback()
        else:
            db.commit()
            if summary["promoted"] or summary["updated_runs"] or summary["updated_routes"] or elev_updated:
                from .snapshot_refresh import request_refresh
                try:
                    request_refresh()
                except OSError:
                    pass
        print(
            f"Promoted {len(summary['promoted'])} races, "
            f"updated {summary['updated_runs']} runs, {summary['updated_routes']} routes, "
            f"recomputed {elev_updated} route elevations"
            + (" (dry-run)" if args.dry_run else "")
        )
        for item in summary["promoted"]:
            print(f"  + {item['date']} {item['name']} ({item['distance_km']:.2f} km, {item['finish_time']})")
    finally:
        db.close()


if __name__ == "__main__":
    main()
