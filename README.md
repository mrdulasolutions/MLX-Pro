<p align="center">
  <img src="Sources/MLXPro/MLXProAppleWhite.icon/Assets/MLX%20Pro.png" width="98" alt="">
</p>
<h1 align="center">MLX Pro</h1>
<p align="center"><strong>Chat with open models, train an add-on and serve a model from your Mac.</strong></p>
<p align="center">
  <a href="https://github.com/mrdulasolutions/MLX-Pro/actions/workflows/checks.yml"><img alt="Build and tests" src="https://github.com/mrdulasolutions/MLX-Pro/actions/workflows/checks.yml/badge.svg?branch=main"></a>
  <a href="LICENSE"><img alt="Apache License 2.0" src="https://img.shields.io/badge/license-Apache_2.0-78634c"></a>
  <img alt="Apple silicon running macOS 15 or newer" src="https://img.shields.io/badge/macOS_15%2B-Apple_silicon-c95820">
</p>
<p align="center">
  <a href="#build-from-source">Build</a> ·
  <a href="Docs/Guide.md">User guide</a> ·
  <a href="Docs/Training.md">Training</a> ·
  <a href="Docs/Network.md">Server</a> ·
  <a href="Docs/Cluster.md">Cluster</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

MLX Pro is a native Mac app built with SwiftUI and [MLX](https://github.com/ml-explore/mlx). Choose a model that fits your Mac, give it a file and check its answer against the source. Once the engine and weights are installed, local chat and training work offline.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Images/chat-dark.png">
  <img src="Docs/Images/chat.png" width="100%" alt="Qwen3 turns an attached garden plan into a planting calendar in an MLX Pro project. The answer links back to the source file.">
</picture>

> [!NOTE]
> **Source-only alpha.** Build locally with Xcode. This repository has no downloadable app release or bundled model weights. Physical Thunderbolt cluster testing is still pending.

## What you can do

| Goal | Start here |
| --- | --- |
| Pick a model | [Models](Docs/Guide.md#choose-a-model) estimates memory, storage and engine support before you download. Check the model card and license first. |
| Switch models | [Choose another model in Chat](Docs/Guide.md#switch-models-in-a-chat) and keep your messages, files and project together. |
| Ask about a file | [Chat](Docs/Guide.md#ask-about-a-document) searches long documents on this Mac. Check the passages and page numbers sent to your model. Compatible models also accept images, sampled video frames or short audio clips. |
| Save files for later | [Knowledge](Docs/Knowledge.md) searches private collections, shows source passages, links a project and lets you grant access to individual API users. |
| Save a conversation | [Export Chat as PDF](Docs/Guide.md#export-a-chat-as-a-pdf) prints the full transcript with formatting, file references and page numbers. |
| Check a fact | [Check Text](Docs/Guide.md#check-a-pdf) shows the original PDF beside its text. Fix a digit before asking a question. Use **Find in Files** to look up a phrase. |
| Teach a response style | [Training](Docs/Training.md) turns notes or replies into examples for review. Train a LoRA or QLoRA add-on, then compare it with the original model. |
| Connect an app | [Server](Docs/Network.md) accepts a subset of OpenAI chat completions. Start on this Mac and optionally share over HTTPS on a trusted network. |
| Give people access to tools | [MCP Servers and API Access](Docs/Tools.md) let you approve tools by connection and choose which ones each API user can run. |
| Run a larger model | [Cluster](Docs/Cluster.md) splits a supported model across Macs. Each Mac holds its own share in memory and needs a full copy on disk. |

<details>
<summary><strong>See model selection, scan review and training</strong></summary>

### Check the fit before downloading

![The model picker shows estimated memory, download size and support for each input type.](Docs/Images/models.png)

### Review scanned text on your Mac

![A generated PDF and its editable text appear side by side, with a check for uncertain pages.](Docs/Images/pdf-review.png)

### Compare the original and the trained model

![The same question answered by a base model and a local add-on trained on a small fictional project.](Docs/Images/training.png)

These examples use sample data. A successful training run does not guarantee factual accuracy.

</details>

## Build from source

Use an Apple silicon Mac with macOS 15 or later, full Xcode with the macOS 26 SDK or newer, and [uv](https://docs.astral.sh/uv/getting-started/installation/) or Python 3.12. Table detection needs macOS 26 or later. Check the [cluster requirements](Docs/Cluster.md#requirements) for multi-Mac use.

```sh
git clone https://github.com/mrdulasolutions/MLX-Pro.git
cd MLX-Pro
Scripts/build.sh Debug
open ".build/Derived/Build/Products/Debug/MLX Pro.app"
```

Xcode fetches pinned Swift packages on the first build. This builds an ad-hoc signed app inside the checkout. For regular use, follow the [single-install guide](Docs/SingleInstall.md) to maintain one copy in your home Applications folder.

1. Choose **Set Up** to install the pinned local engine. This step needs the internet.
2. Open **Models → Add Model**. Choose **Fits this Mac**. Start with Qwen3 0.6B for a small text test or import a compatible MLX folder.
3. Choose **Open Chat** and send a message. Try a short document and ask for a table. Check names and amounts against the original.
4. Use **Help → MLX Pro Help** for shortcuts and guided setup. The [user guide](Docs/Guide.md) covers model updates, attachments, context and saved chats.

## Connect a local client

In **Server**, start a text model and choose **Add Local User**. Set `MLX_PRO_URL` to the displayed URL including `/v1` and provide `MLX_PRO_KEY` privately in your environment. List the active model with this request.

```sh
curl --fail-with-body "$MLX_PRO_URL/models" \
  -H "Authorization: Bearer $MLX_PRO_KEY"
```

See the [request examples and permissions](Docs/Tools.md) and [model context limits](Docs/Context.md). The API returns model output. Rich text, source checks and [recovery from repeated replies](Docs/ChatRepetition.md) run in the Mac chat interface.

## Privacy and limits

- Setup, downloads, Hub searches and catalog refreshes use the internet. You can turn off daily discovery. Local inference requires no hosted account.
- Chats, prepared attachments and Knowledge collections live in local SQLite databases without separate encryption. [Storage details](Docs/Guide.md#files-on-disk) explain what stays on disk.
- Sharing starts off. Cluster peers process model inputs. External MCP services can receive arguments, perform actions or charge fees. Review [access boundaries](SECURITY.md) before granting access.
- A model can give a convincing wrong answer. Use the page preview for exact numbers and [test an add-on](Docs/TrainingQuality.md) on questions you held back.

## Develop

Start with the [architecture](Docs/Architecture.md), [test instructions](CONTRIBUTING.md) and [local verification notes](Docs/Release.md). Model discovery, training and API behavior have separate tests. Read [how local document search works](Docs/Retrieval.md) and see the earlier experiments.

MLX Pro is an independent project by **Carolina SI/AI, a DBA of M.R. Dula Enterprise, LLC**. The source is licensed under [Apache 2.0](LICENSE). Models and third-party dependencies have their own licenses. Apple does not sponsor or endorse this project.
