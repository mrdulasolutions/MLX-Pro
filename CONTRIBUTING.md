# Contributing to MLX Pro

Start with a small, reproducible case. Include the Mac chip, memory, macOS version, model ID and steps that show the problem. Use fictional files and prompts. For anything sensitive, follow the [security guide](SECURITY.md).

## Set up a checkout

Follow [Build from source](README.md#build-from-source). The app targets Apple silicon. Open `MLX Pro.xcodeproj` in Xcode for SwiftUI development. The [architecture guide](Docs/Architecture.md) maps the main code paths. Use a test account or temporary folders when trying changes that write data. A development build can see the same Application Support directory as an installed build.

## Fast checks

On an Apple silicon Mac with Xcode and Python 3.12, run the same checks used by CI.

```sh
Scripts/check-source.sh
```

This builds an unsigned Debug app in temporary storage and runs the reply tests, repository checks and four Python test modules. No model download, GPU inference, installation or release step is involved. Set `PYTHON` to the full path to Python 3.12 if needed.

## Local integration tests

For the full Python suite, choose **Set Up** in the app, then run these commands from the project root.

```sh
support="$(cd Runtime && python3 -B -c 'import library; print(library.ROOT)')"
py="$support/Engine-0.33/bin/python"
"$py" -IB -m unittest discover -s Tests -p 'test_*.py' -v
```

| Area | Run | Local requirements |
| --- | --- | --- |
| PDF recognition | `Tests/check-pdf.sh` | Vision, generated pages, macOS 26+ for structured tables |
| Model selection | `Tests/check-catalog.sh` and `Tests/check-discovery.sh` | Native app and bundled catalog |
| Chat and recovery | `Tests/check-chat-recovery.sh` and `Tests/check-models.sh /absolute/path/to/model` | Text engine and local text weights |
| Files and follow-ups | `Tests/check-document-chat.sh` | Qwen3 0.6B, Gemma 4 E2B and SmolVLM 256M in 4-bit MLX format, plus media setup |
| Media library | `Tests/check-library.sh "$qwen" "$smol" "$gemma"` | Absolute paths to those three local folders in the order shown by the variables |
| Training and removal | `Tests/check-training.sh` and `Tests/check-add-ons.sh` | Local Qwen3 0.6B 4-bit, Metal and space for temporary adapters |
| Permissions and tools | `Tests/check-tools.sh` and `"$py" -IBu Tests/tool_mesh.py` | Local runtime and fixture services |
| Local server and distributed workers | `"$py" -IBu Tests/smoke.py` and `"$py" -IBu Tests/ring.py` | Qwen3 0.6B 4-bit, Metal and local sockets |
| Single installation | `python3 -IB Tests/check-install.py` | macOS signing tools and isolated fixture bundles |

Run the relevant checks for your changes. Report what you tested and what you could not test. Use the [cluster plan](Docs/Cluster.md) for real hardware. The loopback test alone cannot demonstrate a physical cluster.

## Before opening a pull request

- Add a regression test for the original problem. Keep generated files under `.build/` and use temporary chat databases.
- Keep the UI easy to read. Test keyboard access, light and dark mode, and a narrow window for layout changes.
- Check both a new conversation and a reopened one. For API changes include streaming, cancellation and an access-denied case.
- Review `git diff --check` and the staged file list. Exclude account data, keys, local paths, model weights, personal screenshots, builds and training sets.
- Describe changes to storage, network access or user permissions. Keep signing, packaging and version changes separate unless the change needs them.

For curated model updates, follow the [catalog workflow](Docs/Updates.md). Contributors can test changes without the publisher’s private key.
