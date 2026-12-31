"""Rank-zero access control and explicitly requested native model tool calls.

No policy, connection details or credentials are passed to generation workers.
Like the rest of a distributed prompt, tool descriptions, arguments and results
are visible to participating Macs as model tokens.
"""
from dataclasses import dataclass
import hashlib
import hmac
import json
import os
import re
import secrets
import stat
import time

import library

_MAX_POLICY = 16 * 1024 * 1024
_MAX_TOOLS = 16
_MAX_CALLS = 3


class PromptTooLong(ValueError):
    """The tokenizer succeeded but the full prompt exceeds the model budget."""


class ToolError(Exception):
    """Only fixed, client-safe diagnostics belong here."""
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status


def _policy():
    try:
        path = library.ROOT / "Tools" / "access.json"
        # Check the opened file itself, including during concurrent atomic saves.
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as stream:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                    or info.st_mode & 0o077 or info.st_size > _MAX_POLICY):
                raise ValueError
            data = json.loads(stream.read(_MAX_POLICY + 1))
            if not isinstance(data, dict) or not all(
                isinstance(data.get(key), list) and all(isinstance(r, dict) for r in data[key])
                for key in ("users", "servers")
            ):
                raise ValueError
            return data
    except FileNotFoundError:
        return {"servers": [], "users": []}
    except (OSError, ValueError, RecursionError):
        raise ToolError(503, "Tool access settings are unavailable. Check the Tools panel.") from None


def _denied():
    return ToolError(403, "This key does not have access to the requested tool.")


def _strings(value):
    if isinstance(value, list) and all(isinstance(s, str) for s in value):
        return set(value)
    return set()


@dataclass(frozen=True)
class Access:
    # Only the ephemeral owner key has no named-user digest.
    digest: str | None
    network: bool = False

    @classmethod
    def authenticate(cls, header, owner_key, *, network=False):
        if isinstance(header, str) and header.startswith("Bearer "):
            supplied = header[7:].encode()
            if not network and supplied and hmac.compare_digest(supplied, owner_key.encode()):
                return cls(None)
            if supplied:
                access = cls(hashlib.sha256(supplied).hexdigest(), network)
                access._grants(_policy())
                return access
        raise ToolError(401, "Local bearer key required.")

    def _grants(self, policy, field="grants"):
        if self.digest is None:
            return None
        # A duplicate key must never silently inherit another user's rights.
        matches = [u for u in policy["users"] if isinstance(u.get("tokenHash"), str)
                   and hmac.compare_digest(u["tokenHash"].encode(), self.digest.encode())]
        if (len(matches) != 1 or matches[0].get("enabled") is not True
                or (self.network and matches[0].get("networkAllowed") is not True)):
            raise ToolError(401, "Local bearer key required.")
        return _strings(matches[0].get(field))

    def knowledge_ids(self):
        # A named key has no document rights until the owner explicitly grants them.
        return self._grants(_policy(), "knowledge")

    def catalog(self):
        from tool_secrets import available

        policy = _policy()
        grants = self._grants(policy)
        catalog = {}
        seen = set()
        for server in policy["servers"]:
            sid = server.get("id")
            if not isinstance(sid, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,128}", sid):
                continue
            if sid in seen:
                raise ToolError(503, "Duplicate MCP server ID in tool settings.")
            seen.add(sid)
            if "credentialID" in server and (not isinstance(server["credentialID"], str)
                                             or server.get("transport") not in ("http", "stdio")):
                continue
            if (server.get("enabled") is not True or not isinstance(server.get("tools"), list)
                    or not available(server)):
                continue
            allowed = _strings(server.get("allowed"))
            for tool in server["tools"]:
                if not isinstance(tool, dict):
                    continue
                name, schema = tool.get("name"), tool.get("inputSchema")
                if not isinstance(name, str) or not name or name not in allowed or not isinstance(schema, dict):
                    continue
                key = f"{sid}/{name}"
                if grants is not None and key not in grants:
                    continue
                if key in catalog:
                    raise ToolError(503, "Duplicate MCP tool in tool settings.")
                catalog[key] = (server, {
                    "id": key, "server": server.get("name", sid), "name": name,
                    "description": tool.get("description") or "", "inputSchema": schema,
                })
        return catalog

    def visible(self):
        return [public for _, public in self.catalog().values()]

    def call(self, key, arguments, *, expected=None, notify=None):
        if not isinstance(key, str) or not isinstance(arguments, dict):
            raise ToolError(400, "Provide a tool ID and an arguments object.")
        # Recheck after model generation and between calls, even in the same chat.
        target = self.catalog().get(key)
        if target is None or (expected is not None and target != expected):
            raise _denied()
        server, public = target
        if notify:
            notify(key)
        try:
            from tool_secrets import resolve_server
            from mcp_client import call_tool
            config = resolve_server(server)
            return call_tool(config, public["name"], arguments)
        except Exception:
            # Never surface command lines, HTTP URLs, credentials, or process stderr.
            raise ToolError(502, "MCP request failed. Check the connection in Tools.") from None


def tool_ids(value, *, reviewed=False):
    if not isinstance(value, list) or (not reviewed and len(value) > _MAX_TOOLS) or not all(
        isinstance(item, str) and item for item in value
    ) or len(set(value)) != len(value):
        if reviewed:
            raise ToolError(400, "Invalid tool selection for the chosen connections.")
        raise ToolError(400, f"mlx_tools must be a list of up to {_MAX_TOOLS} unique tool IDs.")
    return value


def native_support(tokenizer):
    return bool(getattr(tokenizer, "has_chat_template", False)
                and getattr(tokenizer, "has_tool_calling", False)
                and getattr(tokenizer, "tool_call_start", None)
                and callable(getattr(tokenizer, "tool_parser", None)))


def _compact_tool(tool, required_only=False):
    """Shorten model-facing hints only. Dispatch and parsing keep the saved definitions."""
    fn = tool["function"]
    schema = fn["parameters"]
    required = schema.get("required", [])
    if not isinstance(required, list):
        required = []
    properties = {}
    fields = schema.get("properties", {})
    for key, spec in (fields.items() if isinstance(fields, dict) else ()):
        if required_only and key not in required:
            continue
        spec = spec if isinstance(spec, dict) else {}
        fieldspec = {k: spec[k] for k in ("type", "const") if k in spec}
        if isinstance(spec.get("items"), dict) and "type" in spec["items"]:
            fieldspec["items"] = {"type": spec["items"]["type"]}
        if "enum" in spec and len(json.dumps(spec["enum"])) <= 100:
            fieldspec["enum"] = spec["enum"]
        properties[key] = fieldspec
    params = {"type": "object", "properties": properties, "required": required}
    return {"type": "function", "function": {
        "name": fn["name"], "description": fn["description"][:64 if required_only else 100],
        "parameters": params,
    }}


def _tool_hint(messages, tools):
    """Highlight a strong catalog match without hiding tools or choosing a call."""
    if not messages or messages[-1]["role"] != "user" or messages[0]["role"] == "system":
        return None
    # The native client prepends attached documents. Rank the user's request alone.
    request = messages[-1]["content"].rsplit("\n\nUser request:\n", 1)[-1]
    tokens = set(re.findall(r"[\w-]+", request.casefold()))
    ignore = {"and", "are", "can", "for", "from", "get", "give", "how", "please", "show",
              "that", "the", "this", "tool", "use", "what", "with", "you", "your"}

    def words(text):
        text = re.sub(r"([a-z])([A-Z])", r"\1 \2", text)
        return set(re.findall(r"[^\W_]{3,}", text.casefold())) - ignore

    query = words(request)
    matches = []
    for tool in tools:
        fn = tool["function"]
        name = fn["name"]
        parts = words(name)
        shared = len(query & parts)
        context = len(query & words(fn["description"][:256]))
        explicit = name.casefold() in tokens
        if not explicit and (parts & {"delete", "cancel", "remove", "create", "update", "write", "send",
                                     "purchase", "post", "transfer", "pay", "publish"}) - query:
            continue
        if explicit or shared or context >= 2:
            score = 20 * explicit + 4 * shared + min(6, context) + shared / max(1, len(parts))
            matches.append((score, name))
    if not matches:
        return None
    matches.sort(reverse=True)
    if len(matches) > 1 and matches[0][0] == matches[1][0]:
        return None
    # Only a sanitized model alias goes into the system message, never provider prose.
    return {"role": "system", "content":
            "Use available tools for live information and external actions the user requested. "
            f"Relevant tool: {matches[0][1]}. If applicable, return a single native tool call "
            "without prose first. Wait for the result before answering."}


class ToolSession:
    """One request. Only explicitly selected tools are ever offered to the model."""

    def __init__(self, access, selected, tokenizer, review=None, report_result=None):
        self.access = access
        self.review = review
        self.report_result = report_result
        self.tokenizer = tokenizer
        self.tools, self.targets, self.called = [], {}, []
        if review is not None and access.digest is not None:
            raise ToolError(403, "Interactive review is reserved for Mac Chat.")
        selected = tool_ids(selected, reviewed=review is not None)
        catalog = access.catalog()
        multiple_connections = len({key.partition("/")[0] for key in selected}) > 1
        for key in selected:
            if key not in catalog:
                raise _denied()
            _, public = catalog[key]
            # Canonical IDs stay local. Use model-safe function names and
            # disambiguate collisions without letting a model supply a server.
            alias = re.sub(r"[^A-Za-z0-9_-]", "_", public["name"])[:64]
            if alias in self.targets:
                alias = f"{alias[:42]}_{len(self.targets)}"
                while alias in self.targets:
                    alias += "_"
            self.targets[alias] = catalog[key]
            description = public["description"]
            if review is not None and multiple_connections:
                description = f'{public["server"]}: {description}'
            self.tools.append({"type": "function", "function": {
                "name": alias, "description": description,
                "parameters": public["inputSchema"],
            }})
        if not native_support(tokenizer):
            raise ToolError(400, "This model has no supported native tool parser. Use a tool-capable model or /v1/tools/call.")

    def parse(self, text, reason):
        """Authorize only complete, standalone native calls. Ignore prose and code examples."""
        start, end = self.tokenizer.tool_call_start, self.tokenizer.tool_call_end
        text = text.strip()
        if not text.startswith(start):
            return None
        if reason != "stop" or (end and not text.endswith(end)):
            raise ToolError(422, "The model returned an incomplete tool call. Increase the reply limit.")
        if len(self.called) >= _MAX_CALLS:
            raise ToolError(422, "This reply reached the tool call limit.")
        try:
            payload = text[len(start):len(text) - len(end or "")]
            parsed = self.tokenizer.tool_parser(payload, self.tools)
            if isinstance(parsed, list):
                parsed, = parsed  # Exactly one operation per round.
            name, args = parsed["name"], parsed["arguments"]
            if not isinstance(name, str) or not isinstance(args, dict):
                raise ValueError
            json.dumps(args, allow_nan=False)
        except Exception:
            raise ToolError(422, "The model did not return one valid native tool call.") from None
        if name not in self.targets:
            raise _denied()
        return name, args

    def invoke(self, call, messages, notify):
        name, args = call
        target = self.targets[name]
        key = target[1]["id"]
        if self.review:
            if self.access.catalog().get(key) != target:
                raise _denied()
            self.review(key, args)
        started = None
        def dispatch(tool):
            nonlocal started
            if notify:
                notify(tool)
            started = time.monotonic()

        # Announce a result only for a call that actually passed the last policy
        # check. Do not send arguments, provider output or credentials as status.
        success = False
        try:
            result = self.access.call(key, args, expected=target, notify=dispatch)
            success = not result.get("isError", False)
        finally:
            if started is not None and self.review and self.report_result:
                self.report_result(key, success, round((time.monotonic() - started) * 1000))
        self.called.append(key)
        # Do not feed binary content or arbitrary MCP response metadata to a model.
        content = result.get("content")
        parts = [part["text"] for part in (content if isinstance(content, list) else [])
                 if isinstance(part, dict) and part.get("type") == "text" and isinstance(part.get("text"), str)]
        if not parts and "structuredContent" in result:
            parts = [json.dumps(result["structuredContent"], ensure_ascii=False)]
        answer = "\n".join(parts) or "The tool returned no text."
        if result.get("isError"):
            answer = "Tool error: " + answer
        if len(answer) > 6000:
            answer = answer[:6000] + "\n[Tool result truncated]"
        call_id = "call_" + secrets.token_hex(8)
        messages.extend([
            {"role": "assistant", "content": "", "tool_calls": [
                {"id": call_id, "type": "function", "function": {"name": name, "arguments": args}}
            ]},
            {"role": "tool", "name": name, "tool_call_id": call_id, "content": answer},
        ])

    def prepare(self, runner, messages, limit):
        # Retry after tool results too. Keep every approved alias or fail explicitly.
        api_error = "The model cannot fit or format this tool prompt. Select fewer tools or shorten the chat."
        formats = ("full", "compact", "required") if self.review is not None else ("full",)
        hint = _tool_hint(messages, self.tools) if self.review and not self.called else None
        for mode in formats:
            try:
                tools = self.tools if mode == "full" else [
                    _compact_tool(t, required_only=mode == "required") for t in self.tools
                ]
                if hint:
                    try:
                        return runner.prepare([hint, *messages], limit, tools)
                    except PromptTooLong:
                        # Keep the original request usable even at the context boundary.
                        pass
                    except Exception:
                        # Some model templates reject the system role.
                        hint = None
                return runner.prepare(messages, limit, tools)
            except PromptTooLong:
                continue
            except Exception:
                message = "The model cannot format this tool prompt." if self.review is not None else api_error
                raise ToolError(400, message) from None
        if self.review is not None:
            raise ToolError(400, "These connections exceed the model’s context. Shorten the chat, lower the reply limit or select fewer connections.")
        raise ToolError(400, api_error)

    def generate(self, runner, prompt, messages, limit, notify):
        # Each distributed round must finish on every rank before the coordinator
        # invokes a tool or sends the next token array. Buffer potential calls
        # as strings only, never retaining per-token MLX logits.
        messages = list(messages)
        self.prompt_tokens = self.generation_tokens = 0
        start = self.tokenizer.tool_call_start
        while True:
            prefix, visible, last = "", False, None
            for last in runner.generate(prompt, limit):
                if visible:
                    yield last.text
                    continue
                prefix += last.text
                trimmed = prefix.lstrip()
                if not start.startswith(trimmed) and not trimmed.startswith(start):
                    visible = True
                    yield prefix
            if last is None or not last.finish_reason:
                raise ToolError(502, "The model did not finish its reply.")
            self.prompt_tokens += last.prompt_tokens
            self.generation_tokens += last.generation_tokens
            self.finish_reason = last.finish_reason
            self.generation_tps, self.peak_memory = last.generation_tps, last.peak_memory
            if visible:
                return
            call = self.parse(prefix, self.finish_reason)
            if call is None:
                yield prefix
                return
            limit -= last.generation_tokens
            if limit < 1:
                raise ToolError(422, "The reply limit leaves no room for a tool result.")
            self.invoke(call, messages, notify)
            prompt = self.prepare(runner, messages, limit)
