import sys
from pathlib import Path
import unittest
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
from context_window import auto_context, model_limits, GIB
from inference import Runner, PromptTooLong

DEVICE = {"memory_size": 24 * GIB, "max_recommended_working_set_size": 19069665280}
QWEN = dict(model_type="qwen3", max_position_embeddings=40960, num_attention_heads=16,
            num_key_value_heads=8, head_dim=128, num_hidden_layers=28)
GEMMA = dict(model_type="gemma4", vision_config={}, text_config=dict(
    max_position_embeddings=131072, num_hidden_layers=35, num_key_value_heads=1,
    head_dim=256, global_head_dim=512, hidden_size_per_layer_input=256,
    layer_types=(["sliding_attention"] * 4 + ["full_attention"]) * 7))


class ContextTests(unittest.TestCase):
    def test_model_window(self):
        self.assertEqual(model_limits(QWEN), (32768, 114688))
        self.assertEqual(auto_context(QWEN, 335450584, DEVICE), 32768)
        self.assertEqual(model_limits(GEMMA), (131072, 60928))
        self.assertEqual(auto_context(GEMMA, 3550670554, DEVICE), 131072)
        self.assertEqual(auto_context(GEMMA, 3550670554, DEVICE, attachments=True), 8192)
        self.assertEqual(auto_context(GEMMA | {"max_position_embeddings": 4096}, 1, DEVICE), 4096)
        self.assertEqual(auto_context(QWEN | {"n_positions": 2048}, 1, DEVICE), 2048)
        self.assertEqual(auto_context(QWEN | {"max_position_embeddings": 1024}, 1, {}), 1024)
        self.assertEqual(auto_context({"text_config": {"max_seq_len": 512}}, 0, DEVICE), 512)

    def test_budget_and_unknowns(self):
        small = DEVICE | {"memory_size": 8 * GIB}
        self.assertTrue(8192 < auto_context(QWEN, GIB, small) < 32768)
        self.assertEqual(auto_context(QWEN, 8 * GIB, small), 8192)
        for config in ({}, {"max_position_embeddings": 100000}, {"text_config": None},
                       QWEN | {"num_hidden_layers": -3}, QWEN | {"max_position_embeddings": "bad"}):
            self.assertEqual(auto_context(config, GIB, DEVICE), 8192)
        self.assertEqual(auto_context(QWEN, GIB, {}), 8192)
        self.assertEqual(auto_context(QWEN, GIB, DEVICE | {"max_recommended_working_set_size": GIB}), 8192)

    def test_exact_prompt_and_reserved_reply(self):
        r = Runner.__new__(Runner)
        r.context = 32768
        r.tokenizer = SimpleNamespace(apply_chat_template=lambda *a, **k: [8] * (32000 + bool(k.get("tools"))))
        self.assertEqual(len(r.prepare([], 768)), 32000)
        with self.assertRaisesRegex(PromptTooLong, "32,000 tokens plus 769.*32,768"):
            r.prepare([], 769)
        with self.assertRaises(PromptTooLong):
            r.prepare([], 768, tools=[{}])
