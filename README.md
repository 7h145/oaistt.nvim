# oaistt.nvim
<!-- vim: set textwidth=72 expandtab: -->

Speech-to-text dictation for Neovim.

<!-- TOC -->

- [What this is](#what-this-is)
- [Requirements](#requirements)
- [Installation](#installation)
- [Usage](#usage)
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
Dictation can be inserted at the cursor, replace selected lines, or be
placed into a terminal prompt without submitting it.

The plugin has no required Neovim plugin dependencies. If
[Fidget](https://github.com/j-hui/fidget.nvim) is installed, oaistt.nvim
can use it to show progress; otherwise it uses its own small status
window.

## Requirements

- Neovim 0.11 or newer.
- `curl`.
- A working microphone with recording permission.
- `pw-record`, `parecord`, `arecord`, or a custom recorder command.
- A reachable OpenAI-compatible audio transcription service.
- An API key if that service requires one.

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

</details>

## Usage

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

Run `:checkhealth oaistt` to check the installation.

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

  -- Reserved for context-aware correction in oaistt.nvim 0.2.
  -- It must remain false in 0.1.
  correction = {
    enabled = false,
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
  language = "en",
})
require("oaistt").stop()
require("oaistt").cancel()
require("oaistt").toggle({ transcription_model = "openai_transcribe" })
require("oaistt").status()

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
