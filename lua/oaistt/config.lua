--- oaistt.nvim configuration
--
-- Purpose: validate user options and resolve transcription provider/model profiles.
-- Strategy: namespace transcription and future correction services, deep-merge data-only
-- defaults, validate references eagerly, and resolve credentials lazily.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.1
-- Date: 2026-07-26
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
	-- Reserved in 0.1 so contextual correction can be added in 0.2 without moving
	-- transcription providers/models or introducing a breaking configuration shape.
	correction = {
		enabled = false,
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
		local key_type = type(provider.api_key)
		if provider.api_key ~= nil
			and provider.api_key ~= false
			and key_type ~= "string"
			and key_type ~= "function"
		then
			return fail(
				('transcription provider %q api_key must be false, an environment-variable name, or a function')
					:format(name)
			)
		end
		if key_type == "string" and provider.api_key == "" then
			return fail(('transcription provider %q api_key environment-variable name cannot be empty'):format(name))
		end
		if provider.headers ~= nil and type(provider.headers) ~= "table" then
			return fail(('transcription provider %q headers must be a table'):format(name))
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
		if model.headers ~= nil and type(model.headers) ~= "table" then
			return fail(('transcription model %q headers must be a table'):format(name))
		end
	end

	if not nonempty_string(transcription.default_model)
		or not transcription.models[transcription.default_model]
	then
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
	if type(config.correction) ~= "table" or type(config.correction.enabled) ~= "boolean" then
		return fail("correction.enabled must be a boolean")
	end
	if config.correction.enabled then
		return fail("correction is reserved for oaistt.nvim 0.2 and is not implemented in 0.1")
	end
	if not nonempty_string(config.curl_command) then
		return fail("curl_command must be a nonempty string")
	end
	if type(config.ui) ~= "table"
		or not ({ auto = true, native = true, notify = true, fidget = true })[config.ui.backend]
	then
		return fail("ui.backend must be auto, native, notify, or fidget")
	end
	if type(config.text) ~= "table"
		or not ({ space = true, preserve = true })[config.text.newlines]
	then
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
	if config.recorder.on_max_duration ~= "cancel"
		and config.recorder.on_max_duration ~= "transcribe"
	then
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

function M.resolve_transcription_model(name, language)
	local transcription = current.transcription
	name = name or transcription.default_model
	local model = transcription.models[name]
	if not model then
		return fail(('unknown transcription model %q'):format(tostring(name)))
	end
	local provider = transcription.providers[model.provider]
	if not provider then
		return fail(
			('transcription model %q references unknown provider %q'):format(name, tostring(model.provider))
		)
	end

	local headers = vim.tbl_extend("force", {}, provider.headers or {}, model.headers or {})
	local api_key = provider.api_key
	if model.api_key ~= nil then
		api_key = model.api_key
	end
	return {
		name = name,
		provider_name = model.provider,
		endpoint = model.endpoint or provider.endpoint,
		model = model.model,
		language = language or model.language or transcription.language,
		api_key = api_key,
		headers = headers,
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
			return fail(
				('environment variable %q required by provider %q is not set'):format(spec, profile.provider_name)
			)
		end
		return value
	end
	if type(spec) == "function" then
		local ok, value = pcall(spec)
		if not ok then
			return fail(
				('API-key function for provider %q failed: %s'):format(profile.provider_name, tostring(value))
			)
		end
		if type(value) ~= "string" or value == "" then
			return fail(('API-key function for provider %q returned no key'):format(profile.provider_name))
		end
		return value
	end
	return fail(('provider %q has an invalid API-key source'):format(profile.provider_name))
end

function M.transcription_model_names()
	local names = vim.tbl_keys(current.transcription.models)
	table.sort(names)
	return names
end

function M.defaults()
	return vim.deepcopy(defaults)
end

return M
