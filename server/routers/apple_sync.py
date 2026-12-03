import hmac
import logging
import math
import os
from datetime import datetime

from fastapi import APIRouter, Depends, Header, HTTPException
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from ..snapshot_refresh import request_refresh
from ..database import get_db
from ..models import Race, Route, RunRecord
from ..race_classifier import (
    GENERIC_RUN_NAMES,
    build_run_title,
    classify_race,
    compute_elevation_gain,
    default_race_name,
    extract_local_datetime,
    infer_city,
    recompute_race_pbs,
    route_name_for,
)
from ..schemas import (
    AppleWorkoutSyncRequest,
    AppleWorkoutSyncResponse,
    AppleWorkoutSyncResult,
    HealthRoutePoint,
)

router = APIRouter(prefix="/api/sync", tags=["sync"])
logger = logging.getLogger(__name__)
PRIVACY_RADIUS_METERS = 600


def require_sync_token(authorization: str | None = Header(None)):
    expected = os.getenv("RUNNING_SYNC_TOKEN", "").strip()
    if not expected:
        raise HTTPException(status_code=503, detail="Apple Health sync is not configured")
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Missing sync token")
    supplied = authorization.removeprefix("Bearer ").strip()
    if not hmac.compare_digest(supplied, expected):
        raise HTTPException(status_code=403, detail="Invalid sync token")


def haversine_meters(a: HealthRoutePoint, b: HealthRoutePoint) -> float:
    radius = 6_371_000
    lat1, lat2 = math.radians(a.latitude), math.radians(b.latitude)
    dlat = lat2 - lat1
    dlon = math.radians(b.longitude - a.longitude)
    value = math.sin(dlat / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin(dlon / 2) ** 2
    return 2 * radius * math.asin(math.sqrt(value))


def trim_route(points: list[HealthRoutePoint], radius_meters: int) -> list[HealthRoutePoint]:
    if len(points) < 3 or radius_meters <= 0:
        return points
    cumulative = [0.0]
    for previous, current in zip(points, points[1:]):
        cumulative.append(cumulative[-1] + haversine_meters(previous, current))
    total = cumulative[-1]
    if total <= radius_meters * 2:
        return []
    start = next((index for index, distance in enumerate(cumulative) if distance >= radius_meters), len(points))
    end = next((index for index, distance in enumerate(cumulative) if total - distance <= radius_meters), len(points))
    return points[start:end]


def sample_coordinates(coordinates: list[list[float]], limit: int = 300) -> list[list[float]]:
    if len(coordinates) <= limit:
        return coordinates
    step = (len(coordinates) - 1) / (limit - 1)
    return [coordinates[round(index * step)] for index in range(limit)]


def elevation_gain(elevations: list[float]) -> float:
    return compute_elevation_gain(elevations)


def duration_text(seconds: float) -> str:
    total = max(0, round(seconds))
    hours, remainder = divmod(total, 3600)
    minutes, secs = divmod(remainder, 60)
    return f"{hours:02d}:{minutes:02d}:{secs:02d}"


def pace_text(distance_km: float, duration_seconds: float) -> str:
    if distance_km <= 0:
        return ""
    seconds = round(duration_seconds / distance_km)
    minutes, secs = divmod(seconds, 60)
    return f"{minutes:02d}:{secs:02d}"


def interval_payloads(data) -> list[dict]:
    return [interval.model_dump() for interval in data.intervals]


def workout_date(run_id: str, start_date: datetime):
    """Use the local date embedded in the deterministic Apple workout ID.

    JSON encodes Date as UTC, so using start_date.date() directly can move an
    early-morning workout to the previous day in east-Asian time zones.
    """
    if run_id.startswith("apple-"):
        try:
            return datetime.strptime(run_id.removeprefix("apple-"), "%Y%m%d-%H%M%S").date()
        except ValueError:
            pass
    return start_date.date()


def upsert_workout(data, db: Session) -> tuple[AppleWorkoutSyncResult, bool]:
    run_id = data.id.strip()
    if not run_id or len(run_id) > 128:
        raise HTTPException(status_code=422, detail="Invalid workout id")

    race = db.query(Race).filter(Race.source_run_id == run_id).first()
    existing_run = db.get(RunRecord, run_id)
    points = sorted(data.route_points, key=lambda point: point.timestamp)
    trimmed = trim_route(points, PRIVACY_RADIUS_METERS)
    heart_rate = [round(sample.value) for sample in data.heart_rate_samples]
    heart_elapsed = [round(sample.elapsed_seconds, 1) for sample in data.heart_rate_samples]
    intervals = interval_payloads(data)
    candidate_route_id = race.route_id if race and race.route_id else f"route-{run_id}"
    route = db.get(Route, candidate_route_id)

    local_dt = extract_local_datetime(run_id, data.start_date)
    date_val = workout_date(run_id, data.start_date)
    date_str = date_val.isoformat()
    raw_coords = [[point.longitude, point.latitude] for point in trimmed] if trimmed else (
        route.coordinates or route.preview_coordinates if route else []
    )
    inferred_city = (data.city or "").strip() or (
        race.city.strip() if race and race.city else ""
    ) or (
        route.city.strip() if route and route.city else ""
    ) or (
        existing_run.city.strip() if existing_run and existing_run.city else ""
    ) or infer_city(raw_coords)

    race_created = False
    if race is None and not (existing_run and getattr(existing_run, "race_excluded", False)):
        classified = classify_race(run_id, data.start_date, data.distance_km)
        if classified:
            race_type, _ = classified
            race = Race(
                id=f"race-{run_id}",
                source_run_id=run_id,
                name=default_race_name(race_type, date_str, inferred_city),
                type=race_type,
                date=date_val,
                city=inferred_city,
                country="",
                distance_km=data.distance_km,
                finish_time=duration_text(data.duration_seconds),
                pace=pace_text(data.distance_km, data.duration_seconds),
                bib_number="",
                is_pb=False,
                notes="",
                photos=[],
                customized=False,
            )
            db.add(race)
            race_created = True

    route_id = None
    if trimmed:
        route_id = candidate_route_id
        coordinates = [[point.longitude, point.latitude] for point in trimmed]
        elevations = [round(point.altitude, 1) for point in trimmed]
        start_time = data.start_date
        elapsed = [max(0, round((point.timestamp - start_time).total_seconds(), 1)) for point in trimmed]
        pace = [round(1000 / point.speed_mps / 60, 2) if point.speed_mps and point.speed_mps > 0.4 else None for point in trimmed]
        time_series = {
            "elapsed": elapsed,
            "pace": pace,
            "elevation": elevations,
            "heartRate": heart_rate,
            "heartRateElapsed": heart_elapsed,
        }
        if route is None:
            route = Route(id=route_id)
            db.add(route)
        if race:
            route.name = race.name
        elif (route.name or "").strip() in GENERIC_RUN_NAMES:
            if (data.name or "").strip() not in GENERIC_RUN_NAMES:
                route.name = data.name.strip()
            else:
                route.name = route_name_for(local_dt, inferred_city, data.distance_km, date_str)
        route.city = (race.city if race and race.customized and race.city else inferred_city) or route.city or ""
        route.distance_km = data.distance_km
        if data.elevation_gain_m is not None and data.elevation_gain_m >= 0:
            route.elevation_gain = round(float(data.elevation_gain_m), 1)
        else:
            route.elevation_gain = elevation_gain(elevations)
        route.point_count = len(coordinates)
        route.privacy = f"healthkit start/end {PRIVACY_RADIUS_METERS}m hidden"
        route.hidden_start_end_meters = PRIVACY_RADIUS_METERS
        route.preview_coordinates = sample_coordinates(coordinates)
        route.coordinates = coordinates
        route.elevations = elevations
        route.time_series = time_series
        route.intervals = intervals
    elif route is not None and heart_rate:
        # Some old HealthKit workouts retain heart-rate samples after their
        # route series has become unavailable. Merge the denser heart data into
        # the generated route without erasing its coordinates or pace data.
        route_id = route.id
        time_series = dict(route.time_series or {})
        time_series["heartRate"] = heart_rate
        time_series["heartRateElapsed"] = heart_elapsed
        route.time_series = time_series
        route.intervals = intervals
        if not (route.privacy or "").startswith("healthkit "):
            route.privacy = f"healthkit {(route.privacy or '').strip()}".strip()
    elif route is not None:
        # A re-sync can legitimately contain no route points, but still carry
        # interval activities/events. Preserve the new segment payload.
        route.intervals = intervals

    if race:
        race.distance_km = data.distance_km
        race.finish_time = duration_text(data.duration_seconds)
        race.pace = pace_text(data.distance_km, data.duration_seconds)
        if not race.customized and inferred_city and not race.city:
            if race.name == default_race_name(race.type, date_str, ""):
                race.name = default_race_name(race.type, date_str, inferred_city)
                if route is not None:
                    route.name = race.name
            race.city = inferred_city
        if route_id:
            race.route_id = route_id
        for field, value in (
            ("avg_heart_rate", data.avg_heart_rate),
            ("max_heart_rate", data.max_heart_rate),
            ("avg_cadence", data.avg_cadence),
            ("avg_power", data.avg_power),
        ):
            if value is not None:
                setattr(race, field, value)
        if existing_run:
            db.delete(existing_run)
        return AppleWorkoutSyncResult(
            id=run_id,
            status="created" if race_created else "updated",
            route_points=len(trimmed),
        ), True

    run = existing_run
    status = "updated" if run else "created"
    if run is None:
        run = RunRecord(id=run_id)
        db.add(run)
    if (run.name or "").strip() in GENERIC_RUN_NAMES:
        if (data.name or "").strip() not in GENERIC_RUN_NAMES:
            run.name = data.name.strip()
        else:
            run.name = build_run_title(local_dt, inferred_city, data.distance_km)
    run.date = date_val
    if inferred_city and not (run.city or "").strip():
        run.city = inferred_city
    run.distance_km = data.distance_km
    run.duration = duration_text(data.duration_seconds)
    run.finish_time = run.duration
    run.pace = pace_text(data.distance_km, data.duration_seconds)
    if route_id:
        run.route_id = route_id
    for field, value in (
        ("avg_heart_rate", data.avg_heart_rate),
        ("max_heart_rate", data.max_heart_rate),
        ("avg_cadence", data.avg_cadence),
        ("avg_power", data.avg_power),
    ):
        if value is not None:
            setattr(run, field, value)
    run.source = "healthkit"
    return AppleWorkoutSyncResult(id=run_id, status=status, route_points=len(trimmed)), False


@router.post("/apple-workouts", response_model=AppleWorkoutSyncResponse)
def sync_apple_workouts(
    request: AppleWorkoutSyncRequest,
    _: None = Depends(require_sync_token),
    db: Session = Depends(get_db),
):
    if not 1 <= len(request.workouts) <= 50:
        raise HTTPException(status_code=422, detail="Send between 1 and 50 workouts")
    results = []
    touched_race = False
    try:
        for workout in request.workouts:
            result, is_race = upsert_workout(workout, db)
            results.append(result)
            touched_race = touched_race or is_race
        if touched_race:
            db.flush()
            recompute_race_pbs(db)
        db.commit()
    except OperationalError as error:
        db.rollback()
        logger.exception("Apple Health sync database operation failed")
        message = str(error).lower()
        if "readonly database" in message:
            detail = "同步数据库不可写，请检查服务器数据库目录权限"
        elif "database is locked" in message:
            detail = "同步数据库正忙，请稍后重试"
        else:
            detail = "同步数据库暂时不可用，请稍后重试"
        raise HTTPException(status_code=503, detail=detail) from error
    except HTTPException:
        db.rollback()
        raise
    except Exception:
        db.rollback()
        logger.exception("Apple Health sync failed")
        raise
    try:
        request_refresh()
    except OSError:
        logger.exception("Could not queue route snapshot refresh; daily timer will retry")
    return AppleWorkoutSyncResponse(synced=results)
