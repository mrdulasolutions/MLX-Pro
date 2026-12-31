"""Run the storage tests without third-party modules or a network connection."""
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
import knowledge as k


class FakeEncoder:
    @staticmethod
    def encode(text):
        return [memoryview(b"vector") for _ in text]


def sample(name, text="Café visitors park here."):
    return dict(attachment=dict(name=name, text=text), parts=[dict(page=2, start=0, end=len(text.encode()))])


class StoreTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.assertEqual(k.handle(self.root, {"op": "list"}), {"collections": []})
        self.assertFalse((self.root / "Knowledge").exists())
        self.first = k.handle(self.root, dict(op="create", name="A"))["collections"][0]["id"]
        self.second = k.handle(self.root, dict(op="create", name="B"))["collections"][1]["id"]
        self.enterContext(patch.object(k, "encoder", return_value=FakeEncoder()))

    def test_scope_delete(self):
        req = dict(op="add", collection=self.first, sources=[sample("Manual")])
        data = k.handle(self.root, req)
        file = data["collections"][0]["files"][0]["id"]
        self.assertEqual((self.root / "Knowledge/Library.sqlite").stat().st_mode & 0o777, 0o600)
        with k.database(self.root) as db:
            self.assertEqual(k.catalog(db, set()), [])
            self.assertEqual(k.catalog(db, {self.second}, public=True), [dict(name="B", id=self.second)])
            self.assertEqual(db.execute("SELECT count(*) FROM terms WHERE terms MATCH 'visitors'").fetchone()[0], 1)
        with self.assertRaises(k.SearchError):
            k.handle(self.root, dict(op="read", collection=self.second, file=file))
        k.handle(self.root, dict(op="remove", collection=self.second, file=file))
        self.assertEqual(k.handle(self.root, dict(op="read", collection=self.first, file=file))["attachment"],
                         req["sources"][0]["attachment"])
        k.handle(self.root, dict(op="delete", collection=self.first))
        with k.database(self.root) as db:
            for table in ("terms", "parts", "files"):
                self.assertEqual(db.execute(f"SELECT count(*) FROM {table}").fetchone()[0], 0)
        recreated = k.handle(self.root, dict(op="create", name="A"))["collections"][0]["id"]
        self.assertNotEqual(self.first, recreated)

    def test_atomic_import_and_project(self):
        k.handle(self.root, dict(op="link", collection=self.first, project="test"))
        with self.assertRaises(sqlite3.IntegrityError):
            k.handle(self.root, dict(op="link", collection=self.second, project="test"))
        with self.assertRaises(k.SearchError):
            k.handle(self.root, dict(op="add", collection=self.first, sources=[sample("File"), sample("file")]))
        with k.database(self.root) as db:
            self.assertEqual(k.catalog(db)[0]["files"], [])
        k.handle(self.root, dict(op="link", collection=self.first))
        k.handle(self.root, dict(op="link", collection=self.second, project="test"))

    def test_incompatible_vectors(self):
        with k.database(self.root, writable=True) as db:
            db.execute("UPDATE metadata SET value='wrong' WHERE key='index'")
        with self.assertRaises(k.SearchError):
            k.handle(self.root, dict(op="list"))
