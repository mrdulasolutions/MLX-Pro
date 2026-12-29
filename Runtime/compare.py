"""One question, two local replies. Use one model at a time, with no server or tools."""
import gc
import json
import library
from library import event
from training_quality import read_reply


def compare(model, adapter, question):
    if not isinstance(question, str) or not question.strip() or len(question.encode()) > 8192:
        raise ValueError("Ask a short question to compare the answers.")
    if adapter.is_symlink() or adapter.resolve().parent != library.ADAPTERS.resolve():
        raise ValueError("Choose a version you trained on this Mac.")
    info = adapter / "mlx-pro.json"
    if not info.exists():
        info = adapter / "brasswing.json"
    if (not (adapter / "adapters.safetensors").is_file() or
            json.loads(info.read_text()).get("base") != str(model)):
        raise ValueError("Choose a version made for this model.")
    library.check_model(model)
    import mlx.core as mx
    from inference import Runner
    messages = [dict(role="user", content=question.strip())]
    for name, path in (("original", None), ("trained", str(adapter))):
        event("progress", text=f"Asking the {name} model…")
        runner = Runner(model, path)
        prompt = runner.prepare(messages, 256)
        answer, reason = read_reply(runner.generate(prompt, 256))
        event("comparison", version=name, answer=answer, limited=reason == "length", reason=reason)
        del runner
        gc.collect()
        mx.clear_cache()
    event("compared")
