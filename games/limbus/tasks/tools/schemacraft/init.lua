local mod = require("shared.schemacraft.schemacraft")
local runner = require("shared.runtime.neo_task_runner")

return runner.make({
    module = mod,
    entry = function()
        local inst = mod.new(function(msg)
            if type(Auto) == "table" and type(Auto.log) == "function" then
                Auto.log("info", "[schemacraft] " .. tostring(msg))
            end
        end)
        inst:run()
        return true
    end,
})
