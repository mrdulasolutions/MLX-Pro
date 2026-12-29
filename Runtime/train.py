"""Local adapter training. Validate a single snapshot before making any changes."""
from contextlib import contextmanager
from datetime import datetime
import json
import math
import os
from pathlib import Path
import signal
import stat
import tempfile
import threading
import gc
import uuid

from library import check_model, ADAPTERS, event
from training_quality import CHECK_VERSION, answer_loss, check_saved, check_splits


MAX_TOKENS = 512


def _text(value):
    return isinstance(value, str) and bool(value.strip()) and "\0" not in value


def _format(row, location):
    if not isinstance(row, dict):
        raise ValueError(f"{location} needs one JSON object.")
    formats = row.keys() & {"text", "messages", "prompt"}
    if len(formats) != 1 or ("prompt" in formats) != ("completion" in row):
        raise ValueError(f"{location} needs text, messages, or a prompt and completion.")
    kind = next(iter(formats))
    if kind == "messages":
        turns = row[kind]
        if not isinstance(turns, list) or not turns:
            raise ValueError(f"{location} needs a question and an answer.")
        expected = "user"
        for index, turn in enumerate(turns):
            if not isinstance(turn, dict) or not _text(turn.get("content")):
                raise ValueError(f"{location} has a missing or empty message.")
            if not index and turn.get("role") == "system":
                continue
            if turn.get("role") != expected:
                raise ValueError(f"{location} needs a {expected} message at position {index + 1}.")
            expected = "assistant" if expected == "user" else "user"
        if turns[-1]["role"] != "assistant":
            raise ValueError(f"{location} must end with an answer from the assistant.")
    elif kind == "prompt":
        if not _text(row[kind]) or not _text(row["completion"]):
            raise ValueError(f"{location} needs both a prompt and an answer.")
    elif not _text(row[kind]):
        raise ValueError(f"{location} needs some text.")
    return kind


def _read_examples(rows, name):
    examples, first = [], None
    for line, raw in enumerate(rows, 1):
        location = f"{name} line {line}"
        try:
            row = json.loads(raw.decode("utf-8"))
        except (ValueError, RecursionError):
            raise ValueError(f"Check {location}. Use one JSON object per line in UTF-8.") from None
        kind = _format(row, location)
        if first and kind != first:
            raise ValueError(f"{location} uses a different format. Use one format per file.")
        first = kind
        examples.append(row)
    if not examples:
        raise ValueError(f"{name} is empty. Add at least one example.")
    return examples


def dataset(path):
    """Read only the two local splits we use. Never resolve a dataset ID online."""
    splits = {"train": [], "valid": []}
    for split in splits:
        file = Path(path) / f"{split}.jsonl"
        try:
            fd = os.open(file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        except FileNotFoundError:
            if split == "valid":
                continue
            raise ValueError("Choose a folder that contains train.jsonl.") from None
        except OSError:
            raise ValueError(f"Use a readable local copy of {file.name}.") from None
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            os.close(fd)
            raise ValueError(f"Choose a regular file for {file.name}.")
        with os.fdopen(fd, "rb") as rows:
            splits[split] = _read_examples(rows, file.name)
    return splits


class _Examples(list):
    """MLX LM's CacheDataset expects process(row). Reuse the exact tokens we checked."""
    @staticmethod
    def process(row):
        return row


def _prepare(rows, tokenizer, split, limit=MAX_TOKENS):
    prepared = _Examples()
    for line, row in enumerate(rows, 1):
        location = f"{split}.jsonl line {line}"
        try:
            if "text" in row:
                tokens = tokenizer.encode(row["text"])
                end = tokenizer.eos_token_id
                if tokens and end is not None and tokens[-1] != end:
                    tokens.append(end)
                offset = 0
            else:
                messages = row.get("messages") or [
                    {"role": "user", "content": row["prompt"]},
                    {"role": "assistant", "content": row["completion"]},
                ]
                # Match the app's generation prompt. Templates can add hidden
                # reasoning markers, so verify the prefix before masking it.
                options = {"enable_thinking": False, "tokenize": True}
                if row.get("tools"):
                    options["tools"] = row["tools"]
                prefix = tokenizer.apply_chat_template(messages[:-1], add_generation_prompt=True, **options)
                tokens = tokenizer.apply_chat_template(messages, add_generation_prompt=False, **options)
                offset = len(prefix)
                if not offset or tokens[:offset] != prefix:
                    raise ValueError
        except Exception:
            raise ValueError(f"This model can’t read {location}. Check the messages or choose a different text model.") from None
        if len(tokens) > limit:
            raise ValueError(f"Shorten {location}. It uses {len(tokens)} tokens. The limit is {limit}, including the model’s formatting.")
        if len(tokens) < 2 or offset >= len(tokens):
            raise ValueError(f"Add a longer answer or more text to {location}.")
        prepared.append((tokens, offset))
    return prepared


@contextmanager
def _staging(folder):
    # Process.terminate() sends SIGTERM. Let the context clean up even during a save.
    def cancel(*_):
        raise SystemExit(0)

    main = threading.current_thread() is threading.main_thread()
    if main:
        previous = signal.signal(signal.SIGTERM, cancel)
    try:
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=".training-", dir=folder) as scratch:
            yield Path(scratch) / "adapter"
    finally:
        if main:
            signal.signal(signal.SIGTERM, previous)


def _metric(value):
    if not math.isfinite(value):
        raise ValueError("Training hit a math error. Try a lower learning rate.")
    return round(value, 5)


def _inputs(folder, stream, reviewed):
    if stream is None:
        return dataset(folder)
    if not reviewed:
        return {"train": _read_examples(stream, "train.jsonl"), "valid": []}
    # The app sends a private JSON envelope over stdin. Validation examples
    # have no path into the optimizer, export, saved config or adapter metadata.
    source = json.load(stream)
    def split(name):
        return _read_examples((json.dumps(row).encode() for row in source[name]), name + ".jsonl")
    return {"train": split("train"), "valid": split("valid") if source["valid"] else []}


def _probes(rows):
    prompts = []
    for row in (rows["valid"] or rows["train"])[:1]:
        if "messages" in row and not row.get("tools"):
            prompts.append(row["messages"][:-1])
        elif "prompt" in row:
            prompts.append([dict(role="user", content=row["prompt"])])
    return prompts


def run(model, folder, steps, layers, rate, out=ADAPTERS, *, stream=None, reviewed=False):
    if not (1 <= steps <= 10000 and 1 <= layers <= 32 and 1e-7 <= rate <= .001):
        raise ValueError("Check the number of steps, layers and learning rate.")
    rows = _inputs(folder, stream, reviewed)
    check_splits(rows)
    probes = _probes(rows)
    model = check_model(model)
    from mlx_lm import lora
    from mlx_lm.utils import load
    import numpy as np
    import mlx.core as mx

    event("progress", text="Checking the model and your examples…")
    try:
        network, tokenizer, config = load(str(model), tokenizer_config={"trust_remote_code": False},
                                         lazy=True, return_config=True, trust_remote_code=False)
        available = len(network.layers)
        context = (config.get("text_config") or config).get("max_position_embeddings") or MAX_TOKENS
        if not available or not isinstance(context, int) or context < 2:
            raise ValueError
    except Exception:
        raise ValueError("This model can’t open for training. Choose a supported MLX text model.") from None
    if layers > available:
        raise ValueError(f"This model has {available} layers. Choose fewer layers in training settings.")
    limit = min(MAX_TOKENS, context)
    training = _prepare(rows["train"], tokenizer, "train", limit)
    validation = _prepare(rows["valid"], tokenizer, "valid", limit)
    masked = "text" not in rows["train"][0]
    del rows

    counts = {"examples": len(training), "validationExamples": len(validation)}
    target = Path(out) / (datetime.now().strftime("%Y-%m-%d %H.%M") + " · " + uuid.uuid4().hex[:8])
    with _staging(Path(out)) as stage:
        options = lora.CONFIG_DEFAULTS | dict(
            model=str(model), data="Local examples", train=True, mask_prompt=masked,
            num_layers=layers, iters=steps, batch_size=1, max_seq_length=limit, steps_per_report=1,
            learning_rate=rate, steps_per_eval=max(1, len(training)), val_batches=-1, save_every=steps + 1,
            grad_checkpoint=True, adapter_path=str(stage))
        np.random.seed(options["seed"])
        mx.random.seed(options["seed"])
        event("progress", text="Training the add-on…", **counts)
        try:
            quality = _fit(network, training, validation, options, stage)
        except (AttributeError, KeyError, TypeError, NotImplementedError):
            raise ValueError("This model does not support this training setup. Try another text model.") from None
        if not (stage / "adapters.safetensors").is_file():
            raise RuntimeError("Training ended before the add-on was saved.")
        del network, tokenizer, training, validation
        gc.collect()
        mx.clear_cache()
        event("progress", text="Checking the saved add-on for broken replies…")
        quality["replyChecks"] = check_saved(model, stage, probes)
        quality["replyCheckVersion"] = CHECK_VERSION
        metadata = {"base": str(model), "steps": steps, "layers": layers, "learningRate": rate,
                    "maskPrompt": masked, **counts, **quality}
        (stage / "mlx-pro.json").write_text(json.dumps(metadata), encoding="utf-8")
        stage.rename(target)
    event("trained", path=str(target), **counts, **quality)


def _fit(network, training, validation, options, stage):
    """Use the MLX LM trainer's loss hook. Checkpoints are private until verified."""
    import mlx.core as mx
    import mlx.optimizers as optim
    from mlx.utils import tree_flatten
    from mlx_lm import lora
    steps = options["iters"]
    stage.mkdir()
    adapter = stage / "adapters.safetensors"
    best = stage / "best.safetensors"
    network.freeze()
    lora.linear_to_lora_layers(network, options["num_layers"], options["lora_parameters"])
    lora.save_config(options, stage / "adapter_config.json")
    train_set = lora.CacheDataset(training)
    valid_set = lora.CacheDataset(validation)
    args = lora.TrainingArgs(batch_size=1, iters=steps, val_batches=-1, steps_per_report=1,
                             steps_per_eval=options["steps_per_eval"], steps_per_save=steps + 1,
                             adapter_file=adapter, max_seq_length=options["max_seq_length"], grad_checkpoint=True)

    class Metrics(lora.TrainingCallback):
        baseline = None
        lowest = math.inf
        chosen = 0

        def on_train_loss_report(self, info):
            event("step", step=info["iteration"], loss=_metric(info["train_loss"]),
                  rate=round(info["tokens_per_second"], 1), fraction=info["iteration"] / steps)

        def on_val_loss_report(self, info):
            # MLX reports validation BEFORE each scheduled update, starting at zero.
            point, loss = info["iteration"], _metric(info["val_loss"])
            event("validation", loss=loss)
            if point == 0:
                self.baseline = loss
            elif loss < self.lowest:
                self.lowest, self.chosen = loss, point
                if point < steps:
                    mx.save_safetensors(str(best), dict(tree_flatten(network.trainable_parameters())))

    metrics = Metrics()
    # MLX LM 0.32.2 wraps the layer class for gradient checkpointing. Restore
    # its call method before reloading the saved model for ordinary inference.
    layer = type(network.layers[0])
    original = layer.__call__
    try:
        lora.train(model=network, optimizer=optim.Adam(learning_rate=options["learning_rate"]),
                   train_dataset=train_set, val_dataset=valid_set, args=args, loss=answer_loss,
                   training_callback=metrics)
        if validation:
            loss = lora.evaluate(network, valid_set, batch_size=1, num_batches=-1,
                                 max_seq_length=args.max_seq_length, loss=answer_loss)
            metrics.on_val_loss_report({"iteration": steps, "val_loss": loss})
    finally:
        layer.__call__ = original
    if not validation:
        return {"selectedStep": steps}
    if metrics.baseline is None or metrics.lowest >= metrics.baseline:
        raise ValueError("The model didn’t improve on your check examples. No add-on was saved. "
                         "Review the answers or add more varied examples.")
    if metrics.chosen < steps:
        best.replace(adapter)
    else:
        best.unlink(missing_ok=True)
    event("validation", loss=metrics.lowest)
    return {"selectedStep": metrics.chosen, "originalLoss": metrics.baseline, "selectedLoss": metrics.lowest}
