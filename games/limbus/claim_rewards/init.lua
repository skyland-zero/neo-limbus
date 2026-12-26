local back_init_menu = require("back_init_menu")
local get_prize = require("get_prize")
local runner = require("neo_task_runner")

local function build_args(opts)
    if type(opts) ~= "table" then opts = {} end
    local claim_missions = opts.claim_missions ~= false and opts.claim_missions ~= "false"
    local claim_rewards = opts.claim_rewards ~= false and opts.claim_rewards ~= "false"
    local claim_mail = opts.claim_mail ~= false and opts.claim_mail ~= "false"
    return { claim_missions, claim_rewards, claim_mail }
end

return runner.make({
    module = get_prize,
    entry = function(claim_missions, claim_rewards, claim_mail)
        if not (claim_missions or claim_rewards or claim_mail) then
            return true
        end
        back_init_menu.back_init_menu()
        if claim_missions or claim_rewards then
            if not get_prize.get_pass_prize({ __py_kw = true, claim_missions = claim_missions, claim_rewards = claim_rewards }) then
                return false
            end
            back_init_menu.back_init_menu()
        end
        if claim_mail then
            get_prize.get_mail_prize()
            back_init_menu.back_init_menu()
        end
        return true
    end,
    build_args = build_args,
})
