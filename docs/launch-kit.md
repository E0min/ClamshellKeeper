# ClamshellKeeper Launch Kit

## Positioning

ClamshellKeeper is the safe clamshell mode for long-running Codex and Claude Code tasks.

Primary promise: **Close the lid. Keep the work alive.**

Audience: MacBook users running long AI coding, build, test, or research jobs from Codex and Claude Code CLI.

Proof points:

- Watchdog-owned activation and crash recovery
- 3-hour bounded default session
- AI-process auto-off with a 5-minute grace period
- Battery and thermal safety
- Exact two-command sudoers scope
- 33 regression tests and signed app bundle validation

## Five low-cost growth plays

### 1. The lid-close video

- Channel: X, YouTube Shorts, Reddit
- Message: “Start Codex. Close the MacBook. Come back to a finished task.”
- Why it works: The value is visual and understood in seconds.
- Cost efficiency: One screen recording, one laptop, no paid production.

### 2. The before/after developer story

- Channel: Hacker News, r/macapps, r/LocalLLaMA
- Message: “Before: leave the lid open and waste desk space. After: close it and let the job run safely.”
- Why it works: It turns a small annoyance into a relatable workflow upgrade.
- Cost efficiency: Founder-written post using the existing README and demo.

### 3. The safety teardown

- Channel: GitHub Discussions and technical blog post
- Message: “Why ClamshellKeeper uses a lease, process-group recovery, and exact sudoers rules instead of a blind caffeinate loop.”
- Why it works: Technical audiences reward transparent failure handling.
- Cost efficiency: Reuse the existing SECURITY.md and test suite as evidence.

### 4. The AI tool integration post

- Channel: Codex/Claude Code communities
- Message: “Your AI coding agent can keep working after you close the laptop.”
- Why it works: It attaches ClamshellKeeper to an existing intent instead of selling a generic sleep utility.
- Cost efficiency: Community posts target users already feeling the pain.

### 5. The open-source credibility loop

- Channel: GitHub README, release notes, weekly changelog
- Message: “Every safety claim is backed by code, tests, and a reversible recovery command.”
- Why it works: Power-management utilities need trust before adoption.
- Cost efficiency: Documentation compounds with every release.

## Ready-to-post copy

### X / Threads

> Your MacBook can sleep. Your Codex job doesn’t have to.
>
> ClamshellKeeper lets you start a long Codex or Claude Code task, close the lid, and walk away — with timers, battery safety, AI auto-off, and a crash watchdog.
>
> Close the lid. Keep the work alive.

### Hacker News

> I built ClamshellKeeper for a simple workflow: start a long Codex or Claude Code task, close the MacBook, and let it keep running in clamshell mode.
>
> The interesting part is the failure handling. It uses a durable lease, watchdog-owned activation, a suspended process group recorded before ON, exact sudoers scope, bounded timers, and recovery tests for delayed process races.
>
> It is source-build-only for now and documents the recovery path explicitly.

### Reddit

> Does anyone else leave their MacBook open just so a long AI coding task keeps running?
>
> I made ClamshellKeeper to solve that workflow: close the lid, keep Codex/Claude Code running, and automatically clean up with a timer, battery protection, and crash recovery.
>
> It is macOS-only and source-build-only, with the safety model documented in the repo.
