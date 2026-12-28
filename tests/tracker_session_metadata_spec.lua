-- luacheck: ignore 122

local sent = {}
local metadata = nil

package.preload['blast.socket'] = function()
  return {
    send_activity = function(payload)
      sent[#sent + 1] = payload
    end,
  }
end

package.preload['blast.utils'] = function()
  return {
    get_project_info = function(filepath)
      if metadata then
        return metadata.project, metadata.remote, metadata.private, metadata.branch
      end
      if filepath:match '/private/' then
        return 'demo-project', 'git@github.com:taigrr/demo.git', true, 'main'
      end
      return 'demo-project', 'git@github.com:taigrr/demo.git', false, 'main'
    end,
    clear_project_cache = function() end,
    get_git_root = function()
      return '/tmp'
    end,
  }
end

package.preload['blast'] = function()
  return {
    is_stopped = function()
      return false
    end,
  }
end

local tracker = require 'blast.tracker'

local original_time = os.time
local original_api = {
  nvim_get_current_buf = vim.api.nvim_get_current_buf,
  nvim_buf_get_name = vim.api.nvim_buf_get_name,
  nvim_buf_line_count = vim.api.nvim_buf_line_count,
  nvim_buf_get_lines = vim.api.nvim_buf_get_lines,
  nvim_buf_is_valid = vim.api.nvim_buf_is_valid,
  nvim_create_augroup = vim.api.nvim_create_augroup,
  nvim_create_autocmd = vim.api.nvim_create_autocmd,
}
local original_bo = vim.bo
local original_schedule = vim.schedule
local original_defer_fn = vim.defer_fn
local original_notify = vim.notify

local now = 100
local current_buf = 1
local buffers = {
  [1] = {
    name = '/tmp/public/one.lua',
    lines = { 'hello world' },
    filetype = 'lua',
    buftype = '',
  },
  [2] = {
    name = '/tmp/private/two.lua',
    lines = { 'secret work' },
    filetype = 'lua',
    buftype = '',
  },
}

os.time = function()
  return now
end

vim.api.nvim_get_current_buf = function()
  return current_buf
end

vim.api.nvim_buf_get_name = function(bufnr)
  return buffers[bufnr].name
end

vim.api.nvim_buf_line_count = function(bufnr)
  return #buffers[bufnr].lines
end

vim.api.nvim_buf_get_lines = function(bufnr)
  return buffers[bufnr].lines
end

vim.api.nvim_buf_is_valid = function(bufnr)
  return buffers[bufnr] ~= nil
end

vim.bo = setmetatable({}, {
  __index = function(_, bufnr)
    return {
      filetype = buffers[bufnr].filetype,
      buftype = buffers[bufnr].buftype,
    }
  end,
})

vim.schedule = function(callback)
  callback()
end

vim.api.nvim_create_augroup = function()
  return 1
end

vim.api.nvim_create_autocmd = function() end

vim.notify = function() end
vim.defer_fn = function(callback)
  callback()
end

local function assert_eq(actual, expected, message)
  if actual ~= expected then
    error(string.format('%s\nexpected: %s\nactual: %s', message, vim.inspect(expected), vim.inspect(actual)))
  end
end

local ok, err = pcall(function()
  tracker.setup {
    idle_timeout = 120,
    debounce_ms = 1000,
    debug = false,
  }

  tracker.on_buffer_activity()

  now = now + 12
  current_buf = 2
  tracker.on_buffer_activity()

  assert_eq(#sent, 1, 'changing only session privacy should flush the public session')
  assert_eq(sent[1].project, 'demo-project', 'public session should keep the configured project name')
  assert_eq(sent[1].filename, 'public/one.lua', 'public session should include the relative filename')

  now = now + 12
  tracker.end_session()

  assert_eq(#sent, 2, 'ending the private session should send a second activity')
  assert_eq(sent[2].project, 'private', 'private session should redact the project name')
  assert_eq(sent[2].git_remote, 'private', 'private session should redact the git remote')
  assert_eq(sent[2].git_branch, 'private', 'private session should redact the git branch')
  assert_eq(sent[2].filename, nil, 'private session should not include the filename')

  local baseline = {
    project = 'demo-project',
    remote = 'git@github.com:taigrr/demo.git',
    private = false,
    branch = 'main',
  }
  local cases = {
    { field = 'project', value = 'renamed-project' },
    { field = 'remote', value = 'git@github.com:taigrr/other.git' },
    { field = 'remote' },
    { field = 'branch', value = 'feature' },
    { field = 'branch' },
    { field = 'private', value = true },
  }

  current_buf = 1
  for _, case in ipairs(cases) do
    -- Exercise both directions, including metadata disappearing and reappearing.
    for _, reverse in ipairs { false, true } do
      local changed = vim.deepcopy(baseline)
      changed[case.field] = case.value
      metadata = reverse and changed or vim.deepcopy(baseline)
      tracker.on_buffer_activity()
      local old_session = tracker.get_session()
      local before = #sent
      now = now + 12
      metadata = reverse and vim.deepcopy(baseline) or changed
      tracker.on_buffer_activity()

      assert_eq(#sent, before + 1, case.field .. ' transition should flush exactly one old activity')
      assert_eq(tracker.get_session() == old_session, false, case.field .. ' transition should replace the session')
      assert_eq(sent[#sent].project, old_session.private and 'private' or old_session.project, 'old project boundary')
      assert_eq(
        sent[#sent].git_remote,
        old_session.private and 'private' or old_session.git_remote,
        'old remote boundary'
      )
      assert_eq(
        sent[#sent].git_branch,
        old_session.private and 'private' or old_session.git_branch,
        'old branch boundary'
      )
      assert_eq(sent[#sent].filename, not old_session.private and 'public/one.lua' or nil, 'old filename privacy')

      local session = tracker.get_session()
      assert_eq(session.project, metadata.project, 'new project metadata')
      assert_eq(session.git_remote, metadata.remote, 'new remote metadata')
      assert_eq(session.git_branch, metadata.branch, 'new branch metadata')
      assert_eq(session.private, metadata.private, 'new privacy metadata')
      now = now + 12
      tracker.end_session()
      assert_eq(#sent, before + 2, 'new session should independently report its activity')
      assert_eq(sent[#sent].project, metadata.private and 'private' or metadata.project, 'new project privacy')
      assert_eq(sent[#sent].git_remote, metadata.private and 'private' or metadata.remote, 'new remote privacy')
      assert_eq(sent[#sent].git_branch, metadata.private and 'private' or metadata.branch, 'new branch privacy')
      assert_eq(sent[#sent].filename, not metadata.private and 'public/one.lua' or nil, 'new filename privacy')
    end
  end

  metadata = vim.deepcopy(baseline)
  tracker.on_buffer_activity()
  local session = tracker.get_session()
  local before = #sent
  now = now + 12
  tracker.on_buffer_activity()
  assert_eq(tracker.get_session(), session, 'unchanged metadata should retain the session')
  assert_eq(#sent, before, 'unchanged metadata should not flush')
  metadata.private = nil
  tracker.on_buffer_activity()
  assert_eq(tracker.get_session(), session, 'omitted privacy should match explicit false')
  tracker.end_session()
end)

os.time = original_time
vim.api.nvim_get_current_buf = original_api.nvim_get_current_buf
vim.api.nvim_buf_get_name = original_api.nvim_buf_get_name
vim.api.nvim_buf_line_count = original_api.nvim_buf_line_count
vim.api.nvim_buf_get_lines = original_api.nvim_buf_get_lines
vim.api.nvim_buf_is_valid = original_api.nvim_buf_is_valid
vim.bo = original_bo
vim.schedule = original_schedule
vim.defer_fn = original_defer_fn
vim.notify = original_notify
vim.api.nvim_create_augroup = original_api.nvim_create_augroup
vim.api.nvim_create_autocmd = original_api.nvim_create_autocmd

if not ok then
  error(err)
end
