# Tools in MLX Pro

## Connect an MCP server

Open **Tools → MCP Servers** after setting up MLX. Choose a preset or **Add Server**. Nothing runs automatically on first launch.

| Option | Connection | Authentication |
|---|---|---|
| [Firecrawl](https://docs.firecrawl.dev/mcp-server) | `https://mcp.firecrawl.dev/v2/mcp` | Try public discovery or supply a Firecrawl API key in the bearer field. The available tools can vary by account. |
| [Treg](https://treg.to/docs) | `https://treg.to/mcp/` | Supply a managed MCP bearer key. The public endpoint required authentication during testing. |
| Custom Streamable HTTP | Public HTTPS endpoint or explicit loopback such as `http://127.0.0.1:3000/mcp` | Optional bearer token. Redirects, private network destinations outside loopback and interactive OAuth are unsupported. |
| Custom local process | Absolute executable path with an array of string arguments | Optional environment object with string values. A trusted local process runs as the signed-in Mac user. |

Enter the token without a Bearer prefix. Keep secrets out of the URL, command arguments, server name and tool definitions. For a local Node server, choose an installed Node executable and enter an argument array such as `["/Users/me/my-server/index.js"]`. Environment variables use the format `{"EXAMPLE_TOKEN":"your-token"}`. MLX Pro starts a fresh process per operation and does not run a shell command string. Inspect programs before authorizing discovery.

1. Select **Discover Tools**. This contacts the configured service or launches its executable. Inspect the returned descriptions and input schemas. Discovery alone cannot verify permission to execute.
2. Choose individual tools or use **Select All** and **Clear All**. With a search active, **Select Matches** and **Clear Matches** preserve selections outside the results. **Save & Enable** applies the selection. With nothing selected, **Save Disabled** turns this connection off. Cancel discards edits. Bulk selection never approves future discoveries or grants new access to API users.
3. For manual use, choose **Run Tool**, enter a JSON object and review it before sending. Inspect the result before copying or attaching it as a document. The existing document limits apply.
4. For automatic use, choose the wrench next to the paperclip in Chat. Turn on one or more connections for this reply. The count below each name reflects the tools approved in **MCP Servers**. Sending clears the selection for the next message. Supported MLX LM tokenizers can request up to three calls per reply, one at a time. Chat shows the tool and arguments before each call. Allow once or decline to stop. Each proposal expires after 90 seconds. MLX-VLM sessions and models without a recognized tool parser can use manual results.

Chat resolves the selected connections to their currently approved tools when you send. If the complete tool definitions exceed the context window, Chat shortens descriptions and schema hints. Under tighter limits it shows the model only the required parameters. All approved tool names remain available. If they still cannot fit, Chat asks you to reduce the context or choose fewer connections. Review the proposed arguments carefully. For precise control, use **Run Tool**.

### What ran in Chat

Direct English requests for the local day, date or time, such as “What day is it?”, read the Mac clock locally. The answer is labeled **MLX Pro** and the activity row shows **Mac clock**. This works without connecting an external service. Requests with attachments, other time zones and compound tasks go to the selected model.

For a reviewed request, MLX Pro can highlight an approved function whose name and description match your question. The model can still choose whether to propose a call. The connection picker controls which tools are offered. You still review every proposed external call. When a selected connection goes unused, Chat shows **No tools used**.

An activity row shows each proposed tool, approval, dispatch and outcome. A completed call means the provider returned without a tool error. It does not verify the information returned. An interrupted call may already have reached the service. Check before retrying. A declined first call restores the draft. You can inspect tool status in saved conversations. Chat stores connection and tool labels, status and elapsed time. It does not add raw arguments or provider payloads to the activity record.

**Connect a service** shows **Connected** for a saved, enabled connection with approved tools. MLX Pro makes no background provider request to check availability. **Disabled** means the connection is saved but off. **Restart needed** means the running local or cluster server has not loaded a connection. Check Keychain and restart the server. Choose **Manage** to edit an existing connection or repeat discovery. Use **Add Server** for another account. Removing an approval or changing a tool definition revokes its grants. Replacing connection details resets all grants for that server.

Only select trusted services. A call can send information from prompts, previous replies and attachments. It can spend provider credits, run local code or change an account. Content from tools can contain misleading instructions. Stopping a reply or removing access cannot undo a dispatched call. Check the provider before retrying after a timeout.

## Give a client access

**Tools → API Access** issues a separate key for each person or app. Copy it once and store it securely. Avoid using a shared clipboard. An enabled key can run the current model and starts with no tool or [collection grants](Knowledge.md#api). Approve specific tools, disable the key, replace it or delete the user. The session owner key has all enabled approvals and changes on restart. Only the Mac app manages permissions. Anyone with access to the signed-in Mac account can administer the app.

User grants permit direct and model-driven calls **without interactive review**. Each grant covers every argument accepted by that tool. For example, Treg’s general-purpose `call` tool can reach many paid operations. Restrict the upstream account or leave that tool ungranted. Each connection uses the same upstream identity for all its callers. These controls do not supply provider-side roles, rate limits, quotas, separate model libraries or operating-system isolation.

The local and cluster servers use the same routes. Set `MLX_PRO_URL` to the displayed URL including `/v1` and supply your user key through `MLX_PRO_KEY`. Use the exact model ID and tool ID from the responses.

```sh
curl "$MLX_PRO_URL/models" -H "Authorization: Bearer $MLX_PRO_KEY"
curl "$MLX_PRO_URL/tools" -H "Authorization: Bearer $MLX_PRO_KEY"
```

The second response includes `tools_supported` for the loaded model and a filtered `data` list with IDs, names, descriptions and schemas. Each ID combines the connection UUID and original tool name. Clients cannot register endpoints or provide executable commands through these routes.

The following illustrative requests use a hypothetical weather server. Substitute an actual ID and follow that tool’s input schema. Each example can cause real provider actions.

```sh
curl "$MLX_PRO_URL/tools/call" \
  -H "Authorization: Bearer $MLX_PRO_KEY" -H "Content-Type: application/json" \
  -d '{"tool":"SERVER-UUID/get_weather","arguments":{"city":"Paris"}}'
```

A direct call returns the MCP result, including any tool-level `isError`. A model-driven API request uses the MLX Pro extension `mlx_tools` with up to 16 unique tool IDs. Choosing connections in the Mac app never grants additional API access.

```sh
curl "$MLX_PRO_URL/chat/completions" \
  -H "Authorization: Bearer $MLX_PRO_KEY" -H "Content-Type: application/json" \
  -d '{"model":"MODEL-ID","messages":[{"role":"user","content":"Check the weather in Paris."}],"mlx_tools":["SERVER-UUID/get_weather"],"max_tokens":512}'
```

Without `mlx_tools`, the normal text endpoint stays unchanged. An opted-in response can include `message.mlx_tools_used`. Streaming clients receive activity in `delta.mlx_tool` and answer text in `delta.content`. Activity means a dispatch was attempted. A model can choose to answer without making a call. MLX Pro handles native call parsing and result follow-up on the server. The reply budget is shared across rounds. Tool input to the model uses text or serialized structured content and truncates after 6,000 characters. Standard client-supplied OpenAI `tools` and `tool_choice` are unsupported. Rich formatting remains in Chat.

## Privacy and the cluster

MLX Pro stores provider connection details in the login Keychain. The owner-only `Tools/access.json` contains the catalog, approvals, user names, hashed user keys and grants. Only active connection settings are passed privately to the server on startup. Missing credentials leave the affected tools unavailable. The coordinator rechecks access for each dispatch. Tokens, connection details and the policy file are excluded from the SSH worker configuration. Peers process prompt tokens, including tool definitions, calls and results. Use trusted peers. Chat history stores tool names with the answer. It can contain provider data quoted by the model or attached by the user.

The local API uses loopback. For another device, follow [Share a model](Network.md). The HTTPS listener accepts only enabled keys with **Allow network access**. Each request and tool call checks user access on the first Mac. The owner key and old keys without network access are refused.

Administrators can separately arrange [local port forwarding](https://man.openbsd.org/ssh.1) using a separate account restricted to the intended destination. For example, on the client with coordinator port 8714 and an unused client port 18714, use the following command.

```sh
ssh -NT -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes \
  -L 127.0.0.1:18714:127.0.0.1:8714 client@coordinator
```

The client can then use `http://127.0.0.1:18714/v1` with its own MLX Pro key. An SSH tunnel connects to the local HTTP service as a local client and bypasses network key restrictions. Only grant tunnel access to people you trust with local access. Keep the owner login and session key private. MLX Pro does not set up tunnels or install a background service.

See the [design comparison](ToolsResearch.md) and [cluster notes](Cluster.md).
