"""Local-only checks for the exact examples passed to MLX LM."""
import json
import os
from pathlib import Path
import signal
import sys
from tempfile import TemporaryDirectory
import unittest
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
import train
import training_quality as quality


class TinyTokenizer:
    eos_token_id = 999

    @staticmethod
    def encode(text):
        return list(text.encode())

    def apply_chat_template(self, messages, add_generation_prompt, enable_thinking, tokenize):
        assert not enable_thinking and tokenize
        result = "".join(f"[{m['role']}]{m['content']}" for m in messages)
        return self.encode(result + ("[assistant]" if add_generation_prompt else ""))


class TrainingTests(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name)
        self.file = self.path / "train.jsonl"
        self.tokenizer = TinyTokenizer()

    def save(self, *rows):
        self.file.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")

    def test_answer_only_and_prompt_completion(self):
        question = {"role": "user", "content": "Where?"}
        answer = {"role": "assistant", "content": "Library."}
        turns = [{"role": "system", "content": "Short replies."}, question, answer, question, answer]
        for row in ({"messages": turns}, {"prompt": "Where?", "completion": "Library."}):
            self.save(row)
            data = train.dataset(self.path)
            self.assertEqual(data["valid"], [])
            self.save({"text": "changed after validation"})
            examples = train._prepare(data["train"], self.tokenizer, "train")
            tokens, offset = examples.process(examples[0])
            self.assertEqual(bytes(tokens[offset:]), b"Library.")

    def test_missing_answers_and_invalid_roles(self):
        user = {"role": "user", "content": "hello"}
        reply = {"role": "assistant", "content": "yes"}
        for bad in ([], [user], [reply], [user, None], [user, user, reply],
                    [user, {"role": "assistant", "content": "   "}],
                    [{"role": "system", "content": "only a system message"}],
                    [user, {"role": "tool", "content": "unexpected"}]):
            with self.subTest(messages=bad):
                self.save({"messages": [user, reply]}, {"messages": bad})
                with self.assertRaisesRegex(ValueError, "train.jsonl line 2"):
                    train.dataset(self.path)

    def test_local_file_formats(self):
        for row in ({"text": "text", "messages": []}, {"prompt": "question"},
                    {"prompt": "question", "completion": " "}, {"text": 0}):
            self.save(row)
            with self.assertRaisesRegex(ValueError, "train.jsonl line 1"):
                train.dataset(self.path)
        self.save({"text": "ok"}, {"prompt": "Q", "completion": "A"})
        with self.assertRaisesRegex(ValueError, "line 2"):
            train.dataset(self.path)
        self.file.write_bytes(b"\xff")
        with self.assertRaisesRegex(ValueError, "UTF-8"):
            train.dataset(self.path)
        self.save({"text": "ok"})
        valid = self.path / "valid.jsonl"
        valid.symlink_to(self.file)
        with self.assertRaisesRegex(ValueError, "valid.jsonl"):
            train.dataset(self.path)
        valid.unlink()
        valid.mkdir()
        with self.assertRaisesRegex(ValueError, "regular file"):
            train.dataset(self.path)
        valid.rmdir()
        os.mkfifo(valid)
        with self.assertRaisesRegex(ValueError, "regular file"):
            train.dataset(self.path)

    def test_token_limit_includes_template_and_end_token(self):
        for length in (510, 511):
            data = train._prepare([{"text": "x" * length}], self.tokenizer, "train")
            tokens, offset = data[0]
            self.assertEqual((len(tokens), tokens[-1], offset), (length + 1, 999, 0))
        for row in ({"text": "x" * 512}, {"prompt": "x" * 500, "completion": "yes"}):
            with self.assertRaisesRegex(ValueError, r"valid.jsonl line 1.*512"):
                train._prepare([row], self.tokenizer, "valid")
        with self.assertRaisesRegex(ValueError, "limit is 32"):
            train._prepare([{"text": "x" * 32}], self.tokenizer, "train", 32)

    def test_bad_template_does_not_echo_private_text(self):
        def fail(*args, **kwargs):
            raise RuntimeError("private content")
        self.tokenizer.apply_chat_template = fail
        with self.assertRaisesRegex(ValueError, "train.jsonl line 1") as caught:
            train._prepare([{"prompt": "private content", "completion": "personal"}], self.tokenizer, "train")
        self.assertNotIn("private", str(caught.exception))
        self.tokenizer.apply_chat_template = lambda *a, **k: [0] if k["add_generation_prompt"] else [1, 2]
        with self.assertRaisesRegex(ValueError, "choose a different text model"):
            train._prepare([{"prompt": "question", "completion": "reply"}], self.tokenizer, "train")

    def test_cancel_or_failure_cleans_only_this_run(self):
        original = self.path / "previous"
        original.mkdir()
        previous_handler = signal.getsignal(signal.SIGTERM)
        for error in (SystemExit, RuntimeError):
            with self.assertRaises(error):
                with train._staging(self.path) as stage:
                    stage.mkdir()
                    (stage / "adapter_config.json").write_text("{}")
                    if error is SystemExit:
                        signal.getsignal(signal.SIGTERM)(signal.SIGTERM, None)
                    raise RuntimeError("save failed")
            self.assertEqual(list(self.path.iterdir()), [original])
            self.assertEqual(signal.getsignal(signal.SIGTERM), previous_handler)

    def test_metrics_must_be_finite(self):
        for value in (float("inf"), float("nan")):
            with self.assertRaises(ValueError):
                train._metric(value)

    def test_target_boundaries(self):
        import mlx.core as mx
        from mlx_lm.tuner.trainer import iterate_batches
        batch, lengths = next(iterate_batches([([8, 9, 10, 11, 12], 3)], batch_size=1, max_seq_length=512))
        model = lambda x: mx.broadcast_to(mx.arange(32, dtype=mx.float32), (*x.shape, 32))
        loss, n = quality.answer_loss(model, batch, lengths)
        self.assertEqual(n.item(), 2)
        batch[:, 5:] = 31
        changed, n = quality.answer_loss(model, batch, lengths)
        self.assertEqual(loss.item(), changed.item())
        self.assertEqual(quality.answer_loss(model, batch[:, :5], lengths)[1].item(), 2)

    def test_bad_replies(self):
        for text in ["AAAAZ002D" + "002D" * 60, "ULOB" + "002DUL" * 8, "a" * 60, "He repeats this. " * 8]:
            self.assertTrue(quality.looping(text))
        for text in ["-" * 80, "word " * 2, "42", "The amount due is $2,050.17."]:
            self.assertFalse(quality.looping(text))
            self.assertIsNone(quality.issue(text))
        self.assertIsNotNone(quality.issue("AB12300" * 5))
        self.assertIsNotNone(quality.issue("bad\ufffdtext"))

    def test_stuck_add_on_on_load_and_after_training(self):
        class Probe:
            def __init__(self, replies):
                self.replies = iter(replies)
                self.prompts = []

            def prepare(self, messages, limit):
                self.prompts.append(messages)
                return [42]

            def generate(self, tokens, limit):
                for part in next(self.replies):
                    yield SimpleNamespace(text=part, finish_reason="stop")

        paragraph = "The model keeps writing one long paragraph. " * 5 + "This is the end.\n\n"
        for bad in [[""], ["002DUL"] * 8, [paragraph] * 3]:
            with self.assertRaises(quality.ReplyCheckFailed):
                quality.check_older_run(Probe([["4"], bad]), self.path)
        with self.assertRaisesRegex(quality.ReplyCheckFailed, "three different questions") as failure:
            quality.check_replies(Probe([["Private text"], ["private  text"], ["PRIVATE TEXT\n"]]))
        self.assertNotIn("private", str(failure.exception).lower())
        probe = Probe([["4"], ["Paris"], ["yellow"], ["yellow"]])
        self.assertEqual(quality.check_replies(probe, [[dict(role="user", content="Example")]]), 4)
        self.assertEqual(len({p[-1]["content"] for p in probe.prompts}), 4)
        metadata = self.path / "mlx-pro.json"
        metadata.write_text(json.dumps({"replyChecks": 3}))
        with self.assertRaises(quality.ReplyCheckFailed):
            quality.check_older_run(Probe([[""]]), self.path)
        metadata.write_text(json.dumps({"replyCheckVersion": quality.CHECK_VERSION}))
        quality.check_older_run(Probe([]), self.path)

    def test_reviewed_data(self):
        import io
        pair = {"prompt": "When?", "completion": "On Monday."}
        other = {"prompt": "What day?", "completion": "Monday."}
        obj = {"train": [pair], "valid": [other]}
        stream = io.BytesIO(json.dumps(obj).encode())
        result = train._inputs(None, stream, True)
        self.assertEqual(result, obj)
        quality.check_splits(result)
        with self.assertRaisesRegex(ValueError, "different question"):
            quality.check_splits({"train": [pair], "valid": [pair]})
        with self.assertRaisesRegex(ValueError, "two different answers"):
            quality.check_splits({"train": [pair, pair | {"completion": "Tuesday"}], "valid": []})
        with self.assertRaisesRegex(ValueError, "long ID"):
            quality.check_splits({"train": [pair | {"completion": "A23432452631234523412345"}], "valid": []})
