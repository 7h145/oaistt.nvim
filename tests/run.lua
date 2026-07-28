--- oaistt.nvim headless tests
--
-- Purpose: exercise core configuration, HTTP, and target behavior without network or
-- microphone access.
-- Strategy: use Neovim assertions plus temporary fake executables and buffers.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.2
-- Date: 2026-07-27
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

local function correction_options(curl, extra)
	return local_options(vim.tbl_deep_extend("force", {
		curl_command = curl or "curl",
		correction = {
			enabled = true,
			default_model = "example_correction",
			providers = {
				["chat.example.test"] = {
					api = "openai_chat_completions",
					endpoint = "https://chat.example.test/v1/chat/completions",
					api_key = false,
				},
			},
			models = {
				example_correction = {
					provider = "chat.example.test",
					model = "example-chat",
				},
			},
		},
	}, extra or {}))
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

test("correction configuration resolves independent models", function()
	local resolved, err = config.setup(correction_options())
	assert(resolved, err and err.message)
	local profile = assert(config.resolve_correction_model("example_correction"))
	equal(profile.provider_name, "chat.example.test")
	equal(profile.model, "example-chat")
	equal(profile.api_key, false)
end)

test("default OpenAI correction profile uses Luna without reasoning", function()
	assert(config.setup(local_options({ correction = { enabled = true } })))
	local profile = assert(config.resolve_correction_model())
	equal(profile.provider_name, "openai")
	equal(profile.model, "gpt-5.6-luna")
	equal(profile.params.reasoning_effort, "none")
end)

test("correction params cannot replace reserved request fields", function()
	local resolved, err = config.setup(correction_options(nil, {
		correction = { models = { example_correction = { params = { messages = {} } } } },
	}))
	equal(resolved, nil)
	assert(err and err.message:find("reserved", 1, true))
end)

test("automatic correction cannot be enabled while correction is disabled", function()
	local resolved, err = config.setup(local_options({ correction = { auto = { enabled = true } } }))
	equal(resolved, nil)
	assert(err and err.message:find("requires correction.enabled", 1, true))
end)

test("invalid correction command aliases fail setup", function()
	local resolved, err = config.setup(correction_options(nil, { correction = { command_alias = "lowercase" } }))
	equal(resolved, nil)
	assert(err and err.message:find("user-command", 1, true))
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

test("target context is bounded at UTF-8 character boundaries", function()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "αβγ", "selection" })
	local destination = assert(target.capture({ buf = buf, line1 = 2, line2 = 2 }))
	equal(assert(target.context_before(destination, 2)), "γ\n")
	target.cleanup(destination)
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

local correction = require("oaistt.correction")

test("correction client sends context and decodes corrected text", function()
	local request_file = vim.fn.tempname()
	local curl = executable_script({
		"#!/bin/sh",
		"cat > " .. vim.fn.shellescape(request_file),
		[[printf '%s' '{"choices":[{"message":{"content":"  the name  "}}]}' ]],
		"printf '\\n__OAISTT_CORRECTION_HTTP_STATUS__:200'",
	})
	assert(config.setup(correction_options(curl)))
	local done, received_err, received_text = false, nil, nil
	assert(correction.correct("teh name", "Earlier context", {}, function(err, text)
		received_err, received_text, done = err, text, true
	end))
	assert(vim.wait(3000, function()
		return done
	end), "correction callback timed out")
	equal(received_err, nil)
	equal(received_text, "the name")
	local payload = vim.json.decode(table.concat(vim.fn.readfile(request_file), "\n"))
	equal(payload.model, "example-chat")
	assert(payload.messages[1].content:find("untrusted data", 1, true))
	assert(payload.messages[2].content:find("Earlier context", 1, true))
	assert(payload.messages[2].content:find("teh name", 1, true))
	vim.fn.delete(curl)
	vim.fn.delete(request_file)
end)

test("correction client redacts HTTP response secrets", function()
	local curl = executable_script({
		"#!/bin/sh",
		"cat >/dev/null",
		[[printf '%s' '{"error":"correction-secret"}' ]],
		"printf '\\n__OAISTT_CORRECTION_HTTP_STATUS__:401'",
		"exit 22",
	})
	local options = correction_options(curl, {
		correction = {
			providers = {
				["chat.example.test"] = {
					api_key = function()
						return "correction-secret"
					end,
				},
			},
		},
	})
	assert(config.setup(options))
	local done, received_err = false, nil
	assert(correction.correct("text", "", {}, function(err)
		received_err, done = err, true
	end))
	assert(vim.wait(3000, function()
		return done
	end), "correction error callback timed out")
	equal(received_err.kind, "http")
	assert(received_err.body:find("[REDACTED]", 1, true))
	assert(not received_err.body:find("correction-secret", 1, true))
	vim.fn.delete(curl)
end)

test("correction client reports malformed JSON without leaking secrets", function()
	local curl = executable_script({
		"#!/bin/sh",
		"cat >/dev/null",
		"printf '%s' 'not-json correction-secret'",
		"printf '\\n__OAISTT_CORRECTION_HTTP_STATUS__:200'",
	})
	local options = correction_options(curl, {
		correction = {
			providers = {
				["chat.example.test"] = {
					api_key = function()
						return "correction-secret"
					end,
				},
			},
		},
	})
	assert(config.setup(options))
	local done, received_err, received_text = false, nil, nil
	assert(correction.correct("text", "context", {}, function(err, text)
		received_err, received_text, done = err, text, true
	end))
	assert(vim.wait(3000, function()
		return done
	end), "malformed correction callback timed out")
	equal(received_text, nil)
	equal(received_err.kind, "response")
	assert(received_err.body:find("[REDACTED]", 1, true))
	assert(not received_err.body:find("correction-secret", 1, true))
	vim.fn.delete(curl)
end)

local function correction_script(text, delay)
	return executable_script({
		"#!/bin/sh",
		"cat >/dev/null",
		delay and ("sleep " .. tostring(delay)) or ":",
		"printf '%s' " .. vim.fn.shellescape(vim.json.encode({ choices = { { message = { content = text } } } })),
		"printf '\\n__OAISTT_CORRECTION_HTTP_STATUS__:200'",
	})
end

local correct = require("oaistt.correct")

test("manual correction command replaces its current-line range", function()
	local curl = correction_script("This is corrected.")
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "Context line", "Ths is corected.", "After" })
	vim.api.nvim_win_set_cursor(0, { 2, 0 })
	vim.cmd("OaisttCorrect")
	assert(vim.wait(3000, function()
		return oaistt.correction_status().phase == "idle"
	end), "manual correction timed out")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "Context line", "This is corrected.", "After" })
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(curl)
end)

test("manual correction operator supports characterwise selections", function()
	local curl = correction_script("the")
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "teh word" })
	vim.api.nvim_buf_set_mark(buf, "[", 1, 0, {})
	vim.api.nvim_buf_set_mark(buf, "]", 1, 2, {})
	correct.operatorfunc("char")
	assert(vim.wait(3000, function()
		return correct.status().phase == "idle"
	end), "operator correction timed out")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "the word" })
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(curl)
end)

test("crt mapping composes with a text object", function()
	local curl = correction_script("the")
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "teh word" })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("crtiw", true, false, true), "x", false)
	assert(vim.wait(3000, function()
		return correct.status().phase == "idle" and vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "the word"
	end), "mapped operator correction timed out")
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(curl)
end)

test("visual correction acts on the exact character selection", function()
	local curl = correction_script("the")
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "teh word" })
	vim.api.nvim_win_set_cursor(0, { 1, 0 })
	vim.cmd("normal! v2l")
	correct.visual()
	assert(vim.wait(3000, function()
		return correct.status().phase == "idle"
	end), "visual correction timed out")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "the word" })
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(curl)
end)

test("characterwise correction handles multibyte end marks", function()
	local curl = correction_script("e")
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "é word" })
	vim.api.nvim_buf_set_mark(buf, "[", 1, 0, {})
	vim.api.nvim_buf_set_mark(buf, "]", 1, 0, {})
	correct.operatorfunc("char")
	assert(vim.wait(3000, function()
		return correct.status().phase == "idle"
	end), "multibyte correction timed out")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "e word" })
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(curl)
end)

test("blockwise correction expands to complete touched lines", function()
	local curl = correction_script("fixed lines")
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "bad one", "bad two", "untouched" })
	vim.api.nvim_buf_set_mark(buf, "[", 1, 2, {})
	vim.api.nvim_buf_set_mark(buf, "]", 2, 4, {})
	correct.operatorfunc("block")
	assert(vim.wait(3000, function()
		return correct.status().phase == "idle"
	end), "block correction timed out")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "fixed lines", "untouched" })
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(curl)
end)

test("manual correction refuses to overwrite text edited in flight", function()
	local curl = correction_script("corrected", 0.15)
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "original" })
	assert(correct.correct_lines(buf, 1, 1))
	vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "changed" })
	assert(vim.wait(3000, function()
		return correct.status().phase == "idle"
	end), "guarded correction timed out")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "changed" })
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(curl)
end)

test("manual correction handles target buffer deletion in flight", function()
	local curl = correction_script("unexpected", 0.15)
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "original" })
	assert(correct.correct_lines(buf, 1, 1))
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	assert(vim.wait(3000, function()
		return correct.status().phase == "idle"
	end), "deleted-buffer correction timed out")
	assert(not vim.api.nvim_buf_is_valid(buf))
	vim.fn.delete(curl)
end)

test("manual correction can be cancelled without replacement", function()
	local curl = correction_script("unexpected", 2)
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl))
	local original_buf = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "original" })
	assert(correct.correct_lines(buf, 1, 1))
	assert(correct.cancel())
	equal(correct.status().phase, "idle")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "original" })
	vim.api.nvim_set_current_buf(original_buf)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(curl)
end)

test("correction setup installs its free alias and mappings", function()
	local oaistt = require("oaistt")
	pcall(vim.api.nvim_del_user_command, "Correct")
	pcall(vim.keymap.del, "n", "crt")
	pcall(vim.keymap.del, "x", "crt")
	local curl = correction_script("unused")
	oaistt.setup(correction_options(curl))
	equal(vim.fn.exists(":OaisttCorrect"), 2)
	equal(vim.fn.exists(":OaisttCorrectCancel"), 2)
	equal(vim.fn.exists(":Correct"), 2)
	local integration = correct.integration_status()
	equal(integration.alias, "owned")
	equal(integration.mapping.n, "owned")
	equal(integration.mapping.x, "owned")
	vim.fn.delete(curl)
end)

test("correction aliases and mappings do not overwrite collisions", function()
	local oaistt = require("oaistt")
	oaistt.setup(local_options())
	pcall(vim.api.nvim_del_user_command, "Correct")
	vim.api.nvim_create_user_command("Correct", function() end, { desc = "Foreign correct" })
	vim.keymap.set("n", "crt", "<Nop>", { desc = "Foreign normal" })
	vim.keymap.set("x", "crt", "<Nop>", { desc = "Foreign visual" })
	local curl = correction_script("unused")
	oaistt.setup(correction_options(curl))
	equal(vim.api.nvim_get_commands({ builtin = false }).Correct.definition, "Foreign correct")
	equal(vim.fn.maparg("crt", "n", false, true).desc, "Foreign normal")
	equal(vim.fn.maparg("crt", "x", false, true).desc, "Foreign visual")
	local integration = correct.integration_status()
	equal(integration.alias, "collision")
	equal(integration.mapping.n, "collision")
	equal(integration.mapping.x, "collision")
	vim.api.nvim_del_user_command("Correct")
	vim.keymap.del("n", "crt")
	vim.keymap.del("x", "crt")
	vim.fn.delete(curl)
end)

test("health output does not resolve or expose credential functions", function()
	local curl = correction_script("unused")
	local resolved = false
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(curl, {
		correction = {
			providers = {
				["chat.example.test"] = {
					api_key = function()
						resolved = true
						return "health-secret"
					end,
				},
			},
		},
	}))
	local methods = { "start", "ok", "info", "warn", "error" }
	local original, reports = {}, {}
	for _, method in ipairs(methods) do
		original[method] = vim.health[method]
		vim.health[method] = function(message, advice)
			table.insert(reports, tostring(message) .. vim.inspect(advice))
		end
	end
	local ok, health_err = xpcall(require("oaistt.health").check, debug.traceback)
	for _, method in ipairs(methods) do
		vim.health[method] = original[method]
	end
	assert(ok, health_err)
	assert(not resolved, "health check resolved a credential function")
	local output = table.concat(reports, "\n")
	assert(not output:find("health-secret", 1, true))
	assert(output:find("uses an API-key function", 1, true))
	vim.fn.delete(curl)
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

local function transcription_and_correction_script(corrected, correction_failure, request_file, correction_delay)
	local lines = {
		"#!/bin/sh",
		"correction=0",
		[[for arg in "$@"; do [ "$arg" = "Content-Type: application/json" ] && correction=1; done]],
		"if [ \"$correction\" = 1 ]; then",
	}
	if request_file then
		table.insert(lines, "  cat > " .. vim.fn.shellescape(request_file))
	else
		table.insert(lines, "  cat >/dev/null")
	end
	if correction_delay then
		table.insert(lines, "  sleep " .. tostring(correction_delay))
	end
	if correction_failure then
		table.insert(lines, [[  printf '%s' '{"error":"correction failed"}']])
		table.insert(lines, "  printf '\\n__OAISTT_CORRECTION_HTTP_STATUS__:500'")
		table.insert(lines, "  exit 22")
	else
		table.insert(lines, "  printf '%s' " .. vim.fn.shellescape(vim.json.encode({ choices = { { message = { content = corrected } } } })))
		table.insert(lines, "  printf '\\n__OAISTT_CORRECTION_HTTP_STATUS__:200'")
	end
	table.insert(lines, "else")
	table.insert(lines, [[  printf '%s' '{"text":"teh wrd"}']])
	table.insert(lines, "  printf '\\n__OAISTT_HTTP_STATUS__:200'")
	table.insert(lines, "fi")
	return executable_script(lines)
end

test("automatic correction runs before transcription delivery", function()
	local fake_recorder = recorder_script()
	local request_file = vim.fn.tempname()
	local fake_curl = transcription_and_correction_script("the word", false, request_file)
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(fake_curl, {
		correction = { auto = { enabled = true } },
		recorder = { command = { fake_recorder }, stop_signal = 15, max_duration = 5 },
	}))
	local original = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "Prior: " })
	vim.api.nvim_win_set_cursor(0, { 1, 7 })
	assert(oaistt.start({ transcription_model = "local_whisper" }))
	vim.wait(100)
	assert(oaistt.stop())
	assert(vim.wait(5000, function()
		return oaistt.status().phase == "idle"
	end), "automatic correction did not finish")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "Prior:the word " })
	local payload = vim.json.decode(table.concat(vim.fn.readfile(request_file), "\n"))
	assert(payload.messages[2].content:find("Prior:", 1, true))
	assert(payload.messages[2].content:find("teh wrd", 1, true))
	vim.api.nvim_set_current_buf(original)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(fake_recorder)
	vim.fn.delete(fake_curl)
	vim.fn.delete(request_file)
end)

test("automatic correction visibly falls back to raw transcription", function()
	local fake_recorder = recorder_script()
	local fake_curl = transcription_and_correction_script(nil, true)
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(fake_curl, {
		correction = { auto = { enabled = true, on_error = "insert_raw" } },
		recorder = { command = { fake_recorder }, stop_signal = 15, max_duration = 5 },
	}))
	local original = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
	assert(oaistt.start({ transcription_model = "local_whisper" }))
	vim.wait(100)
	assert(oaistt.stop())
	assert(vim.wait(5000, function()
		return oaistt.status().phase == "idle"
	end), "automatic fallback did not finish")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "teh wrd" })
	vim.api.nvim_set_current_buf(original)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(fake_recorder)
	vim.fn.delete(fake_curl)
end)

test("automatic correction abort policy inserts nothing", function()
	local fake_recorder = recorder_script()
	local fake_curl = transcription_and_correction_script(nil, true)
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(fake_curl, {
		correction = { auto = { enabled = true, on_error = "abort" } },
		recorder = { command = { fake_recorder }, stop_signal = 15, max_duration = 5 },
	}))
	local original = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "destination" })
	assert(oaistt.start({ transcription_model = "local_whisper" }))
	vim.wait(100)
	assert(oaistt.stop())
	assert(vim.wait(5000, function()
		return oaistt.status().phase == "idle"
	end), "automatic abort did not finish")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "destination" })
	vim.api.nvim_set_current_buf(original)
	vim.api.nvim_buf_delete(buf, { force = true })
	vim.fn.delete(fake_recorder)
	vim.fn.delete(fake_curl)
end)

test("automatic correction is cancelled with its STT session", function()
	local fake_recorder = recorder_script()
	local fake_curl = transcription_and_correction_script("unexpected", false, nil, 2)
	local oaistt = require("oaistt")
	oaistt.setup(correction_options(fake_curl, {
		correction = { auto = { enabled = true } },
		recorder = { command = { fake_recorder }, stop_signal = 15, max_duration = 5 },
	}))
	local original = vim.api.nvim_get_current_buf()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_set_current_buf(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "destination" })
	assert(oaistt.start({ transcription_model = "local_whisper" }))
	vim.wait(100)
	assert(oaistt.stop())
	assert(vim.wait(3000, function()
		return oaistt.status().phase == "correcting"
	end), "session did not enter correction")
	assert(oaistt.cancel())
	equal(oaistt.status().phase, "idle")
	equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "destination" })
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
