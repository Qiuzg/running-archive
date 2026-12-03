import importlib
import os
import sqlite3
import sys
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from server.database import Base, get_db
from server.models import Route, RunRecord
from server.race_classifier import ensure_schema_columns
from server.routers import apple_sync


class SchemaUpgradeTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name) / "old.db"
        with sqlite3.connect(self.path) as db:
            db.execute("CREATE TABLE routes (id TEXT PRIMARY KEY, coordinates JSON)")
            db.execute("INSERT INTO routes VALUES (?, ?)", ("existing", "[[118,32]]"))
        self.engine = create_engine(
            f"sqlite:///{self.path}",
            connect_args={"check_same_thread": False, "timeout": 30},
        )
        self.addCleanup(self.engine.dispose)

    def test_concurrent_upgrade_preserves_records_and_is_repeatable(self):
        with ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(lambda _: ensure_schema_columns(self.engine), range(8)))
        with sqlite3.connect(self.path) as db:
            self.assertEqual(db.execute("SELECT * FROM routes").fetchall(),
                             [("existing", "[[118,32]]", None)])
            db.execute("UPDATE routes SET intervals = ?", ('[{"index":1}]',))
        ensure_schema_columns(self.engine)
        with sqlite3.connect(self.path) as db:
            self.assertEqual(db.execute("SELECT intervals FROM routes").fetchone()[0],
                             '[{"index":1}]')

    def test_empty_database_is_left_for_table_creation(self):
        empty = self.path.with_name("new.db")
        engine = create_engine(f"sqlite:///{empty}", connect_args={"check_same_thread": False})
        self.addCleanup(engine.dispose)
        ensure_schema_columns(engine)
        with sqlite3.connect(empty) as db:
            self.assertEqual(db.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall(), [])

    def test_actual_api_startup_upgrades_existing_database(self):
        engine = create_engine(f"sqlite:///{self.path}")
        self.addCleanup(engine.dispose)
        # Import the production startup with an isolated DB, never the user's DB.
        with patch("server.database.DB_PATH", self.path), patch("server.database.engine", engine):
            sys.modules.pop("server.main", None)
            try:
                module = importlib.import_module("server.main")
                fields = module.app.openapi()["components"]["schemas"]["AppleWorkoutSync"]["properties"]
                self.assertIn("intervals", fields)
            finally:
                sys.modules.pop("server.main", None)
        with sqlite3.connect(self.path) as db:
            self.assertIn("intervals", [r[1] for r in db.execute("PRAGMA table_info(routes)")])
            self.assertEqual(db.execute("SELECT coordinates FROM routes").fetchone()[0], "[[118,32]]")


class AppleSyncTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = Path(directory.name) / "sync.db"
        self.engine = create_engine(f"sqlite:///{path}", connect_args={"check_same_thread": False})
        self.addCleanup(self.engine.dispose)
        Base.metadata.create_all(self.engine)
        # Exercise the same legacy table shape that production was using.
        with sqlite3.connect(path) as db:
            db.execute("ALTER TABLE routes DROP COLUMN intervals")
        ensure_schema_columns(self.engine)
        self.sessions = sessionmaker(bind=self.engine)

        def test_db():
            with self.sessions() as session:
                yield session

        app = FastAPI()
        app.include_router(apple_sync.router)
        app.dependency_overrides[get_db] = test_db
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.token_patch = patch.dict(os.environ, RUNNING_SYNC_TOKEN="test-only-token")
        self.token_patch.start()
        self.addCleanup(self.token_patch.stop)
        self.refresh_patch = patch.object(apple_sync, "request_refresh")
        self.refresh = self.refresh_patch.start()
        self.addCleanup(self.refresh_patch.stop)

    def payload(self, intervals=True):
        start = datetime(2026, 10, 26, 0, 0, tzinfo=timezone.utc)
        workout = {
            "id": "apple-20261026-080000", "name": "sync regression",
            "start_date": start.isoformat(), "distance_km": 4, "duration_seconds": 1600,
            "route_points": [
                {"timestamp": (start + timedelta(seconds=i * 20)).isoformat(),
                 "latitude": 32, "longitude": 118 + i * .0005}
                for i in range(81)
            ],
        }
        if intervals:
            workout["intervals"] = [{"index": 1, "start_elapsed_seconds": 0,
                                      "end_elapsed_seconds": 1600, "duration_seconds": 1600,
                                      "distance_km": 4, "label": "steady"}]
        return workout

    def upload(self, workouts, token="test-only-token"):
        return self.client.post("/api/sync/apple-workouts", json={"workouts": workouts},
                                headers={"Authorization": f"Bearer {token}"})

    def test_segments_persist_and_retry_updates_one_record(self):
        workout = self.payload()
        response = self.upload([workout])
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()["synced"][0]["status"], "created")
        workout["intervals"][0]["label"] = "updated"
        self.assertEqual(self.upload([workout]).json()["synced"][0]["status"], "updated")
        with self.sessions() as db:
            self.assertEqual(db.query(RunRecord).count(), 1)
            self.assertEqual(db.query(Route).count(), 1)
            route = db.query(Route).one()
            self.assertEqual(route.intervals[0]["label"], "updated")
            self.assertLess(len(route.coordinates), len(workout["route_points"]))
            self.assertEqual(route.hidden_start_end_meters, 600)
        self.assertEqual(self.refresh.call_count, 2)

    def test_older_client_without_segments_can_sync(self):
        response = self.upload([self.payload(intervals=False)])
        self.assertEqual(response.status_code, 200, response.text)
        with self.sessions() as db:
            self.assertEqual(db.query(Route).one().intervals, [])

    def test_no_route_workout_can_sync(self):
        workout = self.payload()
        workout["route_points"] = []
        self.assertEqual(self.upload([workout]).status_code, 200)
        with self.sessions() as db:
            self.assertEqual(db.query(RunRecord).count(), 1)
            self.assertEqual(db.query(Route).count(), 0)

    def test_invalid_token_does_not_write(self):
        self.assertEqual(self.upload([self.payload()], token="wrong").status_code, 403)
        with self.sessions() as db:
            self.assertEqual(db.query(RunRecord).count(), 0)
        self.refresh.assert_not_called()

    def test_failed_batch_rolls_back_and_does_not_queue_snapshot(self):
        invalid = dict(self.payload(), id=" ")
        self.assertEqual(self.upload([self.payload(), invalid]).status_code, 422)
        with self.sessions() as db:
            self.assertEqual(db.query(RunRecord).count(), 0)
            self.assertEqual(db.query(Route).count(), 0)
        self.refresh.assert_not_called()


if __name__ == "__main__":
    unittest.main()
