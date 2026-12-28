local utils = require 'blast.utils'
local root = vim.fn.tempname()
vim.fn.mkdir(root .. '/project/src', 'p')
vim.fn.mkdir(root .. '/project/.git', 'p')
local config_path = root .. '/project/.blast.toml'
local filepath = root .. '/project/src/main.lua'
local original_exec = utils.exec
local remote = 'https://example.invalid/first.git'
local branch = 'first'
utils.exec = function(command)
  if command:find('remote get-url', 1, true) then
    return remote
  end
  return branch
end

local function check(expected_name, expected_private)
  local project, _, private = utils.get_project_info(filepath)
  assert(project == expected_name, 'project name should reflect current config')
  assert(private == expected_private, 'privacy should reflect current config')
end

local ok, err = pcall(function()
  utils.clear_project_cache()
  check('project', false)
  local _, initial_remote, _, initial_branch = utils.get_project_info(filepath)
  assert(initial_remote == remote and initial_branch == branch, 'initial Git metadata should be returned')
  remote = 'https://example.invalid/second.git'
  branch = 'second'
  local _, updated_remote, _, updated_branch = utils.get_project_info(filepath)
  assert(updated_remote == remote and updated_branch == branch, 'Git metadata should refresh after cache warmup')
  vim.fn.writefile({ 'name = "first"', 'private = true' }, config_path)
  check('first', true)
  vim.fn.writefile({ 'name = "second"', 'private = false' }, config_path)
  check('second', false)
  vim.fn.delete(config_path)
  check('project', false)
  -- Config outside the Git root must never affect this project.
  vim.fn.writefile({ 'name = "parent"', 'private = true' }, root .. '/.blast.toml')
  check('project', false)
end)

utils.exec = original_exec
utils.clear_project_cache()
vim.fn.delete(root, 'rf')
assert(ok, err)
