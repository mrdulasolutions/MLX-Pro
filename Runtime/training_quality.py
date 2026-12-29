"""Local training checks. Return only reasons and counts to the app."""
import json
from pathlib import Path
import re


CHECK_VERSION = 2
CONTROL_QUESTIONS = (
    "What is two plus two? Answer briefly.",
    "Name the capital of France in one word.",
    "What color is a ripe banana?",
)


class ReplyCheckFailed(ValueError):
    """An observed bad reply, separate from a load, memory or template error."""


def looping(text):
    # A trailing newline can belong to the repeated unit or follow the loop.
    tail = text[-1536:]
    return _repeated_tail(tail) or (bool(tail) and tail[-1].isspace() and _repeated_tail(tail.rstrip()))


def _repeated_tail(tail):
    # Exact repeated suffix only. Avoid treating ordinary punctuation, separators
    # and runs of whitespace as broken prose. Bound work on long outputs.
    if len(tail) < 36:
        return False
    for width in range(1, min(len(tail) // 3, 512) + 1):
        if tail[-1] != tail[-1 - width] or tail[-1] != tail[-1 - width * 2]:
            continue
        count = max(3 if width >= 48 else 4 if width >= 12 else 6, (36 + width - 1) // width)
        unit = tail[-width:]
        if len(tail) >= width * count and tail.endswith(unit * count) and any(c.isalnum() for c in unit):
            return True
    return False


def issue(value):
    value = value.strip()
    if "\ufffd" in value or re.search(r"[\ue000-\uf8ff]", value):
        return "Some text looks damaged. Check the source and rewrite the answer."
    if looping(value):
        return "Text repeats over and over. Replace it with a clear answer."
    if (len(value) >= 20 and re.fullmatch(r"[a-zA-Z0-9._/-]+", value) and
            sum(c.isdigit() for c in value) >= len(value) * 0.45):
        return "The answer looks like a long ID. Explain what it means or leave this example out."
    return None


def check_splits(rows):
    questions = {}
    for split in ("train", "valid"):
        for index, row in enumerate(rows[split], 1):
            location = f"{split}.jsonl line {index}"
            if "text" in row:
                key = ("text", row["text"].strip())
                answer = row["text"]
            else:
                turns = row.get("messages") or [
                    {"role": "user", "content": row["prompt"]},
                    {"role": "assistant", "content": row["completion"]},
                ]
                # Keep case significant for code examples.
                key = tuple((m["role"], m["content"].strip()) for m in turns[:-1])
                answer = turns[-1]["content"]
                if not row.get("tools"):
                    for field in (turns[-2]["content"], answer):
                        reason = issue(field)
                        if reason:
                            raise ValueError(f"Check {location}. {reason}")
            if key in questions:
                other, prior = questions[key]
                if other != split:
                    raise ValueError(f"Check {location}. Use a different question to check the model. This one is in training.")
                if prior != answer.strip():
                    raise ValueError(f"Check {location}. The same question has two different answers.")
            questions[key] = (split, answer.strip())


def answer_loss(model, batch, lengths):
    """MLX LM supplies [first target index, unpadded token count]."""
    import mlx.core as mx
    import mlx.nn as nn
    logits = model(batch[:, :-1])
    targets = batch[:, 1:]
    positions = mx.arange(1, targets.shape[1] + 1)
    use = (positions >= lengths[:, 0:1]) & (positions < lengths[:, 1:])
    ce = nn.losses.cross_entropy(logits, targets)
    count = use.sum()
    return mx.where(use, ce, 0).astype(mx.float32).sum() / count, count


def read_reply(parts):
    output = ""
    limited = False
    for part in parts:
        output += part.text
        limited = part.finish_reason == "length"
        if looping(output):
            return output, "loop"
    if not output.strip():
        return "", "empty"
    return output, "length" if limited else "stop"


def check_replies(runner, examples=()):
    """Look for collapsed output, without grading knowledge or logging replies."""
    controls = [[dict(role="user", content=question)] for question in CONTROL_QUESTIONS]
    answers = set()
    for index, messages in enumerate([*controls, *examples]):
        tokens = runner.prepare(messages, 96)
        text, reason = read_reply(runner.generate(tokens, 96))
        if reason in ("empty", "loop"):
            raise ReplyCheckFailed("This add-on gave an empty reply." if reason == "empty"
                                   else "This add-on kept repeating text.")
        if index < len(controls):
            answers.add(" ".join(text.casefold().split()))
    if len(answers) == 1:
        raise ReplyCheckFailed("This add-on gave the same answer to three different questions.")
    return len(controls) + len(examples)


def check_older_run(runner, path):
    # Never rewrite a user's existing add-on. Check older runs once per load.
    try:
        info = json.loads((Path(path) / "mlx-pro.json").read_bytes())
    except (OSError, ValueError):
        info = None
    if isinstance(info, dict) and info.get("replyCheckVersion") == CHECK_VERSION:
        return
    check_replies(runner)


def check_saved(model, path, prompts):
    """Load the actual staging files exactly as Chat does. Do not expose test answers."""
    from inference import Runner
    try:
        return check_replies(Runner(model, str(path)), prompts)
    except ReplyCheckFailed as exc:
        raise ValueError(f"{exc} It wasn’t saved. Check your examples or try fewer steps.") from None
