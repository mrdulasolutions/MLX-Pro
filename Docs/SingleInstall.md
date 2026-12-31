# Keep one installed copy of MLX Pro

Use the development Mac’s **~/Applications/MLX Pro.app** as the launch target. The application identifier is `com.matthewdula.MLXPRO`. Builds through 9 used `local.brasswing.mac`. The installer recognizes those older copies for migration, audit and recovery only. It upgrades the same application path and keeps the previous ZIP. Use the installed app for everyday launches.

On first launch, the app copies the previous selected model and imported folder paths into the new preferences domain if missing. Models, adapters, chats and the tool policy remain in the existing Application Support folder. The Keychain service name stays unchanged to preserve saved connections. macOS may request access again when an updated ad-hoc signed app uses a saved credential. No installer step writes to Application Support.

## Build and install

Increment `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `MLX Pro.xcconfig` for each local release. From the project root run the following command.

```sh
Scripts/build-install.sh
```

The wrapper explicitly clears `SIGN_ID`, packages an ad-hoc local build, runs the bundle verifier and places the versioned ZIP and checksum in `dist`. It then installs the release and retires redundant project bundles. Each version gets its own directory. Reusing a version number stops the wrapper before packaging.

## Install an existing local release

Use a release produced by this project on this Mac. The installer checks ZIP integrity, the app and executable names, the bundle identifier, the local ad-hoc signature, the marketing version and build number. A matching checksum and an ad-hoc signature establish consistency only. Never use this workflow to install a ZIP from an untrusted source.

```sh
python3 -IB Scripts/install-local.py --audit
python3 -IB Scripts/install-local.py --release 'dist/MLX Pro 0.6.13'
python3 -IB Scripts/install-local.py --release 'dist/MLX Pro 0.6.13' --apply --zip-only --defer
```

The second command is a dry run. Replace `0.6.13` with the actual packaged version. A fresh installation uses an exclusive rename. Updates swap the verified bundle into place atomically on the same volume. A conflicting or lower build number, a lower product version, an unexpected app or a symlink at a managed location stops installation. An identical installed release can be rechecked.

## What cleanup covers

Cleanup is limited to `~/Applications/Brasswing.app` and this project’s recognized local copies. These include versioned `dist` products, previous `.build/install.*` staging copies, two legacy staging folders and Xcode’s project-local Debug and Release products. It checks each bundle before acting. Separately identified previews, other users’ applications, unrelated bundles and system-wide installations remain untouched.

Each retired bundle gets an existing matching release ZIP or a new ZIP under `.build/Recovery.noindex`. The installer extracts that ZIP, verifies its app signature and compares all file bytes, relative paths and executable bits with the source. It then moves the original bundle to a private non-app backup folder. The `--zip-only` option removes only the newly moved backup after a second comparison. Omit it to keep the extra `.saved` copy. Existing ZIPs and screenshots remain available. Launch Services gets a targeted unregister request for each retiring path and a registration request for the canonical installation. There is no global database reset.

The installer checks active app paths and never sends a quit or kill signal. With `--defer`, a busy target or duplicate triggers a single background process. It retries only the inspected paths after those sessions exit. It stops on a changed copy, failure, completion or the 24-hour timeout. Status and logs are under `.build/Recovery.noindex/wait-*`. It installs no login item or recurring service. If the Mac restarts or the wait expires, repeat the install command. Without `--defer` busy copies remain in place and the command reports them.

## Verify

After any active older windows close, run the checks below. The audit should show one matching bundle at `~/Applications/MLX Pro.app`. Spotlight may need time to refresh. Inspect any extra locations before changing them. The installer only manages the paths listed above.

```sh
python3 -IB Scripts/install-local.py --audit
Tests/verify-bundle.sh
mdfind "kMDItemCFBundleIdentifier == 'com.matthewdula.MLXPRO' || kMDItemCFBundleIdentifier == 'local.brasswing.mac'"
```

The integration test runs against two existing project ZIPs in a temporary fixture tree. It uses mock process state and disables Launch Services changes. It exercises a busy target and duplicate, the old app name when available, a verified upgrade, recovery ZIPs, data preservation, idempotence and rejection of invalid checksums, symlinks and downgrades.

```sh
python3 -IB Tests/check-install.py
```
