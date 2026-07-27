--- oaistt.nvim headless tests
--
-- Purpose: exercise core configuration, HTTP, and target behavior without network or
-- microphone access.
-- Strategy: use Neovim assertions plus temporary fake executables and buffers.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.1
-- Date: 2026-07-26
-- Last verified with Neovim: 0.11.7, 0.12.4

local source = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(source, ":h:h")
vim.opt.runtimepath:prepend(root)

local failures = 0
local tests = 0

local function equal(actual, expected, message)
	if not vim.deep_equal(actual, expected) then
		error((message or "values differ") .. "\nexpected: " .. vim.inspect(expected) .. "\nactual:   " .. vim.inspect(actual))
	end
end

local function test(name, fn)
	tests = tests + 1
	local ok, err = xpcall(fn, debug.traceback)
	if ok then
		print("ok - " .. name)
	else
		failures = failures + 1
		print("not ok - " .. name .. "\n" .. err)
	end
end

local function local_options(extra)
	return vim.tbl_deep_extend("force", {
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
				},
			},
		},
		notify = false,
	}, extra or {})
end

local config = require("oaistt.config")

test("provider and model configuration resolves local profile", function()
	local resolved, err = config.setup(local_options())
	assert(resolved, err and err.message)
	local profile = assert(config.resolve_transcription_model("local_whisper"))
	equal(profile.provider_name, "localhost")
	equal(profile.model, nil)
	equal(profile.language, "en")
	local key, key_err = config.resolve_api_key(profile)
	equal(key, nil)
	equal(key_err, nil)
end)

test("API key environment-variable names resolve lazily", function()
	vim.env.OAISTT_TEST_KEY = nil
	assert(config.setup({}))
	local profile = assert(config.resolve_transcription_model("openai_transcribe"))
	equal(profile.model, "gpt-4o-transcribe")
	local key, err = config.resolve_api_key(profile)
	equal(key, nil)
	assert(err and err.message:find("OPENAI_API_KEY", 1, true))
	vim.env.OPENAI_API_KEY = "test-secret"
	key, err = config.resolve_api_key(profile)
	equal(key, "test-secret")
	equal(err, nil)
	vim.env.OPENAI_API_KEY = nil
end)

test("legacy top-level transcription configuration fails clearly", function()
	local resolved, err = config.setup({ default_model = "openai_transcribe" })
	equal(resolved, nil)
	assert(err and err.message:find("transcription.default_model", 1, true))
end)

test("invalid transcription model references fail setup", function()
	local resolved, err = config.setup({
		transcription = {
			default_model = "broken",
			models = { broken = { provider = "missing", model = "x" } },
		},
	})
	equal(resolved, nil)
	assert(err and err.kind == "config")
end)

test("correction is reserved but disabled in 0.1", function()
	local resolved, err = config.setup(local_options({ correction = { enabled = true } }))
	equal(resolved, nil)
	assert(err and err.message:find("0.2", 1, true))
end)

test("invalid maximum-duration behavior fails setup", function()
	local resolved, err = config.setup(local_options({ recorder = { on_max_duration = "surprise" } }))
	equal(resolved, nil)
	assert(err and err.message:find("on_max_duration", 1, true))
end)

test("invalid newline handling fails setup", function()
	local resolved, err = config.setup(local_options({ text = { newlines = "paragraphs" } }))
	equal(resolved, nil)
	assert(err and err.message:find("text.newlines", 1, true))
end)

local target = require("oaistt.target")

test("buffer target follows its extmark and preserves newlines", function()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "abc" })
	local destination = assert(target.capture({ buf = buf, cursor = { 1, 1 } }))
	vim.api.nvim_buf_set_text(buf, 0, 1, 0, 1, { "X" })
	assert(target.deliver(destination, "hello\nworld"))
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "aXhello", "worldbc" })
	vim.api.nvim_buf_delete(buf, { force = true })
end)

test("buffer target clamps a one-past-end extmark after line deletion", function()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two" })
	local destination = assert(target.capture({ buf = buf, cursor = { 2, 3 } }))
	vim.api.nvim_buf_set_lines(buf, 1, 2, false, {})
	assert(target.deliver(destination, "!"))
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "one!" })
	vim.api.nvim_buf_delete(buf, { force = true })
end)

test("range target replaces captured complete lines", function()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three" })
	local destination = assert(target.capture({ buf = buf, line1 = 1, line2 = 2 }))
	assert(target.deliver(destination, "replacement"))
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "replacement", "three" })
	vim.api.nvim_buf_delete(buf, { force = true })
end)

local function executable_script(lines)
	local path = vim.fn.tempname()
	vim.fn.writefile(lines, path)
	assert(vim.fn.setfperm(path, "rwx------") == 1)
	return path
end

local function audio_fixture()
	local path = vim.fn.tempname() .. ".wav"
	vim.fn.writefile({ "RIFF-test-audio" }, path, "b")
	return path
end

local function named_script(directory, name, exit_code)
	local path = directory .. "/" .. name
	vim.fn.writefile({ "#!/bin/sh", "exit " .. tostring(exit_code or 0) }, path)
	assert(vim.fn.setfperm(path, "rwx------") == 1)
	return path
end

local recorder = require("oaistt.recorder")

test("automatic recorder selection prefers an active PipeWire service", function()
	local directory = vim.fn.tempname()
	assert(vim.fn.mkdir(directory, "p") == 1)
	named_script(directory, "pw-record", 0)
	named_script(directory, "pw-cli", 0)
	named_script(directory, "parecord", 0)
	named_script(directory, "pactl", 0)
	named_script(directory, "arecord", 0)
	local old_path = vim.env.PATH
	vim.env.PATH = directory
	local done, selected, selection_err = false, nil, nil
	recorder.select({ backend = "auto" }, function(backend, err)
		selected, selection_err, done = backend, err, true
	end)
	assert(vim.wait(3000, function()
		return done
	end), "recorder selection timed out")
	vim.env.PATH = old_path
	equal(selection_err, nil)
	equal(selected, "pipewire")
	vim.fn.delete(directory, "rf")
end)

test("automatic recorder selection falls back to ALSA", function()
	local directory = vim.fn.tempname()
	assert(vim.fn.mkdir(directory, "p") == 1)
	named_script(directory, "arecord", 0)
	local old_path = vim.env.PATH
	vim.env.PATH = directory
	local selected
	recorder.select({ backend = "auto" }, function(backend)
		selected = backend
	end)
	vim.env.PATH = old_path
	equal(selected, "alsa")
	vim.fn.delete(directory, "rf")
end)

local client = require("oaistt.client")

test("client decodes and boundary-trims successful transcription", function()
	local curl = executable_script({
		"#!/bin/sh",
		"for arg in \"$@\"; do case \"$arg\" in model=*) exit 9 ;; esac; done",
		"printf '%s' '{\"text\":\"  hello\\nworld  \"}'",
		"printf '\\n__OAISTT_HTTP_STATUS__:200'",
	})
	assert(config.setup(local_options({ curl_command = curl })))
	local profile = assert(config.resolve_transcription_model("local_whisper"))
	local audio = audio_fixture()
	local done, received_err, received_text = false, nil, nil
	assert(client.transcribe(audio, profile, {}, function(err, text)
		received_err, received_text, done = err, text, true
	end))
	assert(vim.wait(3000, function()
		return done
	end), "client callback timed out")
	equal(received_err, nil)
	equal(received_text, "hello world")
	vim.fn.delete(curl)
	vim.fn.delete(audio)
end)

test("client can preserve transcription newlines", function()
	local curl = executable_script({
		"#!/bin/sh",
		"printf '%s' '{\"text\":\"hello\\nworld\"}'",
		"printf '\\n__OAISTT_HTTP_STATUS__:200'",
	})
	assert(config.setup(local_options({ curl_command = curl, text = { newlines = "preserve" } })))
	local profile = assert(config.resolve_transcription_model("local_whisper"))
	local audio = audio_fixture()
	local done, received_text = false, nil
	assert(client.transcribe(audio, profile, {}, function(err, text)
		assert(not err, err and err.message)
		received_text, done = text, true
	end))
	assert(vim.wait(3000, function()
		return done
	end), "client callback timed out")
	equal(received_text, "hello\nworld")
	vim.fn.delete(curl)
	vim.fn.delete(audio)
end)

test("client reports HTTP status and response body", function()
	local curl = executable_script({
		"#!/bin/sh",
		"printf '%s' '{\"error\":\"test-secret\"}'",
		"printf '\\n__OAISTT_HTTP_STATUS__:401'",
		"printf '%s' 'unauthorized' >&2",
		"exit 22",
	})
	assert(config.setup(local_options({ curl_command = curl })))
	local profile = assert(config.resolve_transcription_model("local_whisper"))
	profile.api_key = function()
		return "test-secret"
	end
	local audio = audio_fixture()
	local done, received_err = false, nil
	assert(client.transcribe(audio, profile, {}, function(err)
		received_err, done = err, true
	end))
	assert(vim.wait(3000, function()
		return done
	end), "client callback timed out")
	assert(received_err)
	equal(received_err.kind, "http")
	equal(received_err.status, 401)
	assert(received_err.body:find("[REDACTED]", 1, true))
	assert(not received_err.body:find("test-secret", 1, true))
	vim.fn.delete(curl)
	vim.fn.delete(audio)
end)

local function recorder_script()
	return executable_script({
		"#!/bin/sh",
		"for arg in \"$@\"; do output=$arg; done",
		"printf '%s' 'RIFF-test-audio' > \"$output\"",
		"trap 'exit 0' INT TERM",
		"while :; do sleep 0.1; done",
	})
end

test("session records, stops, transcribes, and inserts", function()
	local fake_recorder = recorder_script()
	local fake_curl = executable_script({
		"#!/bin/sh",
		[[printf '%s' '{"text":" spoken "}']],
		"printf '\\n__OAISTT_HTTP_STATUS__:200'",
	})
	local oaistt = require("oaistt")
	oaistt.setup(local_options({
		curl_command = fake_curl,
		recorder = { command = { fake_recorder }, stop_signal = 15, max_duration = 5 },
	}))
	local original = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "prompt" })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	for _ = 1, 2 do
		assert(oaistt.start({ transcription_model = "local_whisper" }))
		vim.wait(100)
		assert(oaistt.stop())
		assert(vim.wait(5000, function()
			return oaistt.status().phase == "idle"
		end), "session did not finish")
	end
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "spokenspokenprompt" })
	vim.api.nvim_set_current_buf(original)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(fake_recorder)
	vim.fn.delete(fake_curl)
end)

test("maximum recording duration cancels without uploading", function()
	local fake_recorder = recorder_script()
	local upload_marker = vim.fn.tempname()
	local fake_curl = executable_script({
		"#!/bin/sh",
		"touch " .. vim.fn.shellescape(upload_marker),
		"printf '%s' '{\"text\":\"unexpected\"}'",
		"printf '\\n__OAISTT_HTTP_STATUS__:200'",
	})
	local oaistt = require("oaistt")
	oaistt.setup(local_options({
		curl_command = fake_curl,
		recorder = { command = { fake_recorder }, stop_signal = 15, max_duration = 0.05 },
	}))
	local original = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	assert(oaistt.start({ transcription_model = "local_whisper" }))
	assert(vim.wait(5000, function()
		return oaistt.status().phase == "idle"
	end), "maximum-duration cancellation did not finish")
	equal(vim.fn.filereadable(upload_marker), 0)
	vim.api.nvim_set_current_buf(original)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(fake_recorder)
	vim.fn.delete(fake_curl)
	vim.fn.delete(upload_marker)
end)

test("maximum recording duration can stop and transcribe", function()
	local fake_recorder = recorder_script()
	local fake_curl = executable_script({
		"#!/bin/sh",
		[[printf '%s' '{"text":"automatic "}']],
		"printf '\\n__OAISTT_HTTP_STATUS__:200'",
	})
	local oaistt = require("oaistt")
	oaistt.setup(local_options({
		curl_command = fake_curl,
		recorder = {
			command = { fake_recorder },
			stop_signal = 15,
			max_duration = 0.05,
			on_max_duration = "transcribe",
		},
	}))
	local original = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "draft" })
	assert(oaistt.start({ transcription_model = "local_whisper" }))
	assert(vim.wait(5000, function()
		return oaistt.status().phase == "idle"
	end), "maximum-duration transcription did not finish")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "automaticdraft" })
	vim.api.nvim_set_current_buf(original)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(fake_recorder)
	vim.fn.delete(fake_curl)
end)

test("native progress badge persists, updates, and closes", function()
	assert(config.setup(local_options({ notify = true, ui = { backend = "native" } })))
	local ui = require("oaistt.ui")
	local old_notify = vim.notify
	local notified
	vim.notify = function(message)
		notified = message
	end
	local ok, err = xpcall(function()
		local session = {}
		ui.begin(session, "Recording…")
		equal(session.ui_backend, "native")
		assert(vim.api.nvim_win_is_valid(session.ui_win))
		local window = session.ui_win
		assert(vim.api.nvim_buf_get_lines(session.ui_buf, 0, 1, false)[1]:find("Recording", 1, true))
		ui.update(session, "Transcribing…")
		assert(vim.api.nvim_buf_get_lines(session.ui_buf, 0, 1, false)[1]:find("Transcribing", 1, true))
		ui.finish(session, "Complete")
		assert(not vim.api.nvim_win_is_valid(window))
		equal(notified, "Complete")
	end, debug.traceback)
	vim.notify = old_notify
	assert(ok, err)
end)

test("Fidget progress handle stays active and receives session updates", function()
	local created_message, reported_message, finished
	package.loaded["fidget.progress"] = {
		handle = {
			create = function(message)
				created_message = message.message
				return {
					report = function(_, update)
						reported_message = update.message
					end,
					finish = function()
						finished = true
					end,
				}
			end,
		},
	}
	assert(config.setup(local_options({ notify = true, ui = { backend = "fidget" } })))
	local ui = require("oaistt.ui")
	local session = {}
	ui.begin(session, "Recording…")
	equal(session.ui_backend, "fidget")
	equal(created_message, "Recording…")
	ui.update(session, "Transcribing…")
	equal(reported_message, "Transcribing…")
	ui.finish(session, "Complete")
	equal(reported_message, "Complete")
	equal(finished, true)
	package.loaded["fidget.progress"] = nil
end)

test("legacy per-call model option fails clearly", function()
	local oaistt = require("oaistt")
	oaistt.setup(local_options())
	local session_id, err = oaistt.start({ model = "local_whisper" })
	equal(session_id, nil)
	assert(err and err.message:find("transcription_model", 1, true))
end)

test("public setup creates commands", function()
	local oaistt = require("oaistt")
	oaistt.setup(local_options())
	equal(vim.fn.exists(":Oaistt"), 2)
	equal(vim.fn.exists(":OaisttCancel"), 2)
	equal(oaistt.status().phase, "idle")
end)

print(("%d tests, %d failures"):format(tests, failures))
if failures > 0 then
	vim.cmd("cquit " .. failures)
else
	vim.cmd("qa!")
end
