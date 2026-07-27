--- oaistt.nvim transcription targets
--
-- Purpose: capture, contextualize, and update a stable buffer, range, or terminal target.
-- Strategy: use extmarks for editable buffers, retain terminal channels, expose bounded
-- preceding context, and validate targets again before asynchronous delivery.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.2
-- Date: 2026-07-27
-- Last verified with Neovim: 0.11.7, 0.12.4

local M = {}
local namespace = vim.api.nvim_create_namespace("oaistt_targets")

local function make_error(message, details)
	return vim.tbl_extend("force", { kind = "target", message = message }, details or {})
end

function M.capture(opts)
	opts = opts or {}
	local buf = opts.buf or vim.api.nvim_get_current_buf()
	if not vim.api.nvim_buf_is_valid(buf) then
		return nil, make_error("destination buffer is invalid")
	end
	if vim.bo[buf].buftype == "terminal" then
		local channel = vim.bo[buf].channel
		if not channel or channel == 0 then
			return nil, make_error("terminal job channel is unavailable")
		end
		return { kind = "terminal", buf = buf, channel = channel }
	end
	if not vim.bo[buf].modifiable then
		return nil, make_error("destination buffer is not modifiable", { buf = buf })
	end

	if opts.line1 and opts.line2 then
		local line_count = vim.api.nvim_buf_line_count(buf)
		local start_row = math.max(0, math.min(opts.line1 - 1, line_count - 1))
		local end_row = math.max(start_row, math.min(opts.line2 - 1, line_count - 1))
		local end_line = vim.api.nvim_buf_get_lines(buf, end_row, end_row + 1, false)[1] or ""
		local start_mark = vim.api.nvim_buf_set_extmark(buf, namespace, start_row, 0, { right_gravity = false })
		local end_mark = vim.api.nvim_buf_set_extmark(buf, namespace, end_row, #end_line, { right_gravity = true })
		return { kind = "range", buf = buf, start_mark = start_mark, end_mark = end_mark }
	end

	local cursor = opts.cursor or vim.api.nvim_win_get_cursor(0)
	local row = cursor[1] - 1
	local col = cursor[2]
	local mark = vim.api.nvim_buf_set_extmark(buf, namespace, row, col, { right_gravity = true })
	return { kind = "buffer", buf = buf, mark = mark }
end

local function mark_position(target, id)
	local position = vim.api.nvim_buf_get_extmark_by_id(target.buf, namespace, id, {})
	if not position or #position < 2 then
		return nil
	end

	-- Extmarks may legally settle one row past the current end of a buffer when the
	-- line containing them is deleted while transcription is in flight. set_text()
	-- does not accept that boundary, so map it to the current end-of-buffer position.
	local line_count = vim.api.nvim_buf_line_count(target.buf)
	if line_count < 1 then
		return nil
	end
	local past_end = position[1] >= line_count
	local row = math.max(0, math.min(position[1], line_count - 1))
	local line = vim.api.nvim_buf_get_lines(target.buf, row, row + 1, false)[1] or ""
	local col = past_end and #line or math.max(0, math.min(position[2], #line))
	return { row, col }
end

local function set_text(target_value, start_position, end_position, replacement)
	local ok, err = pcall(
		vim.api.nvim_buf_set_text,
		target_value.buf,
		start_position[1],
		start_position[2],
		end_position[1],
		end_position[2],
		replacement
	)
	if not ok then
		return nil, make_error("failed to update destination buffer: " .. tostring(err))
	end
	return true
end

local function truncate_preceding(text, max_chars)
	if max_chars <= 0 or text == "" then
		return ""
	end
	local count = vim.str_utfindex(text)
	if count <= max_chars then
		return text
	end
	local byte = vim.str_byteindex(text, count - max_chars)
	return text:sub(byte + 1)
end

function M.context_before(target, max_chars)
	max_chars = max_chars or 0
	if not target or not target.buf or not vim.api.nvim_buf_is_valid(target.buf) then
		return nil, make_error("destination buffer no longer exists")
	end
	local position
	if target.kind == "buffer" then
		position = mark_position(target, target.mark)
	elseif target.kind == "range" then
		position = mark_position(target, target.start_mark)
	elseif target.kind == "terminal" then
		local line_count = vim.api.nvim_buf_line_count(target.buf)
		local line = vim.api.nvim_buf_get_lines(target.buf, line_count - 1, line_count, false)[1] or ""
		position = { line_count - 1, #line }
	end
	if not position then
		return nil, make_error("destination position no longer exists")
	end
	if max_chars <= 0 then
		return ""
	end
	local first_row = math.max(0, position[1] - math.max(100, max_chars))
	local parts = vim.api.nvim_buf_get_text(target.buf, first_row, 0, position[1], position[2], {})
	return truncate_preceding(table.concat(parts, "\n"), max_chars)
end

function M.deliver(target, text)
	if target.kind == "terminal" then
		if not vim.api.nvim_buf_is_valid(target.buf) or vim.bo[target.buf].buftype ~= "terminal" then
			return nil, make_error("terminal destination no longer exists")
		end
		local ok, err = pcall(vim.api.nvim_chan_send, target.channel, text)
		if not ok then
			return nil, make_error("failed to send transcription to terminal: " .. tostring(err))
		end
		return true
	end

	if not vim.api.nvim_buf_is_valid(target.buf) then
		return nil, make_error("destination buffer no longer exists")
	end
	if not vim.bo[target.buf].modifiable then
		return nil, make_error("destination buffer is no longer modifiable")
	end
	local replacement = vim.split(text, "\n", { plain = true })

	if target.kind == "buffer" then
		local position = mark_position(target, target.mark)
		if not position then
			return nil, make_error("destination position no longer exists")
		end
		local ok, err = set_text(target, position, position, replacement)
		if not ok then
			return nil, err
		end
		M.cleanup(target)
		return true
	end

	if target.kind == "range" then
		local start_position = mark_position(target, target.start_mark)
		local end_position = mark_position(target, target.end_mark)
		if not start_position or not end_position then
			return nil, make_error("destination range no longer exists")
		end
		if start_position[1] > end_position[1]
			or (start_position[1] == end_position[1] and start_position[2] > end_position[2])
		then
			return nil, make_error("destination range became invalid while transcription was in flight")
		end
		local ok, err = set_text(target, start_position, end_position, replacement)
		if not ok then
			return nil, err
		end
		M.cleanup(target)
		return true
	end

	return nil, make_error("unknown destination kind " .. tostring(target.kind))
end

function M.cleanup(target)
	if not target or not target.buf or not vim.api.nvim_buf_is_valid(target.buf) then
		return
	end
	for _, key in ipairs({ "mark", "start_mark", "end_mark" }) do
		if target[key] then
			pcall(vim.api.nvim_buf_del_extmark, target.buf, namespace, target[key])
		end
	end
end

return M
