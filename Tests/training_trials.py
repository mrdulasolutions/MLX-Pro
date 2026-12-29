"""Small reproducible LoRA regression test. Reads installed weights. Writes only to a temporary directory."""
import gc
import io
import json
from pathlib import Path
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
from library import MODELS
import mlx.core as mx
from inference import Runner
from train import run
from training_quality import read_reply

questions = ["What is the project called?", "What is the name of the project?",
             "What did we name our project?", "Which name did we pick for our project?"]
holdout = "What name did we give the project?"
answer = "The name of the project is Apricot."
data = dict(train=[dict(prompt=q, completion=answer) for q in questions],
            valid=[dict(prompt=holdout, completion=answer)])
probes = ["Which name did our project get?", "What is the project name?",
          "What is two plus two?", "What color is a ripe banana?", "Which city is the capital of France?"]
base = MODELS / ("mlx-community--" + (sys.argv[1] if len(sys.argv) > 1 else "Qwen3-0.6B-4bit"))


def check(path):
    r = Runner(base, path)
    scores = []
    for q, words in zip(probes, [("apricot",), ("apricot",), ("four", "4"), ("yellow",), ("paris",)]):
        text, status = read_reply(r.generate(r.prepare([dict(role="user", content=q)], 96), 96))
        scores.append(status == "stop" and any(word in text.lower() for word in words))
    print("RESULT", "recall", sum(scores[:2]), "/2 controls", sum(scores[2:]), "/3")


if __name__ == "__main__":
    print("BASE")
    check(None)
    for steps, rate in [(8, 1e-5), (16, 1e-5), (8, 5e-5), (16, 5e-5), (16, 1e-4)]:
        gc.collect()
        mx.clear_cache()
        with tempfile.TemporaryDirectory() as tmp:
            print("TRIAL", steps, rate)
            try:
                run(base, None, steps, 4, rate, out=tmp, reviewed=True,
                    stream=io.BytesIO(json.dumps(data).encode()))
                adapter = next(Path(tmp).iterdir())
                report = json.loads((adapter / "mlx-pro.json").read_bytes())
                print("BEST", report["selectedStep"], "loss", report["originalLoss"], "to", report["selectedLoss"])
                check(str(adapter))
            except ValueError as exc:
                print("REJECTED", str(exc))
