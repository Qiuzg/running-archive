"""Additive SQLite upgrades, independent of generated-data imports."""
import sqlite3
from pathlib import Path


def ensure_compatible_schema(db_path: Path):
    """Keep existing records; serialize concurrent API worker upgrades."""
    if not db_path.exists():
        return
    connection = sqlite3.connect(db_path, timeout=30)
    try:
        # Check inside the write transaction: two starting workers must not
        # both observe a missing column and attempt the same ALTER TABLE.
        connection.execute("BEGIN IMMEDIATE")
        columns = {row[1] for row in connection.execute("PRAGMA table_info(routes)")}
        if columns and "intervals" not in columns:
            connection.execute("ALTER TABLE routes ADD COLUMN intervals JSON")
        connection.commit()
    except Exception:
        connection.rollback()
        raise
    finally:
        connection.close()
