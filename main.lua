local M = {}

local PLUGIN_NAME = "macos-trash"
local HOME_DIR = os.getenv("HOME") or ""
local DANGER_WARNING = "This action cannot be undone."

local STATE_KEY = {
  CONFIG = "config",
  READY = "ready",
}

local LIST_LINE = "^(%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d) (.+)$"
local LINE_BREAK = "[^\n]+"
local ACTIONS = {}
local MENU_ITEMS = {
  { on = "o", desc = "Open Trash", action = "open" },
  { on = "r", desc = "Restore from Trash", action = "restore" },
  { on = "d", desc = "Delete from Trash", action = "delete" },
  { on = "e", desc = "Empty Trash", action = "empty" },
  { on = "D", desc = "Empty by Days", action = "emptyDays" },
}

local set_state = ya.sync(function(state, key, value)
  state[key] = value
end)

local get_state = ya.sync(function(state, key)
  return state[key]
end)

local get_cwd = ya.sync(function()
  return tostring(cx.active.current.cwd)
end)

local get_selected_files = ya.sync(function()
  local tab, paths = cx.active, {}
  for _, url in pairs(tab.selected) do
    paths[#paths + 1] = tostring(url)
  end
  if #paths == 0 and tab.current.hovered then paths[1] = tostring(tab.current.hovered.url) end
  return paths
end)

local function manager_emit(name, args)
  local emit = ya.emit or ya.mgr_emit or ya.manager_emit
  emit(name, args)
end

local function clear_selection()
  manager_emit("select_all", { state = false })
end

local function fmt(message, ...)
  local ok, content = pcall(string.format, message, ...)
  content = ok and content or message
  return tostring(content):gsub("[\r\n]+", " "):gsub("%s+$", "")
end

local function notify(level, message, ...)
  local content = fmt(message, ...)
  if level == "error" then ya.err(content) end
  ya.notify({
    title = PLUGIN_NAME,
    content = content,
    level = level,
    timeout = level == "info" and 3 or 8,
  })
end

local function basename(path)
  return path:match("([^/]+)$") or path
end

local function starts_with(value, prefix)
  return type(value) == "string" and type(prefix) == "string" and value:sub(1, #prefix) == prefix
end

local function trim_trailing_newlines(value)
  return (value or ""):gsub("[\r\n]+$", "")
end

local function expand_home(path)
  if type(path) ~= "string" or path == "" then return nil end
  if path == "~" then return HOME_DIR end
  if path:sub(1, 2) == "~/" then return HOME_DIR .. path:sub(2) end
  return path
end

local function normalize_dir(path)
  path = expand_home(path)
  if type(path) ~= "string" or path == "" then return nil end
  if path:sub(-1) ~= "/" then path = path .. "/" end
  return path
end

local function join_path(dir, name)
  if dir:sub(-1) == "/" then return dir .. name end
  return dir .. "/" .. name
end

local function format_bytes(bytes)
  if not bytes or bytes < 0 then return "unknown size" end
  if bytes < 1024 then return string.format("%d B", bytes) end

  local units = { "KB", "MB", "GB", "TB" }
  local size = bytes / 1024
  local unit = 1

  while size >= 1024 and unit < #units do
    size = size / 1024
    unit = unit + 1
  end

  if size >= 100 then
    return string.format("%.0f %s", size, units[unit])
  elseif size >= 10 then
    return string.format("%.1f %s", size, units[unit])
  else
    return string.format("%.2f %s", size, units[unit])
  end
end

local function run_command(command, args, input)
  local cmd = Command(command)
  for _, arg in ipairs(args or {}) do
    cmd:arg(arg)
  end

  cmd:stdout(Command.PIPED):stderr(Command.PIPED)
  cmd:stdin(input and Command.PIPED or Command.INHERIT)

  local child, spawn_err = cmd:spawn()
  if not child then return nil, tostring(spawn_err or "failed to start command") end

  if input then
    local ok, write_err = child:write_all(input)
    if not ok then return nil, tostring(write_err or "failed to write stdin") end

    local flushed, flush_err = child:flush()
    if not flushed then return nil, tostring(flush_err or "failed to flush stdin") end
  end

  local output, wait_err = child:wait_with_output()
  if not output then return nil, tostring(wait_err or "failed to read command output") end

  if output.status and not output.status.success then
    local stderr = trim_trailing_newlines(output.stderr)
    local stdout = trim_trailing_newlines(output.stdout)
    return nil, stderr ~= "" and stderr or stdout ~= "" and stdout or ("command failed: " .. command)
  end

  return output, nil
end

local function default_trash_dir()
  if HOME_DIR == "" then return nil end
  return normalize_dir(HOME_DIR .. "/.Trash")
end

local function merge_config(user_config)
  local trash_dir = type(user_config) == "table" and user_config.trash_dir or nil
  return { trash_dir = normalize_dir(trash_dir or default_trash_dir()) }
end

local function configured_trash_dir(config)
  return config and config.trash_dir or nil
end

local function run_trash_command(config, subcommand, args, input)
  local trash_args = { subcommand }

  if config and config.trash_dir then
    trash_args[#trash_args + 1] = "--trash-dir"
    trash_args[#trash_args + 1] = config.trash_dir
  end

  for _, arg in ipairs(args or {}) do
    trash_args[#trash_args + 1] = arg
  end

  return run_command("trash", trash_args, input)
end

local function path_exists_as_dir(path)
  local cha = fs.cha(Url(path))
  return cha and cha.is_dir or false
end

local function ensure_trash_dir(config)
  local root = configured_trash_dir(config)
  if not root then
    notify("error", "Trash directory is not configured")
    return false
  end

  if not path_exists_as_dir(root) then
    notify("error", "Trash directory not found: %s", root)
    return false
  end

  return true
end

local function text_body(lines)
  local rendered = {}
  for _, line in ipairs(lines) do
    rendered[#rendered + 1] = ui.Line(line)
  end
  return ui.Text(rendered):align(ui.Align.LEFT):wrap(ui.Wrap.YES)
end

local function prompt(title, default_value)
  local value, event = ya.input({
    title = title,
    value = default_value or "",
    pos = { "center", y = 3, w = 60 },
  })
  if event ~= 1 then return nil end
  return value
end

local function confirm(title, lines, pos)
  local body = lines and text_body(lines) or nil
  local data = {
    title = ui.Line(title),
    pos = pos or { "center", w = 78, h = 24, x = 0, y = 0 },
    body = body,
    content = body,
  }
  return ya.confirm(data)
end

local function choose(title, items)
  local keys = "1234567890abcdefghijklmnopqrstuvwxyz"
  local candidates = {}
  for i, item in ipairs(items) do
    if i > #keys then break end
    candidates[#candidates + 1] = { on = keys:sub(i, i), desc = item }
  end
  return ya.which({ title = title, cands = candidates })
end

local function resolve_realpath(path)
  local output, err = run_command("realpath", { path })
  if err then return path end

  local resolved = trim_trailing_newlines(output.stdout)
  return resolved ~= "" and resolved or path
end

local function is_trash_path(path, config)
  local normalized = normalize_dir(path)
  if not normalized then return false end

  local root = normalize_dir(configured_trash_dir(config))
  return starts_with(normalized, root)
end

local function open_trash(config)
  if not ensure_trash_dir(config) then return end
  manager_emit("cd", { Url(configured_trash_dir(config)) })
end

local function ensure_inside_trash(config)
  local current = get_cwd()
  if is_trash_path(current, config) or is_trash_path(resolve_realpath(current), config) then return true end

  local open_now = confirm("Not in Trash Directory", {
    "This action only works inside the trash view.",
    "Open the trash now?",
  }, { "center", w = 68, h = 10, x = 0, y = 0 })

  if open_now then
    open_trash(config)
    notify("info", "Trash opened. Run the command again.")
  else
    notify("info", "Operation cancelled")
  end

  return false
end

local function ensure_trash_view(config)
  return ensure_trash_dir(config) and ensure_inside_trash(config)
end

local function parse_deleted_time(timestamp)
  local year, month, day, hour, min, sec = timestamp:match("(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)")
  if not year then return nil end

  return os.time({
    year = tonumber(year),
    month = tonumber(month),
    day = tonumber(day),
    hour = tonumber(hour),
    min = tonumber(min),
    sec = tonumber(sec),
  })
end

local function list_trash_entries(config)
  local output, err = run_trash_command(config, "list", {})
  if err then return nil, err end

  local entries = {}
  local seen_names = {}

  for line in (output.stdout or ""):gmatch(LINE_BREAK) do
    local deleted_at, original_path = line:match(LIST_LINE)
    if deleted_at and original_path then
      local original_name = basename(original_path)
      local seen = seen_names[original_name] or 0
      seen_names[original_name] = seen + 1

      local stored_name = original_name
      if seen > 0 then stored_name = string.format("%s_%d", original_name, seen) end

      entries[#entries + 1] = {
        deleted_at = deleted_at,
        deleted_time = parse_deleted_time(deleted_at),
        original_name = original_name,
        original_path = original_path,
        restore_index = #entries,
        stored_name = stored_name,
      }
    end
  end

  return entries, nil
end

local function enrich_entry_sizes(config, entries)
  local base_dir = configured_trash_dir(config)
  if not base_dir then return end

  for _, entry in ipairs(entries) do
    local cha = fs.cha(Url(join_path(base_dir, entry.stored_name)))
    entry.bytes = cha and cha.len or nil
    entry.size = format_bytes(entry.bytes)
  end
end

local function total_trash_size(config)
  local base_dir = configured_trash_dir(config)
  if not base_dir then return "unknown size" end

  local output, err = run_command("du", { "-sh", base_dir })
  if err or not output or output.stdout == "" then return "unknown size" end

  return output.stdout:match("^(%S+)") or "unknown size"
end

local function load_trash_entries(config, with_sizes)
  local entries, err = list_trash_entries(config)
  if err then
    notify("error", "Failed to read trash contents: %s", err)
    return nil
  end

  if with_sizes then enrich_entry_sizes(config, entries) end
  return entries
end

local function selected_entries(config, operation_name)
  local selected = get_selected_files()
  if #selected == 0 then
    notify("warn", "No files selected for %s", operation_name)
    return nil
  end

  local entries = load_trash_entries(config, true)
  if not entries then return nil end

  local by_stored_name = {}
  for _, entry in ipairs(entries) do
    by_stored_name[entry.stored_name] = entry
  end

  local resolved = {}
  for _, path in ipairs(selected) do
    local name = basename(path)
    local entry = by_stored_name[name]
    if entry then
      resolved[#resolved + 1] = entry
    else
      notify("warn", "Could not match trash entry for %s", name)
    end
  end

  if #resolved == 0 then
    notify("warn", "No matching trash entries found for the current selection")
    return nil
  end

  return resolved
end

local function entry_label(entry, options)
  local label = entry.stored_name

  if options and options.show_original_path then
    label = string.format("%s -> %s", label, entry.original_path)
  end

  label = string.format("%s (%s)", label, entry.size or "unknown size")

  if options and options.show_deleted_at then
    label = string.format("%s - deleted: %s", label, entry.deleted_at)
  end

  if entry.needs_overwrite then label = label .. " [overwrite]" end
  return label
end

local function confirm_entries(title, entries, options)
  local lines = {}
  for _, entry in ipairs(entries) do
    lines[#lines + 1] = "  " .. entry_label(entry, options)
  end

  if options and options.warning then
    lines[#lines + 1] = ""
    lines[#lines + 1] = options.warning
  end

  return confirm(title, lines, options and options.pos or nil)
end

local function confirm_or_cancel(title, entries, cancel_message, options)
  if confirm_entries(title, entries, options) then return true end
  notify("info", cancel_message)
  return false
end

local function process_entries(entries, run_one, error_message)
  local success_count = 0
  local failed_count = 0

  for _, entry in ipairs(entries) do
    local err = run_one(entry)
    if err then
      failed_count = failed_count + 1
      notify("error", error_message, entry.stored_name, err)
    else
      success_count = success_count + 1
    end
  end

  if success_count > 0 then clear_selection() end
  return success_count, failed_count
end

local function split_restore_conflicts(entries)
  local safe = {}
  local conflicts = {}

  for _, entry in ipairs(entries) do
    if fs.cha(Url(entry.original_path)) then
      conflicts[#conflicts + 1] = entry
    else
      safe[#safe + 1] = entry
    end
  end

  return safe, conflicts
end

local function choose_restore_plan(entries)
  local safe, conflicts = split_restore_conflicts(entries)
  if #conflicts == 0 then return entries, false end

  local choices = { "Cancel restore" }
  if #safe > 0 then choices[#choices + 1] = string.format("Skip %d conflict(s) and restore the rest", #conflicts) end
  choices[#choices + 1] = string.format("Overwrite %d conflicting item(s)", #conflicts)

  local choice = choose("Restore Conflicts", choices)
  if not choice or choice == 1 then return nil, false end

  if #safe > 0 and choice == 2 then
    notify("info", "Skipping %d conflicting item(s)", #conflicts)
    return safe, false
  end

  local conflict_lines = {
    "Existing paths that will be overwritten:",
    "",
  }
  for _, entry in ipairs(conflicts) do
    conflict_lines[#conflict_lines + 1] = "  " .. entry.original_path
  end
  conflict_lines[#conflict_lines + 1] = ""
  conflict_lines[#conflict_lines + 1] = "This cannot be undone."

  if not confirm("Confirm Overwrite", conflict_lines, { "center", w = 80, h = 20, x = 0, y = 0 }) then
    return nil, false
  end

  local conflicted = {}
  for _, entry in ipairs(conflicts) do
    conflicted[entry.original_path] = true
  end
  for _, entry in ipairs(entries) do
    entry.needs_overwrite = conflicted[entry.original_path] or nil
  end

  return entries, true
end

local function report_result(success_count, failed_count, success_message, partial_message, failure_message)
  if success_count > 0 and failed_count == 0 then
    notify("info", success_message, success_count)
  elseif success_count > 0 then
    notify("warn", partial_message, success_count, failed_count)
  else
    notify("error", failure_message)
  end
end

local function cmd_empty_trash(config)
  if not ensure_trash_dir(config) then return end

  local entries = load_trash_entries(config, true)
  if not entries then return end
  if #entries == 0 then
    notify("info", "Trash is already empty")
    return
  end

  local size = total_trash_size(config)

  if not confirm_or_cancel(string.format("Empty trash (%d item(s))?", #entries), entries, "Empty trash cancelled", {
    warning = DANGER_WARNING,
  }) then
    return
  end

  local _, empty_err = run_trash_command(config, "empty", {}, "y\n")
  if empty_err then
    notify("error", "Failed to empty trash: %s", empty_err)
    return
  end

  notify("info", "Trash emptied (%d item(s), %s freed)", #entries, size)
end

local function cmd_empty_trash_by_days(config)
  if not ensure_trash_dir(config) then return end

  local raw_days = prompt("Delete trash items older than (days)", "30")
  if not raw_days then
    notify("info", "Empty trash by days cancelled")
    return
  end

  local days = tonumber(raw_days)
  if not days or days <= 0 or math.floor(days) ~= days then
    notify("error", "Invalid input: please enter a positive integer")
    return
  end

  local entries = load_trash_entries(config, false)
  if not entries then return end

  local cutoff = os.time() - (days * 24 * 60 * 60)
  local old_entries = {}
  for _, entry in ipairs(entries) do
    if entry.deleted_time and entry.deleted_time < cutoff then
      old_entries[#old_entries + 1] = entry
    end
  end

  if #old_entries == 0 then
    notify("info", "No items found that are older than %d days", days)
    return
  end

  enrich_entry_sizes(config, old_entries)

  if not confirm_or_cancel(
    string.format("Delete %d item(s) older than %d days?", #old_entries, days),
    old_entries,
    "Empty trash by days cancelled",
    {
      show_deleted_at = true,
      warning = DANGER_WARNING,
    }
  ) then
    return
  end

  local _, empty_err = run_trash_command(config, "empty", { tostring(days) }, "y\n")
  if empty_err then
    notify("error", "Failed to empty trash by days: %s", empty_err)
    return
  end

  notify("info", "Removed %d item(s) older than %d days", #old_entries, days)
end

local function cmd_delete_selection(config)
  if not ensure_trash_view(config) then return end

  local entries = selected_entries(config, "deletion")
  if not entries then return end

  if not confirm_or_cancel(string.format("Permanently delete %d file(s)?", #entries), entries, "Delete cancelled", {
    warning = DANGER_WARNING,
  }) then
    return
  end

  local success_count, failed_count = process_entries(entries, function(entry)
    local _, err = run_trash_command(config, "rm", { entry.original_path })
    return err
  end, "Failed to delete %s: %s")

  report_result(
    success_count,
    failed_count,
    "Permanently deleted %d file(s)",
    "Deleted %d file(s), failed %d",
    "Failed to delete any files"
  )
end

local function cmd_restore_selection(config)
  if not ensure_trash_view(config) then return end

  local entries = selected_entries(config, "restoration")
  if not entries then return end

  local plan, overwrite = choose_restore_plan(entries)
  if not plan then return end

  if not confirm_or_cancel(string.format("Restore %d file(s)?", #plan), plan, "Restore cancelled", {
    show_original_path = true,
  }) then
    return
  end

  table.sort(plan, function(a, b)
    return (a.restore_index or -1) > (b.restore_index or -1)
  end)

  local success_count, failed_count = process_entries(plan, function(entry)
    local args = {}
    if overwrite then args[#args + 1] = "--overwrite" end

    local restore_input = string.format("%d\n", entry.restore_index or 0)
    local _, err = run_trash_command(config, "restore", args, restore_input)
    return err
  end, "Failed to restore %s: %s")

  report_result(
    success_count,
    failed_count,
    "Restored %d file(s)",
    "Restored %d file(s), failed %d",
    "Failed to restore any files"
  )
end

local function cmd_show_menu(config)
  local choice = ya.which({ title = "macOS Trash Menu", cands = MENU_ITEMS })
  local item = choice and MENU_ITEMS[choice]
  if item then ACTIONS[item.action](config) end
end

local function check_dependencies()
  local _, err = run_command("trash", { "--version" })
  if err then
    notify("error", "trash not found. Is it installed and in PATH? PATH=%s", os.getenv("PATH") or "(unset)")
    return false
  end
  return true
end

local function init()
  if get_state(STATE_KEY.READY) then return true end
  if not check_dependencies() then return false end
  set_state(STATE_KEY.READY, true)
  return true
end

local function get_config()
  local config = get_state(STATE_KEY.CONFIG)
  if config then return config end

  config = merge_config()
  set_state(STATE_KEY.CONFIG, config)
  return config
end

function M:setup(config)
  set_state(STATE_KEY.CONFIG, merge_config(config))
end

ACTIONS.menu = cmd_show_menu
ACTIONS.open = open_trash
ACTIONS.restore = cmd_restore_selection
ACTIONS.delete = cmd_delete_selection
ACTIONS.empty = cmd_empty_trash
ACTIONS.emptyDays = cmd_empty_trash_by_days

function M:entry(job)
  if not init() then return end

  local action = job.args[1] or "menu"
  local handler = ACTIONS[action]
  if not handler then
    notify("error", "Unknown action '%s'. Valid actions: menu, open, restore, delete, empty, emptyDays", tostring(action))
    return
  end

  handler(get_config())
end

return M
