--[[
* Turns Ashita's controller events into button presses that can be used in binds.
*
* Buttons get codes above the keyboard's: Xbox (XInput) buttons start at 1000 and all other controllers'
* (DirectInput) start at 2000. The sticks are left alone, since they move the character and camera.
--]]

local controller = {};

local XBOX, DIRECT = 1000, 2000;
local UP, RIGHT, DOWN, LEFT = DIRECT + 200, DIRECT + 201, DIRECT + 202, DIRECT + 203;

local XBOX_NAMES = {
    [0] = 'D-pad Up', [1] = 'D-pad Down', [2] = 'D-pad Left', [3] = 'D-pad Right', [4] = 'Start', [5] = 'Back',
    [6] = 'L3', [7] = 'R3', [8] = 'LB', [9] = 'RB', [12] = 'A', [13] = 'B', [14] = 'X', [15] = 'Y',
    [16] = 'LT', [17] = 'RT',
};
local DPAD_NAMES = { [UP] = 'D-pad Up', [RIGHT] = 'D-pad Right', [DOWN] = 'D-pad Down', [LEFT] = 'D-pad Left' };

-- DirectInput reports the D-pad as an angle, in hundredths of a degree.
local DPAD = {
    [0] = { UP }, [4500] = { UP, RIGHT }, [9000] = { RIGHT }, [13500] = { RIGHT, DOWN },
    [18000] = { DOWN }, [22500] = { DOWN, LEFT }, [27000] = { LEFT }, [31500] = { LEFT, UP },
};
local DPAD_ID, FIRST_BUTTON, BUTTON_COUNT = 32, 48, 128;

-- How far a trigger must be pulled to count, out of 255.
local TRIGGER_THRESHOLD = 30;

controller.held = {};
local blocked = {};

function controller.name(code)
    if (code >= DIRECT) then
        return DPAD_NAMES[code] or ('Button %d'):format(code - DIRECT + 1);
    end
    return XBOX_NAMES[code - XBOX] or ('Button %d'):format(code - XBOX);
end

---Older Ashita versions number the triggers from 32 instead of 16.
local function xbox_states(button, value)
    local first = ashita.interface_version ~= nil and 16 or 32;
    if (button == first or button == first + 1) then
        return { [XBOX + 16 + button - first] = value > TRIGGER_THRESHOLD };
    elseif (button < 16 and XBOX_NAMES[button] ~= nil) then
        return { [XBOX + button] = value ~= 0 };
    end
    return {};
end

local function direct_states(button, value)
    if (button == DPAD_ID) then
        local states = { [UP] = false, [RIGHT] = false, [DOWN] = false, [LEFT] = false };
        for _, code in ipairs(DPAD[value] or {}) do
            states[code] = true;
        end
        return states;
    elseif (button >= FIRST_BUTTON and button < FIRST_BUTTON + BUTTON_COUNT) then
        return { [DIRECT + button - FIRST_BUTTON] = value ~= 0 };
    end
    return {};
end

---Handles an event. Calls `on_change(code, down)` for each button that changed; if it returns true for a
---press, the game does not see that button until it is released.
function controller.handle(e, is_xbox, on_change)
    local states = is_xbox and xbox_states(e.button, e.state) or direct_states(e.button, e.state);
    for code, down in pairs(states) do
        local block = blocked[code];
        if (down ~= (controller.held[code] == true)) then
            controller.held[code] = down or nil;
            local wants_block = on_change(code, down);
            if (down) then
                block = wants_block;
                blocked[code] = wants_block or nil;
            else
                blocked[code] = nil;
            end
        end
        if (block) then
            e.blocked = true;
        end
    end
end

return controller;
