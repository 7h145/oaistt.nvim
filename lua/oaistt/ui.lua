--- oaistt.nvim session UI
--
-- Purpose: keep recording/transcription progress visible without requiring a UI plugin.
-- Strategy: prefer an optional Fidget progress handle, fall back to a small persistent
-- native floating badge, and retain transient notifications as an explicit backend.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.1
-- Date: 2026-07-26
-- Last verified with Neovim: 0.11.7, 0.12.4

local config = require("oaistt.config")

local M = {}
local warned_missing_fidget = false

local function notify(message, level)
	if config.get().notify then
		vim.notify(message, level or vim.log.levels.INFO, { title = "oaistt.nvim" })
	end
end

local function create_fidget_handle(message)
	local backend = config.get().ui.backend
	if backend == "notify" or backend == "native" then
		return nil
	end
	local ok, progress = pcall(require, "fidget.progress")
	if not ok or type(progress) ~= "table" or not progress.handle or type(progress.handle.create) ~= "function" then
		if backend == "fidget" and not warned_missing_fidget then
			warned_missing_fidget = true
			notify("Fidget UI requested but fidget.nvim is unavailable; using native progress", vim.log.levels.WARN)
		end
		return nil
	end
	local created, handle = pcall(progress.handle.create, {
		title = "oaistt.nvim",
		message = message,
		lsp_client = { name = "oaistt.nvim" },
	})
	if created then
		return handle
	end
	return nil
end

local function fit_message(message, max_width)
	local text = " ● " .. message .. " "
	if vim.fn.strdisplaywidth(text) <= max_width then
		return text
	end
	local suffix = "… "
	local available = math.max(1, max_width - vim.fn.strdisplaywidth(" ● " .. suffix))
	local result = ""
	for index = 0, vim.fn.strchars(message) - 1 do
		local character = vim.fn.strcharpart(message, index, 1)
		if vim.fn.strdisplaywidth(result .. character) > available then
			break
		end
		result = result .. character
	end
	return " ● " .. result .. suffix
end

local function native_window_config(width, creating)
	local window_config = {
		relative = "editor",
		row = math.max(0, vim.o.lines - 4),
		col = math.max(0, vim.o.columns - width - 3),
		width = width,
		height = 1,
		style = "minimal",
		border = "rounded",
		focusable = false,
		zindex = 60,
	}
	if creating then
		window_config.noautocmd = true
	end
	return window_config
end

local function update_native(session, message)
	if not session.ui_buf or not vim.api.nvim_buf_is_valid(session.ui_buf) then
		return false
	end
	local ok = pcall(function()
		local max_width = math.max(10, math.min(60, vim.o.columns - 4))
		local text = fit_message(message, max_width)
		local width = math.max(1, vim.fn.strdisplaywidth(text))
		vim.bo[session.ui_buf].modifiable = true
		vim.api.nvim_buf_set_lines(session.ui_buf, 0, -1, false, { text })
		vim.bo[session.ui_buf].modifiable = false
		if session.ui_win and vim.api.nvim_win_is_valid(session.ui_win) then
			vim.api.nvim_win_set_config(session.ui_win, native_window_config(width, false))
		end
		session.ui_message = message
	end)
	return ok
end

local function create_native(session, message)
	local ok = pcall(function()
		session.ui_buf = vim.api.nvim_create_buf(false, true)
		vim.bo[session.ui_buf].bufhidden = "wipe"
		local max_width = math.max(10, math.min(60, vim.o.columns - 4))
		local text = fit_message(message, max_width)
		local width = math.max(1, vim.fn.strdisplaywidth(text))
		vim.api.nvim_buf_set_lines(session.ui_buf, 0, -1, false, { text })
		vim.bo[session.ui_buf].modifiable = false
		session.ui_win = vim.api.nvim_open_win(session.ui_buf, false, native_window_config(width, true))
		session.ui_resize_autocmd = vim.api.nvim_create_autocmd("VimResized", {
			callback = function()
				if session.ui_win and vim.api.nvim_win_is_valid(session.ui_win) then
					update_native(session, session.ui_message or message)
				end
			end,
		})
	end)
	if ok then
		session.ui_message = message
		return true
	end
	if session.ui_resize_autocmd then
		pcall(vim.api.nvim_del_autocmd, session.ui_resize_autocmd)
		session.ui_resize_autocmd = nil
	end
	if session.ui_win and vim.api.nvim_win_is_valid(session.ui_win) then
		pcall(vim.api.nvim_win_close, session.ui_win, true)
	end
	if session.ui_buf and vim.api.nvim_buf_is_valid(session.ui_buf) then
		pcall(vim.api.nvim_buf_delete, session.ui_buf, { force = true })
	end
	session.ui_win, session.ui_buf = nil, nil
	return false
end

local function close_native(session)
	if session.ui_resize_autocmd then
		pcall(vim.api.nvim_del_autocmd, session.ui_resize_autocmd)
		session.ui_resize_autocmd = nil
	end
	if session.ui_win and vim.api.nvim_win_is_valid(session.ui_win) then
		pcall(vim.api.nvim_win_close, session.ui_win, true)
	end
	session.ui_win = nil
	if session.ui_buf and vim.api.nvim_buf_is_valid(session.ui_buf) then
		pcall(vim.api.nvim_buf_delete, session.ui_buf, { force = true })
	end
	session.ui_buf = nil
end

function M.begin(session, message)
	if not config.get().notify then
		session.ui_backend = "none"
		return
	end
	local backend = config.get().ui.backend
	local handle = create_fidget_handle(message)
	if handle then
		session.ui_backend = "fidget"
		session.ui_handle = handle
	elseif backend ~= "notify" and create_native(session, message) then
		session.ui_backend = "native"
	else
		session.ui_backend = "notify"
		notify(message)
	end
end

function M.update(session, message)
	if session and session.ui_backend == "fidget" and session.ui_handle then
		local ok = pcall(session.ui_handle.report, session.ui_handle, { message = message })
		if ok then
			return
		end
	elseif session and session.ui_backend == "native" and update_native(session, message) then
		return
	end
	if not session or session.ui_backend ~= "none" then
		notify(message)
	end
end

function M.finish(session, message, level)
	if session and session.ui_backend == "fidget" and session.ui_handle then
		pcall(session.ui_handle.report, session.ui_handle, { message = message })
		pcall(session.ui_handle.finish, session.ui_handle)
		session.ui_handle = nil
		if level and level >= vim.log.levels.ERROR then
			-- Preserve actionable errors in notification history as well as progress UI.
			notify(message, level)
		end
		return
	elseif session and session.ui_backend == "native" then
		close_native(session)
		notify(message, level)
		return
	end
	if not session or session.ui_backend ~= "none" then
		notify(message, level)
	end
end

function M.notify(message, level)
	notify(message, level)
end

return M
