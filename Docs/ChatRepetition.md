# Repeated replies in Chat

A model can loop inside one answer or copy a whole answer on the next turn. Those failures need different checks. A repeated answer can also be correct. Two questions can have the same date, price or yes/no answer.

## What other chat apps do

| Reference | Relevant behavior | Decision for MLX Pro |
| --- | --- | --- |
| [Ollama model settings](https://docs.ollama.com/modelfile) | A repetition penalty can look back over recent tokens. The documented default window is 64 tokens and the default penalty of 1 disables it. | Check copies across turns as well. A token window can miss a repeated paragraph. |
| [LM Studio chat options](https://lmstudio.ai/docs/developer/rest/chat) and [regeneration](https://lmstudio.ai/blog/lmstudio-v0.3.0) | Exposes sampling controls and lets readers revisit earlier generations. | Keep the first attempt available after a retry. |
| [Open WebUI conversations](https://docs.openwebui.com/features/chat/) | A regenerated answer has its own branch. The current branch supplies future context. | Keep one visible exchange and send just its active answer. No branch picker is needed for a single retry. |
| [llama.cpp server](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md) | Supports a sequence repetition penalty called DRY, disabled by default. | Stop repetitive output in the shared stream handler. Avoid a global penalty that could discourage copying labels or amounts. |

## What the local test showed

Using the MLX 4-bit Qwen3 0.6B model with thinking off, I tried a synthetic club dues conversation. The model repeated a full answer to two consecutive “ok” messages with greedy decoding and again with [Qwen’s recommended non-thinking settings](https://huggingface.co/Qwen/Qwen3-0.6B#best-practices) of temperature 0.7, top-p 0.8 and top-k 20. This was a single seed (42) and one fixture. It shows that sampling alone can leave this problem in place. Ordinary API clients, training comparisons and distributed decoding keep their existing settings.

## How native Chat handles it

1. [ChatContinuity](../Sources/MLXPro/ChatContinuity.swift) recognizes short standalone acknowledgments. When the prior reply appears complete, [ChatPrompt](../Sources/MLXPro/DocumentChat.swift) asks for a brief response without resending the old document. It keeps the conversation for pending questions and skips this shortcut when the message includes files or tools.
2. For later prompts, Chat leaves completed acknowledgments and redundant copies out of the model input. The transcript stays intact. A later question about a document can still use its attachment. A request for details about one field gets a specific question prompt when Chat can match the subject.
3. [ChatRecovery](../Sources/MLXPro/ChatRecovery.swift) stops a stream that gets stuck repeating a sequence. A completed long reply is checked for a copy of the previous one. The comparison allows minor formatting differences and checks for changed numbers, currency and signs. It skips fenced code and explicit requests to repeat text.
4. For an eligible copy on a new question or repeated follow-up, [Workspace](../Sources/MLXPro/Workspace.swift) asks the same model once more with a focused prompt. Click **Show first reply** to compare. Canceling the retry restores the first answer. A retry uses local compute and can take as long as another reply. Chat never repeats an MCP call. Document replies use their source checks and can show file excerpts instead.
5. If the model still repeats, choose **New Chat with This Question** to prepare a fresh draft. Review it before sending.

The acknowledgment and follow-up cues are English phrases. The text comparison works across model families but can miss a paraphrase or flag two correct answers that share wording. The checks do not establish accuracy. Source excerpts are labeled separately.

## Document follow-ups

When a file has several labeled dates, Chat can show the rows matching the event in a date question. It keeps the scan text unchanged. If a full month name on a scan is one letter away from a single valid month, a separate note suggests a possible reading. Check it against the original. Asking “answer my question” again can reuse the last user question in the same file or collection. Switching sources clears that link.

An overview followed by “How much is it?” exposed a second problem. Including a previous request for a summary in a new prompt led to a recap with the new fact buried at the end. Some older chats also marked the overview as a question. Chat now checks the original wording when resolving a short reference. It keeps the file scope and omits the old summary request and model prose.

[Document search](Retrieval.md) selects the evidence for the current question. The same selected model answers questions about bills, manuals and other files. The reader can inspect the text and page references. An explicit request to revise or repeat an answer keeps the conversation.

## Comparing LlamaIndex chat engines

The optional [comparison](../Tests/compare_chat_engines.py) starts the local MLX Pro API on a temporary loopback port. It gives each of three LlamaIndex engines the same fictional one-page permit, a fresh memory buffer and seven questions. The page contains both a permit ID and a contact ID. It grants a time-limited permit and explicitly denies renewal. The prompt supplies no current date. Every turn returned one source node, so this test isolates answer generation and history handling from PDF reading and search ranking.

Run `uv run --isolated --no-project Tests/compare_chat_engines.py` with the MLX Pro engine, media support and both models installed in the default library. The first run may download the pinned test dependencies. This comparison runs outside the app with its own OpenAI-compatible client. Native Chat uses the same core framework with a direct MLX adapter. The script uses no saved chats or personal files. It counts an exact repeat only when adjacent replies match after trimming outer whitespace.

| Chat engine | Qwen3 0.6B 4-bit | Gemma 4 E2B 4-bit |
| --- | --- | --- |
| Condense Question with Citation Query | Two exact repeats. Claimed renewal was granted. | One exact repeat. Correct on renewal. |
| Context | No exact repeats. Confused the original permission with renewal. | No exact repeats. Quoted the renewal field correctly. |
| Condense Plus Context | No exact repeats. Claimed the renewal field was missing. | No exact repeats. Quoted the renewal field correctly. |

All six conversations picked the correct permit ID. [ContextChatEngine](https://developers.llamaindex.ai/python/framework-api-reference/chat_engines/context/) is the engine for native document questions. The user chooses the model. It avoids an extra model call to rewrite the question. The [citation engine](https://developers.llamaindex.ai/python/framework-api-reference/query_engine/citation/) can return a source alongside an incorrect claim. Check the cited text as well as repetition. These results describe one run on one page. Continue testing native Chat on unseen forms, long files, ordinary conversations, missing answers and conflicting sources. Measure latency and memory on the same hardware and check cancellation, streaming and file permissions.

## Verification

Run these checks with the local starter models installed. The tests use synthetic data and temporary histories.

```sh
Tests/check-chat-recovery.sh
Tests/check-chat-pdf.sh
Tests/check-document-chat.sh
Tests/check-knowledge.sh
Tests/check-models.sh "/path/to/local/text/model"
Tests/check-tools.sh
```

The document probe asks Qwen3 0.6B, Gemma 4 E2B and SmolVLM 256M about a synthetic scanned notice. It checks that two acknowledgments produce distinct short responses, then verifies the balance and source link. The recovery probe forces duplicate responses through a loopback fixture and checks the request count, cancellation and saved first reply. The model probe compares ordinary Chat text with a separate API client.
