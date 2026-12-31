"""Offline integration against the exact LlamaIndex package used by MLX Pro."""
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
from inference import validate

READY = Path(sys.prefix).parent / "Chat-1/.ready"


class Tokenizer:
    def encode(self, text, *, add_special_tokens):
        return text.split()


class Contract(unittest.TestCase):
    def test_api_does_not_accept_native_prompt_fields(self):
        body = dict(model="local", messages=[dict(role="user", content="hello")])
        with self.assertRaises(ValueError):
            validate(body | dict(mlx_context={"sources": ["private"]}), "local")
        self.assertEqual(validate(body, "local")[0], body["messages"])


@unittest.skipUnless(READY.is_file(), "Requires local chat setup.")
class NativeChat(unittest.TestCase):
    def setUp(self):
        no_network = patch("socket.socket.connect", side_effect=AssertionError("External connection"))
        no_network.start()
        self.addCleanup(no_network.stop)
        import local_chat
        self.engine = local_chat
        self.requests = []

    def generate(self, messages):
        self.requests.append(messages)
        return "A reply"

    def answer(self, turns, context=None, window=4096, name="local"):
        messages = [{"role": "user" if i % 2 == 0 else "assistant", "content": text}
                    for i, text in enumerate(turns)]
        return self.engine.answer(messages, context or {}, Tokenizer(), window, 256, name, self.generate)

    def test_evidence_and_history_are_separate(self):
        files = {"mode": "question", "sources": ["File A\nTotal 18", "File B\nTotal 12"]}
        response = self.answer(["First?", "Earlier answer", "Compare {totals}."], files)
        self.assertEqual(str(response), "A reply")
        self.assertEqual(len(response.source_nodes), 2)
        self.assertEqual(len(self.requests), 1)
        system, first, previous, current = self.requests[0]
        self.assertEqual(system["role"], "system")
        self.assertNotIn("Earlier answer", system["content"])
        self.assertIn("Total 18", system["content"])
        self.assertIn("Total 12", system["content"])
        self.assertEqual(first["content"], "First?")
        self.assertEqual(current["content"], "Compare {totals}.")
        self.assertEqual(previous["content"], "Earlier answer")
        self.answer(["Unrelated question"])
        self.assertEqual(self.requests[-1], [{"role": "user", "content": "Unrelated question"}])

    def test_model_change_rebudgets_history(self):
        history = ["Old " * 900, "Reply", "New", "Yes", "What now?"]
        self.answer(history)
        self.answer(history, window=1024, name="smaller")
        self.assertEqual(len(self.requests[0]), 5)
        self.assertEqual([m["content"] for m in self.requests[1]], history[-3:])
        self.assertEqual(self.requests[1][0]["role"], "user")
        self.answer(history, context={"mode": "question", "sources": ["Receipt"]}, window=1024)
        self.assertEqual([m["content"] for m in self.requests[2][1:]], history[-3:])

    def test_missing_or_oversized_context_does_not_generate(self):
        for sources in [[], [" "], ["huge " * 5000]]:
            with self.subTest(sources=len(sources)), self.assertRaises(ValueError):
                self.answer(["Where?"], {"mode": "question", "sources": sources})
        self.assertFalse(self.requests)
