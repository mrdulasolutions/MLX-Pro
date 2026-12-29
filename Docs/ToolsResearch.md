# Tools and Chat design research

These are design recommendations. Actual support depends on the installed MLX Pro build, the model and the administrator’s grants.

## What to borrow

| Product | Observed behavior | Recommendation for MLX Pro |
|---|---|---|
| LM Studio | [Chat confirmations](https://lmstudio.ai/blog/lmstudio-v0.3.17) let people inspect arguments. [API integrations](https://lmstudio.ai/docs/developer/core/mcp) can restrict tools per request. | Keep server installation in Tools. Allow a narrower selection beside the Chat composer. Show the destination and proposed arguments before consequential calls. |
| Ollama | Its [tool loop](https://docs.ollama.com/capabilities/tool-calling) returns structured calls to the host. [Streaming](https://docs.ollama.com/capabilities/streaming) requires assembling partial fields. | Execute only complete, validated calls. Keep tool events separate from answer text. Bound the loop and give the user a stop control. |
| Unsloth | [Studio recipes](https://unsloth.ai/docs/new/studio/data-recipe) share MCP tool profiles across steps. [Managed accounts and approvals](https://www.unsloth.ai/blog/security) separate owner and user capabilities. | Make grants visible per user and per tool. Keep a new connection disabled until reviewed. Projects should organize chats without implicitly granting access. |
| MLX | [MLX LM](https://github.com/ml-explore/mlx-lm/blob/main/mlx_lm/tokenizer_utils.py) selects parsers using tokenizer metadata and templates. [MLX-VLM](https://github.com/Neywa-Labs/mlx-vlm/blob/main/docs/usage.md) documents tool-call streaming separately from media. | Check the loaded processor and template for tool support. Show an explanation for unavailable tools. Never execute a code fence or an ordinary JSON reply as a tool. |

## Connection presets

- **Firecrawl** uses `https://mcp.firecrawl.dev/v2/mcp`. Limited keyless discovery and use are available. An API key goes in the bearer header. The [hosted OAuth endpoint](https://docs.firecrawl.dev/mcp-server) uses a separate sign-in flow. Discover tools using the chosen credentials because availability varies by account.
- **Treg** uses `https://treg.to/mcp/` with a managed bearer key. Its [REST authentication](https://treg.to/docs) differs. [Treg’s MCP implementation](https://github.com/superdesigndev/treg/blob/main/docs/context/architecture/mcp-oauth.md) describes bearer and OAuth flows. The public endpoint required authentication in our test. Report discovery separately from successful execution. A grant for the generic `call` router can cover many paid or state-changing operations. Restrict it at the provider or leave it disabled.
- **Custom MCP** should offer a trusted HTTPS endpoint or a reviewed executable with separate arguments. Explain that a local process inherits the user’s operating-system access. Review changed destinations, commands and schemas before reusing grants.

## Serving and release checks

1. Require an authenticated principal. Intersect the enabled server tools, user grants and request selection. Recheck access immediately before dispatch, including after a model turn. Reject request-supplied endpoints, executable paths and credentials.
2. Keep external calls on the coordinator. Give inference peers only the model context they require. Explain that this includes tool results and may contain private information. Remote services receive arguments and may bill the connected account. A loopback listener limits how clients can reach the server.
3. Store provider secrets in [macOS Keychain](https://developer.apple.com/documentation/Security/adding-a-password-to-the-keychain) where possible. Separate upstream credentials from local API keys. Avoid secrets in URLs, model context, logs, chat history and exports. Follow [MCP security guidance](https://modelcontextprotocol.io/specification/latest/basic/security_best_practices).
4. Check [protocol compatibility](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning) during discovery. Modern peers use per-request metadata while older peers initialize sessions. Avoid replaying a potentially paid or destructive call after an ambiguous failure.
5. Treat [tool descriptions, annotations and results](https://modelcontextprotocol.io/specification/2026-07-28/server/tools) as untrusted. Exercise revoked credentials, duplicate tool names, malformed arguments, cancellation and multi-rank execution against local fixtures. Verify one authorized action produces exactly one upstream call.
