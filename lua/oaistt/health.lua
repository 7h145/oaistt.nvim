--- oaistt.nvim health checks
--
-- Purpose: explain whether Neovim, HTTP, recorder, temporary storage, and configured
-- credentials are ready for use.
-- Strategy: perform non-destructive local checks and provide backend-specific guidance.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.1
-- Date: 2026-07-26
-- Last verified with Neovim: 0.11.7, 0.12.4

local config = require("oaistt.config")

local M = {}

local function executable(name)
	return vim.fn.executable(name) == 1
end

function M.check()
	vim.health.start("oaistt.nvim")
	if vim.fn.has("nvim-0.11") == 1 then
		vim.health.ok("Neovim 0.11 or newer")
	else
		vim.health.error("oaistt.nvim requires Neovim 0.11 or newer")
	end

	local cfg = config.get()
	if executable(cfg.curl_command) then
		vim.health.ok(('curl executable found: %s'):format(cfg.curl_command))
	else
		vim.health.error(('curl executable %q was not found'):format(cfg.curl_command), {
			"Install curl or configure curl_command.",
		})
	end

	local rec = cfg.recorder
	if rec.command then
		if type(rec.command) == "function" then
			vim.health.ok("custom recorder command builder configured")
		elseif executable(rec.command[1]) then
			vim.health.ok(('custom recorder executable found: %s'):format(rec.command[1]))
		else
			vim.health.error(('custom recorder executable %q was not found'):format(rec.command[1]))
		end
	else
		local found = {}
		for _, name in ipairs({ "pw-record", "parecord", "arecord" }) do
			if executable(name) then
				table.insert(found, name)
			end
		end
		if #found > 0 then
			vim.health.ok("audio recorder(s) found: " .. table.concat(found, ", "))
		else
			vim.health.error("no supported audio recorder was found", {
				"Install pw-record, parecord, or arecord, or configure recorder.command.",
			})
		end
	end

	local temp = vim.fn.tempname()
	local parent = vim.fn.fnamemodify(temp, ":h")
	if vim.fn.isdirectory(parent) == 1 and vim.fn.filewritable(parent) == 2 then
		vim.health.ok("temporary directory is writable: " .. parent)
	else
		vim.health.error("temporary directory is not writable: " .. parent)
	end

	for name, provider in pairs(cfg.transcription.providers) do
		if type(provider.api_key) == "string" then
			if vim.env[provider.api_key] and vim.env[provider.api_key] ~= "" then
				vim.health.ok(('transcription provider %q API-key variable %q is set'):format(name, provider.api_key))
			else
				vim.health.warn(('transcription provider %q API-key variable %q is not set'):format(name, provider.api_key), {
					"This matters only when a model using this provider is selected.",
				})
			end
		elseif provider.api_key == nil or provider.api_key == false then
			vim.health.ok(('transcription provider %q is configured without authentication'):format(name))
		else
			vim.health.ok(('transcription provider %q uses an API-key function'):format(name))
		end
	end
end

return M
