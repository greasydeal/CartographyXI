--[[
* Key binds made of one or more keys held together, such as Ctrl + M.
*
* A bind is a list of Windows virtual key codes, or of controller button codes from controller.lua. An empty list means it is not set.
--]]

local bit = require 'bit';
local controller = require 'controller';

local keybinds = {};

keybinds.MAX_KEYS = 4;

local SHIFT, CTRL, ALT, ESCAPE = 0x10, 0x11, 0x12, 0x1B;
local MODIFIERS = { CTRL, ALT, SHIFT };

-- Left and right versions count as the same key.
local SAME_KEY = {
    [0xA0] = SHIFT, [0xA1] = SHIFT, [0xA2] = CTRL, [0xA3] = CTRL, [0xA4] = ALT, [0xA5] = ALT,
};

local NAMES = {
    [0x08] = 'Backspace', [0x09] = 'Tab', [0x0D] = 'Enter', [SHIFT] = 'Shift', [CTRL] = 'Ctrl', [ALT] = 'Alt',
    [0x13] = 'Pause', [0x14] = 'Caps Lock', [0x20] = 'Space', [0x21] = 'Page Up', [0x22] = 'Page Down',
    [0x23] = 'End', [0x24] = 'Home', [0x25] = 'Left', [0x26] = 'Up', [0x27] = 'Right', [0x28] = 'Down',
    [0x2C] = 'Print Screen', [0x2D] = 'Insert', [0x2E] = 'Delete', [0x5B] = 'Left Win', [0x5C] = 'Right Win',
    [0x6A] = 'Num *', [0x6B] = 'Num +', [0x6D] = 'Num -', [0x6E] = 'Num .', [0x6F] = 'Num /',
    [0x90] = 'Num Lock', [0x91] = 'Scroll Lock', [0xBA] = ';', [0xBB] = '=', [0xBC] = ',', [0xBD] = '-',
    [0xBE] = '.', [0xBF] = '/', [0xC0] = '`', [0xDB] = '[', [0xDC] = '\\', [0xDD] = ']', [0xDE] = '\'',
};

local function contains(keys, key)
    for _, k in ipairs(keys) do
        if (k == key) then
            return true;
        end
    end
    return false;
end

local function key_name(key)
    if (key >= 1000) then
        return controller.name(key);
    elseif (NAMES[key] ~= nil) then
        return NAMES[key];
    elseif ((key >= 0x30 and key <= 0x39) or (key >= 0x41 and key <= 0x5A)) then
        return string.char(key);
    elseif (key >= 0x60 and key <= 0x69) then
        return ('Num %d'):format(key - 0x60);
    elseif (key >= 0x70 and key <= 0x87) then
        return ('F%d'):format(key - 0x6F);
    end
    return ('Key %d'):format(key);
end

-- The game reads keys through DirectInput, which numbers them differently: these are its codes for each key.
local DIK = {
    [0x08] = { 0x0E }, [0x09] = { 0x0F }, [0x0D] = { 0x1C, 0x9C }, [SHIFT] = { 0x2A, 0x36 }, [CTRL] = { 0x1D, 0x9D },
    [ALT] = { 0x38, 0xB8 }, [0x13] = { 0xC5 }, [0x14] = { 0x3A }, [ESCAPE] = { 0x01 }, [0x20] = { 0x39 },
    [0x21] = { 0xC9 }, [0x22] = { 0xD1 }, [0x23] = { 0xCF }, [0x24] = { 0xC7 }, [0x25] = { 0xCB }, [0x26] = { 0xC8 },
    [0x27] = { 0xCD }, [0x28] = { 0xD0 }, [0x2C] = { 0xB7 }, [0x2D] = { 0xD2 }, [0x2E] = { 0xD3 }, [0x5B] = { 0xDB },
    [0x5C] = { 0xDC }, [0x6A] = { 0x37 }, [0x6B] = { 0x4E }, [0x6D] = { 0x4A }, [0x6E] = { 0x53 }, [0x6F] = { 0xB5 },
    [0x90] = { 0x45 }, [0x91] = { 0x46 }, [0xBA] = { 0x27 }, [0xBB] = { 0x0D }, [0xBC] = { 0x33 }, [0xBD] = { 0x0C },
    [0xBE] = { 0x34 }, [0xBF] = { 0x35 }, [0xC0] = { 0x29 }, [0xDB] = { 0x1A }, [0xDC] = { 0x2B }, [0xDD] = { 0x1B },
    [0xDE] = { 0x28 },
};
-- Runs of keys: the first virtual key code, then the DirectInput code of each key from there on.
local RUNS = {
    { 0x30, { 0x0B, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A } }, -- 0 to 9
    { 0x41, { 0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32, -- A to M
        0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D, 0x15, 0x2C } }, -- N to Z
    { 0x60, { 0x52, 0x4F, 0x50, 0x51, 0x4B, 0x4C, 0x4D, 0x47, 0x48, 0x49 } }, -- Num 0 to Num 9
    { 0x70, { 0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58, 0x64, 0x65, 0x66 } }, -- F1 to F15
};
for _, run in ipairs(RUNS) do
    for i, code in ipairs(run[2]) do
        DIK[run[1] + i - 1] = { code };
    end
end

local FROM_DIK = {};
for key, codes in pairs(DIK) do
    for _, code in ipairs(codes) do
        FROM_DIK[code] = key;
    end
end

---Returns the DirectInput codes of a key. Keys with a left and a right version have two.
function keybinds.dik(key)
    return DIK[key] or {};
end

---Returns the key with a DirectInput code, or nil.
function keybinds.from_dik(code)
    return FROM_DIK[code];
end

---Returns a bind as text, with Ctrl, Alt and Shift first.
function keybinds.describe(keys)
    local names = {};
    for _, k in ipairs(MODIFIERS) do
        if (contains(keys, k)) then
            table.insert(names, key_name(k));
        end
    end
    for _, k in ipairs(keys) do
        if (not contains(MODIFIERS, k)) then
            table.insert(names, key_name(k));
        end
    end
    return #names > 0 and table.concat(names, ' + ') or 'Not set';
end

---Reads a Windows keyboard message. Returns the key, whether it went down, and whether it is a held-key repeat.
function keybinds.read_event(wparam, lparam)
    local down = bit.band(lparam, 0x80000000) == 0;
    local held = bit.band(lparam, 0x40000000) ~= 0;
    return SAME_KEY[wparam] or wparam, down, down and held;
end

local function matches(keys, key, is_down)
    if (not contains(keys, key)) then
        return false;
    end
    for _, k in ipairs(keys) do
        if (k ~= key and not is_down(k)) then
            return false;
        end
    end
    -- Ctrl + M must not also set off a bind for plain M.
    for _, k in ipairs(MODIFIERS) do
        if (k ~= key and not contains(keys, k) and is_down(k)) then
            return false;
        end
    end
    return true;
end

---Returns the name of the controller bind whose buttons are exactly the ones held, or nil. Being exact keeps
---a bind on one button from going off when that button is used with a trigger for a macro.
function keybinds.find_held(binds, held)
    local keys = {};
    for code in pairs(held) do
        table.insert(keys, code);
    end
    for name, bind in pairs(binds) do
        if (#bind > 0 and keybinds.same(bind, keys)) then
            return name;
        end
    end
    return nil;
end

---Returns the name of the bind that a key press completes, or nil. The bind with the most keys wins.
function keybinds.find(binds, key, is_down)
    local best = nil;
    for name, keys in pairs(binds) do
        if (matches(keys, key, is_down) and (best == nil or #keys > #binds[best])) then
            best = name;
        end
    end
    return best;
end

---Returns whether a key that is down has to be kept from the game: it completes one of the binds, and isn't just
---the Ctrl, Alt or Shift of it, which the game has already seen by then.
function keybinds.claims(binds, key, is_down)
    local name = keybinds.find(binds, key, is_down);
    if (name == nil) then
        return false;
    elseif (not contains(MODIFIERS, key)) then
        return true;
    end
    for _, k in ipairs(binds[name]) do
        if (not contains(MODIFIERS, k)) then
            return false;
        end
    end
    return true;
end

function keybinds.is_cancel(key)
    return key == ESCAPE;
end

---Feeds a key event to a recording: a list that collects keys until one of them is released.
---Returns 'done' or 'cancel' when finished, else nil.
function keybinds.record(keys, key, down)
    if (down) then
        if (key == ESCAPE) then
            return 'cancel';
        end
        if (#keys < keybinds.MAX_KEYS and not contains(keys, key)) then
            table.insert(keys, key);
        end
    elseif (contains(keys, key)) then
        return 'done';
    end
    return nil;
end

---Converts a bind to text for saving, such as '17,77'. Text can be saved as empty; the settings library
---would refill an empty list from its default, so a cleared bind would come back.
function keybinds.to_text(keys)
    return table.concat(keys, ',');
end

function keybinds.from_text(text)
    local keys = {};
    for k in text:gmatch('%d+') do
        table.insert(keys, tonumber(k));
    end
    return keys;
end

---Returns whether two binds use the same keys, in any order.
function keybinds.same(a, b)
    if (#a ~= #b) then
        return false;
    end
    for _, k in ipairs(a) do
        if (not contains(b, k)) then
            return false;
        end
    end
    return true;
end

return keybinds;
