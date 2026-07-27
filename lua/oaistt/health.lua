--- oaistt.nvim health checks
--
-- Purpose: explain whether Neovim, HTTP, recorder, temporary storage, and configured
-- credentials are ready for use.
-- Strategy: perform non-destructive local checks and provide backend-specific guidance.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.2
-- Date: 2026-07-27
-- Last verified with Neovim: 0.11.7, 0.12.4

local config = require("oaistt.config")

local M = {}

local function executable(name)
	return vim.fn.executable(name) == 1
end

local function default_provider(service, name)
	local model = service.models[service.default_model]
	return model and model.provider == name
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
				local message = ('transcription provider %q API-key variable %q is not set')
					:format(name, provider.api_key)
				if default_provider(cfg.transcription, name) then
					vim.health.warn(message, { "The default transcription model uses this provider." })
				else
					vim.health.info(message .. "; it is needed only when a model using this provider is selected")
				end
			end
		elseif provider.api_key == nil or provider.api_key == false then
			vim.health.ok(('transcription provider %q is configured without authentication'):format(name))
		else
			vim.health.ok(('transcription provider %q uses an API-key function'):format(name))
		end
	end

	if not cfg.correction.enabled then
		vim.health.ok("context-aware correction is disabled")
		return
	end
	for name, provider in pairs(cfg.correction.providers) do
		if type(provider.api_key) == "string" then
			if vim.env[provider.api_key] and vim.env[provider.api_key] ~= "" then
				vim.health.ok(('correction provider %q API-key variable %q is set'):format(name, provider.api_key))
			else
				local message = ('correction provider %q API-key variable %q is not set')
					:format(name, provider.api_key)
				if default_provider(cfg.correction, name) then
					vim.health.warn(message, { "The default correction model uses this provider." })
				else
					vim.health.info(message .. "; it is needed only when a model using this provider is selected")
				end
			end
		elseif provider.api_key == nil or provider.api_key == false then
			vim.health.ok(('correction provider %q is configured without authentication'):format(name))
		else
			vim.health.ok(('correction provider %q uses an API-key function'):format(name))
		end
		vim.health.ok(('correction provider %q uses supported protocol %q'):format(name, provider.api))
	end

	if vim.fn.exists(":OaisttCorrect") == 2 and vim.fn.exists(":OaisttCorrectCancel") == 2 then
		vim.health.ok("canonical correction commands are available")
	else
		vim.health.error("canonical correction commands are unavailable; run require('oaistt').setup()")
	end
	local integration = require("oaistt.correct").integration_status()
	if integration.alias == "owned" then
		vim.health.ok(('correction command alias %q is installed'):format(cfg.correction.command_alias))
	elseif integration.alias == "disabled" then
		vim.health.ok("correction command alias is disabled")
	else
		vim.health.warn(
			('correction command alias %q was not installed because the name is occupied')
				:format(cfg.correction.command_alias)
		)
	end
	for mode, label in pairs({ n = "normal", x = "visual" }) do
		local state = integration.mapping[mode]
		if state == "owned" then
			vim.health.ok(('%s-mode correction mapping %q is installed'):format(label, cfg.correction.mapping))
		elseif state == "disabled" then
			vim.health.ok(('%s-mode correction mapping is disabled'):format(label))
		else
			vim.health.warn(
				('%s-mode correction mapping %q was not installed because it is occupied')
					:format(label, cfg.correction.mapping)
			)
		end
	end
end

return M
