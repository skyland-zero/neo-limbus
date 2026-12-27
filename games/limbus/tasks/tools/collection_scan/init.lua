local mod = require("shared.collection.scan")
local runner = require("shared.runtime.neo_task_runner")

local function build_args(opts)
    local scope = "both"
    if type(opts) == "table" and opts.scope ~= nil then
        scope = tostring(opts.scope)
    end
    return { scope }
end

return runner.make({
    module = mod,
    entry = function(scope)
        return mod.run(scope)
    end,
    build_args = build_args,
})
