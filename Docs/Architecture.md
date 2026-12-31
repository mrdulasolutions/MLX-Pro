# How MLX Pro runs a request

[User guide](Guide.md) · [Test matrix](../CONTRIBUTING.md) · [Design and verification](Release.md)

The SwiftUI app manages the workspace, permissions and local files. Separate Python processes run the models. A single workspace reserves the engine for one active workload. Chat and API clients can share the same text server.

```mermaid
flowchart TD
    A[Mac app] --> B[Chat and attachment preparation]
    B --> C[(Local chat history)]
    B --> D[Text server on loopback]
    B --> E[Local media worker]
    A --> F[Review examples]
    F --> G[MLX LM trainer]
    G --> H[(Local adapters)]
    H --> D
    I[Network client] -->|Optional HTTPS| J[Network sharing]
    J --> D
    D --> K[Local model or cluster]
    D --> L[Tool policy]
    L -->|Approved calls| M[MCP connection]
```

## Follow a chat turn

1. [ChatAttachments.swift](../Sources/MLXPro/ChatAttachments.swift) checks file type, size and local model support. [PDFReader.swift](../Sources/MLXPro/PDFReader.swift) reads the text layer, renders the crop box at the requested resolution and compares Vision results. It can align labels with numbers when Vision misses a table.
2. [PDFReview.swift](../Sources/MLXPro/PDFReview.swift) lets the user correct the draft while reading the original. A review changes only the prepared text. PDF paths and page images stay out of the saved transcript. For a new scan of an older attachment, add the original file again.
3. [ChatArchive.swift](../Sources/MLXPro/ChatArchive.swift) stores turns. [DocumentChat.swift](../Sources/MLXPro/DocumentChat.swift) scopes attachments and builds a fresh question using the text selected by [DocumentRetriever.swift](../Sources/MLXPro/DocumentRetriever.swift). VecturaKit combines BM25 and Apple sentence embeddings for longer files. History stores passage ranges alongside the reply. Chat can show the source if the model repeats an answer or invents an amount. These checks cannot prove an answer is correct.
4. [LlamaIndex Core](../Runtime/local_chat.py) runs in the selected worker for ordinary Chat and file questions. SimpleChatEngine uses a fresh in-memory history buffer. ContextChatEngine gets a SummaryIndex of scoped, already ranked text nodes. The tokenizer and context budget come from the loaded checkpoint. The local adapter streams directly through the existing MLX or MLX-VLM worker. MCP calls, media attachments and public API calls retain their dedicated paths.
5. [Workspace.swift](../Sources/MLXPro/Workspace.swift) dispatches the prompt. [inference.py](../Runtime/inference.py) serves text. [media.py](../Runtime/media.py) handles supported media. [context_window.py](../Runtime/context_window.py) helps set the input and output budget. [ReplyRenderer.swift](../Sources/MLXPro/ReplyRenderer.swift) formats the assistant response for the Mac.
6. [ChatRecovery.swift](../Sources/MLXPro/ChatRecovery.swift) detects loops while streaming and excludes failed turns from later prompts. [ChatContinuity.swift](../Sources/MLXPro/ChatContinuity.swift) checks completed replies across turns and can request one retry. See [repeated replies in Chat](ChatRepetition.md) for the comparison with other apps, test results and limitations.

## Learn a style or find a fact

[TrainingStudio.swift](../Sources/MLXPro/TrainingStudio.swift) keeps draft examples separate from approved pairs. [train.py](../Runtime/train.py) prepares the run. [training_quality.py](../Runtime/training_quality.py) checks the model and adapter. Training writes a separate add-on and leaves base weights intact. See [quality checks](TrainingQuality.md) for limitations.

For an exact fact, [SourceSearch.swift](../Sources/MLXPro/SourceSearch.swift) searches prepared text, with page references where available. See [document retrieval](Retrieval.md) for the in-app search path and earlier benchmark.

[Knowledge.swift](../Sources/MLXPro/Knowledge.swift) sends a local worker the reviewed attachment and exact page ranges. [knowledge.py](../Runtime/knowledge.py) stores, searches and reranks passages. The HTTP handler exposes read-only [collection search](Knowledge.md#api) after checking grants. [Search setup](../Runtime/setup_search.py) verifies pinned model digests and installs [its own dependencies](../Runtime/search.lock) separately from the chat engine.

## Trust boundaries

- The local text server binds to loopback. [sharing.py](../Runtime/sharing.py) adds optional HTTPS access on a chosen network. Review the [network guide](Network.md).
- [tool_policy.py](../Runtime/tool_policy.py) checks the caller and allowed tools. [mcp_client.py](../Runtime/mcp_client.py) contacts a configured server. The owner reviews Chat calls. API grants can allow unattended use.
- [cluster.py](../Runtime/cluster.py) runs the distributed workload. The initiating Mac hosts the API. The [physical test plan](Cluster.md) covers hardware that a single-Mac test cannot validate.
- [Catalog updates](Updates.md) and model downloads use separate checks. Developer setup installs pinned packages from [requirements.lock](../Runtime/requirements.lock) and optionally [media.lock](../Runtime/media.lock).
