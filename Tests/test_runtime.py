import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest
rt = Path(__file__).resolve().parents[1] / "Runtime"
sys.path.insert(0, str(rt))
from cluster import host_list
from inference import validate
from library import check_model, download
from train import dataset

class Guardrails(unittest.TestCase):
    def test_requests(self):
        base = {"model":"local", "messages":[{"role":"user","content":"hey"}]}
        self.assertEqual(validate(base,"local"), (base["messages"],512))
        for opts in ({"model":"remote"}, {"adapter_path":"unexpected"}, {"messages":[]}, {"max_tokens":0},
                     {"max_tokens":1e8}, {"max_tokens":True}, {"temperature":1}, {"stream":"yes"},
                     {"messages":[{"role":"user","content":"x","tool_calls":[]}]}):
            with self.subTest(opts=opts), self.assertRaises(ValueError):
                validate(base | opts,"local")

    def test_host_list(self):
        doc = json.loads((rt/"hosts.json").read_text())
        self.assertEqual(len(host_list(doc)), 2)
        for bad in ["-oFlag","my laptop","me@host;foo","127.0.0.1",""]:
            doc["hosts"][1]["ssh"] = bad
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                host_list(doc)
        doc["hosts"][1]["ssh"] = "my-mac.local"
        with self.assertRaises(ValueError):
            host_list(doc | {"envs":["PATH=other"]})
        doc["hosts"][0]["rdma"][1] = None
        with self.assertRaises(ValueError):
            host_list(doc)

    def test_data(self):
        with TemporaryDirectory() as tmp:
            d = Path(tmp)
            for text in ("", "nope", "{}", '{"text": ""}', '{"text":"ok"}\n{'):
                (d/"train.jsonl").write_text(text)
                with self.assertRaises(ValueError):
                    dataset(d)
            (d/"train.jsonl").write_bytes((rt/"example.jsonl").read_bytes())
            dataset(d)

    def test_download_path(self):
        for repo in ("..", "/etc/passwd", "path/../../bad", "user/..", "a/--b"):
            with self.assertRaises(ValueError):
                download(repo)
    def test_weight_index(self):
        with TemporaryDirectory() as tmp:
            d = Path(tmp)
            (d/"config.json").write_text("{}")
            (d/"model.safetensors").touch()
            check_model(d)
            (d/"model.safetensors.index.json").write_text('{"weight_map":{"a":"missing.safetensors"}}')
            with self.assertRaises(ValueError):
                check_model(d)
