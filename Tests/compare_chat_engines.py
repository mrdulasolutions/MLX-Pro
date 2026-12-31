# /// script
# requires-python = ">=3.12,<3.13"
# dependencies = ["llama-index-core==0.14.26", "llama-index-llms-openai-like==0.9.0"]
# ///
"""Compare stock LlamaIndex engines with the installed local chat API.

Run from an isolated environment. One fictional page and a fresh conversation
per strategy hold retrieval constant. These are observations, not accuracy scores.
"""
import json
from pathlib import Path
import socket
import subprocess
import sys
import tempfile

PROJECT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(PROJECT / "Runtime"))
import library

CONNECT = socket.socket.connect


def loopback(sock, address):
    if isinstance(address, tuple) and address[0] not in ("localhost", "127.0.0.1", "::1"):
        raise OSError("External connections are disabled in this benchmark")
    return CONNECT(sock, address)


NOTICE = """RIVER OFFICE SERVICES
Permit ID number:
P-512987
Person to contact:
Name: Alex Example
ID number: 9155724
Phone: 555-0111
Permit status:
Approved
Effective date:
May 8, 2023
Fee waived:
Yes
Renewal authorized:
No
Dear Applicant,
We determined that you are authorized to operate an outdoor stand for the period stated on this notice. Your license will expire twelve months after the effective date. This letter does not authorize a renewal."""

QUESTIONS = [
    "What is this document?", "What is the permit ID number?", "What other information matters?",
    "Is this permit valid today?", "Are you sure about that?", "It says fee waived is yes",
    "Does that mean renewal is authorized?",
]


def compare(ready):
    from llama_index.core import Settings, SummaryIndex
    from llama_index.core.schema import TextNode
    from llama_index.core.chat_engine import (
        CondenseQuestionChatEngine, CondensePlusContextChatEngine, ContextChatEngine,
    )
    from llama_index.core.query_engine import CitationQueryEngine
    from llama_index.llms.openai_like import OpenAILike
    from llama_index.core.memory import ChatMemoryBuffer

    # No hosted tokenizer download. The server checks the exact token budget.
    Settings.tokenizer = lambda text: text.split()
    Settings.llm = OpenAILike(
        model=ready["model"], api_base=f"http://127.0.0.1:{ready['port']}/v1",
        api_key=ready["key"], is_chat_model=True, is_function_calling_model=False,
        context_window=ready["context"], temperature=0.0, max_tokens=180, max_retries=0
    )
    index = SummaryIndex(nodes=[TextNode(text=NOTICE)])
    for engine in [CondenseQuestionChatEngine, ContextChatEngine, CondensePlusContextChatEngine]:
        print(ready["model"], engine.__name__, flush=True)
        if engine == CondenseQuestionChatEngine:
            options = dict(query_engine=CitationQueryEngine.from_args(index, llm=Settings.llm))
        else:
            options = dict(retriever=index.as_retriever())
        memory = ChatMemoryBuffer.from_defaults(token_limit=4096, tokenizer_fn=Settings.tokenizer)
        chat = engine.from_defaults(llm=Settings.llm, memory=memory, **options)
        last = None
        for n, question in enumerate(QUESTIONS):
            answer = chat.chat(question)
            value = str(answer).strip()
            print(n + 1, "repeat" if last == value else "new", len(answer.source_nodes), repr(value), flush=True)
            last = value


def run(model):
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(HOME=tmp, PATH="/usr/bin:/bin", LANG="en_US.UTF-8")
        args = [library.ENGINE / "bin/python", "-IBu", PROJECT / "Runtime/engine.py", "serve", model, "0"]
        server = subprocess.Popen(args, stdout=subprocess.PIPE, stdin=subprocess.DEVNULL, text=True, env=env)
        try:
            for line in server.stdout:
                result = json.loads(line)
                if result["event"] == "ready":
                    compare(result)
                    return
                if result["event"] == "error":
                    raise RuntimeError(result["text"])
            raise RuntimeError("The local server did not start")
        finally:
            server.terminate()
            try:
                server.wait(timeout=8)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()


if __name__ == "__main__":
    socket.socket.connect = loopback
    for name in ("mlx-community--Qwen3-0.6B-4bit", "mlx-community--gemma-4-e2b-it-4bit"):
        path = library.MODELS / name
        if not path.is_dir():
            raise SystemExit(f"Missing local model: {name}")
        run(path)
