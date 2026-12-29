"""MLX Pro worker. The Mac app only passes paths and settings, never prompts in argv."""
from pathlib import Path
import json
import os
import sys
import time
import threading

sys.path.insert(0, str(Path(__file__).resolve().parent))
from library import check_model, event, download

def watch_parent():
    pid = os.getppid()
    def watch():
        while True:
            time.sleep(2)
            if os.getppid() != pid:
                os._exit(1)
    threading.Thread(target=watch, daemon=True).start()

def main(args):
    cmd, *rest = args
    if cmd == "node":
        import cluster
        return cluster.node()
    watch_parent()
    if cmd == "share":
        import sharing
        return sharing.run(rest[0], int(rest[1]))
    if cmd == "download":
        return download(*rest)
    if cmd == "update":
        repo, revision, previous = rest
        return download(repo, revision, previous=previous)
    if cmd == "check-chat":
        # Use a fixed, private prompt and the same engines as Chat. No listener or tool access.
        folder = check_model(rest[0])
        messages = [{"role": "user", "content": "Say hello in one short sentence."}]
        if rest[1] == "media":
            from media import respond
            answered = respond(folder, {"messages": messages, "limit": 32})
        else:
            from inference import Runner
            runner = Runner(folder)
            prompt = runner.prepare(messages, 32)
            answered = bool("".join(step.text for step in runner.generate(prompt, 32)).strip())
        if not answered:
            raise ValueError("The model loaded but returned no text for a short test prompt.")
        return event("checked")
    if cmd == "cluster":
        import cluster
        import base64
        return cluster.launch(Path(rest[0]), json.loads(base64.b64decode(rest[1])), int(rest[2]), rest[3])
    if cmd == "train":
        import train
        stream = sys.stdin.buffer if rest[1] in ("-", ":reviewed:") else None
        return train.run(Path(rest[0]), Path(rest[1]), int(rest[2]), int(rest[3]), float(rest[4]),
                         stream=stream, reviewed=rest[1] == ":reviewed:")
    if cmd == "compare":
        from compare import compare
        return compare(Path(rest[0]), Path(rest[1]), json.load(sys.stdin)["question"])
    if cmd == "serve":
        import tool_secrets
        tool_secrets.activate(tool_secrets.from_app())
        from inference import Runner
        folder = check_model(rest[0])
        event("progress", text="Loading local weights")
        adapter = rest[2] if len(rest) > 2 else None
        runner = Runner(folder, adapter)
        if adapter:
            from training_quality import check_older_run, ReplyCheckFailed
            event("progress", text="Checking the add-on before use…")
            try:
                check_older_run(runner, adapter)
            except ReplyCheckFailed as exc:
                # Do not start a listener, switch models, or submit the pending question.
                return event("addon_failed", text=str(exc))
        return runner.serve(int(rest[1]), folder.name)
    raise ValueError("Invalid app command.")

if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Exception as exc:
        event("error", text=str(exc) or type(exc).__name__)
        sys.exit(1)
