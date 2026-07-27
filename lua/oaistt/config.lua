--- oaistt.nvim configuration
--
-- Purpose: validate user options and resolve transcription and correction profiles.
-- Strategy: keep service namespaces independent, deep-merge data-only defaults,
-- validate references eagerly, and resolve credentials lazily.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.2
-- Date: 2026-07-27
-- Last verified with Neovim: 0.11.7, 0.12.4

local M = {}

local defaults = {
	transcription = {
		default_model = "openai_transcribe",
		language = "en",
		request_timeout = 60,
		providers = {
			openai = {
				endpoint = "https://api.openai.com/v1/audio/transcriptions",
				api_key = "OPENAI_API_KEY",
			},
		},
		models = {
			openai_transcribe = {
				provider = "openai",
				model = "gpt-4o-transcribe",
			},
		},
	},
	correction = {
		enabled = false,
		default_model = "openai_correction",
		request_timeout = 30,
		context = {
			max_chars = 8000,
		},
		command_alias = "Correct",
		mapping = "crt",
		auto = {
			enabled = false,
			on_error = "insert_raw",
		},
		providers = {
			openai = {
				api = "openai_chat_completions",
				endpoint = "https://api.openai.com/v1/chat/completions",
				api_key = "OPENAI_API_KEY",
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
		backend = "auto",
		stop_signal = 2,
		max_duration = 15 * 60,
		on_max_duration = "cancel",
	},
	keep_audio = false,
	notify = true,
	ui = {
		backend = "auto",
	},
	text = {
		newlines = "space",
	},
	curl_command = "curl",
}

local current = vim.deepcopy(defaults)

local function fail(message)
	return nil, { kind = "config", message = message }
end

local function nonempty_string(value)
	return type(value) == "string" and value ~= ""
end

local function validate_api_key(owner, value)
	local value_type = type(value)
	if value ~= nil and value ~= false and value_type ~= "string" and value_type ~= "function" then
		return fail(owner .. " api_key must be false, an environment-variable name, or a function")
	end
	if value_type == "string" and value == "" then
		return fail(owner .. " api_key environment-variable name cannot be empty")
	end
	return true
end

local function validate_headers(owner, value)
	if value ~= nil and type(value) ~= "table" then
		return fail(owner .. " headers must be a table")
	end
	if type(value) == "table" then
		for name, header_value in pairs(value) do
			if not nonempty_string(name) or (type(header_value) ~= "string" and type(header_value) ~= "number") then
				return fail(owner .. " headers require nonempty string names and string or number values")
			end
		end
	end
	return true
end

local function validate_transcription(transcription)
	if type(transcription) ~= "table" then
		return fail("transcription must be a table")
	end
	if type(transcription.providers) ~= "table" then
		return fail("transcription.providers must be a table")
	end
	if type(transcription.models) ~= "table" then
		return fail("transcription.models must be a table")
	end

	for name, provider in pairs(transcription.providers) do
		if not nonempty_string(name) or type(provider) ~= "table" then
			return fail("transcription provider names must be nonempty strings with table values")
		end
		if not nonempty_string(provider.endpoint) then
			return fail(('transcription provider %q requires a nonempty endpoint'):format(name))
		end
		local key_ok, key_err = validate_api_key(('transcription provider %q'):format(name), provider.api_key)
		if not key_ok then
			return nil, key_err
		end
		local headers_ok, headers_err = validate_headers(('transcription provider %q'):format(name), provider.headers)
		if not headers_ok then
			return nil, headers_err
		end
	end

	for name, model in pairs(transcription.models) do
		if not nonempty_string(name) or type(model) ~= "table" then
			return fail("transcription model names must be nonempty strings with table values")
		end
		if not nonempty_string(model.provider) or not transcription.providers[model.provider] then
			return fail(
				('transcription model %q references unknown provider %q'):format(name, tostring(model.provider))
			)
		end
		if model.model ~= nil and not nonempty_string(model.model) then
			return fail(
				('transcription model %q API model identifier must be a nonempty string when configured'):format(name)
			)
		end
		if model.endpoint ~= nil and not nonempty_string(model.endpoint) then
			return fail(('transcription model %q endpoint must be a nonempty string'):format(name))
		end
		local key_ok, key_err = validate_api_key(('transcription model %q'):format(name), model.api_key)
		if not key_ok then
			return nil, key_err
		end
		local headers_ok, headers_err = validate_headers(('transcription model %q'):format(name), model.headers)
		if not headers_ok then
			return nil, headers_err
		end
	end

	if not nonempty_string(transcription.default_model) or not transcription.models[transcription.default_model] then
		return fail(
			('transcription.default_model references unknown model %q'):format(tostring(transcription.default_model))
		)
	end
	if transcription.language ~= nil and not nonempty_string(transcription.language) then
		return fail("transcription.language must be nil or a nonempty string")
	end
	if type(transcription.request_timeout) ~= "number" or transcription.request_timeout <= 0 then
		return fail("transcription.request_timeout must be a positive number")
	end
	return true
end

local function validate_params(owner, params)
	if params ~= nil and type(params) ~= "table" then
		return fail(owner .. " params must be a table")
	end
	for _, reserved in ipairs({ "model", "messages", "stream" }) do
		if params and params[reserved] ~= nil then
			return fail(('%s params cannot override reserved field %q'):format(owner, reserved))
		end
	end
	return true
end

local function validate_correction(correction)
	if type(correction) ~= "table" or type(correction.enabled) ~= "boolean" then
		return fail("correction.enabled must be a boolean")
	end
	if type(correction.providers) ~= "table" then
		return fail("correction.providers must be a table")
	end
	if type(correction.models) ~= "table" then
		return fail("correction.models must be a table")
	end
	if type(correction.request_timeout) ~= "number" or correction.request_timeout <= 0 then
		return fail("correction.request_timeout must be a positive number")
	end
	if type(correction.context) ~= "table"
		or type(correction.context.max_chars) ~= "number"
		or correction.context.max_chars < 0
		or correction.context.max_chars % 1 ~= 0
	then
		return fail("correction.context.max_chars must be a nonnegative integer")
	end
	for _, key in ipairs({ "command_alias", "mapping" }) do
		local value = correction[key]
		if value ~= false and not nonempty_string(value) then
			return fail("correction." .. key .. " must be false or a nonempty string")
		end
	end
	if correction.command_alias ~= false and not correction.command_alias:match("^[A-Z][A-Za-z0-9]*$") then
		return fail("correction.command_alias must be a valid uppercase user-command name or false")
	end
	if type(correction.auto) ~= "table" or type(correction.auto.enabled) ~= "boolean" then
		return fail("correction.auto.enabled must be a boolean")
	end
	if correction.auto.on_error ~= "insert_raw" and correction.auto.on_error ~= "abort" then
		return fail('correction.auto.on_error must be "insert_raw" or "abort"')
	end
	if correction.auto.enabled and not correction.enabled then
		return fail("correction.auto.enabled requires correction.enabled")
	end

	for name, provider in pairs(correction.providers) do
		if not nonempty_string(name) or type(provider) ~= "table" then
			return fail("correction provider names must be nonempty strings with table values")
		end
		if provider.api ~= "openai_chat_completions" then
			return fail(('correction provider %q has unsupported api %q'):format(name, tostring(provider.api)))
		end
		if not nonempty_string(provider.endpoint) then
			return fail(('correction provider %q requires a nonempty endpoint'):format(name))
		end
		local key_ok, key_err = validate_api_key(('correction provider %q'):format(name), provider.api_key)
		if not key_ok then
			return nil, key_err
		end
		local headers_ok, headers_err = validate_headers(('correction provider %q'):format(name), provider.headers)
		if not headers_ok then
			return nil, headers_err
		end
		local params_ok, params_err = validate_params(('correction provider %q'):format(name), provider.params)
		if not params_ok then
			return nil, params_err
		end
	end

	for name, model in pairs(correction.models) do
		if not nonempty_string(name) or type(model) ~= "table" then
			return fail("correction model names must be nonempty strings with table values")
		end
		if not nonempty_string(model.provider) or not correction.providers[model.provider] then
			return fail(('correction model %q references unknown provider %q'):format(name, tostring(model.provider)))
		end
		if not nonempty_string(model.model) then
			return fail(('correction model %q requires a nonempty API model identifier'):format(name))
		end
		if model.endpoint ~= nil and not nonempty_string(model.endpoint) then
			return fail(('correction model %q endpoint must be a nonempty string'):format(name))
		end
		local key_ok, key_err = validate_api_key(('correction model %q'):format(name), model.api_key)
		if not key_ok then
			return nil, key_err
		end
		local headers_ok, headers_err = validate_headers(('correction model %q'):format(name), model.headers)
		if not headers_ok then
			return nil, headers_err
		end
		local params_ok, params_err = validate_params(('correction model %q'):format(name), model.params)
		if not params_ok then
			return nil, params_err
		end
	end

	if not nonempty_string(correction.default_model) or not correction.models[correction.default_model] then
		return fail(('correction.default_model references unknown model %q'):format(tostring(correction.default_model)))
	end
	return true
end

local function validate(config)
	for _, legacy_key in ipairs({ "default_model", "language", "providers", "models", "request_timeout" }) do
		if config[legacy_key] ~= nil then
			return fail(
				("top-level %s moved to transcription.%s before the 0.1 release"):format(legacy_key, legacy_key)
			)
		end
	end

	local transcription_ok, transcription_err = validate_transcription(config.transcription)
	if not transcription_ok then
		return nil, transcription_err
	end
	local correction_ok, correction_err = validate_correction(config.correction)
	if not correction_ok then
		return nil, correction_err
	end
	if not nonempty_string(config.curl_command) then
		return fail("curl_command must be a nonempty string")
	end
	if type(config.ui) ~= "table"
		or not ({ auto = true, native = true, notify = true, fidget = true })[config.ui.backend]
	then
		return fail("ui.backend must be auto, native, notify, or fidget")
	end
	if type(config.text) ~= "table" or not ({ space = true, preserve = true })[config.text.newlines] then
		return fail("text.newlines must be space or preserve")
	end
	if type(config.recorder) ~= "table" then
		return fail("recorder must be a table")
	end
	if config.recorder.command ~= nil
		and type(config.recorder.command) ~= "table"
		and type(config.recorder.command) ~= "function"
	then
		return fail("recorder.command must be an argv table or function")
	end
	if type(config.recorder.command) == "table" and not nonempty_string(config.recorder.command[1]) then
		return fail("recorder.command argv must begin with an executable")
	end
	if config.recorder.command == nil then
		local supported = { auto = true, pipewire = true, pulse = true, alsa = true }
		if not supported[config.recorder.backend] then
			return fail("recorder.backend must be auto, pipewire, pulse, or alsa")
		end
	end
	if type(config.recorder.stop_signal) ~= "number" or config.recorder.stop_signal <= 0 then
		return fail("recorder.stop_signal must be a positive signal number")
	end
	if type(config.recorder.max_duration) ~= "number" or config.recorder.max_duration <= 0 then
		return fail("recorder.max_duration must be a positive number of seconds")
	end
	if config.recorder.on_max_duration ~= "cancel" and config.recorder.on_max_duration ~= "transcribe" then
		return fail('recorder.on_max_duration must be "cancel" or "transcribe"')
	end
	return true
end

function M.setup(opts)
	opts = opts or {}
	if type(opts) ~= "table" then
		return fail("setup options must be a table")
	end
	local merged = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts)
	local ok, err = validate(merged)
	if not ok then
		return nil, err
	end
	current = merged
	return vim.deepcopy(current)
end

function M.get()
	return current
end

local function resolved_value(model, provider, key)
	if model[key] ~= nil then
		return model[key]
	end
	return provider[key]
end

function M.resolve_transcription_model(name, language)
	local transcription = current.transcription
	name = name or transcription.default_model
	local model = transcription.models[name]
	if not model then
		return fail(('unknown transcription model %q'):format(tostring(name)))
	end
	local provider = transcription.providers[model.provider]
	if not provider then
		return fail(('transcription model %q references unknown provider %q'):format(name, tostring(model.provider)))
	end
	local api_key = resolved_value(model, provider, "api_key")
	return {
		name = name,
		provider_name = model.provider,
		endpoint = model.endpoint or provider.endpoint,
		model = model.model,
		language = language or model.language or transcription.language,
		api_key = api_key,
		headers = vim.tbl_extend("force", {}, provider.headers or {}, model.headers or {}),
	}
end

function M.resolve_correction_model(name)
	if not current.correction.enabled then
		return fail("correction is disabled; set correction.enabled = true")
	end
	local correction = current.correction
	name = name or correction.default_model
	local model = correction.models[name]
	if not model then
		return fail(('unknown correction model %q'):format(tostring(name)))
	end
	local provider = correction.providers[model.provider]
	if not provider then
		return fail(('correction model %q references unknown provider %q'):format(name, tostring(model.provider)))
	end
	local api_key = resolved_value(model, provider, "api_key")
	return {
		name = name,
		provider_name = model.provider,
		api = provider.api,
		endpoint = model.endpoint or provider.endpoint,
		model = model.model,
		api_key = api_key,
		headers = vim.tbl_extend("force", {}, provider.headers or {}, model.headers or {}),
		params = vim.tbl_deep_extend("force", {}, provider.params or {}, model.params or {}),
	}
end

function M.resolve_api_key(profile)
	local spec = profile.api_key
	if spec == nil or spec == false then
		return nil
	end
	if type(spec) == "string" then
		local value = vim.env[spec]
		if not value or value == "" then
			return fail(('environment variable %q required by provider %q is not set'):format(spec, profile.provider_name))
		end
		return value
	end
	if type(spec) == "function" then
		local ok, value = pcall(spec)
		if not ok then
			return fail(('API-key function for provider %q failed: %s'):format(profile.provider_name, tostring(value)))
		end
		if type(value) ~= "string" or value == "" then
			return fail(('API-key function for provider %q returned no key'):format(profile.provider_name))
		end
		return value
	end
	return fail(('provider %q has an invalid API-key source'):format(profile.provider_name))
end

local function sorted_keys(values)
	local names = vim.tbl_keys(values)
	table.sort(names)
	return names
end

function M.transcription_model_names()
	return sorted_keys(current.transcription.models)
end

function M.correction_model_names()
	return sorted_keys(current.correction.models)
end

function M.defaults()
	return vim.deepcopy(defaults)
end

return M
