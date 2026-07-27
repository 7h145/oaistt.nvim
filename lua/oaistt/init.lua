--- oaistt.nvim
--
-- Purpose: transcribe speech and optionally correct text with context in Neovim.
-- Strategy: coordinate explicit async transcription sessions and delegate guarded manual
-- correction across narrow configuration, process, target, and UI modules.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.2
-- Date: 2026-07-27
-- Last verified with Neovim: 0.11.7, 0.12.4

local uv = vim.uv
local config = require("oaistt.config")
local recorder = require("oaistt.recorder")
local client = require("oaistt.client")
local target = require("oaistt.target")
local correction = require("oaistt.correction")
local correct = require("oaistt.correct")
local ui = require("oaistt.ui")

local M = {}
local active
local next_session_id = 0
local commands_created = false

local function error_message(err)
	local message = err.message or tostring(err)
	local detail = err.body ~= "" and err.body or err.stderr
	if type(detail) == "string" and detail ~= "" then
		detail = vim.trim(detail)
		if #detail > 500 then
			detail = detail:sub(1, 500) .. "…"
		end
		message = message .. ": " .. detail
	end
	return message
end

local function stop_timer(session)
	if not session.timer then
		return
	end
	if not session.timer:is_closing() then
		session.timer:stop()
		session.timer:close()
	end
	session.timer = nil
end

local function remove_audio(session)
	if session.audio_path and not session.keep_audio then
		pcall(uv.fs_unlink, session.audio_path)
	end
end

local function finish(session, err, message)
	if session.finished then
		return
	end
	session.finished = true
	stop_timer(session)
	target.cleanup(session.target)
	remove_audio(session)
	if active and active.id == session.id then
		active = nil
	end
	if err then
		ui.finish(session, error_message(err), vim.log.levels.ERROR)
	elseif session.cancelled then
		ui.finish(session, session.cancel_reason or "Transcription cancelled", vim.log.levels.INFO)
	else
		ui.finish(session, message or "Transcription complete", vim.log.levels.INFO)
	end
end

local function usable_audio(path)
	local stat = uv.fs_stat(path)
	return stat and stat.type == "file" and stat.size > 0
end

local function deliver_transcription(session, text)
	local ok, delivery_err = target.deliver(session.target, text)
	if not ok then
		finish(session, delivery_err)
		return
	end
	finish(session, nil, "Transcription inserted")
end

local function begin_correction(session, text)
	local correction_config = config.get().correction
	local context, context_err = target.context_before(session.target, correction_config.context.max_chars)
	if not context then
		if correction_config.auto.on_error == "insert_raw" then
			ui.notify("Automatic correction skipped: " .. error_message(context_err), vim.log.levels.WARN)
			deliver_transcription(session, text)
		else
			finish(session, context_err)
		end
		return
	end
	session.phase = "correcting"
	ui.update(session, ("Correcting with %s…"):format(session.correction_profile.name))
	session.request = correction.correct(text, context, { profile = session.correction_profile }, function(err, corrected)
		if not active or active.id ~= session.id or session.finished then
			return
		end
		if err then
			if correction_config.auto.on_error == "insert_raw" then
				ui.notify("Automatic correction failed; inserting raw transcription: " .. error_message(err), vim.log.levels.WARN)
				deliver_transcription(session, text)
			else
				finish(session, err)
			end
			return
		end
		deliver_transcription(session, corrected)
	end)
end

local function begin_transcription(session)
	if not active or active.id ~= session.id or session.finished then
		return
	end
	if not usable_audio(session.audio_path) then
		finish(session, {
			kind = "recorder",
			message = ("The %s recorder stopped without creating a usable WAV file; check microphone access and audio routing")
				:format(session.recorder and session.recorder.backend or "selected"),
		})
		return
	end

	session.phase = "transcribing"
	ui.update(session, ("Transcribing with %s…"):format(session.profile.name))
	session.request = client.transcribe(session.audio_path, session.profile, {}, function(err, text)
		if not active or active.id ~= session.id or session.finished then
			return
		end
		if err then
			finish(session, err)
			return
		end
		if config.get().correction.enabled and config.get().correction.auto.enabled then
			begin_correction(session, text)
		else
			deliver_transcription(session, text)
		end
	end)
end

local function recorder_exited(session, result)
	if not active or active.id ~= session.id or session.finished then
		remove_audio(session)
		return
	end
	stop_timer(session)
	if session.intent == "cancel" then
		session.cancelled = true
		finish(session)
	elseif session.intent == "transcribe" then
		begin_transcription(session)
	else
		finish(session, {
			kind = "recorder",
			message = ("Recorder exited unexpectedly (code %s, signal %s): %s"):format(
				tostring(result.code),
				tostring(result.signal),
				vim.trim(result.stderr or "")
			),
		})
	end
end

local function start_duration_timer(session)
	local max_duration = config.get().recorder.max_duration
	local milliseconds = max_duration * 1000
	session.timer = uv.new_timer()
	session.timer:start(milliseconds, 0, vim.schedule_wrap(function()
		if not active or active.id ~= session.id or session.finished then
			return
		end
		if config.get().recorder.on_max_duration == "transcribe" then
			ui.update(session, ("Maximum recording duration (%g seconds) reached; transcribing…"):format(max_duration))
			M.stop()
		else
			session.cancel_reason = ("Maximum recording duration (%g seconds) reached; cancelled"):format(max_duration)
			ui.update(session, session.cancel_reason)
			M.cancel()
		end
	end))
end

local function validate_call_options(opts)
	if opts.model ~= nil then
		return nil, {
			kind = "config",
			message = "per-call model moved to transcription_model before the 0.1 release",
		}
	end
	return true
end

function M.start(opts)
	opts = opts or {}
	local options_ok, options_err = validate_call_options(opts)
	if not options_ok then
		ui.notify(options_err.message, vim.log.levels.ERROR)
		return nil, options_err
	end
	if active then
		return nil, { kind = "busy", message = ("oaistt is busy (%s)"):format(active.phase) }
	end
	local profile, profile_err = config.resolve_transcription_model(opts.transcription_model, opts.language)
	if not profile then
		ui.notify(profile_err.message, vim.log.levels.ERROR)
		return nil, profile_err
	end
	local correction_profile
	if config.get().correction.enabled and config.get().correction.auto.enabled then
		correction_profile, profile_err = config.resolve_correction_model(opts.correction_model)
		if not correction_profile then
			ui.notify(profile_err.message, vim.log.levels.ERROR)
			return nil, profile_err
		end
	end
	local destination, target_err = target.capture(opts.target or {})
	if not destination then
		ui.notify(target_err.message, vim.log.levels.ERROR)
		return nil, target_err
	end

	next_session_id = next_session_id + 1
	local session = {
		id = next_session_id,
		phase = "recording",
		profile = profile,
		correction_profile = correction_profile,
		target = destination,
		audio_path = vim.fn.tempname() .. ".wav",
		keep_audio = config.get().keep_audio,
	}
	active = session
	ui.begin(session, ("Preparing recorder for %s…"):format(profile.name))

	recorder.start(config.get().recorder, session.audio_path, function(result)
		recorder_exited(session, result)
	end, function(err, handle)
		if not active or active.id ~= session.id or session.finished then
			if handle then
				recorder.stop(handle, config.get().recorder.stop_signal)
			end
			return
		end
		if err then
			finish(session, err)
			return
		end
		session.recorder = handle
		ui.update(session, ("Recording with %s; toggle again to transcribe"):format(handle.backend))
		start_duration_timer(session)
		if session.intent then
			recorder.stop(handle, config.get().recorder.stop_signal)
		end
	end)
	return session.id
end

function M.stop()
	if not active then
		return nil, { kind = "state", message = "oaistt is idle" }
	end
	if active.phase ~= "recording" then
		local err = { kind = "busy", message = ("oaistt is busy (%s)"):format(active.phase) }
		ui.notify(err.message, vim.log.levels.WARN)
		return nil, err
	end
	local session = active
	session.phase = "stopping"
	session.intent = "transcribe"
	stop_timer(session)
	ui.update(session, "Stopping recorder…")
	if session.recorder then
		local ok, err = recorder.stop(session.recorder, config.get().recorder.stop_signal)
		if not ok then
			finish(session, err)
			return nil, err
		end
	end
	return true
end

function M.cancel()
	if not active then
		return nil, { kind = "state", message = "oaistt is idle" }
	end
	local session = active
	session.intent = "cancel"
	session.cancelled = true
	stop_timer(session)
	if session.phase == "transcribing" or session.phase == "correcting" then
		if session.request then
			pcall(session.request.kill, session.request, 15)
		end
		finish(session)
	elseif session.recorder then
		local ok, err = recorder.stop(session.recorder, config.get().recorder.stop_signal)
		if not ok then
			finish(session, err)
			return nil, err
		end
	else
		finish(session)
	end
	return true
end

function M.toggle(opts)
	if not active then
		return M.start(opts)
	end
	if active.phase == "recording" then
		return M.stop()
	end
	local err = { kind = "busy", message = ("oaistt is busy (%s)"):format(active.phase) }
	ui.notify(err.message, vim.log.levels.WARN)
	return nil, err
end

function M.transcribe_file(path, opts, callback)
	opts = opts or {}
	callback = callback or function(err, text)
		if err then
			ui.notify(err.message, vim.log.levels.ERROR)
		else
			ui.notify(text)
		end
	end
	local options_ok, options_err = validate_call_options(opts)
	if not options_ok then
		vim.schedule(function()
			callback(options_err)
		end)
		return nil
	end
	local profile, err = config.resolve_transcription_model(opts.transcription_model, opts.language)
	if not profile then
		vim.schedule(function()
			callback(err)
		end)
		return nil
	end
	return client.transcribe(path, profile, opts, callback)
end

function M.correct(text, context, opts, callback)
	return correction.correct(text, context, opts, callback)
end

function M.correct_range(range, opts)
	return correct.correct_range(range, opts)
end

function M.correct_operator(opts)
	return correct.operator_start(opts)
end

function M.correct_visual(opts)
	return correct.visual(opts)
end

function M.cancel_correction()
	return correct.cancel()
end

function M.correction_status()
	return correct.status()
end

function M.status()
	if not active then
		return { phase = "idle" }
	end
	return {
		id = active.id,
		phase = active.phase,
		transcription_model = active.profile.name,
		correction_model = active.correction_profile and active.correction_profile.name or nil,
	}
end

local function complete_transcription_models(arg_lead)
	return vim.tbl_filter(function(name)
		return vim.startswith(name, arg_lead)
	end, config.transcription_model_names())
end

local function create_commands()
	if commands_created then
		pcall(vim.api.nvim_del_user_command, "Oaistt")
		pcall(vim.api.nvim_del_user_command, "OaisttCancel")
	end
	vim.api.nvim_create_user_command("Oaistt", function(params)
		if #params.fargs > 2 then
			ui.notify("Usage: :Oaistt [transcription-model] [language]", vim.log.levels.ERROR)
			return
		end
		local target_opts
		if params.range > 0 then
			target_opts = { line1 = params.line1, line2 = params.line2 }
		end
		M.toggle({
			transcription_model = params.fargs[1],
			language = params.fargs[2],
			target = target_opts,
		})
	end, {
		nargs = "*",
		range = true,
		complete = complete_transcription_models,
		desc = "Toggle oaistt speech recording",
	})
	vim.api.nvim_create_user_command("OaisttCancel", function()
		local ok, err = M.cancel()
		if not ok and err.kind ~= "state" then
			ui.notify(err.message, vim.log.levels.WARN)
		end
	end, { desc = "Cancel active oaistt recording or transcription" })
	commands_created = true
end

function M.setup(opts)
	local resolved, err = config.setup(opts)
	if not resolved then
		error("oaistt setup failed: " .. err.message)
	end
	create_commands()
	correct.setup()
	return M
end

return M
