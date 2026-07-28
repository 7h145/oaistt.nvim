--- oaistt.nvim transcription client
--
-- Purpose: upload an audio file to an OpenAI-compatible transcription endpoint.
-- Strategy: invoke curl with an argv vector, resolve credentials lazily, retain HTTP
-- diagnostics, and return structured errors without exposing secrets.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.2
-- Date: 2026-07-27
-- Last verified with Neovim: 0.11.7, 0.12.4

local uv = vim.uv
local config = require("oaistt.config")

local M = {}
local STATUS_MARKER = "__OAISTT_HTTP_STATUS__"

local function error_value(kind, message, details)
	return vim.tbl_extend("force", { kind = kind, message = message }, details or {})
end

local function schedule_callback(callback, ...)
	local args = { n = select("#", ...), ... }
	vim.schedule(function()
		callback(unpack(args, 1, args.n))
	end)
end

local function parse_output(stdout)
	stdout = stdout or ""
	local marker_start = stdout:find("\n" .. STATUS_MARKER .. ":", 1, true)
	if not marker_start then
		return stdout, nil
	end
	local status = tonumber(stdout:sub(marker_start + #STATUS_MARKER + 2):match("^(%d%d%d)"))
	return stdout:sub(1, marker_start - 1), status
end

local function readable_file(path)
	local stat = uv.fs_stat(path)
	return stat and stat.type == "file" and stat.size > 0
end

local function redact(value, secret)
	if type(value) ~= "string" or not secret or secret == "" then
		return value
	end
	local escaped = secret:gsub("([^%w])", "%%%1")
	return value:gsub(escaped, "[REDACTED]")
end

function M.transcribe(path, profile, opts, callback)
	opts = opts or {}
	if type(callback) ~= "function" then
		error("oaistt.client.transcribe requires a callback")
	end
	if type(path) ~= "string" or path == "" or not readable_file(path) then
		schedule_callback(callback, error_value("audio_file", "audio file does not exist or is empty", { path = path }))
		return nil
	end

	local api_key, key_err = config.resolve_api_key(profile)
	if key_err then
		schedule_callback(callback, key_err)
		return nil
	end

	local curl = opts.curl_command or config.get().curl_command
	if vim.fn.executable(curl) ~= 1 then
		schedule_callback(
			callback,
			error_value("dependency", ('curl executable %q was not found; install curl or configure curl_command'):format(curl))
		)
		return nil
	end

	local timeout = opts.request_timeout or config.get().transcription.request_timeout
	local args = {
		curl,
		"--silent",
		"--show-error",
		"--fail-with-body",
		"--max-time",
		tostring(timeout),
		"--write-out",
		"\n" .. STATUS_MARKER .. ":%{http_code}",
		profile.endpoint,
	}
	if api_key then
		vim.list_extend(args, { "-H", "Authorization: Bearer " .. api_key })
	end
	for name, value in pairs(profile.headers or {}) do
		vim.list_extend(args, { "-H", name .. ": " .. tostring(value) })
	end
	vim.list_extend(args, { "-F", "file=@" .. path })
	if profile.model then
		vim.list_extend(args, { "-F", "model=" .. profile.model })
	end
	if profile.language then
		vim.list_extend(args, { "-F", "language=" .. profile.language })
	end
	vim.list_extend(args, { "-F", "response_format=json" })

	local ok, process = pcall(vim.system, args, { text = true }, function(result)
		local body, status = parse_output(result.stdout)
		body = redact(body, api_key)
		local stderr = redact(result.stderr, api_key)
		if result.code ~= 0 then
			local kind = status and status >= 400 and "http" or "transport"
			local message
			if kind == "http" then
				message = ('provider %q returned HTTP %d'):format(profile.provider_name, status)
			elseif result.code == 28 then
				message = ('transcription request to provider %q timed out'):format(profile.provider_name)
			else
				message = ('transcription request to provider %q failed'):format(profile.provider_name)
			end
			schedule_callback(callback, error_value(kind, message, {
				code = result.code,
				signal = result.signal,
				status = status,
				stderr = stderr,
				body = body,
			}))
			return
		end
		if body == "" then
			schedule_callback(callback, error_value("response", "transcription endpoint returned an empty response", { status = status }))
			return
		end
		local decoded_ok, response = pcall(vim.json.decode, body)
		if not decoded_ok then
			schedule_callback(callback, error_value("response", "transcription endpoint returned malformed JSON", {
				status = status,
				body = body,
			}))
			return
		end
		if type(response) ~= "table" or type(response.text) ~= "string" then
			schedule_callback(callback, error_value("response", "transcription response has no string text field", {
				status = status,
				body = body,
			}))
			return
		end
		local text = vim.trim(response.text)
		if config.get().text.newlines == "space" then
			text = text:gsub("\r\n", "\n"):gsub("[ \t]*\n+[ \t]*", " ")
		end
		schedule_callback(callback, nil, text)
	end)
	if not ok then
		schedule_callback(callback, error_value("spawn", ('failed to start curl executable %q'):format(curl)))
		return nil
	end
	return process
end

return M
