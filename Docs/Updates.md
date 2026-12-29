# Model discovery and updates

MLX Pro 0.4.0 separates catalog refresh, model weights, local engines and the application. The app never installs software or model weights as part of a catalog check.

## Use the model browser

**Recommended** ranks eligible models on the Mac using estimated memory headroom, disk space, local engine support, verified revisions, the curated list and recent Hub activity. The first choices cover different tasks. When available, a new or trending model with a recognized engine and a comfortable fit gets one of the first two positions.

**New & Trending** reads two public lists from [Hugging Face](https://huggingface.co/docs/hub/en/api). “Newest” follows repository creation date and “Trending” uses the Hub ranking. The app samples public chat models from MLX Community and favors different families over repeated quantizations. Up to 10 new and 14 trending entries are inspected per refresh. The number shown can vary because of overlaps, unsupported repositories and availability. MLX Pro verifies the file list, size, configuration, tokenizer and available weight index before offering a download. It never runs code from search results.

**Explore All** combines the curated and cached discovery catalogs. Type to filter on the Mac. Press Return or click **Search Hub** to send the query to Hugging Face and inspect a page of MLX model results. **Load More** requests another page. Results can be sparse when a repository lacks compatible files. Use **Repository** to look up a specific public ID or model URL, or **Local Folder** for files on disk.

| Status | Meaning |
|---|---|
| Verified | The exact revision passed a test in MLX Pro or the current Mac completed a short generation test. |
| Compatible | The relevant engine recognizes the architecture. The exact conversion still needs a local test. |
| Experimental | Some compatibility information is missing or uncertain. Review the files. |
| Incompatible | A required file, supported hardware or valid weight layout is missing. |
| Setup needed | Install the relevant pinned engine to use this model. |

Memory fit is a separate estimate for a single Mac. A model can exceed the budget even when its architecture is supported. See the [fit calculation](Release.md) and use **Test on This Mac** to check local generation.

## Separate update controls

| Control | Scope |
|---|---|
| MLX Pro → Check for Updates | Opens Updates and refreshes public discovery metadata and any configured signed feed. |
| Models → Updates → Catalog | Toggle automatic refresh, refresh on demand or change the publisher source. The default is every 24 hours while the app is active. After a failure, automatic checks wait at least an hour. The previous cache stays usable. |
| Models → Updates → Models | Click **Check Models** to send the IDs of downloaded public repositories to the Hub. Imports are excluded. Compare the offered revision, memory, license and download size. Each update requires explicit confirmation. |
| Models → Updates → App & Engines | Compare this installation with the signed publisher’s software versions. Setup and repair use the local app’s locked dependencies. A newer version requires a separately reviewed build. |
| Development installer | Use [the single-install workflow](SingleInstall.md) for local app upgrades. It retains verified recovery ZIPs. |

The scheduler runs inside the Mac app. It installs no recurring background agent. Discovery uses ephemeral web sessions and never sends prompts, model inventory, hardware details or user tokens. Explicit repository lookups, model update checks and searches send their corresponding public IDs or query. As with any web request, the services can see the network address. Disable daily checks for manual-only catalog access. The `Catalog` folder inside MLX Pro’s existing Application Support directory holds `discovery.json`, settings and any accepted publisher catalog.

A model update downloads the selected commit into a staging folder. The worker checks disk space, downloaded file lengths, configuration and weight index. It verifies the active revision again and swaps directories on the same volume. The original stays under Models as a hidden folder ending in `.previous`. Keep room for both copies. Chats, project references and adapter paths continue to refer to the active folder. Verify adapter compatibility and match the same revision on every cluster peer. If you need the old model, stop the active server and import its backup directory using Local Folder. In a macOS file picker, Command-Shift-period shows hidden entries.

## Publish a curated recommendation change

The bundled catalog is signed locally with [CryptoKit](https://developer.apple.com/documentation/cryptokit/curve25519/signing/publickey). The app pins the public key in `Runtime/catalog-public-key.json`. The publisher’s private key stays in the owner-only file `~/.config/MLXProPublisher/catalog.key` outside the project and app. Keep it private and make a protected backup. Replacing the key requires a trusted app update. Never send it to a web host.

1. Edit the reviewed choices in `Scripts/UpdateCatalog.swift`. Compile that script with `Sources/MLXPro/ModelManifest.swift` and run it at the project root to rebuild `Runtime/catalog.json`. Inspect the diff, licenses and model revisions.
2. Choose a strictly increasing integer sequence. From the repository root, run `Scripts/sign-catalog.sh 2 /private/tmp/mlx-pro-catalog.json` for a first production successor to revision 1. Use the next unused number on subsequent releases. The signer includes the app version and the versions from both dependency locks.
3. Import the resulting file on a test Mac in **Updates → Catalog → Publisher source**. Verify the recommendations and test the relevant models. To change the catalog bundled with the next app, sign to `Runtime/curated.json` with that release’s sequence.
4. For remote delivery, serve only the signed envelope at a stable direct HTTPS URL. Enter the URL under **Publisher source** and choose **Save**. The app rejects redirects, oversized files, an untrusted signature, unsupported schema and downgrades. No remote hosting is configured in this local build. The Hub’s public discovery lists work without a publisher endpoint.

The feed only supplies metadata. It cannot supply a replacement public key, a shell command, an app binary, a Python dependency or a model verification badge. Publisher authorization and Apple application signing are separate.

## Repeat the checks

`Tests/check-discovery.sh` exercises an isolated catalog, offline behavior, signing and native views. Add `--live` to query public metadata. For an isolated update and replay test, create an ephemeral copy of a signed sequence 2 envelope and pass `--signed /absolute/path/to/file.json`. The signed test uses the bundled sequence 1 baseline. `Tests/test_catalog.py` covers explicit model replacement, retained originals and failed updates. `Tests/check-install.py` exercises application upgrades against temporary copies of existing release ZIPs.
