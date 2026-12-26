-- task_hooks.lua: optional external notification callbacks for headless task runs.

local util = require("shared.runtime.limbus_util")

local M = {}

local function make_task_hooks(fields)
    local hooks = {}
    if type(fields) == "table" then
        for k, v in pairs(fields) do
            hooks[k] = v
        end
    end
    return hooks
end

M.make_task_hooks = make_task_hooks
M.TaskHooks = {
    new = make_task_hooks,
}

local _default_task_hooks = make_task_hooks(nil)

local function get_task_hooks()
    return _default_task_hooks
end

local function set_task_hooks(hooks)
    if hooks ~= nil then
        _default_task_hooks = hooks
    else
        _default_task_hooks = make_task_hooks(nil)
    end
    return _default_task_hooks
end

M.get_task_hooks = get_task_hooks
M.set_task_hooks = set_task_hooks

util.register("shared.runtime.task_hooks", M)
return M
