# AI Usage for Boring Notch

A native Swift extension for subscription quota remaining, reset times, daily local CLI token history, and a **Google Cloud VM workspace tab**. No Electron, embedded browser, Node runtime, or app-side access to CLI credentials.

The existing host is sandboxed. A short-lived, unsandboxed collector reads the coding tools’ credentials/logs and writes a summary. The extension reads only that summary folder, explicitly selected with the macOS file picker. This avoids weakening the host sandbox or asking the extension to access your CLI credentials.

## Build and try

```sh
cd extensions/ai-usage
bash build.sh
swift run --jobs 2 UsageChecks

# Preview fixtures first; this does not read credentials or logs.
./dist/notch-usage --demo --output /private/tmp/notch-usage-demo/usage.json
```

Install `dist/AIUsage-development.zip` in **Settings → Extensions**. This is an ad-hoc signed local extension: the host must be a Debug build with development extensions enabled, or a personal optimized Release built with `BN_LOCAL_ADHOC_EXTENSIONS` as described in [the host guide](../../docs/extensions.md#personal-optimized-release-opt-in). Default official Release builds reject this package. No host signing policy is changed by this extension.

Open **AI Usage → Settings**, click **Choose summary folder**, and select `/private/tmp/notch-usage-demo`. The expanded notch gains an **AI Usage** tab; scroll for daily history. The file is called `usage.json`.

## Google Cloud VM tab

The extension adds a **Workspace** tab for `workspace-ishaan` in project `paddox-dev`, zone `asia-south1-a`. Install the included helper from the extracted build folder with `./install-vm-helper.sh`; it copies a small Swift command to Application Support and registers a per-user LaunchAgent that wakes once a minute, runs `gcloud`, writes `vm-status.json`, and exits. In **AI Usage → Settings → Workspace**, select `~/Library/Application Support/BoringNotchVM`. Start and Stop buttons queue fixed gcloud operations for the helper. It uses the active `gcloud` login and does not read credentials inside the app or install anything on the VM.

CPU utilization comes from Cloud Monitoring's built-in Compute Engine metric and may lag several minutes. Free disk space is shown when the VM already has the Google Cloud Ops Agent sending `agent.googleapis.com/disk/bytes_used`; this build does not install or reconfigure that agent. Missing Monitoring permissions or guest metrics show as unavailable. The status helper polls every 60 seconds, skips metrics while the VM is stopped, and has a 20-second gcloud command timeout. Run `./uninstall-vm-helper.sh` to remove its LaunchAgent; status files stay in Application Support.

For your accounts, sign into Codex and Claude Code first, then run:

```sh
./dist/notch-usage --output "$HOME/Library/Application Support/NotchUsage/usage.json"
```

Choose `~/Library/Application Support/NotchUsage` in the extension’s settings. If the Claude Keychain entry needs a macOS access grant, run the collector manually once with `--allow-keychain-prompt`. Background runs never request interactive Keychain access. The collector does not refresh tokens or modify either CLI’s credentials; if access expires, use the tool’s own login/refresh flow.

The collector currently supports the **default CLI profiles** (`~/.codex`, `~/.claude`, default Claude Keychain service). Custom config directories and Keychain-only Codex authentication are not yet supported. Browser sessions are not read.

## Data sources and accuracy

- **Codex quota:** read-only `GET https://chatgpt.com/backend-api/wham/usage`, using the existing ChatGPT login and account ID from `~/.codex/auth.json`. Window lengths come from the response, not a hard-coded plan allowance.
- **Claude quota:** read-only `GET https://api.anthropic.com/api/oauth/usage`, using `claudeAiOauth` from `~/.claude/.credentials.json` or the `Claude Code-credentials` Keychain item. Includes session, weekly, and available Sonnet/Opus windows. A Team seat is supported only if its login has the usage scope and the service returns these fields. Missing quota stays **unavailable**, never 0% or 100%.
- These are existing client-service endpoints, **not stable public subscription APIs**. They can change. They are also used by [CodexBar](https://github.com/steipete/CodexBar/blob/main/docs/claude.md). Actual access on your Pro/Team accounts still needs a live test. A future Codex adapter can use the documented [`account/rateLimits/read`](https://developers.openai.com/codex/app-server/) protocol instead; this first version avoids starting another Codex process.
- **Daily tokens:** local `~/.codex/sessions`, `~/.codex/archived_sessions`, and `~/.claude/projects` JSONL logs. UTC day buckets, 30 days, both providers separated. Includes non-cached input, output, cache reads and cache writes; this is traffic, **not cost or percent of your subscription**. Codex cumulative counters and Claude message IDs avoid ordinary repeated/streaming records being counted twice. Claude copied parent/subagent messages deduplicate globally by message ID. Codex copied/forked rollouts may still duplicate inherited historical counters; totals are local activity, not an authoritative account ledger.
- Local history cannot include work on other machines, cloud-only sessions, missing/deleted transcripts, or an entire Team workspace. No dollar estimate is presented for your subscription.
- Reset times are absolute local dates; expired measurements explicitly request refresh. Summaries older than 15 minutes show a stale notice. Provider failures replace live bars with an error rather than claiming old values are current.

## Resource limits

- Extension: a maximum **512 KiB summary**, re-read off the main thread once a minute **only while a tab/settings view is mounted**. No credential reads, network requests, log scans, timers per provider, or continuously updating countdowns.
- Collector: runs once and exits; at most two sequential network requests, no retries; ephemeral URL sessions, no cookies/cache, redirects rejected, 256 KiB response cap, request/resource timeouts.
- History: 64 KiB file chunks, 1 MiB line cap, 32 MiB scan budget per invocation, at most 256 recent log files / 20,000 Claude message IDs. A partial scan is labeled; repeated invocations resume offsets. Very large/unusual histories may stay partial. Request IDs, file paths and numeric counters are saved only in private `history-state.json`; transcript text and credentials are never exported. Do not delete that state unless you intend to rebuild history.
- Reuse your existing scheduler to run the collector every **5 minutes**. With `launchd`, use `StartInterval: 300`, `RunAtLoad: true`, and `ProgramArguments` containing the **absolute collector path**, `--output`, and the **absolute usage.json path**. Do not use shell `~` or `$HOME` expansions in a plist. It exits between runs; `launchd` coalesces sleep rather than keeping the Mac awake. Automatic scheduling is not installed by this change.

## Validation

`swift run --jobs 2 UsageChecks` runs deterministic, credential-free regression checks without requiring XCTest/full Xcode. Tests cover quota absence/validation, reset timestamps, cumulative counters, cache accounting, streaming/copy deduplication, incremental resume, partial records/budgets, and private summary boundaries. A successful build/test is not a claim of live account or installed-host UI verification.

You can also run `python3 smoke.py dist/org.local.boringnotch.ai-usage.bnplugin/Contents/MacOS/AIUsage` after building. This checks the real C ABI create/metadata/lifecycle/destroy path without opening UI or reading credentials. The optimized package and collector were built successfully in this workspace; all 10 checks and this smoke check passed. Live quota testing still needs network access to Codex and readable Claude credentials/Keychain access. The full host UI and memory profile still need Xcode validation.
