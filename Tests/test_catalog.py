import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
import library


class CatalogDownloadTests(unittest.TestCase):
    def setUp(self):
        self.folder = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ))
        self.enterContext(patch.object(library, "MODELS", Path(self.folder)))
        self.enterContext(patch.object(library, "event"))
        self.rev = "e" * 40
        self.repo = "test/model"
        self.files = {"config.json": b"{}", "model.safetensors": b"example", "tokenizer.json": b"{}"}
        siblings = [SimpleNamespace(rfilename=k, size=len(v)) for k, v in self.files.items()]
        self.info = SimpleNamespace(sha=self.rev, siblings=siblings)
        self.metadata = self.enterContext(patch("huggingface_hub.HfApi.model_info", return_value=self.info))
        self.fetch = self.enterContext(patch("huggingface_hub.hf_hub_download", side_effect=self.fake_download))

    def fake_download(self, repo, name, *, revision, local_dir, token):
        self.assertEqual((repo, revision, token), (self.repo, self.rev, False))
        (local_dir / name).write_bytes(self.files[name])

    def test_preview_revision(self):
        library.download(self.repo, self.rev)
        self.metadata.assert_called_once_with(self.repo, revision=self.rev, files_metadata=True, token=False)
        self.assertEqual(self.fetch.call_count, len(self.files))
        self.assertEqual((Path(self.folder) / "test--model" / ".revision").read_text(), self.rev)

    def test_changed_revision_never_downloads(self):
        self.info.sha = "c" * 40
        with self.assertRaisesRegex(ValueError, "revision changed"):
            library.download(self.repo, self.rev)
        self.fetch.assert_not_called()

    def test_invalid_revision(self):
        with self.assertRaisesRegex(ValueError, "Invalid model revision"):
            library.download(self.repo, "../local")
        self.metadata.assert_not_called()

    def installed(self):
        directory = Path(self.folder) / "test--model"
        directory.mkdir()
        (directory / ".revision").write_text("a" * 40)
        (directory / "config.json").write_text("{}")
        (directory / "model.safetensors").write_bytes(b"old")
        return directory

    def test_explicit_update_and_recovery(self):
        directory = self.installed()
        library.download(self.repo, self.rev, previous="a" * 40)
        self.assertEqual((directory / ".revision").read_text(), self.rev)
        self.assertEqual((directory / "model.safetensors").read_bytes(), b"example")
        backup, = list(Path(self.folder).glob(".*.previous"))
        self.assertEqual((backup / "model.safetensors").read_bytes(), b"old")
        self.assertEqual((backup / ".revision").read_text(), "a" * 40)

    def test_regular_download_preserves_installed_revision(self):
        directory = self.installed()
        library.download(self.repo, self.rev)
        self.assertEqual((directory / ".revision").read_text(), "a" * 40)
        self.fetch.assert_not_called()

    def test_incomplete_update_preserves_installed_revision(self):
        directory = self.installed()
        self.files["model.safetensors"] = b"short"
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            library.download(self.repo, self.rev, previous="a" * 40)
        self.assertEqual((directory / "model.safetensors").read_bytes(), b"old")

    def test_changed_local_revision(self):
        directory = self.installed()
        with self.assertRaisesRegex(ValueError, "installed model changed"):
            library.download(self.repo, self.rev, previous="b" * 40)
        self.assertEqual((directory / "model.safetensors").read_bytes(), b"old")
        self.fetch.assert_not_called()

    def test_downloader_rechecks_disk(self):
        with patch("library.shutil.disk_usage", return_value=SimpleNamespace(free=2_000_000_000)):
            with self.assertRaisesRegex(ValueError, "disk space"):
                library.download(self.repo, self.rev)
            self.fetch.assert_not_called()
