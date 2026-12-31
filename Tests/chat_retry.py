"""Loopback-only fixture for native Chat's one retry, independent of model output."""
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
import subprocess
import sys
import threading

COPY = "This is a long answer about the railway station and the old town square."


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        assert self.path == "/v1/chat/completions" and body["stream"] and "mlx_tools" not in body
        messages = body["messages"]
        assert [m["role"] for m in messages] == ["user", "assistant", "user"]
        prompt = messages[-1]["content"]
        self.server.prompts.append(prompt)
        if "delay" in prompt and len(self.server.prompts) == 6:
            self.server.cancel.wait(timeout=5)
            return
        text = "The park is across the river." if len(self.server.prompts) == 2 else COPY
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for chunk, finish in [(text, None), ("", "stop")]:
            packet = {"choices": [{"index": 0, "delta": {"content": chunk}, "finish_reason": finish}]}
            self.wfile.write(("data: " + json.dumps(packet) + "\n\n").encode())
        self.wfile.write(b"data: [DONE]\n\n")


if __name__ == "__main__":
    with HTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.prompts = []
        server.cancel = threading.Event()
        worker = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
        worker.start()
        try:
            subprocess.run(sys.argv[1:], env=dict(os.environ, RETRY_PORT=str(server.server_port),
                                               RETRY_ANSWER=COPY), check=True)
        finally:
            server.cancel.set()
            server.shutdown()
            worker.join()
        assert len(server.prompts) == 6, server.prompts
        for first, retry in zip(server.prompts[::2], server.prompts[1::2]):
            assert first != retry and retry.endswith(first), server.prompts
        print("PASS one revised request per copy, no extra calls")
