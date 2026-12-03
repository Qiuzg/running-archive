import uuid
from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.orm import Session

from ..database import get_db
from ..models import Race, Route, RunRecord
from ..race_classifier import (
    build_run_title,
    classify_existing_runs,
    default_race_name,
    extract_local_datetime,
    infer_city,
    recompute_race_pbs,
    route_name_for,
    suggest_race_type,
)
from ..schemas import (
    PromoteRunRequest,
    RaceCreate,
    RaceSummary,
    RaceUpdate,
    RunCreate,
    RunSummary,
)
from ..snapshot_refresh import request_refresh
from .apple_sync import require_sync_token

router = APIRouter(prefix="/api/admin", tags=["admin"], dependencies=[Depends(require_sync_token)])
VALID_RACE_TYPES = {"marathon", "half_marathon", "10k", "other"}


def _trigger_snapshot_refresh() -> None:
    try:
        request_refresh()
    except OSError:
        pass


@router.get("/verify")
def verify_admin_token():
    return {"ok": True}


# ---- Runs CRUD ----
@router.post("/runs", response_model=RunSummary, status_code=201)
def create_run(data: RunCreate, db: Session = Depends(get_db)):
    run_id = data.id or f"manual-{uuid.uuid4().hex[:12]}"
    run = RunRecord(
        id=run_id,
        name=data.name,
        date=data.date,
        city=data.city,
        distance_km=data.distance_km,
        duration=data.duration,
        finish_time=data.duration,
        pace=data.pace,
        avg_heart_rate=data.avg_heart_rate,
        max_heart_rate=data.max_heart_rate,
        source=data.source,
    )
    db.add(run)
    db.commit()
    db.refresh(run)
    _trigger_snapshot_refresh()
    return run


@router.put("/runs/{run_id}", response_model=RunSummary)
def update_run(run_id: str, data: RunCreate, db: Session = Depends(get_db)):
    run = db.query(RunRecord).filter(RunRecord.id == run_id).first()
    if not run:
        raise HTTPException(status_code=404, detail="Run not found")
    for field, value in data.model_dump(exclude_unset=True).items():
        setattr(run, field, value)
    if data.duration:
        run.finish_time = data.duration
    db.commit()
    db.refresh(run)
    _trigger_snapshot_refresh()
    return run


@router.delete("/runs/{run_id}", status_code=204)
def delete_run(run_id: str, db: Session = Depends(get_db)):
    run = db.query(RunRecord).filter(RunRecord.id == run_id).first()
    if not run:
        raise HTTPException(status_code=404, detail="Run not found")
    db.delete(run)
    db.commit()
    _trigger_snapshot_refresh()


# ---- Race auto-classification & promotion/demotion ----
@router.post("/races/auto-classify")
def auto_classify_races(db: Session = Depends(get_db)):
    summary = classify_existing_runs(db)
    db.commit()
    if summary["promoted"] or summary["updated_runs"] or summary["updated_routes"]:
        _trigger_snapshot_refresh()
    return summary


@router.post("/runs/{run_id}/promote", response_model=RaceSummary, status_code=201)
def promote_run_to_race(run_id: str, data: PromoteRunRequest | None = None, db: Session = Depends(get_db)):
    run = db.get(RunRecord, run_id)
    if not run:
        raise HTTPException(status_code=404, detail="Run not found")
    existing = db.query(Race).filter(Race.source_run_id == run_id).first()
    if existing:
        raise HTTPException(status_code=409, detail="该跑步记录已是比赛")

    payload = data or PromoteRunRequest()
    race_type = (payload.type or suggest_race_type(run.distance_km or 0)).strip()
    if race_type not in VALID_RACE_TYPES:
        raise HTTPException(status_code=422, detail="不支持的赛事类型")

    route = db.get(Route, run.route_id) if run.route_id else None
    city = (payload.city if payload.city is not None else run.city or (route.city if route else "")).strip()
    if not city and route is not None:
        city = infer_city(route.coordinates or route.preview_coordinates)

    date_str = run.date.isoformat() if run.date else ""
    name = (payload.name or "").strip() or default_race_name(race_type, date_str, city)

    race = Race(
        id=f"race-{run.id}",
        source_run_id=run.id,
        name=name,
        type=race_type,
        date=run.date,
        city=city,
        country=(payload.country or "").strip(),
        distance_km=run.distance_km or 0,
        finish_time=run.finish_time or run.duration or "",
        pace=run.pace or "",
        bib_number=(payload.bib_number or "").strip(),
        is_pb=False,
        customized=True,
        route_id=run.route_id,
        notes=(payload.notes or "").strip(),
        photos=[],
        avg_heart_rate=run.avg_heart_rate,
        max_heart_rate=run.max_heart_rate,
        avg_cadence=run.avg_cadence,
        avg_power=run.avg_power,
    )
    db.add(race)
    if route is not None:
        route.name = name
        if city:
            route.city = city
    db.delete(run)
    db.flush()
    recompute_race_pbs(db)
    db.commit()
    db.refresh(race)
    _trigger_snapshot_refresh()
    return race


@router.post("/races/{race_id}/demote", response_model=RunSummary)
def demote_race_to_run(race_id: str, db: Session = Depends(get_db)):
    race = db.get(Race, race_id)
    if not race:
        raise HTTPException(status_code=404, detail="Race not found")

    run_id = (race.source_run_id or "").strip() or race.id.removeprefix("race-")
    local_dt = extract_local_datetime(run_id)
    city = (race.city or "").strip()
    route = db.get(Route, race.route_id) if race.route_id else None
    if not city and route is not None:
        city = (route.city or "").strip() or infer_city(route.coordinates or route.preview_coordinates)

    run = db.get(RunRecord, run_id)
    if run is None:
        run = RunRecord(id=run_id)
        db.add(run)
    run.name = build_run_title(local_dt, city, race.distance_km or 0)
    run.date = race.date
    run.city = city
    run.distance_km = race.distance_km or 0
    run.duration = race.finish_time or ""
    run.finish_time = race.finish_time or ""
    run.pace = race.pace or ""
    run.route_id = race.route_id
    run.avg_heart_rate = race.avg_heart_rate
    run.max_heart_rate = race.max_heart_rate
    run.avg_cadence = race.avg_cadence
    run.avg_power = race.avg_power
    run.source = "healthkit" if run_id.startswith("apple-") else "manual"
    run.race_excluded = True

    if route is not None:
        route.name = route_name_for(
            local_dt, city, race.distance_km or 0, race.date.isoformat() if race.date else ""
        )

    db.delete(race)
    db.flush()
    recompute_race_pbs(db)
    db.commit()
    db.refresh(run)
    _trigger_snapshot_refresh()
    return run


# ---- Races CRUD ----
@router.post("/races", response_model=RaceSummary, status_code=201)
def create_race(data: RaceCreate, db: Session = Depends(get_db)):
    if data.type not in VALID_RACE_TYPES:
        raise HTTPException(status_code=422, detail="不支持的赛事类型")
    race_id = f"manual-{uuid.uuid4().hex[:12]}"
    race = Race(
        id=race_id,
        name=data.name.strip(),
        type=data.type,
        date=data.date,
        city=data.city.strip(),
        country=data.country.strip(),
        distance_km=data.distance_km,
        finish_time=data.finish_time.strip(),
        pace=data.pace.strip(),
        bib_number=data.bib_number.strip(),
        is_pb=data.is_pb,
        customized=True,
        route_id=data.route_id,
        notes=data.notes.strip(),
        avg_heart_rate=data.avg_heart_rate,
        avg_power=data.avg_power,
    )
    db.add(race)
    db.flush()
    recompute_race_pbs(db)
    db.commit()
    db.refresh(race)
    _trigger_snapshot_refresh()
    return race


@router.put("/races/{race_id}", response_model=RaceSummary)
def update_race(race_id: str, data: RaceUpdate, db: Session = Depends(get_db)):
    race = db.query(Race).filter(Race.id == race_id).first()
    if not race:
        raise HTTPException(status_code=404, detail="Race not found")
    updates = data.model_dump(exclude_unset=True)
    if "type" in updates and updates["type"] not in VALID_RACE_TYPES:
        raise HTTPException(status_code=422, detail="不支持的赛事类型")
    for field, value in updates.items():
        if isinstance(value, str):
            value = value.strip()
        setattr(race, field, value)
    race.customized = True

    if race.route_id:
        route = db.get(Route, race.route_id)
        if route is not None:
            if race.name:
                route.name = race.name
            if race.city:
                route.city = race.city

    db.flush()
    recompute_race_pbs(db)
    db.commit()
    db.refresh(race)
    _trigger_snapshot_refresh()
    return race


@router.delete("/races/{race_id}", status_code=204)
def delete_race(race_id: str, db: Session = Depends(get_db)):
    race = db.query(Race).filter(Race.id == race_id).first()
    if not race:
        raise HTTPException(status_code=404, detail="Race not found")
    db.delete(race)
    db.flush()
    recompute_race_pbs(db)
    db.commit()
    _trigger_snapshot_refresh()
