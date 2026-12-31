"""Real HTTPS and real API handler, with a private test policy and a stub model."""
import asyncio
import http.client
import ipaddress
import json
import ssl
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

from test_tool_policy import Handler, LocalServer, Runner, OWNER, USER, policy
import library
import knowledge
import sharing
from tool_policy import Access, ToolError


class SharingTests(unittest.IsolatedAsyncioTestCase):
    def save(self):
        self.file.write_text(json.dumps(self.rules))
        self.file.chmod(0o600)

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.enterContext(patch.object(library, "ROOT", root))
        self.enterContext(patch("inference.event"))
        self.file = root / "Tools/access.json"
        self.file.parent.mkdir()
        self.rules = policy()
        self.user = self.rules["users"][0]
        self.save()

    def test_scope(self):
        for ip in ("0.0.0.0/0", "127.0.0.1/8", "::1/128", "172.32.1.1/24", "10.1.2.3/7",
                   "172.16.1.1/8", "192.168.1.2/32", "100.64.0.1/24", "169.254.0.1/16", "8.8.8.8/24"):
            with self.assertRaises(ValueError):
                sharing.interface(ip)
        for ip in ("10.1.2.3/8", "172.31.2.1/16", "192.168.0.2/24"):
            self.assertEqual(str(sharing.interface(ip)), ip)

    def test_permissions(self):
        self.assertIsNone(Access.authenticate("Bearer " + OWNER, OWNER).digest)
        self.assertIsNotNone(Access.authenticate("Bearer " + USER, OWNER).digest)
        for token in (OWNER, USER, "wrong"):
            with self.assertRaises(ToolError):
                Access.authenticate("Bearer " + token, OWNER, network=True)
        self.user["networkAllowed"] = True
        self.save()
        authorized = Access.authenticate("Bearer " + USER, OWNER, network=True)
        self.user["networkAllowed"] = False
        self.save()
        with self.assertRaises(ToolError):
            authorized.visible()

    async def listen(self, subnet="127.0.0.0/8"):
        backend = LocalServer(("127.0.0.1", 0), Handler)
        self.addCleanup(backend.server_close)
        backend.key, backend.runner, backend.name = OWNER, Runner(), "local"
        backend.runner.replies = ["Ready."]
        thread = threading.Thread(target=backend.serve_forever, args=(0.01,), daemon=True)
        thread.start()
        self.addCleanup(thread.join, 2)
        self.addCleanup(backend.shutdown)
        self.backend = backend
        context, pem = await asyncio.to_thread(sharing.identity, "127.0.0.1")
        self.assertEqual(sharing.identity("127.0.0.1")[1], pem)
        self.client = ssl.create_default_context(cadata=pem)
        relay = sharing.Relay(ipaddress.ip_network(subnet), backend.server_port)
        server = await asyncio.start_server(relay, "127.0.0.1", 0, ssl=context)
        self.addAsyncCleanup(server.wait_closed)
        self.addCleanup(server.close)
        self.port = server.sockets[0].getsockname()[1]

    def fetch(self, token=USER, path="/v1/models", body=None, headers=None):
        connection = http.client.HTTPSConnection("127.0.0.1", self.port, context=self.client, timeout=5)
        try:
            connection.request("GET" if body is None else "POST", path, None if body is None else json.dumps(body),
                               {"Authorization": "Bearer " + token, **(headers or {})})
            response = connection.getresponse()
            return response.status, response.read()
        finally:
            connection.close()

    async def test_other_subnet(self):
        await self.listen("192.168.1.0/24")
        with self.assertRaises((ConnectionError, ssl.SSLError)):
            await asyncio.to_thread(self.fetch)

    async def test_collection_permissions(self):
        await self.listen()
        self.user["networkAllowed"] = True
        self.save()
        collection, other = "one", "two"
        with knowledge.database(library.ROOT, writable=True) as db:
            db.executemany("INSERT INTO collections VALUES(?,?,NULL)", [(collection, "Manual"), (other, "Private")])
        path, search, chat = "/v1/knowledge", "/v1/knowledge/search", "/v1/chat/completions"

        async def call(route, body=None):
            return await asyncio.to_thread(self.fetch, USER, route, body)

        request = {"collection": collection, "query": "Where is the parcel?"}
        message = {"messages": [{"role": "user", "content": request["query"]}], "model": "local",
                   "mlx_knowledge": collection}
        hits = [{"text": "The parcel is in the lobby.", "fileID": "one", "page": 7, "name": "Test", "start": 0}]
        with patch("knowledge.lookup", return_value=hits) as lookup:
            self.assertEqual((await asyncio.to_thread(self.fetch, OWNER, path))[0], 401)
            self.assertEqual(json.loads((await call(path))[1])["data"], [])
            self.assertEqual((await call(search, request))[0], 403)
            self.assertEqual((await call(chat, message))[0], 403)
            self.user["knowledge"] = [collection]
            self.save()
            self.assertEqual(json.loads((await call(path))[1])["data"], [{"name": "Manual", "id": collection}])
            self.assertEqual((await call(search, dict(request, collection=other)))[0], 403)
            self.assertEqual((await call(chat, dict(message, mlx_tools=["test/write"])))[0], 400)
            lookup.assert_not_called()
            self.assertEqual(json.loads((await call(search, request))[1])["data"], hits)
            self.backend.runner.replies = ["Lobby.", "Lobby.", "Hello"]
            status, data = await call(chat, message)
            self.assertEqual(status, 200)
            self.assertEqual(json.loads(data)["choices"][0]["message"]["mlx_sources"], hits)
            self.assertIn(hits[0]["text"], self.backend.runner.prompts[-1][0][-1]["content"])
            status, data = await call(chat, dict(message, stream=True))
            self.assertEqual(status, 200)
            self.assertIn(b'"mlx_sources"', data)
            self.assertIn(b"data: [DONE]", data)
            status, data = await call(chat, {"model": "local", "messages": message["messages"]})
            self.assertEqual(status, 200)
            self.assertNotIn(b"mlx_sources", data)
            self.assertEqual(self.backend.runner.prompts[-1][0], message["messages"])

            def revoke(*args):
                self.user["knowledge"] = []
                self.save()
                return hits
            lookup.side_effect = revoke
            status, data = await call(search, request)
            self.assertEqual(status, 403)
            self.assertNotIn(b"lobby", data)
            self.assertEqual((await call(chat, message))[0], 403)

    async def test_https(self):
        await self.listen()
        for key in (OWNER, USER, "wrong"):
            self.assertEqual((await asyncio.to_thread(self.fetch, key))[0], 401)
        self.user["networkAllowed"] = True
        self.save()
        self.assertEqual((await asyncio.to_thread(self.fetch))[0], 200)
        self.assertEqual((await asyncio.to_thread(self.fetch, path="/admin"))[0], 404)
        self.assertEqual((await asyncio.to_thread(self.fetch, headers={"Origin": "https://example.org"}))[0], 400)
        self.assertEqual((await asyncio.to_thread(self.fetch, body="x" * 262144, path="/v1/tools/call"))[0], 413)
        denied = await asyncio.to_thread(self.fetch, body={"tool": "test/write", "arguments": {}}, path="/v1/tools/call")
        self.assertEqual(denied[0], 403)
        chat = {"model": "local", "messages": [{"role": "user", "content": "Hello"}], "stream": True}
        status, data = await asyncio.to_thread(self.fetch, body=chat, path="/v1/chat/completions")
        self.assertEqual(status, 200)
        self.assertIn(b"data: [DONE]", data)
        self.user["enabled"] = False
        self.save()
        self.assertEqual((await asyncio.to_thread(self.fetch))[0], 401)
