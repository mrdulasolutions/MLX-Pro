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
3. [ChatArchive.swift](../Sources/MLXPro/ChatArchive.swift) stores turns. [DocumentChat.swift](../Sources/MLXPro/DocumentChat.swift) builds a separate prompt for document questions. It can show source excerpts when a reply repeats or contains an unsupported amount. These checks cannot prove an answer is correct.
4. [Workspace.swift](../Sources/MLXPro/Workspace.swift) dispatches the prompt. [inference.py](../Runtime/inference.py) serves text. [media.py](../Runtime/media.py) handles supported media. [context_window.py](../Runtime/context_window.py) helps set the input and output budget. [ReplyRenderer.swift](../Sources/MLXPro/ReplyRenderer.swift) formats the assistant response for the Mac.
5. [ChatRecovery.swift](../Sources/MLXPro/ChatRecovery.swift) detects loops while streaming and excludes failed turns from later prompts. The saved history remains available.

## Learn a style or find a fact

[TrainingStudio.swift](../Sources/MLXPro/TrainingStudio.swift) keeps draft examples separate from approved pairs. [train.py](../Runtime/train.py) prepares the run. [training_quality.py](../Runtime/training_quality.py) checks the model and adapter. Training writes a separate add-on and leaves base weights intact. See [quality checks](TrainingQuality.md) for limitations.

For an exact fact, [SourceSearch.swift](../Sources/MLXPro/SourceSearch.swift) searches prepared text, with page references where available. [Longer-term retrieval experiments](Retrieval.md) run outside the production app.

## Trust boundaries

- The local text server binds to loopback. [sharing.py](../Runtime/sharing.py) adds optional HTTPS access on a chosen network. Review the [network guide](Network.md).
- [tool_policy.py](../Runtime/tool_policy.py) checks the caller and allowed tools. [mcp_client.py](../Runtime/mcp_client.py) contacts a configured server. The owner reviews Chat calls. API grants can allow unattended use.
- [cluster.py](../Runtime/cluster.py) runs the distributed workload. The initiating Mac hosts the API. The [physical test plan](Cluster.md) covers hardware that a single-Mac test cannot validate.
- [Catalog updates](Updates.md) and model downloads use separate checks. Developer setup installs pinned packages from [requirements.lock](../Runtime/requirements.lock) and optionally [media.lock](../Runtime/media.lock).
