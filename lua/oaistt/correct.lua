--- oaistt.nvim manual correction
--
-- Purpose: expose correction as Ex commands, an operator, and a visual mapping.
-- Strategy: normalize selections to guarded extmark ranges, capture bounded preceding
-- context, run one asynchronous manual correction, and replace only unchanged text.
--
-- Author: thias <github.attic@typedef.net>, OpenAI Codex (gpt-5.6-sol)
-- License: MIT
-- Version: 0.2
-- Date: 2026-07-27
-- Last verified with Neovim: 0.11.7, 0.12.4

local config = require("oaistt.config")
local correction = require("oaistt.correction")
local ui = require("oaistt.ui")

local M = {}
local namespace = vim.api.nvim_create_namespace("oaistt_corrections")
local active
local pending_operator_opts
local next_id = 0
local owned_alias
local owned_mappings = {}
local COMMAND_DESC = "Correct text with oaistt.nvim"
local CANCEL_DESC = "Cancel active manual oaistt correction"
local ALIAS_DESC = "Correct text with oaistt.nvim (alias)"
local NORMAL_MAP_DESC = "Correct text with oaistt.nvim operator"
local VISUAL_MAP_DESC = "Correct visual selection with oaistt.nvim"

local function make_error(kind, message, details)
	return vim.tbl_extend("force", { kind = kind, message = message }, details or {})
end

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

local function notify_error(err)
	ui.notify(error_message(err), vim.log.levels.ERROR)
end

local function char_end_col(line, col)
	if col >= #line then
		return #line
	end
	local byte = line:byte(col + 1)
	local width = byte < 0x80 and 1 or byte < 0xE0 and 2 or byte < 0xF0 and 3 or 4
	return math.min(#line, col + width)
end

local function ordered(a, b)
	if a[1] < b[1] or (a[1] == b[1] and a[2] <= b[2]) then
		return a, b
	end
	return b, a
end

local function normalize_range(buf, start_position, end_position, selection_type)
	if not vim.api.nvim_buf_is_valid(buf) then
		return nil, make_error("target", "correction buffer is invalid")
	end
	local line_count = vim.api.nvim_buf_line_count(buf)
	if line_count < 1 then
		return nil, make_error("target", "correction buffer is empty")
	end
	local start_pos, end_pos = ordered(start_position, end_position)
	start_pos = { math.max(0, math.min(start_pos[1], line_count - 1)), math.max(0, start_pos[2]) }
	end_pos = { math.max(0, math.min(end_pos[1], line_count - 1)), math.max(0, end_pos[2]) }

	if selection_type == "line" or selection_type == "block" then
		start_pos[2] = 0
		local line = vim.api.nvim_buf_get_lines(buf, end_pos[1], end_pos[1] + 1, false)[1] or ""
		end_pos[2] = #line
		selection_type = "line"
	else
		local start_line = vim.api.nvim_buf_get_lines(buf, start_pos[1], start_pos[1] + 1, false)[1] or ""
		local end_line = vim.api.nvim_buf_get_lines(buf, end_pos[1], end_pos[1] + 1, false)[1] or ""
		start_pos[2] = math.min(start_pos[2], #start_line)
		end_pos[2] = char_end_col(end_line, math.min(end_pos[2], #end_line))
		selection_type = "char"
	end
	return {
		buf = buf,
		selection_type = selection_type,
		start_position = start_pos,
		end_position = end_pos,
	}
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

local function preceding_context(buf, position, max_chars)
	if max_chars <= 0 then
		return ""
	end
	local first_row = math.max(0, position[1] - math.max(100, max_chars))
	local parts = vim.api.nvim_buf_get_text(buf, first_row, 0, position[1], position[2], {})
	return truncate_preceding(table.concat(parts, "\n"), max_chars)
end

local function extmark_position(operation, id)
	if not vim.api.nvim_buf_is_valid(operation.buf) then
		return nil
	end
	local position = vim.api.nvim_buf_get_extmark_by_id(operation.buf, namespace, id, {})
	if not position or #position < 2 then
		return nil
	end
	return { position[1], position[2] }
end

local function cleanup(operation)
	if not operation or not operation.buf or not vim.api.nvim_buf_is_valid(operation.buf) then
		return
	end
	for _, id in ipairs({ operation.start_mark, operation.end_mark }) do
		if id then
			pcall(vim.api.nvim_buf_del_extmark, operation.buf, namespace, id)
		end
	end
end

local function finish(operation, err, message)
	if operation.finished then
		return
	end
	operation.finished = true
	cleanup(operation)
	if active and active.id == operation.id then
		active = nil
	end
	if err then
		ui.finish(operation, error_message(err), vim.log.levels.ERROR)
	elseif operation.cancelled then
		ui.finish(operation, "Correction cancelled", vim.log.levels.INFO)
	else
		ui.finish(operation, message or "Correction applied", vim.log.levels.INFO)
	end
end

local function apply_result(operation, corrected)
	if not vim.api.nvim_buf_is_valid(operation.buf) then
		return nil, make_error("target", "correction buffer no longer exists")
	end
	if not vim.bo[operation.buf].modifiable then
		return nil, make_error("target", "correction buffer is no longer modifiable")
	end
	local start_position = extmark_position(operation, operation.start_mark)
	local end_position = extmark_position(operation, operation.end_mark)
	if not start_position or not end_position then
		return nil, make_error("target", "correction range no longer exists")
	end
	if start_position[1] > end_position[1]
		or (start_position[1] == end_position[1] and start_position[2] > end_position[2])
	then
		return nil, make_error("target", "correction range became invalid")
	end
	local read_ok, current_lines = pcall(
		vim.api.nvim_buf_get_text,
		operation.buf,
		start_position[1],
		start_position[2],
		end_position[1],
		end_position[2],
		{}
	)
	if not read_ok then
		return nil, make_error(
			"changed",
			"selected text changed while correction was in flight; original text was left untouched"
		)
	end
	local current = table.concat(current_lines, "\n")
	if current ~= operation.original then
		return nil, make_error(
			"changed",
			"selected text changed while correction was in flight; original text was left untouched"
		)
	end
	local ok, replace_err = pcall(
		vim.api.nvim_buf_set_text,
		operation.buf,
		start_position[1],
		start_position[2],
		end_position[1],
		end_position[2],
		vim.split(corrected, "\n", { plain = true })
	)
	if not ok then
		return nil, make_error("target", "failed to replace corrected text: " .. tostring(replace_err))
	end
	return true
end

function M.correct_range(range, opts)
	opts = opts or {}
	if active then
		local err = make_error("busy", "a manual correction is already active")
		notify_error(err)
		return nil, err
	end
	if not config.get().correction.enabled then
		local err = make_error("config", "correction is disabled; set correction.enabled = true")
		notify_error(err)
		return nil, err
	end
	if not range or not vim.api.nvim_buf_is_valid(range.buf) then
		local err = make_error("target", "correction buffer is invalid")
		notify_error(err)
		return nil, err
	end
	if not vim.bo[range.buf].modifiable then
		local err = make_error("target", "correction buffer is not modifiable")
		notify_error(err)
		return nil, err
	end
	local original = table.concat(
		vim.api.nvim_buf_get_text(
			range.buf,
			range.start_position[1],
			range.start_position[2],
			range.end_position[1],
			range.end_position[2],
			{}
		),
		"\n"
	)
	if original == "" then
		local err = make_error("correction_input", "selected text is empty")
		notify_error(err)
		return nil, err
	end

	next_id = next_id + 1
	local operation = {
		id = next_id,
		buf = range.buf,
		selection_type = range.selection_type,
		original = original,
		context = preceding_context(range.buf, range.start_position, config.get().correction.context.max_chars),
		start_mark = vim.api.nvim_buf_set_extmark(range.buf, namespace, range.start_position[1], range.start_position[2], {
			right_gravity = false,
		}),
		end_mark = vim.api.nvim_buf_set_extmark(range.buf, namespace, range.end_position[1], range.end_position[2], {
			right_gravity = true,
		}),
	}
	active = operation
	ui.begin(operation, ("Correcting with %s…"):format(opts.correction_model or config.get().correction.default_model))
	operation.request = correction.correct(original, operation.context, opts, function(err, corrected)
		if not active or active.id ~= operation.id or operation.finished then
			return
		end
		if err then
			finish(operation, err)
			return
		end
		local ok, apply_err = apply_result(operation, corrected)
		if not ok then
			finish(operation, apply_err)
			return
		end
		finish(operation, nil, "Correction applied")
	end)
	return operation.id
end

function M.correct_lines(buf, line1, line2, opts)
	buf = buf or vim.api.nvim_get_current_buf()
	local line_count = vim.api.nvim_buf_line_count(buf)
	local start_row = math.max(0, math.min((line1 or 1) - 1, line_count - 1))
	local end_row = math.max(start_row, math.min((line2 or line1 or 1) - 1, line_count - 1))
	local end_line = vim.api.nvim_buf_get_lines(buf, end_row, end_row + 1, false)[1] or ""
	return M.correct_range({
		buf = buf,
		selection_type = "line",
		start_position = { start_row, 0 },
		end_position = { end_row, #end_line },
	}, opts)
end

function M.operatorfunc(selection_type)
	local opts = pending_operator_opts or {}
	pending_operator_opts = nil
	local buf = vim.api.nvim_get_current_buf()
	local start_mark = vim.api.nvim_buf_get_mark(buf, "[")
	local end_mark = vim.api.nvim_buf_get_mark(buf, "]")
	local kind = selection_type == "line" and "line" or selection_type == "block" and "block" or "char"
	local range, err = normalize_range(
		buf,
		{ start_mark[1] - 1, start_mark[2] },
		{ end_mark[1] - 1, end_mark[2] },
		kind
	)
	if not range then
		notify_error(err)
		return
	end
	M.correct_range(range, opts)
end

function M.operator_start(opts)
	pending_operator_opts = opts or {}
	vim.go.operatorfunc = "v:lua.oaistt_correct_operatorfunc"
	return "g@"
end

function M.visual(opts)
	local buf = vim.api.nvim_get_current_buf()
	local mode = vim.fn.mode(1):sub(1, 1)
	local anchor = vim.fn.getpos("v")
	local cursor = vim.fn.getpos(".")
	local kind = mode == "V" and "line" or mode == "\22" and "block" or "char"
	local range, err = normalize_range(
		buf,
		{ anchor[2] - 1, anchor[3] - 1 },
		{ cursor[2] - 1, cursor[3] - 1 },
		kind
	)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
	if not range then
		notify_error(err)
		return
	end
	M.correct_range(range, opts or {})
end

function M.cancel()
	if not active then
		return nil, make_error("state", "no manual correction is active")
	end
	local operation = active
	operation.cancelled = true
	if operation.request then
		pcall(operation.request.kill, operation.request, 15)
	end
	finish(operation)
	return true
end

function M.status()
	if not active then
		return { phase = "idle" }
	end
	return { phase = "correcting", id = active.id, buf = active.buf }
end

local function complete_models(arg_lead)
	return vim.tbl_filter(function(name)
		return vim.startswith(name, arg_lead)
	end, config.correction_model_names())
end

local function command_callback(params)
	M.correct_lines(vim.api.nvim_get_current_buf(), params.line1, params.line2, {
		correction_model = params.fargs[1],
	})
end

local function command_owned(name, description)
	local commands = vim.api.nvim_get_commands({ builtin = false })
	return commands[name] and commands[name].definition == description
end

local function remove_owned_alias()
	if owned_alias and command_owned(owned_alias, ALIAS_DESC) then
		pcall(vim.api.nvim_del_user_command, owned_alias)
	end
	owned_alias = nil
end

local function mapping_owned(mode, lhs, description)
	local mapping = vim.fn.maparg(lhs, mode, false, true)
	return type(mapping) == "table" and mapping.desc == description
end

local function remove_owned_mappings()
	for mode, item in pairs(owned_mappings) do
		if mapping_owned(mode, item.lhs, item.desc) then
			pcall(vim.keymap.del, mode, item.lhs)
		end
	end
	owned_mappings = {}
end

function M.setup()
	_G.oaistt_correct_operatorfunc = function(selection_type)
		require("oaistt.correct").operatorfunc(selection_type)
	end

	pcall(vim.api.nvim_del_user_command, "OaisttCorrect")
	pcall(vim.api.nvim_del_user_command, "OaisttCorrectCancel")
	remove_owned_alias()
	remove_owned_mappings()

	vim.api.nvim_create_user_command("OaisttCorrect", command_callback, {
		nargs = "?",
		range = true,
		complete = complete_models,
		desc = COMMAND_DESC,
	})
	vim.api.nvim_create_user_command("OaisttCorrectCancel", function()
		local ok, err = M.cancel()
		if not ok and err.kind ~= "state" then
			notify_error(err)
		end
	end, { desc = CANCEL_DESC })

	local correction_config = config.get().correction
	if not correction_config.enabled then
		return
	end
	local alias = correction_config.command_alias
	if alias ~= false and vim.fn.exists(":" .. alias) == 0 then
		vim.api.nvim_create_user_command(alias, command_callback, {
			nargs = "?",
			range = true,
			complete = complete_models,
			desc = ALIAS_DESC,
		})
		owned_alias = alias
	end

	local lhs = correction_config.mapping
	if lhs == false then
		return
	end
	if vim.fn.maparg(lhs, "n") == "" then
		vim.keymap.set("n", lhs, M.operator_start, { expr = true, desc = NORMAL_MAP_DESC })
		owned_mappings.n = { lhs = lhs, desc = NORMAL_MAP_DESC }
	end
	if vim.fn.maparg(lhs, "x") == "" then
		vim.keymap.set("x", lhs, M.visual, { desc = VISUAL_MAP_DESC })
		owned_mappings.x = { lhs = lhs, desc = VISUAL_MAP_DESC }
	end
end

function M.integration_status()
	local correction_config = config.get().correction
	local alias = correction_config.command_alias
	local mapping = correction_config.mapping
	local alias_state
	if alias == false then
		alias_state = "disabled"
	elseif vim.fn.exists(":" .. alias) == 0 then
		alias_state = "available"
	elseif command_owned(alias, ALIAS_DESC) then
		alias_state = "owned"
	else
		alias_state = "collision"
	end
	local result = {
		enabled = correction_config.enabled,
		alias = alias_state,
		mapping = {},
	}
	for _, mode in ipairs({ "n", "x" }) do
		if mapping == false then
			result.mapping[mode] = "disabled"
		elseif vim.fn.maparg(mapping, mode) == "" then
			result.mapping[mode] = "available"
		else
			local desc = mode == "n" and NORMAL_MAP_DESC or VISUAL_MAP_DESC
			result.mapping[mode] = mapping_owned(mode, mapping, desc) and "owned" or "collision"
		end
	end
	return result
end

return M
