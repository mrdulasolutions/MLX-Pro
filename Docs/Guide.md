# MLX Pro user guide

[Build from source](../README.md#build-from-source) · [Development and tests](../CONTRIBUTING.md) · [Local upgrades](SingleInstall.md)

## Pick what you want to do

- **Chat** lets you ask a question. Send a message and MLX Pro starts the model for you.
- **Cluster** lets several Macs run one large model. For two Macs, enter the other Mac’s login and cable port. See [Connect Macs](Cluster.md).
- **Server** lets other apps use the model. You can keep chatting while you share. See [Share a model](Network.md).
- **Knowledge** lets you [search a saved set of files](Knowledge.md) and use it in a chat or project.
- **Training** lets you turn your own notes, documents and selected chat replies into examples. See [Teach a model](Training.md).

## Try it

1. Open your local build of MLX Pro. Select **Set Up** to install the pinned MLX stack. A developer build uses `uv` or Python 3.12. The first setup needs internet access.
2. In **Models**, choose **Add Model**. Start with 17 bundled choices and live additions ranked for this Mac. Choose a task, enable **Fits this Mac**, and review download size, memory and engine support. Qwen3 4B is a general writing option. Qwen3 0.6B is a smaller alternative.
3. Select **Open Chat**. Text chat starts a private server on this Mac. Supported media models use a separate local worker. Use Command-Return to send, Command-N for a fresh conversation, and Command-1 through Command-7 to change screens. Chat history is saved on this Mac. Open Help → MLX Pro Help for the searchable guide.
4. Stop the server before starting another workload. Command-period stops the active task. This version reserves the engine for one job at a time.

The model library supports MLX LM text architectures with safetensors weights and a compatible chat template. A GGUF file from Ollama or LM Studio needs a separate compatible MLX version. Gated downloads and embeddings are outside this version. Check each model card for its license, use conditions, redistribution rules and training rights.

## Choose a model

| Task | Try first |
|---|---|
| Writing and questions | Qwen3 4B |
| Short replies on a small memory budget | Qwen3 0.6B |
| Coding | Qwen 2.5 Coder 3B or 7B |
| Images and sampled video frames | SmolVLM 256M or Qwen3 VL 2B |
| Audio and photos | Gemma 4 E2B |

**Recommended** ranks models for this Mac. **New & Trending** checks public releases. **Explore All** filters the combined catalog offline. Press Return or choose Search Hub to query public MLX repositories. **Repository** inspects a specific public model URL or owner/model ID. Downloads use the reviewed revision. **Local Folder** checks weights in place.

**Models → Updates** separates daily discovery, installed model checks, engine repair and application versions. The default daily refresh runs while the app is active, fetches public metadata and keeps the last successful cache. Disable it in Catalog for manual-only checks. The optional signed publisher feed is local until an HTTPS source is configured. Updating any model requires a separate approval. See [Discovery and updates](Updates.md).

The **Fits** badge estimates single-Mac chat memory and disk space. **Tight fit** means the estimate is over 85% of the model budget. **Too large** indicates a model over that budget. The app offers a separate confirmation for larger downloads, for example to prepare a compatible cluster. **Low storage** blocks a download until there is room for the remaining files plus 2 GB. A model can require a separate engine installation. Other apps, long chats, training and media inputs can increase memory requirements.

The engine check distinguishes a known architecture from a specific conversion tested in MLX Pro. To check installed weights, stop the active job and choose **Test on This Mac** from the model's menu. MLX Pro runs a short, fixed text prompt through the base model in an offline worker. This leaves selection, chat history, adapters and API settings alone. The result lasts until the library reloads or the app closes. A successful test checks basic generation. Feature support, accuracy and larger prompts need separate evaluation.

## Switch models in a chat

Open **Chat** and choose another model at the top. If the picker is locked, wait for the reply to end. Stop the server first when it is safe. Stopping a shared server disconnects other users.

The chat keeps its name, project, files and draft. Each reply shows which model wrote it. Reopening the chat selects the last model you chose when the app is idle. A smaller model may see fewer earlier messages. The full chat stays saved.

The new model starts without an add-on or selected tools. Choose tools again if the new model supports them. If the chat contains a photo, video or sound, pick a model that can read it. Use **New Chat** to start fresh.

After an upgrade, **Set Up Chat** downloads the pinned chat library if needed. File search and answers run locally. You can check a reply against the saved source. Models can still make mistakes.

## Organize chats

Choose Chat to search past conversations by title or model. The folder button creates a project. Select a project and choose New Chat. The menu beside a chat lets you rename it, move it or delete it. Removing a project keeps the conversations. Projects organize the list and do not share context between conversations.

MLX Pro saves replies, prompts and prepared attachments to Chats/History.sqlite under Application Support. The file has user-only permissions and no separate encryption. Local backups may include it. API-only calls and unsent drafts are outside history. Earlier memory-only versions have no saved transcripts to migrate. Save any important text before quitting an older build.

## Export a chat as a PDF

Open the chat and choose **File → Export Chat as PDF** or press **Shift-Command-E**. You can also use the export button beside **New Chat**. For a different conversation, open its **…** menu in History. Choose a file name and folder, then click **Export**. Wait for the current reply to finish before you export.

The PDF includes every saved message in order, even those outside the window. It includes earlier reply attempts, warnings, tool names, file names and available page references. It leaves out unsent drafts, original attachments, hidden instructions, tool arguments and the text behind collapsed source references. Anything quoted in a message remains in the PDF. Review the PDF before sharing it.

## Attach local files

Choose the paperclip or drop a local file into Chat. Add your question and send. Model support appears under each model and in the attachment menu. Stop the text server before switching to a media model. On a new Mac, select a supported model and choose Set Up Media. Setup downloads a separate, hash-pinned MLX-VLM environment. Media inference runs locally and reloads the model per reply.

| Input | Processing | Supported sessions |
|---|---|---|
| PDF, including scanned and mixed pages | Read text locally, keep page numbers and detect tables on macOS 26 or later. Choose View to check the result. | Text, media, adapters and compatible clusters |
| DOCX, RTF, UTF-8 text, code, CSV and JSON | Extract text without embedded pictures | Text, media, adapters and compatible clusters |
| JPEG, PNG, TIFF, WebP and HEIC | JPEG copy up to 1,024 pixels on the long edge | Supported local vision model |
| MOV, MP4 and M4V | Four evenly spaced stills in order, without audio | Supported local vision model |
| WAV, AIFF, MP3, AAC, FLAC, CAF and M4A | 16 kHz mono audio, up to 30 seconds | Full Gemma 4 with audio encoder |

The app accepts six files per message. Choose **Context** under the Chat box to see the selected model’s space, the reply reserve and the last prompt size. You can add up to 384 KB of document text in a text chat, or 24 KB in a chat with images, video or sound. The actual token count can impose a smaller limit. A chat can hold up to eight images or frames and one sound clip. Use up to 32 MB per file or 300 MB for a video. The history database stores the processed inputs so follow-ups work without the originals. See [support and design notes](Release.md) for verified models.

## Check a PDF

Before sending a message or making training examples, click **View** or **Check Text** on the file. Compare the page on the left with the text on the right. Click **Zoom In** for small print. Fix mistakes in the text and check each marked page. The original PDF stays the same. If a page is hard to read, try a clearer scan.

The reader checks selectable text, reads the page image and tries smaller sections when a scan looks incomplete. It may still miss words or confuse digits. Check dates, totals and table headings yourself. Older conversations contain the text read at the time. To scan a file again, attach the original in a new chat.

## Ask about a document

When a form lists several IDs, check the label for each one. Ask for the exact field you want, such as “What is the employer ID?” To challenge a reply, ask “Are you sure?” or name the label you want checked. Chat can show lines from the same file under **MLX Pro · From your files**. A dated letter can show what was true when it was written. To check what is true today, use a recent record.

Attach a file and ask about it. For a short file, Chat can read the whole thing. For a long file, Chat looks for matching parts on your Mac. It checks words and, when available, their meaning in English. Asking for a broad summary of a long file can skip details. Ask about a specific topic to find more.

Choose **See text sent to the model** to read the passages for that answer. A quote beside a number shows a matching line. If a reply gives just one number and the source lists several amounts, Chat can show those rows together. Open **Show model reply** to see the number the model picked. Check that the label fits your question. Choose **View source** to see the full saved text. Check scans against the original.

You can reopen a chat and keep asking questions. To change topics, turn off **Use files from this chat**. This leaves your files in History. Opening a chat turns file use back on.

If the model repeats a paragraph or gives an amount that doesn’t match the source, Chat can show lines from the file. Choose **Show model reply** to inspect the answer. The checks can miss errors, including a real amount taken from the wrong row. Chat uses the latest attached group by default. Name a file or ask to compare both files to change the scope. Tool requests and conversations with pictures, sound or video keep their usual message order. These changes are local to Chat. The API still returns the model’s answer.

## Read and copy replies

Chat formats Markdown as the model responds. Headings, emphasis, nested lists, quotes, tables, web links and code blocks work across models and adapters. Your own messages appear exactly as sent. The app displays HTML as text and does not load remote images.

Use **Show Markdown** (`</>`) on a reply to see the original text. Choose **Copy Markdown** for the full answer or **Copy code** for a single snippet. When a model wraps its whole answer in an `md` or `markdown` code block, Chat formats the contents. The source view, clipboard copy of the answer, conversation history and server API keep the original text.

Formatting runs only in the Mac chat view. A JSON object or array appears as literal code so syntax inside strings stays intact. A reply that ends at the token limit gets a separate notice below the answer. Neither styling nor notices enter the next prompt. External clients receive the model’s original text through both streaming and regular chat completions and can render it however they choose.

If a reply gets stuck in a loop, Chat stops it and saves what came back. It skips that question, its files and the broken reply the next time the model reads the chat. **New Chat with This Question** copies your question and files into a fresh draft. Review it and send when ready. Chat can also offer this option when different questions get the same full answer.

If an add-on fails a reply check, choose **Use Original Model**. If the server is running, stop it first when it’s safe. The app keeps your draft and leaves your old chat in History. It never sends the draft or runs a tool on your behalf during this switch.

## Teach a model

1. Open **Training → Add info**. Paste notes or add documents. With a text model running on this Mac, choose **Make Drafts**. If the model is off, you can start it here. In Chat, choose **Use as Training Example** under a reply to start with one exchange.
2. In **Review**, check the question and answer. Fix errors and remove sensitive details. Approve the examples you want to use. Pick **Test Only** for separate checks. **Export Approved** makes a separate MLX dataset you can keep.
3. In **Train**, stop the server when it is safe to do so. Pick a model and confirm the run. Training saves a separate add-on. Your original model stays available.
4. In **Try it**, ask both versions a new question. Try an unrelated question too. Choose **Try in Chat** to use the add-on. For names and numbers, choose **Find in Files** and check the source page.

Choose **Remove File** to remove an import and its linked examples from this set. This leaves the original document, earlier exports and existing add-ons in place.

To delete one trained version, open **Models → Trained models** or choose a saved add-on in **Training → Try it**. Click **Delete…**, check the run name, then choose **Move to Trash**. The original model, other runs, examples and chat history stay on your Mac. Chats that used the removed add-on open for reading.

Read the [training research and local test results](TrainingQuality.md). See the [training guide](Training.md) for examples, privacy, advanced controls, and existing MLX folders. Training runs on a single Mac. Check the license and your rights to use the data. Training can teach a style, but a model can still give wrong answers.

## Connect tools

Open **Tools → MCP Servers** to discover tools from Firecrawl, Treg, a custom Streamable HTTP endpoint or a trusted local executable. Review the schemas and select specific tools. Restart a running server to load new connections. In Chat, choose the wrench to enable entire connections for one reply. Only tools approved in MCP Servers are available. Models with supported native tool parsers can propose calls. Inspect each set of arguments and allow it once or decline. Other models can use reviewed results attached through **Run Tool**.

Use **Tools → API Access** to issue and revoke individual keys. A new key can use the active model. Each tool permission also allows unattended API calls. Services can receive private data, change accounts and charge for requests. Restrict the provider credentials and grant only necessary tools. See the [MCP and API guide](Tools.md) for setup, examples and cluster access, and the [design comparison](ToolsResearch.md) for the research.

## Connect an app

In **Server**, start a text model or use the one already running in Chat or Cluster. Models marked **Chat only** need the media engine. Choose a model that can run text requests, such as Qwen3 or Gemma 4 E2B. For an app on this Mac, use **Add Local User**, the local URL and the model ID. Keep the owner key private. It changes each time the server starts. User keys last until you replace or revoke them.

For another device, choose **Add Network User** or turn on **Allow network access** in **API Access**. Pick a private network and choose **Start Sharing**. Give the user the network URL, model ID and public certificate. Send their key privately. The client must support a trusted server certificate. **Stop Sharing** keeps Chat running. Sharing is off at launch. Read the [network guide](Network.md) before sharing.

[Knowledge](Knowledge.md#api) adds optional collection search and source passages. Grant access to each collection separately.

Use the OpenAI chat completions protocol with text-only messages, optional streaming, and temperature zero. Omit unsupported parameters. GET /v1/models lists the single loaded model. GET /v1/tools lists permitted tools. POST /v1/tools/call invokes a tool. Use the optional mlx_tools array for model-driven calls. POST /v1/chat/completions accepts up to 256 KiB and 256 messages, with a maximum of 4,096 output tokens. The [context window](Context.md) for the prompt and reply depends on the loaded model and memory estimates. A cluster uses the smallest window among its Macs. The example on the server screen expects MLX_PRO_KEY in the client's environment.

No hosted inference account is used. Repository lookups and downloads contact Hugging Face. Setup contacts package and Python distribution hosts. Inference and training use local paths with offline mode enabled. Optional MCP tools may contact external providers. A cluster shares computation, prompt tokens and tool results with selected peers. Use trusted models and peers only.

## Files on disk

Fresh installations use ~/Library/Application Support/MLX Pro. Existing installations continue to use their original application-support directory, including models, adapters and the Python environment. Tools/access.json stores approvals, tool definitions and hashes of user keys. Connection details live in Keychain. Network holds each address’s public certificate and private key. Keep the private keys on this Mac. Models contains downloaded weights. Adapters contains training output. Training Sets holds saved examples and source quotes. The sample comes with the app. Engine-0.33 contains the Python environment. The packaged installer also uses Python and Cache. Imported folders stay where they are. A stopped download can leave a hidden partial directory. Resume by choosing the same repository. Keep the model and its adapter together.
