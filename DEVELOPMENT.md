# Development
<!-- vim: set textwidth=72 expandtab: -->

## Scope

oaistt.nvim 0.1 is intentionally focused on one asynchronous pipeline:

```text
record WAV → upload for transcription → insert text
```

The base plugin has no Lua dependencies and does not require audio
conversion tools. Fidget integration is optional. Context-aware
correction is reserved for 0.2 and should remain separately configurable
from transcription providers and models.

## Layout

```text
lua/oaistt/config.lua    defaults, validation, and profile/credential resolution
lua/oaistt/recorder.lua  recorder selection and process control
lua/oaistt/client.lua    curl multipart transcription client
lua/oaistt/target.lua    buffer, range, and terminal delivery
lua/oaistt/ui.lua        Fidget, native, and notification progress
lua/oaistt/init.lua      public API, commands, and session state machine
lua/oaistt/health.lua    :checkhealth oaistt
tests/run.lua            dependency-free headless test suite
```

Only one session may be active:

```text
idle → recording → stopping → transcribing → idle
```

Recorder and curl handles, temporary audio, target state, and
cancellation intent are owned by that session. Cleanup must remain
idempotent on success, cancellation, and all error paths.

## Architecture and invariants

- Spawn processes with argv tables, never shell command strings.
- Snapshot the model, language, and target when a session starts; reject
  stale callbacks by session ID.
- Resolve credentials only when used and redact secrets from diagnostics.
- Keep internal errors structured and notify only at public boundaries.
- Delete only plugin-owned temporary files and make cleanup idempotent.
- Keep optional integrations from becoming base runtime dependencies.

## Version 0.2 direction

Add optional context-aware correction between transcription and
delivery. Correction providers and models remain separate from
transcription. Give the model bounded target context followed by
dictation treated strictly as data; it should correct likely recognition
errors without changing intent. Never execute or submit corrected text,
and make privacy limits and failure fallback behavior explicit. The
feature remains disabled by default.

## Tests

The suite uses fake recorder and curl executables. It requires neither a
microphone nor network access:

```sh
nvim --headless -u NONE -l tests/run.lua
```

The supported release matrix is Neovim 0.11 and 0.12. Before submitting
a change, run the suite against both lines and check for whitespace
errors:

```sh
git diff --check
```

Real-world checks should additionally cover:

- start, stop, cancellation, and repeated sessions with a real
  microphone;
- local unauthenticated and remote authenticated endpoints;
- normal, insert, selected-range, and terminal destinations;
- Fidget and native progress backends;
- `:checkhealth oaistt` guidance.

## Commit messages

Use lowercase for a one-line commit message:

```text
add github actions ci
```

When a commit has a body, use normal capitalization in both its subject
and body:

```text
Add GitHub Actions CI

Run the test suite on both supported Neovim versions.
```

## Release checklist

1. Run the complete test matrix.
2. Smoke-test `require("oaistt").setup()` and `:checkhealth oaistt`.
3. Verify README installation and configuration examples.
4. Confirm source headers and `LICENSE` attribution.
5. Commit on `main`, then tag the release (for example, `v0.1.0`).
6. Push `main` and the tag and create GitHub release notes.

## Attribution

The implementation was written by thias with OpenAI Codex assistance.
Source headers record authorship, license, version, date, and the Neovim
versions used for verification. The design was informed by gp.nvim's
Whisper workflow, but oaistt.nvim is an independent implementation and
has no gp.nvim runtime dependency.
