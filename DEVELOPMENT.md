# Development
<!-- vim: set textwidth=72 expandtab: -->

## Scope

oaistt.nvim keeps two narrow asynchronous paths:

```text
record → transcribe → optional correction → insert
selection → correction → guarded replacement
```

The base plugin has no Lua dependencies and does not require audio
conversion tools. Fidget integration is optional. Correction remains
separately configurable from transcription providers and models.

## Layout

```text
lua/oaistt/config.lua    defaults, validation, and profile/credential resolution
lua/oaistt/recorder.lua  recorder selection and process control
lua/oaistt/client.lua    curl multipart transcription client
lua/oaistt/correction.lua correction prompt and Chat Completions client
lua/oaistt/correct.lua   commands, mappings, ranges, guarded replacement
lua/oaistt/target.lua    buffer, range, and terminal delivery
lua/oaistt/ui.lua        Fidget, native, and notification progress
lua/oaistt/init.lua      public API, commands, and session state machine
lua/oaistt/health.lua    :checkhealth oaistt
tests/run.lua            dependency-free headless test suite
```

Only one STT session may be active:

```text
idle → recording → stopping → transcribing → [correcting] → idle
```

Recorder and curl handles, temporary audio, target state, correction
profile, and cancellation intent are owned by that session. One manual
correction may run independently and may overlap an STT session. Cleanup
must remain idempotent on success, cancellation, and all error paths.

## Architecture and invariants

- Spawn processes with argv tables, never shell command strings.
- Snapshot models, language, and target when a session starts; reject stale
  callbacks by operation or session ID.
- Resolve credentials only when used and redact secrets from diagnostics.
- Keep internal errors structured and notify only at public boundaries.
- Delete only plugin-owned temporary files and make cleanup idempotent.
- Share the text-only correction client between manual and automatic paths;
  never implement automatic correction by temporarily inserting raw text.
- Never overwrite foreign commands or mappings; report collisions through
  `:checkhealth oaistt`.
- Keep optional integrations from becoming base runtime dependencies.

## Correction

Manual correction captures bounded preceding context and an extmark range.
It replaces text only if the range still matches its original snapshot.
Characterwise and linewise ranges retain their shape; blockwise selections
expand to all touched lines. `:OaisttCorrectCancel` cancels the one active
manual request without changing its text.

Automatic correction operates on the raw transcript before delivery and is
owned by the STT session. Failure either inserts the uncorrected transcript
with a warning or aborts, according to `correction.auto.on_error`. Context
and dictation are untrusted data; corrected text is never executed or
submitted. The feature remains disabled by default.

`:OaisttCorrect` is canonical. Setup installs the `:Correct` alias and
normal/visual `crt` mappings only when correction is enabled and the exact
names are free. Lazy-loading placeholders must be gone before collision
checks run.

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
- command, operator, visual, and automatic correction paths;
- local and remote correction providers, cancellation, and raw fallback;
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
5. Merge the reviewed development branch into `main` and wait for CI.
6. Tag the release commit (for example, `v0.2.0`), push the tag, and create
   GitHub release notes.

## Attribution

The implementation was written by thias with OpenAI Codex assistance.
Source headers record authorship, license, version, date, and the Neovim
versions used for verification. The design was informed by gp.nvim's
Whisper workflow, but oaistt.nvim is an independent implementation and
has no gp.nvim runtime dependency.
