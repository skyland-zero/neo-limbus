local mod = require("shared.event.event_exchange")
local runner = require("shared.runtime.neo_task_runner")

local function to_bool(v, default)
    if v == nil then return default end
    return v == true or v == "true" or v == "True" or v == "1" or v == 1
end

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    return {
        {
            priority_mode = opts.priority_mode or "practical",
            reserve_for_welfare = to_bool(opts.reserve_for_welfare, true),
            skip_cosmetics = to_bool(opts.skip_cosmetics, true),
            reserve_currency = tonumber(opts.reserve_currency) or 0,
            max_scroll_pages = tonumber(opts.max_scroll_pages) or 3,
            dry_run = to_bool(opts.dry_run, false),
        },
    }
end

return runner.make({
    module = mod,
    entry = function(runner_opts)
        local inst = mod.new(runner_opts)
        return inst:run()
    end,
    build_args = build_args,
})
