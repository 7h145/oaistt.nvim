--- oaistt.nvim recorder
--
-- Purpose: select and control a Linux microphone recorder that writes a WAV file.
-- Strategy: prefer an active PipeWire or PulseAudio-compatible service, fall back to
-- ALSA, support custom argv builders, and keep process ownership session-scoped.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.2
-- Date: 2026-07-27
-- Last verified with Neovim: 0.11.7, 0.12.4

local M = {}

local backends = {
	pipewire = {
		executable = "pw-record",
		probe = { "pw-cli", "info", "0" },
		argv = function(path)
			return { "pw-record", "--rate", "16000", "--channels", "1", "--format", "s16", path }
		end,
	},
	pulse = {
		executable = "parecord",
		probe = { "pactl", "info" },
		argv = function(path)
			return {
				"parecord",
				"--file-format=wav",
				"--format=s16le",
				"--rate=16000",
				"--channels=1",
				path,
			}
		end,
	},
	alsa = {
		executable = "arecord",
		argv = function(path)
			return { "arecord", "-q", "-t", "wav", "-c", "1", "-f", "S16_LE", "-r", "16000", path }
		end,
	},
}

local function make_error(kind, message, details)
	return vim.tbl_extend("force", { kind = kind, message = message }, details or {})
end

local function available(executable)
	return vim.fn.executable(executable) == 1
end

local function probe(candidate, callback)
	if not candidate.probe or not available(candidate.probe[1]) then
		callback(false)
		return
	end
	local ok, process = pcall(vim.system, candidate.probe, { text = true }, function(result)
		vim.schedule(function()
			callback(result.code == 0)
		end)
	end)
	if not ok or not process then
		callback(false)
	end
end

local function select_auto(callback)
	local pipewire = backends.pipewire
	if available(pipewire.executable) then
		probe(pipewire, function(active)
			if active then
				callback("pipewire")
				return
			end
			local pulse = backends.pulse
			if available(pulse.executable) then
				probe(pulse, function(pulse_active)
					if pulse_active then
						callback("pulse")
					elseif available(backends.alsa.executable) then
						callback("alsa")
					else
						callback(nil)
					end
				end)
			elseif available(backends.alsa.executable) then
				callback("alsa")
			else
				callback(nil)
			end
		end)
		return
	end

	local pulse = backends.pulse
	if available(pulse.executable) then
		probe(pulse, function(active)
			if active then
				callback("pulse")
			elseif available(backends.alsa.executable) then
				callback("alsa")
			else
				callback(nil)
			end
		end)
	elseif available(backends.alsa.executable) then
		callback("alsa")
	else
		callback(nil)
	end
end

function M.select(opts, callback)
	if opts.command ~= nil then
		callback("custom")
		return
	end
	if opts.backend == "auto" then
		select_auto(callback)
		return
	end
	local candidate = backends[opts.backend]
	if not candidate or not available(candidate.executable) then
		callback(nil, make_error(
			"dependency",
			('recorder executable %q for backend %q was not found'):format(candidate and candidate.executable or "?", opts.backend)
		))
		return
	end
	callback(opts.backend)
end

local function build_argv(opts, backend, output_path)
	if backend == "custom" then
		if type(opts.command) == "function" then
			local ok, argv = pcall(opts.command, output_path)
			if not ok then
				return nil, make_error("recorder_config", "recorder.command failed: " .. tostring(argv))
			end
			if type(argv) ~= "table" or type(argv[1]) ~= "string" or argv[1] == "" then
				return nil, make_error("recorder_config", "recorder.command must return a nonempty argv table")
			end
			return argv
		end
		local argv = vim.deepcopy(opts.command)
		table.insert(argv, output_path)
		return argv
	end
	return backends[backend].argv(output_path)
end

function M.start(opts, output_path, on_exit, callback)
	M.select(opts, function(backend, select_err)
		if not backend then
			callback(select_err or make_error(
				"dependency",
				"no supported audio recorder was found; install pw-record, parecord, or arecord, or configure recorder.command"
			))
			return
		end
		local argv, argv_err = build_argv(opts, backend, output_path)
		if not argv then
			callback(argv_err)
			return
		end
		if not available(argv[1]) then
			callback(make_error("dependency", ('recorder executable %q was not found'):format(argv[1]), { backend = backend }))
			return
		end

		local process
		local ok, spawn_err = pcall(function()
			process = vim.system(argv, { text = true }, function(result)
				vim.schedule(function()
					on_exit(result)
				end)
			end)
		end)
		if not ok or not process then
			callback(make_error("spawn", "failed to start recorder: " .. tostring(spawn_err), { backend = backend }))
			return
		end
		callback(nil, {
			backend = backend,
			process = process,
			argv0 = argv[1],
		})
	end)
end

function M.stop(handle, signal)
	if not handle or not handle.process then
		return nil, make_error("recorder", "recorder process is not available")
	end
	local ok, err = pcall(handle.process.kill, handle.process, signal or 2)
	if not ok then
		return nil, make_error("recorder", "failed to signal recorder: " .. tostring(err), { backend = handle.backend })
	end
	return true
end

function M.backends()
	return vim.deepcopy(backends)
end

return M
