"""Local-only ACL, MCP dispatch and model-loop regression checks."""
import copy
import hashlib
import http.client
import json
from pathlib import Path
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "Runtime"))
from inference import Handler, LocalServer
import library
import mcp_client
import tool_secrets
from tool_policy import Access, PromptTooLong, ToolError, ToolSession, tool_ids

OWNER = "test-owner"
USER = "test-bearer"
ID = "test/search"
CALL = '<tool_call>{"name":"search","arguments":{"q":"moon"}}</tool_call>'


def tool(name):
    return {"name": name, "description": "Lookup", "inputSchema": {"type": "object"}}


def policy():
    return {"servers": [
        {"id": "test", "name": "Maps", "transport": "http", "credentialID": "local",
         "enabled": True, "tools": [tool("search"), tool("read"), tool("write")], "allowed": ["search", "read"]},
        {"id": "off", "name": "Disabled", "transport": "http", "credentialID": "other",
         "enabled": False, "tools": [tool("search")], "allowed": ["search"]}],
        "users": [{"id": "user", "name": "Reader", "enabled": True,
                   "tokenHash": hashlib.sha256(USER.encode()).hexdigest(),
                   "grants": [ID, "test/write", "off/search"]}]}


class Runner:
    group = None

    def __init__(self):
        self.tokenizer = SimpleNamespace(has_chat_template=True, has_tool_calling=True,
            tool_call_start="<tool_call>", tool_call_end="</tool_call>",
            tool_parser=lambda text, tools: json.loads(text))
        self.replies = [CALL, "Moon result."]
        self.prompts = []
        self.before_generation = lambda: None

    def prepare(self, messages, limit, tools=None):
        self.prompts.append(copy.deepcopy((messages, limit, tools)))
        return [1, 2]

    def generate(self, prompt, limit):
        self.before_generation()
        reply = self.replies.pop(0)
        for index, char in enumerate(reply[:limit]):
            done = index + 1 == min(len(reply), limit)
            reason = "stop" if len(reply) < limit else "length"
            yield SimpleNamespace(text=char, generation_tokens=index + 1, prompt_tokens=len(prompt),
                                  finish_reason=reason if done else None, generation_tps=70, peak_memory=1)


class ToolPolicyTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.path = root / "Tools" / "access.json"
        self.path.parent.mkdir()
        self.rules = policy()
        self.save()
        self.enterContext(patch.object(library, "ROOT", root))
        self.enterContext(patch.object(tool_secrets, "_connections", {
            "other": {"id": "off", "transport": "http", "url": "https://other.invalid/"},
            "local": {"id": "test", "transport": "http", "url": "https://fixture.invalid/",
                      "token": "private-token"}}))
        self.invoke = self.enterContext(patch.object(mcp_client, "call_tool", return_value={
            "content": [{"type": "text", "text": "Moon result."}, {"type": "image", "data": "ignored-image"}]
        }))
        self.enterContext(patch("inference.event"))
        self.runner = Runner()
        self.body = {"model": "local", "messages": [{"role": "user", "content": "look up moon"}],
                     "mlx_tools": [ID]}

    def save(self):
        self.path.write_text(json.dumps(self.rules))
        self.path.chmod(0o600)

    def listen(self):
        server = LocalServer(("127.0.0.1", 0), Handler)
        self.addCleanup(server.server_close)
        server.runner, server.key, server.name = self.runner, OWNER, "local"
        self.port = server.server_port
        worker = threading.Thread(target=server.serve_forever, args=(0.01,), daemon=True)
        worker.start()
        self.addCleanup(worker.join, 2)
        self.addCleanup(server.shutdown)

    def request(self, path="/v1/chat/completions", body=None, token=USER, headers=None):
        client = http.client.HTTPConnection("127.0.0.1", self.port, timeout=4)
        try:
            client.request("GET" if body is None else "POST", path,
                           json.dumps(body) if body is not None else None,
                           {"Authorization": "Bearer " + token, **(headers or {})})
            res = client.getresponse()
            payload = res.read().decode()
            if res.getheader("Content-Type") == "text/event-stream":
                self.assertTrue(payload.endswith("data: [DONE]\n\n"))
                return res.status, [json.loads(line[6:]) for line in payload.splitlines() if line.startswith("data: {")]
            return res.status, json.loads(payload)
        finally:
            client.close()

    def test_discovery_and_calls(self):
        self.listen()
        for key, expect in [(USER, [ID]), (OWNER, [ID, "test/read"])]:
            code, response = self.request("/v1/tools", token=key)
            self.assertEqual(code, 200)
            self.assertTrue(response["tools_supported"])
            self.assertEqual([tool["id"] for tool in response["data"]], expect)
            self.assertNotIn("private-token", json.dumps(response))
            self.assertNotIn("credentialID", json.dumps(response))
            for name in ["test/write", "off/search", "unknown", "off"]:
                self.assertEqual(self.request("/v1/tools/call", {"tool": name, "arguments": {}}, key)[0], 403)
        self.assertEqual(self.request("/v1/tools/call", {"tool": "test/read", "arguments": {}})[0], 403)
        self.assertEqual(self.request("/v1/tools/call", {"tool": ID, "arguments": {}, "url": "no"})[0], 400)
        self.invoke.assert_not_called()
        code, result = self.request("/v1/tools/call", {"tool": ID, "arguments": {"q": "moon"}})
        self.assertEqual((code, result), (200, self.invoke.return_value))
        server, name, args = self.invoke.call_args.args
        self.assertEqual((server["token"], name, args), ("private-token", "search", {"q": "moon"}))

    def test_live_grants_authentication_and_invalid_policy(self):
        self.listen()
        self.assertEqual(self.request("/v1/tools", token="wrong")[0], 401)
        self.assertEqual(self.request("/v1/tools", headers={"Origin": "https://fixture.invalid"})[0], 401)
        self.assertEqual(self.request("/v1/models")[0], 200)
        self.rules["users"][0]["grants"] = []
        self.save()
        self.assertEqual(self.request("/v1/tools")[1]["data"], [])
        self.assertEqual(self.request(body=self.body)[0], 403)
        self.rules["users"][0]["enabled"] = False
        self.save()
        self.assertEqual(self.request("/v1/models")[0], 401)
        self.path.chmod(0o644)
        self.assertEqual(self.request("/v1/tools", token=OWNER)[0], 503)
        self.assertEqual(self.request("/v1/models", token=OWNER)[0], 200)
        self.path.unlink()
        self.assertEqual(self.request("/v1/tools", token=OWNER)[1]["data"], [])
        self.invoke.assert_not_called()

    def test_credentials_unavailable_and_failures(self):
        self.listen()
        with patch.object(tool_secrets, "_connections", {}):
            self.assertEqual(self.request("/v1/tools")[1]["data"], [])
            self.assertEqual(self.request(body=self.body)[0], 403)
        self.rules["servers"][0]["credentialID"] = []
        self.save()
        self.assertEqual(self.request("/v1/tools")[1]["data"], [])
        self.rules["servers"][0]["credentialID"] = "local"
        self.save()
        self.invoke.side_effect = ValueError("private-token")
        status, response = self.request("/v1/tools/call", {"tool": ID, "arguments": {}})
        self.assertEqual(status, 502)
        self.assertNotIn("private-token", json.dumps(response))

    def test_model_round_trip_and_accounting(self):
        self.listen()
        status, reply = self.request(body=self.body)
        self.assertEqual(status, 200, reply)
        message = reply["choices"][0]["message"]
        self.assertEqual(message, {"role": "assistant", "content": "Moon result.", "mlx_tools_used": [ID]})
        self.invoke.assert_called_once()
        self.assertEqual(reply["usage"]["completion_tokens"], len(CALL) + len("Moon result."))
        history, remaining, tools = self.runner.prompts[1]
        self.assertEqual(remaining, 512 - len(CALL))
        self.assertEqual([t["function"]["name"] for t in tools], ["search"])
        self.assertEqual(history[-1]["role"], "tool")
        self.assertEqual(history[-1]["content"], "Moon result.")
        self.assertEqual(history[-1]["tool_call_id"], history[-2]["tool_calls"][0]["id"])
        self.assertNotIn("private-token", repr(self.runner.prompts))
        self.assertNotIn("ignored-image", repr(self.runner.prompts))

    def test_structured_result_without_text(self):
        self.listen()
        self.invoke.return_value = {"content": None, "structuredContent": {"temperature": 17}}
        self.assertEqual(self.request(body=self.body)[0], 200)
        self.assertEqual(json.loads(self.runner.prompts[1][0][-1]["content"]), {"temperature": 17})

    def test_sse_ordinary_and_explicit(self):
        self.listen()
        for explicit in [False, True]:
            self.runner.replies = [CALL, "Moon result."]
            body = self.body | {"stream": True}
            if not explicit:
                del body["mlx_tools"]
            status, chunks = self.request(body=body)
            self.assertEqual(status, 200)
            deltas = [c["choices"][0]["delta"] for c in chunks]
            self.assertEqual(deltas[0], {"role": "assistant"})
            self.assertEqual([d["mlx_tool"] for d in deltas if "mlx_tool" in d], [ID] if explicit else [])
            self.assertEqual("".join(d.get("content", "") for d in deltas), "Moon result." if explicit else CALL)
            self.assertEqual(chunks[-1]["choices"][0]["finish_reason"], "stop")
            self.assertEqual(self.invoke.call_count, int(explicit))
            self.assertNotIn("mlx_tool_result", json.dumps(chunks))

    def test_reviewed_chat_distinguishes_success_error_and_transport_failure(self):
        self.listen()
        body = self.body | {"stream": True, "mlx_review": True}
        for kind in ("ok", "error", "unreachable"):
            self.runner.replies = [CALL, "Moon result."]
            self.invoke.return_value = {"content": [{"type": "text", "text": "fixture-result"}], "isError": kind == "error"}
            self.invoke.side_effect = OSError("private diagnostic") if kind == "unreachable" else None
            with patch("inference.review"):
                status, events = self.request(body=body, token=OWNER)
            self.assertEqual(status, 200)
            deltas = [e["choices"][0]["delta"] for e in events if "choices" in e]
            self.assertEqual(deltas[1], {"mlx_tool": ID})
            result = deltas[2]["mlx_tool_result"]
            self.assertEqual(set(result), {"tool", "success", "duration_ms"})
            self.assertEqual((result["tool"], result["success"]), (ID, kind == "ok"))
            self.assertGreaterEqual(result["duration_ms"], 0)
            self.assertNotIn("private diagnostic", json.dumps(events))
            self.assertNotIn("fixture-result", json.dumps(events))
        self.invoke.reset_mock()
        self.runner.replies = ["No call was needed."]
        with patch("inference.review") as approve:
            _, events = self.request(body=body, token=OWNER)
        self.assertNotIn("mlx_tool", json.dumps(events))
        self.invoke.assert_not_called()
        approve.assert_not_called()

    def test_native_hint_ignores_document_and_preserves_approval_boundaries(self):
        server = self.rules["servers"][0]
        server["tools"] = [tool("docs_search"), tool("web_search"), tool("web_delete"), tool("unapproved")]
        server["tools"][1]["description"] = "Current results from the web. Private fixture description."
        server["allowed"] = ["docs_search", "web_search", "web_delete"]
        self.save()
        ids = ["test/" + name for name in server["allowed"]]
        chat = ToolSession(Access(None), ids, self.runner.tokenizer, review=lambda *_: None)
        messages = [{"role": "user", "content": "docs_search\n\nUser request:\nSearch the web for current releases."}]
        chat.prepare(self.runner, messages, 512)
        prepared, _, offered = self.runner.prompts[-1]
        self.assertEqual(prepared[0]["role"], "system")
        self.assertIn("web_search", prepared[0]["content"])
        self.assertNotIn("fixture", prepared[0]["content"])
        self.assertEqual(prepared[1:], messages)
        self.assertEqual([t["function"]["name"] for t in offered], server["allowed"])
        plain = ToolSession(Access(None), ids, self.runner.tokenizer)
        plain.prepare(self.runner, messages, 512)
        self.assertEqual(self.runner.prompts[-1][0], messages)
        with patch.object(self.runner, "prepare", side_effect=[ValueError("no system"), [42]]):
            self.assertEqual(chat.prepare(self.runner, messages, 512), [42])
        self.invoke.assert_not_called()

    def test_live_revocation_mid_generation(self):
        self.listen()
        def revoke():
            self.rules["users"][0]["grants"] = []
            self.save()
        self.runner.before_generation = revoke
        status, events = self.request(body=self.body | {"stream": True})
        self.assertEqual(status, 200)
        self.assertIn("access", events[-1]["error"]["message"])
        self.assertNotIn("mlx_tool", json.dumps(events))
        self.invoke.assert_not_called()

    def test_per_call_review_and_revocation(self):
        self.listen()
        body = self.body | {"stream": True, "mlx_review": True}
        self.assertEqual(self.request(body=body)[0], 403)
        def revoke(*args):
            self.rules["servers"][0]["enabled"] = False
            self.save()
        with patch("inference.review", side_effect=revoke) as consent:
            _, events = self.request(body=body, token=OWNER)
            self.assertIn("access", events[-1]["error"]["message"])
            self.assertEqual(consent.call_args.args[-2:], (ID, {"q": "moon"}))
        self.invoke.assert_not_called()

    def test_selection_and_unsupported_models(self):
        self.listen()
        for selection in [None, [ID] * 2, "test/search", [[]], list(map(str, range(17)))]:
            with self.assertRaises(ToolError):
                tool_ids(selection)
        self.runner.tokenizer.has_tool_calling = False
        self.assertFalse(self.request("/v1/tools")[1]["tools_supported"])
        self.assertEqual(self.request(body=self.body)[0], 400)
        self.assertEqual(self.request("/v1/tools/call", {"tool": ID, "arguments": {}})[0], 200)

    def test_reviewed_chat_handles_large_connections_without_widening_api(self):
        server = self.rules["servers"][0]
        server["tools"] = [tool(f"read_{i}") for i in range(40)] + [tool("search"), tool("denied")]
        for t in server["tools"]:
            t["description"] = "Search the web. " * 100
            t["inputSchema"].update(properties={"q": {"type": "string", "description": "Search term"},
                                                "mode": {"type": "string", "enum": ["fast", "slow"]}}, required=["q"])
        server["allowed"] = [t["name"] for t in server["tools"][:-1]]
        self.save()
        self.listen()
        ids = ["test/" + name for name in server["allowed"]]
        req = self.body | {"stream": True, "mlx_tools": ids}
        self.assertEqual(self.request(body=req, token=OWNER)[0], 400)
        req["mlx_review"] = True
        self.assertEqual(self.request(body=req, token=USER)[0], 403)
        self.assertEqual(self.request(body=req | {"mlx_tools": ids + ["test/denied"]}, token=OWNER)[0], 403)
        original = self.runner.prepare
        def small_context(messages, limit, tools):
            if len(tools[0]["function"]["description"]) > 100:
                raise PromptTooLong()
            return original(messages, limit, tools)
        self.runner.prepare = small_context
        with patch("inference.review") as consent:
            status, chunks = self.request(body=req, token=OWNER)
        self.assertEqual(status, 200)
        self.assertEqual(consent.call_args.args[-2:], (ID, {"q": "moon"}))
        self.assertEqual(self.invoke.call_count, 1)
        self.assertEqual("".join(c["choices"][0]["delta"].get("content", "") for c in chunks), "Moon result.")
        for _, _, offered in self.runner.prompts:
            self.assertEqual([item["function"]["name"] for item in offered], server["allowed"])
            fields = offered[-1]["function"]["parameters"]
            self.assertEqual(fields["required"], ["q"])
            self.assertEqual(fields["properties"]["mode"]["enum"], ["fast", "slow"])
        with patch.object(self.runner, "prepare", side_effect=PromptTooLong):
            status, result = self.request(body=req, token=OWNER)
            self.assertEqual(status, 400)
            self.assertIn("connections", result["error"]["message"])
        self.assertEqual(self.invoke.call_count, 1)

    def test_native_call_boundaries_and_selection(self):
        self.listen()
        self.runner.replies = [CALL.replace("search", "read")]
        self.assertEqual(self.request(body=self.body, token=OWNER)[0], 403)
        self.runner.replies = ["Example:\n" + CALL]
        self.assertEqual(self.request(body=self.body)[0], 200)
        self.runner.replies = [CALL]
        self.assertEqual(self.request(body=self.body | {"max_tokens": 24})[0], 422)
        self.runner.replies = [CALL.replace("moon", "x") + CALL]
        self.assertEqual(self.request(body=self.body)[0], 422)
        self.invoke.assert_not_called()
        self.runner.replies = [CALL] * 4
        self.assertEqual(self.request(body=self.body)[0], 422)
        self.assertEqual(self.invoke.call_count, 3)

    def test_colliding_names_are_routed_to_the_selected_server(self):
        self.rules["servers"][1]["enabled"] = True
        self.save()
        session = ToolSession(Access(None), [ID, "off/search"], self.runner.tokenizer)
        names = [tool["function"]["name"] for tool in session.tools]
        self.assertNotEqual(names[0], names[1])
        session.invoke((names[1], {}), [], lambda _: None)
        self.assertEqual(self.invoke.call_args.args[0]["id"], "off")
        reviewed = ToolSession(Access(None), [ID, "off/search"], self.runner.tokenizer, review=lambda *_: None)
        self.assertEqual([t["function"]["description"] for t in reviewed.tools], ["Maps: Lookup", "Disabled: Lookup"])
