# oaistt.nvim
<!-- vim: set textwidth=72 expandtab: -->

Speech-to-text dictation and context-aware text correction for Neovim.

<!-- TOC -->

- [What this is](#what-this-is)
- [Requirements](#requirements)
- [Installation](#installation)
- [Usage](#usage)
- [Correction](#correction)
- [Options](#options)
- [Lua API](#lua-api)
- [Troubleshooting](#troubleshooting)
- [Development and license](#development-and-license)

<!-- /TOC -->

## What this is

oaistt.nvim turns speech into text in Neovim. Press a key to start
recording, continue working without blocking the editor, then press it
again to transcribe and insert what you said.

It works with local or remote OpenAI-compatible transcription services.
Dictation can be inserted at the cursor, used to replace selected lines,
or placed into a terminal prompt without submitting it. Optional
context-aware correction can repair likely recognition errors manually
or before a transcription is inserted.

Correction is also useful independently of speech-to-text. Run
`:OaisttCorrect` (`:Correct` when available) on a line or range, use `crt`
as an operator with motions and text objects, or use visual `crt` on a
selection. Bounded preceding context helps the correction model preserve
technical names, terminology, tone, and intent without requiring audio.

The plugin has no required Neovim plugin dependencies. If
[Fidget](https://github.com/j-hui/fidget.nvim) is installed, oaistt.nvim
can use it to show progress; otherwise it uses its own small status
window.

## Requirements

- Neovim 0.11 or newer.
- `curl`.
- For dictation:
  - a working microphone with recording permission;
  - `pw-record`, `parecord`, `arecord`, or a custom recorder command;
  - a reachable OpenAI-compatible audio transcription service.
- For correction: a reachable OpenAI-compatible Chat Completions service.
- An API key when the selected service requires one.

## Installation

<details>
  <summary>vim.pack (Neovim 0.12+)</summary>

```lua
vim.pack.add({
  "https://github.com/7h145/oaistt.nvim",
})

require("oaistt").setup()
```

</details>

<details>
  <summary>lazy.nvim</summary>

```lua
{
  "7h145/oaistt.nvim",
  opts = {},
  cmd = {
    "Oaistt",
    "OaisttCancel",
    "OaisttCorrect",
    "OaisttCorrectCancel",
  },
  keys = {
    {
      "<F8>",
      function() require("oaistt").toggle() end,
      mode = { "n", "i", "t" },
      desc = "Toggle speech-to-text recording",
    },
  },
}
```

Correction is disabled by default, so its `crt` loading trigger is shown
with the correction configuration below.

</details>

## Usage

### Dictation

The default configuration uses OpenAI's `gpt-4o-transcribe` model. Set
its API key in the environment that starts Neovim:

```sh
export OPENAI_API_KEY="..."
```

The lazy.nvim example above creates the `<F8>` mapping and loads the
plugin when it is first used. With `vim.pack`, add the mapping directly:

```lua
vim.keymap.set({ "n", "i", "t" }, "<F8>", function()
  require("oaistt").toggle()
end, { desc = "Toggle speech-to-text recording" })
```

Press `<F8>` once to start recording. Press it again to stop,
transcribe, and insert the text. Use `:OaisttCancel` to discard an
active recording or transcription.

The equivalent commands are:

```vim
:Oaistt
:Oaistt {transcription-model}
:Oaistt {transcription-model} {language}
:OaisttCancel
```

Run `:Oaistt` with a visual or command range to replace those complete
lines. In a terminal buffer, the transcription is inserted without an
extra newline, so it can be reviewed before submission.

### Correct text

After enabling correction, use it independently on existing text:

```text
:OaisttCorrect              correct the current line
:'<,'>OaisttCorrect          correct a line range
crt{motion}                  correct a motion or text object
visual selection, crt        correct the exact selection
```

When its name is free, `:Correct` is a shorter alias for the canonical
`:OaisttCorrect` command.

For example, `crtiw` corrects the word under the cursor and `crtap`
corrects a paragraph. Blockwise selections correct all complete lines
touched by the block. See [Correction](#correction) for setup, models,
privacy, automatic dictation correction, and collision behavior.

Run `:checkhealth oaistt` to check the installation.

## Correction

Correction is opt-in because it sends selected or dictated text and
preceding buffer context to the configured provider. Enable it with:

```lua
require("oaistt").setup({
  correction = {
    enabled = true,
  },
})
```

The default uses OpenAI's `gpt-5.6-luna` through Chat Completions and
reads `$OPENAI_API_KEY`. Correction providers and models are independent
from transcription providers and models. They support the same
`endpoint`, `api_key`, and `headers` overrides. Provider and model
`params` are merged for protocol-specific request fields; `model`,
`messages`, and `stream` are reserved.

Manual correction uses only bounded text before the selection as context:

```vim
:OaisttCorrect                 " current line
:'<,'>OaisttCorrect            " line range
:OaisttCorrect another_model   " one-shot model
:OaisttCorrectCancel
```

When available, `:Correct` aliases `:OaisttCorrect`. The `crt` operator
accepts motions and text objects, for example `crtiw` or `crtap`; visual
`crt` corrects the selection. Blockwise selections correct every complete
line touched by the block. Operators use the default correction model;
model-specific mappings can call `correct_operator()` or
`correct_visual()` with `{ correction_model = "name" }`.

oaistt.nvim never overwrites an existing `:Correct` or `crt` mapping.
`:checkhealth oaistt` reports collisions. Because requests are
asynchronous, extmarks track the selected range; if its text changes
before the response arrives, oaistt.nvim aborts instead of overwriting
new edits. Only one manual correction can run at a time, independently of
an active dictation session.

Set `correction.auto.enabled = true` to correct each transcription before
delivery. Automatic failures warn and insert the raw transcription by
default. Set `correction.auto.on_error = "abort"` to insert nothing.
Corrected terminal text is never submitted automatically.

For lazy.nvim, add correction commands and the plugin-owned mapping as
load triggers when correction is enabled:

```lua
{
  "7h145/oaistt.nvim",
  cmd = {
    "Oaistt",
    "OaisttCancel",
    "OaisttCorrect",
    "OaisttCorrectCancel",
  },
  keys = {
    {
      "<F8>",
      function()
        require("oaistt").toggle()
      end,
      mode = { "n", "i", "t" },
      desc = "Toggle speech-to-text recording",
    },
    { "crt", mode = { "n", "x" } },
  },
  opts = {
    correction = {
      enabled = true,
    },
  },
}
```

lazy.nvim removes its `crt` placeholder before setup, allowing
oaistt.nvim to install and own the mappings without a false collision.
The optional `:Correct` alias becomes available after the plugin first
loads; it is intentionally not registered as a lazy command because that
could claim a name owned by another plugin.

## Options

The following block shows every setup option and its default value.
oaistt.nvim deep-merges the table passed to `setup()` with these
defaults.

```lua
require("oaistt").setup({
  transcription = {
    -- Name of the model profile used when a call does not select one.
    default_model = "openai_transcribe",

    -- Language sent with transcription requests.
    language = "en",

    -- Maximum time in seconds for a transcription request.
    request_timeout = 60,

    providers = {
      openai = {
        endpoint = "https://api.openai.com/v1/audio/transcriptions",

        -- Environment-variable name, false for no Authorization header,
        -- or a synchronous function that returns an API key.
        api_key = "OPENAI_API_KEY",

        -- Additional HTTP headers.
        headers = {},
      },
    },

    models = {
      openai_transcribe = {
        provider = "openai",

        -- API model identifier. This may be omitted when the server chooses
        -- its model, as whisper.cpp commonly does.
        model = "gpt-4o-transcribe",

        -- A model profile may also override these provider/request values:
        -- endpoint = "https://...",
        -- api_key = "OTHER_API_KEY",
        -- headers = {},
        -- language = "en",
      },
    },
  },

  correction = {
    -- Enable manual context-aware correction.
    enabled = false,
    default_model = "openai_correction",
    request_timeout = 30,

    context = {
      -- Number of characters before the corrected text sent as context.
      max_chars = 8000,
    },

    -- Installed only when enabled and the names are free.
    command_alias = "Correct", -- false disables it
    mapping = "crt",           -- false disables it

    auto = {
      -- Correct transcriptions before inserting them.
      enabled = false,

      -- "insert_raw" warns and inserts uncorrected dictation; "abort"
      -- inserts nothing.
      on_error = "insert_raw",
    },

    providers = {
      openai = {
        api = "openai_chat_completions",
        endpoint = "https://api.openai.com/v1/chat/completions",
        api_key = "OPENAI_API_KEY",
        headers = {},
        params = {},
      },
    },

    models = {
      openai_correction = {
        provider = "openai",
        model = "gpt-5.6-luna",
        params = {
          reasoning_effort = "none",
        },
      },
    },
  },

  recorder = {
    -- "auto", "pipewire", "pulse", or "alsa".
    backend = "auto",

    -- Signal sent to stop the recorder. 2 is SIGINT.
    stop_signal = 2,

    -- Maximum recording duration in seconds.
    max_duration = 15 * 60,

    -- "cancel" discards audio at the limit; "transcribe" uploads it.
    on_max_duration = "cancel",

    -- Optional custom recorder. See "Custom recorder" below.
    -- command = { "my-recorder", "--format", "wav" },
    -- command = function(output_path)
    --   return { "my-recorder", "--output", output_path }
    -- end,
  },

  -- Keep temporary audio files after the session finishes.
  keep_audio = false,

  -- Show progress, completion messages, and errors.
  notify = true,

  ui = {
    -- "auto", "fidget", "native", or "notify".
    backend = "auto",
  },

  text = {
    -- "space" replaces response newlines with spaces; "preserve" keeps them.
    newlines = "space",
  },

  -- curl executable name or path.
  curl_command = "curl",
})
```

### Transcription providers and models

A provider describes how to connect and authenticate. A model is the
profile selected by `:Oaistt`, `transcription.default_model`, or the Lua
API. Several models can share a provider.

For example, this makes a local whisper.cpp-compatible server the
default while keeping OpenAI available:

```lua
require("oaistt").setup({
  transcription = {
    default_model = "local_whisper",

    providers = {
      localhost = {
        endpoint = "http://127.0.0.1:8080/v1/audio/transcriptions",
        api_key = false,
      },
    },

    models = {
      local_whisper = {
        provider = "localhost",
        -- No model field: the server selected its model when it started.
      },
    },
  },
})
```

`api_key` accepts:

- an environment-variable name, resolved only when that provider is
  used;
- `false`, which omits the Authorization header;
- a synchronous function that returns the key.

A configured string is never treated as a literal secret. Provider and
model `headers` are combined, with model headers taking precedence.
Model-level `endpoint`, `api_key`, `headers`, and `language` values
override their provider or transcription defaults.

### Recorder

With `recorder.backend = "auto"`, Linux recorders are considered in this
order:

```text
PipeWire with pw-record
→ PulseAudio-compatible service with parecord
→ ALSA with arecord
```

Select a backend explicitly with `"pipewire"`, `"pulse"`, or `"alsa"`.
Automatic selection does not switch backends after a real recording
failure, because that could hide microphone, permission, or
device-routing problems.

At `recorder.max_duration`, `on_max_duration = "cancel"` stops and
discards the recording. Use `"transcribe"` to stop and transcribe it
instead.

#### Custom recorder

Set `recorder.command` to support another recorder, platform, or device
setup. A function receives the temporary output path and returns an argv
table:

```lua
recorder = {
  command = function(output_path)
    return {
      "my-recorder",
      "--channels", "1",
      "--rate", "16000",
      "--output", output_path,
    }
  end,
  stop_signal = 2,
}
```

No shell is involved. The process must write a nonempty audio file to
`output_path`, exit after receiving `stop_signal`, and produce a format
accepted by the transcription service.

A fixed argv table is also accepted. oaistt.nvim appends the temporary
output path as the final argument:

```lua
recorder = {
  command = { "my-recorder", "--format", "wav" },
}
```

The plugin waits for the recorder to exit before uploading. It deletes
the temporary file after the session unless `keep_audio = true`.

### Progress and notifications

`notify = false` disables all oaistt.nvim progress UI and notifications.

With `notify = true`, `ui.backend` selects:

- `"auto"`: use Fidget when available, otherwise the native status
  window;
- `"fidget"`: request Fidget and fall back to the native window when
  unavailable;
- `"native"`: use oaistt.nvim's persistent floating status window;
- `"notify"`: use transient `vim.notify()` messages.

### Transcription text

Leading and trailing whitespace is always removed. With `text.newlines =
"space"`, newlines returned at transcription segment boundaries become
spaces. Set it to `"preserve"` to keep the response's newlines.

## Lua API

```lua
require("oaistt").start({
  transcription_model = "openai_transcribe",
  correction_model = "openai_correction", -- when automatic correction is enabled
  language = "en",
})
require("oaistt").stop()
require("oaistt").cancel()
require("oaistt").toggle({ transcription_model = "openai_transcribe" })
require("oaistt").status()

require("oaistt").correct(text, preceding_context, {
  correction_model = "openai_correction",
}, function(err, corrected)
  -- Exactly one of err and corrected is non-nil.
end)
-- Helpers for model-specific operator and visual mappings.
vim.keymap.set("n", "crx", function()
  return require("oaistt").correct_operator({
    correction_model = "openai_correction",
  })
end, { expr = true })
vim.keymap.set("x", "crx", function()
  require("oaistt").correct_visual({
    correction_model = "openai_correction",
  })
end)
require("oaistt").cancel_correction()
require("oaistt").correction_status()

require("oaistt").transcribe_file(path, {
  transcription_model = "openai_transcribe",
  language = "en",
  request_timeout = 60,
  curl_command = "curl",
}, function(err, text)
  -- Exactly one of err and text is non-nil.
end)
```

Options passed when stopping an active recording are ignored; the
session keeps the model, language, and destination captured when it
started.

## Troubleshooting

Start with:

```vim
:checkhealth oaistt
```

Useful host checks include:

```sh
command -v curl pw-record parecord arecord
pw-cli info 0    # PipeWire service
pactl info       # PulseAudio-compatible service
arecord -l       # ALSA capture devices
```

If recording produces no usable audio, check microphone permission, the
selected input, and audio routing. For endpoint failures, verify the
configured URL and whether the service expects a `model` field.

## Development and license

See [DEVELOPMENT.md](DEVELOPMENT.md) for tests and project structure.

oaistt.nvim is licensed under the [MIT License](LICENSE).
