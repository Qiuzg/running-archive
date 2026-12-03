import os
import tempfile
import unittest
from datetime import date, datetime, timezone
from pathlib import Path
from unittest.mock import patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from server.database import Base, get_db
from server.main import app
from server.migrate import migrate_data
from server.models import Race, Route, RunRecord
from server.race_classifier import (
    classify_existing_runs,
    classify_race,
    compute_elevation_gain,
    ensure_schema_columns,
    infer_city,
    recompute_route_elevations,
)
from server.routers.apple_sync import upsert_workout
from server.schemas import AppleWorkoutSync, HealthRoutePoint


class RaceClassifierUnitTests(unittest.TestCase):
    def test_infer_city_for_nanjing_hefei_maanshan(self):
        self.assertEqual(infer_city([[118.728, 32.011]]), "南京")
        self.assertEqual(infer_city([[117.300, 31.781]]), "合肥")
        self.assertEqual(infer_city([[118.448, 31.663]]), "马鞍山")
        self.assertEqual(infer_city([[0.0, 0.0]]), "")

    def test_classify_race_respects_distance_and_morning_hour(self):
        # 07:50 local (encoded in apple ID even if start_date is UTC 23:50 previous day)
        utc_start = datetime(2026, 11, 21, 23, 50, 0, tzinfo=timezone.utc)
        self.assertEqual(classify_race("apple-20261122-075000", utc_start, 42.93), ("marathon", "全马"))
        self.assertEqual(classify_race("apple-20261101-080146", None, 21.28), ("half_marathon", "半马"))
        # Afternoon/evening runs are not auto-classified as races
        self.assertIsNone(classify_race("apple-20261024-172327", None, 22.50))
        self.assertIsNone(classify_race("apple-20260815-093935", None, 34.43))

    def test_elevation_gain_filters_gps_jitter_and_preserves_hills(self):
        # 500 noisy flat samples oscillating +/- 0.3m around 20m -> 0.0m gain
        noisy_flat = [20.0 + (0.3 if i % 2 == 0 else -0.3) for i in range(500)]
        self.assertEqual(compute_elevation_gain(noisy_flat), 0.0)

        # Single-point spike among flat samples -> filtered out by median smoothing
        with_spike = list(noisy_flat)
        with_spike[250] = 65.0
        self.assertEqual(compute_elevation_gain(with_spike), 0.0)

        # Real 40m hill climb across 300 points -> preserves ~40m climb
        hill = [10.0 + (i / 150.0) * 40.0 for i in range(150)] + [50.0 - (i / 150.0) * 40.0 for i in range(150)]
        gain = compute_elevation_gain(hill)
        self.assertGreaterEqual(gain, 35.0)
        self.assertLessEqual(gain, 42.0)


class RaceSyncAndAdminTests(unittest.TestCase):
    def setUp(self):
        self.tmpdir = tempfile.TemporaryDirectory()
        self.db_path = Path(self.tmpdir.name) / "test.db"
        self.engine = create_engine(
            f"sqlite:///{self.db_path}",
            connect_args={"check_same_thread": False},
        )
        Base.metadata.create_all(bind=self.engine)
        ensure_schema_columns(self.engine)
        self.Session = sessionmaker(autocommit=False, autoflush=False, bind=self.engine)

    def tearDown(self):
        self.engine.dispose()
        self.tmpdir.cleanup()

    def _route_points(self, lon: float, lat: float):
        # Create ~2km spread so privacy trim keeps points
        return [
            HealthRoutePoint(
                timestamp=datetime(2026, 11, 8, 7, 32, i, tzinfo=timezone.utc),
                latitude=lat + i * 0.001,
                longitude=lon + i * 0.001,
                altitude=20.0,
                speed_mps=3.5,
            )
            for i in range(25)
        ]

    def test_sync_auto_classifies_race_and_infers_city_and_pb(self):
        db = self.Session()
        try:
            # First marathon: 03:28:17 in Nanjing
            w1 = AppleWorkoutSync(
                id="apple-20261122-075000",
                name="户外跑步",
                start_date=datetime(2026, 11, 21, 23, 50, 0, tzinfo=timezone.utc),
                distance_km=42.93,
                duration_seconds=3 * 3600 + 28 * 60 + 17,
                route_points=self._route_points(118.728, 32.011),
            )
            res1, is_race1 = upsert_workout(w1, db)
            self.assertTrue(is_race1)
            self.assertEqual(res1.status, "created")

            # Regular evening run: gets smart title + city, stays in RunRecord
            w_run = AppleWorkoutSync(
                id="apple-20261117-184613",
                name="户外跑步",
                start_date=datetime(2026, 11, 17, 10, 46, 13, tzinfo=timezone.utc),
                distance_km=5.01,
                duration_seconds=30 * 60 + 26,
                route_points=self._route_points(118.728, 32.011),
            )
            _, is_race_run = upsert_workout(w_run, db)
            self.assertFalse(is_race_run)
            db.commit()

            race = db.get(Race, "race-apple-20261122-075000")
            self.assertIsNotNone(race)
            self.assertEqual(race.type, "marathon")
            self.assertEqual(race.city, "南京")
            self.assertEqual(race.name, "南京全马 2026-11-22")
            self.assertIsNone(db.get(RunRecord, "apple-20261122-075000"))

            run = db.get(RunRecord, "apple-20261117-184613")
            self.assertIsNotNone(run)
            self.assertEqual(run.city, "南京")
            self.assertIn("下午跑", run.name)
        finally:
            db.close()

    def test_backfill_and_admin_workflow(self):
        db = self.Session()
        try:
            # Seed unclassified HealthKit runs matching production scenario
            db.add(Route(
                id="route-apple-20261108-073223",
                name="户外跑步",
                city="",
                distance_km=43.10,
                preview_coordinates=[[117.300, 31.781], [117.305, 31.785]],
                coordinates=[[117.300, 31.781], [117.305, 31.785]],
            ))
            db.add(RunRecord(
                id="apple-20261108-073223",
                name="户外跑步",
                date=date(2026, 11, 8),
                city="",
                distance_km=43.10,
                duration="03:26:40",
                finish_time="03:26:40",
                pace="04:48",
                route_id="route-apple-20261108-073223",
                source="healthkit",
            ))
            db.add(RunRecord(
                id="apple-20261101-080146",
                name="户外跑步",
                date=date(2026, 11, 1),
                city="",
                distance_km=21.28,
                duration="01:38:23",
                finish_time="01:38:23",
                pace="04:37",
                source="healthkit",
            ))
            db.add(RunRecord(
                id="apple-20261018-072841",
                name="户外跑步",
                date=date(2026, 10, 18),
                city="",
                distance_km=10.64,
                duration="00:52:35",
                finish_time="00:52:35",
                pace="04:56",
                source="healthkit",
            ))
            db.commit()
        finally:
            db.close()

        def override_get_db():
            s = self.Session()
            try:
                yield s
            finally:
                s.close()

        app.dependency_overrides[get_db] = override_get_db
        try:
            with patch.dict(os.environ, {"RUNNING_SYNC_TOKEN": "test-secret"}), patch(
                "server.routers.admin.request_refresh"
            ):
                client = TestClient(app)

                # Unauthenticated requests are rejected
                self.assertEqual(client.get("/api/admin/verify").status_code, 401)
                self.assertEqual(
                    client.post("/api/admin/races/auto-classify", headers={"Authorization": "Bearer wrong"}).status_code,
                    403,
                )

                headers = {"Authorization": "Bearer test-secret"}
                self.assertEqual(client.get("/api/admin/verify", headers=headers).status_code, 200)

                # Auto-classify promotes the 2 morning races (marathon + half) and skips 10K
                resp = client.post("/api/admin/races/auto-classify", headers=headers)
                self.assertEqual(resp.status_code, 200)
                data = resp.json()
                self.assertEqual(len(data["promoted"]), 2)

                races = client.get("/api/races").json()
                self.assertEqual(len(races), 2)
                hefei = next(r for r in races if r["date"] == "2026-11-08")
                self.assertEqual(hefei["city"], "合肥")
                self.assertTrue(hefei["is_pb"])

                # Edit race name
                upd = client.put(
                    f"/api/admin/races/{hefei['id']}",
                    headers=headers,
                    json={"name": "2026合肥马拉松", "bib_number": "A1024"},
                )
                self.assertEqual(upd.status_code, 200)
                self.assertEqual(upd.json()["name"], "2026合肥马拉松")
                self.assertTrue(upd.json()["customized"])

                # Promote 10K run manually
                prom = client.post(
                    "/api/admin/runs/apple-20261018-072841/promote",
                    headers=headers,
                    json={"name": "2026南京10K测试赛", "type": "10k", "city": "南京"},
                )
                self.assertEqual(prom.status_code, 201)
                self.assertEqual(prom.json()["type"], "10k")

                # Demote it back -> marked race_excluded=True, auto-classify won't re-promote
                dem = client.post(f"/api/admin/races/{prom.json()['id']}/demote", headers=headers)
                self.assertEqual(dem.status_code, 200)
                self.assertTrue(dem.json()["race_excluded"])

                # Demote half marathon too, verify auto-classify skips excluded run
                half = next(r for r in client.get("/api/races").json() if r["date"] == "2026-11-01")
                self.assertEqual(client.post(f"/api/admin/races/{half['id']}/demote", headers=headers).status_code, 200)
                re_run = client.post("/api/admin/races/auto-classify", headers=headers)
                self.assertEqual(len(re_run.json()["promoted"]), 0)
        finally:
            app.dependency_overrides.clear()

    def test_migrate_preserves_server_races_and_excluded_runs(self):
        # Seed server-side records in temp DB, then run migrate_data into that DB
        db = self.Session()
        try:
            db.add(Route(
                id="route-apple-20261122-075000",
                name="2026南京马拉松",
                city="南京",
                distance_km=42.93,
                privacy="healthkit start/end 600m hidden",
                preview_coordinates=[[118.728, 32.011]],
                coordinates=[[118.728, 32.011]],
            ))
            db.add(Race(
                id="race-apple-20261122-075000",
                source_run_id="apple-20261122-075000",
                name="2026南京马拉松",
                type="marathon",
                date=date(2026, 11, 22),
                city="南京",
                distance_km=42.93,
                finish_time="03:28:17",
                pace="04:51",
                customized=True,
                route_id="route-apple-20261122-075000",
            ))
            db.add(RunRecord(
                id="apple-20261101-080146",
                name="马鞍山长距离 21.3km",
                date=date(2026, 11, 1),
                city="马鞍山",
                distance_km=21.28,
                duration="01:38:23",
                finish_time="01:38:23",
                pace="04:37",
                source="healthkit",
                race_excluded=True,
            ))
            db.commit()
        finally:
            db.close()

        migrate_data(self.db_path)

        verify_engine = create_engine(
            f"sqlite:///{self.db_path}",
            connect_args={"check_same_thread": False},
        )
        VerifySession = sessionmaker(bind=verify_engine)
        vdb = VerifySession()
        try:
            preserved_race = vdb.get(Race, "race-apple-20261122-075000")
            self.assertIsNotNone(preserved_race)
            self.assertEqual(preserved_race.name, "2026南京马拉松")
            self.assertTrue(preserved_race.customized)
            self.assertTrue(preserved_race.is_pb)

            preserved_run = vdb.get(RunRecord, "apple-20261101-080146")
            self.assertIsNotNone(preserved_run)
            self.assertTrue(preserved_run.race_excluded)
        finally:
            vdb.close()
            verify_engine.dispose()

    def test_recompute_route_elevations_and_optional_healthkit_override(self):
        db = self.Session()
        try:
            noisy = [20.0 + (0.25 if i % 2 == 0 else -0.25) for i in range(400)]
            db.add(Route(
                id="route-noisy",
                name="平路噪声测试",
                distance_km=10.0,
                elevation_gain=50.0,
                elevations=noisy,
            ))
            db.commit()
            changed = recompute_route_elevations(db)
            db.commit()
            self.assertEqual(changed, 1)
            self.assertEqual(db.get(Route, "route-noisy").elevation_gain, 0.0)

            w = AppleWorkoutSync(
                id="apple-20261125-070000",
                name="户外跑步",
                start_date=datetime(2026, 11, 24, 23, 0, 0, tzinfo=timezone.utc),
                distance_km=10.0,
                duration_seconds=3000,
                elevation_gain_m=42.4,
                route_points=self._route_points(118.728, 32.011),
            )
            upsert_workout(w, db)
            db.commit()
            self.assertEqual(db.get(Route, "route-apple-20261125-070000").elevation_gain, 42.4)
        finally:
            db.close()


if __name__ == "__main__":
    unittest.main()
