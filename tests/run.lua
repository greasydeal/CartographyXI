-- Runs the addon outside the game, with stand-ins for Ashita, ImGui and Direct3D.
-- Usage, from the repository root: luajit tests/run.lua
package.path = './cartographyxi/?.lua;' .. package.path;
local ffi = require 'ffi';
local bit = require 'bit';

local function near(a, b, what)
    assert(math.abs(a - b) < 1e-6, ('%s: expected %s, got %s'):format(what or 'value', b, a));
end
local function le(n, size)
    local t = {};
    for i = 1, size do t[i] = string.char(n % 256); n = math.floor(n / 256); end
    return table.concat(t);
end

-- Fake Direct3D -----------------------------------------------------------------------------------
ffi.cdef[[ enum { S_OK = 0, D3DPOOL_MANAGED = 1, D3DFMT_A8R8G8B8 = 21, D3DFMT_DXT3 = 0x33545844 }; ]];
local alive, fake_textures = 0, {};
local real_cast = ffi.cast;
package.preload['d3d8'] = function ()
    return { get_device = function ()
        return { CreateTexture = function (_, w, h, _, _, format)
            alive = alive + 1;
            local t = { w = w, h = h, format = format, pitch = w * 4 + 16, addr = 1000 + #fake_textures };
            t.bits = ffi.new('uint8_t[?]', t.pitch * h);
            function t:LockRect() return 0, { pBits = self.bits, Pitch = self.pitch }; end
            function t:UnlockRect() end
            function t:Release() assert(not self.freed, 'released twice'); self.freed = true; alive = alive - 1; end
            table.insert(fake_textures, t);
            return 0, t;
        end };
    end };
end
-- The addon casts textures and functions to native types; translate the fakes instead.
local floor_now, floor_args = 0, nil;
local files, current_dat, overlay, opened, closed;
local ui;
local pressed = {};
package.loaded['ffi'] = setmetatable({ C = setmetatable({
    GetKeyState = function (k) return pressed[k] and -32768 or 0; end,
    -- Like XIPivot: swaps the file only when the path looks the way the game writes it.
    CreateFileA = function (path)
        opened = path;
        if (not path:find('//ROM/17/42.DAT', 1, true)) then return nil; end
        return { data = overlay or files[current_dat] };
    end,
    GetFileSize = function (f) return #f.data; end,
    ReadFile = function (f, buffer, size, count) ffi.copy(buffer, f.data, size); count[0] = size; return 1; end,
    CloseHandle = function () closed = (closed or 0) + 1; end,
}, { __index = ffi.C }) }, { __index = ffi });
ffi.cast = function (ct, v)
    if (type(v) == 'table') then return v.addr; end
    if (ct == 'void*' and v == -1) then return false; end
    if (ct == 'cxi_get_floor_f') then
        return function (_, x, height, y) floor_args = { x, height, y }; return x == 77 and 99 or floor_now; end;
    end
    return real_cast(ct, v);
end
local real_cdef = ffi.cdef;
ffi.cdef = function (s) return real_cdef((s:gsub('__%w+call', ''))); end

-- Fake game memory --------------------------------------------------------------------------------
local bytes, TABLE = {}, 0x5000;
local function poke(addr, s) for i = 1, #s do bytes[addr + i - 1] = s:byte(i); end end
local function peek(addr, n) local v = 0; for i = n - 1, 0, -1 do v = v * 256 + (bytes[addr + i] or 0); end return v; end
poke(0x101C, le(TABLE, 4)); poke(0x300E, le(0x4000, 4)); poke(0x4000, le(0x9999, 4));
local function entry(i, zone, floor, flags, scale, dat, ox, oy)
    poke(TABLE + i * 14, le(zone, 2) .. le(floor, 1) .. '\0' .. le(flags, 1) .. le(scale % 256, 1) .. '\0\0'
        .. le(dat, 2) .. le(ox % 65536, 2) .. le(oy % 65536, 2));
end
entry(0, 100, 0, 0, 4, 1, -256, -256);
entry(1, 101, 1, 1, -8, 2, 10, -20);
entry(2, 101, 2, 2, 4, 3, 0, 0);
entry(3, 101, 2, 2, 9, 7, 0, 0); -- Duplicate: the first one wins.
entry(4, 101, 3, 1, -8, 2, 10, -20); -- Another floor on the same map as floor 1.
local signatures = { ['8A0D'] = 0x1000, ['8B54'] = 0x2000, ['8B74'] = 0x3000 };

-- Fake DAT files, laid out like the game's: a 44-byte image header at 0x41, then the palette or pixels --------
local function header(w, h, bits, kind)
    return ('\0'):rep(0x41) .. le(40, 4) .. le(w, 4) .. le(h, 4) .. le(1, 2) .. le(bits, 2) .. ('\0'):rep(20) .. le(32, 4) .. le(kind, 4);
end
local palette = { '\0\0\0\0', '\10\20\30\128' };
for i = 3, 256 do palette[i] = '\0\0\0\0'; end
files = {
    [5313] = header(2, 2, 8, 0x0A) .. table.concat(palette) .. '\1\0\0\0',     -- bottom left pixel set
    [53297] = header(8, 4, 0, 0x44585433) .. ('\0'):rep(8) .. ('A'):rep(16) .. ('B'):rep(16),
    [54298] = header(2, 2, 24, 0x0A) .. '\1\2\3',                              -- cut short
};
-- The game's own file, at a path that ends like a real one.
local folder = os.tmpname(); os.remove(folder);
os.execute('mkdir -p ' .. folder .. '/ROM/17');
local tmp = folder .. '/ROM/17/42.DAT';

-- Fake Ashita -------------------------------------------------------------------------------------
local me = { zone = 100, x = 0, y = 0, z = 5, yaw = 0, zoning = 0 };
local members = {}; -- By party slot: 1 to 5 are the party, 6 to 17 the alliance.
local sent = {}; -- Packets the addon has sent.
local events, saves, clock, printed = {}, 0, 0, {};
os.clock = function () return clock; end
print = function (s) table.insert(printed, s); end
addon = {};
T = function (t) return t; end
string.args = function (s) local r = {}; for w in s:gmatch('%S+') do table.insert(r, w); end return r; end
GetPlayerEntity = function () return {}; end
ashita = {
    interface_version = 4.3,
    events = { register = function (name, _, f) events[name] = f; end },
    fs = {
        exists = function (p) local f = io.open(p, 'r'); if (f) then f:close(); end return f ~= nil; end,
        create_dir = function (p) os.execute('mkdir -p ' .. p); end,
    },
    memory = {
        find = function (_, _, sig, offset) local a = signatures[sig:sub(1, 4)]; return a and a + offset or 0; end,
        read_uint8 = function (a) return peek(a, 1); end,
        read_uint16 = function (a) return peek(a, 2); end,
        read_uint32 = function (a) return peek(a, 4); end,
    },
};
AshitaCore = {
    GetMemoryManager = function () return {
        GetPlayer = function () return { GetIsZoning = function () return me.zoning; end }; end,
        GetParty = function () return {
            GetMemberZone = function (_, i) return i == 0 and me.zone or members[i].zone or me.zone; end,
            GetMemberTargetIndex = function (_, i) return i + 1; end,
            GetMemberIsActive = function (_, i) return members[i] and 1 or 0; end,
            GetMemberName = function (_, i) return members[i].name; end,
            GetMemberServerId = function (_, i) return 500 + i; end,
        }; end,
        GetEntity = function () return {
            GetRawEntity = function (_, t) return not members[t - 1].gone and {} or nil; end,
            GetServerId = function (_, t) return members[t - 1].id or 500 + t - 1; end,
            GetRenderFlags0 = function (_, t) return members[t - 1].flags or 0x200; end,
            GetLocalPositionX = function (_, t) return (members[t - 1] or me).x; end, GetLocalPositionY = function (_, t) return (members[t - 1] or me).y; end,
            GetLocalPositionZ = function (_, t) return (members[t - 1] or me).z; end, GetLocalPositionYaw = function () return me.yaw; end,
        }; end,
    }; end,
    GetChatManager = function () return { IsInputOpen = function () return ui.chat or 0; end }; end,
    GetPacketManager = function () return { AddOutgoingPacket = function (_, id, data) table.insert(sent, { id = id, data = data }); end }; end,
    GetInstallPath = function () return folder; end,
    GetResourceManager = function () return { GetString = function (_, _, id) return 'Zone ' .. id; end, GetFilePath = function (_, id)
        if (files[id] == nil) then return ''; end
        current_dat = id;
        local f = io.open(tmp, 'wb'); f:write(files[id]); f:close();
        return tmp .. '\0\0\0';
    end }; end,
};
package.preload['common'] = function () return {}; end
package.preload['chat'] = function ()
    return { header = function (s) return { append = function (_, m) return s .. m; end }; end, message = function (s) return s; end };
end
local saved, on_settings, defaults;
package.preload['settings'] = function () return {
    load = function (d)
        -- Like a settings file from before markers existed: the marker table is shared with the defaults.
        defaults, saved = d, {};
        for k, v in pairs(d) do saved[k] = v; end
        return saved;
    end, save = function () saves = saves + 1; end,
    reset = function () local s = {}; for k, v in pairs(defaults) do s[k] = v; end; saved = s; on_settings(s); end,
    register = function (_, _, f) on_settings = f; end,
}; end

-- Fake ImGui --------------------------------------------------------------------------------------
ImGuiCond_FirstUseEver, ImGuiMouseButton_Right, ImGuiInputTextFlags_AllowTabInput = 4, 1, 32;
ImGuiCol_WindowBg, ImGuiCol_Button, ImGuiCol_ButtonHovered, ImGuiCol_ButtonActive = 2, 21, 22, 23;
ImGuiCond_Appearing = 8;
ImGuiMouseButton_Left, ImGuiHoveredFlags_ChildWindows, ImGuiHoveredFlags_AllowWhenBlockedByActiveItem = 0, 1, 128;
ImGuiCond_Always, ImGuiStyleVar_WindowPadding = 1, 2;
ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoScrollWithMouse, ImGuiWindowFlags_NoCollapse = 8, 16, 32;
ImGuiWindowFlags_AlwaysAutoResize = 64;
ui = { win = { 0, 0, 200, 200 }, mouse = { 0, 0 }, wheel = 0 };
local frame;
local depth = 0;
local drawlist = {
    PushClipRect = function () depth = depth + 1; end, PopClipRect = function () depth = depth - 1; end,
    AddImage = function (_, id, a, b, _, _, col)
        for _, t in ipairs(fake_textures) do assert(t.addr ~= id or not t.freed, 'drew a freed texture'); end
        frame.image = { id = id, a = a, b = b, col = col };
        table.insert(frame.images, frame.image);
    end,
    AddText = function (_, at, _, s) frame.labels[s] = at; end,
    AddRectFilled = function (_, a, b, col) table.insert(frame.rects, { a = a, b = b, alpha = bit.rshift(col, 24) }); end,
    AddRect = function () end,
    AddTriangleFilled = function (_, a, b, c, col) frame.arrow, frame.fill = { a, b, c }, col; end,
    AddTriangle = function (_, _, _, _, col, width) frame.line, frame.width = col, width; end,
    AddCircleFilled = function (_, at, r, col) table.insert(frame.circles, { at = at, col = col }); frame.circle, frame.fill = r, col; end,
    AddCircle = function (_, _, _, col, _, width) frame.line, frame.width = col, width; end,
    AddQuadFilled = function (_, a, _, _, _, col) frame.quad, frame.fill = a, col; end,
    AddQuad = function (_, _, _, _, _, col, width) frame.line, frame.width = col, width; end,
};
-- Records which controls share a row.
local function item(name)
    frame.drew = true;
    local rows = frame.rows;
    if (frame.same and #rows > 0) then rows[#rows] = rows[#rows] .. ' ' .. name; else table.insert(rows, name); end
    frame.same = false;
end
local imgui = {
    SetNextWindowPos = function (p, cond, pivot) if (cond == ImGuiCond_FirstUseEver) then return; end if (pivot) then frame.editor_at = { p, pivot }; return; end ui.win[1], ui.win[2] = p[1], p[2]; end,
    SetNextWindowSize = function (s, cond) if (cond == ImGuiCond_FirstUseEver) then return; end ui.win[3], ui.win[4] = s[1], s[2]; end,
    SetNextWindowSizeConstraints = function () end,
    SetNextWindowBgAlpha = function (a) frame.bg = a; end,
    PushStyleVar = function () depth = depth + 1; end, PopStyleVar = function () depth = depth - 1; end,
    Begin = function (name, open)
        depth = depth + 1;
        if (name == 'CartographyXI') then frame.drawn = true; if (ui.close) then open[1] = false; end elseif (name == 'Map marker') then frame.editor = true;
        elseif (name:find('###cartographyxi_menu')) then frame.menu = true;
        elseif (name:find('###cartographyxi_window_')) then
            local title, id = name:match('^(.-)###cartographyxi_window_(.+)$');
            frame.extra[id] = title; if (ui.close_extra == id) then open[1] = false; end
        elseif (name:find('###cartographyxi_notepad')) then frame.notepad = name:match('^(.-)###');
        else frame.settings = true; end
        return true;
    end,
    End = function () depth = depth - 1; end,
    GetWindowPos = function () return ui.win[1], ui.win[2]; end,
    GetWindowSize = function () return ui.win[3], ui.win[4]; end,
    GetStyleColorVec4 = function () return 0.1, 0.1, 0.1, 1; end,
    -- The cursor moves down past the toolbar once any of its controls have been drawn.
    GetCursorScreenPos = function () return ui.win[1], (frame.cursor or ui.win[2]) + (frame.drew and ui.toolbar or 0); end,
    SetCursorScreenPos = function (p) frame.cursor, frame.drew = p[2], false; end,
    GetContentRegionAvail = function () return ui.win[3], ui.win[4]; end,
    InvisibleButton = function (label) frame.last = label; return ui.click == label; end,
    IsItemActive = function () return ui.active; end,
    IsItemHovered = function () if (frame.last == 'Other maps') then return ui.on_button; end return true; end,
    IsWindowHovered = function () return ui.in_menu; end,
    GetMousePos = function () return ui.mouse[1], ui.mouse[2]; end,
    GetIO = function () return { MouseWheel = ui.wheel, WantTextInput = ui.typing or false }; end,
    GetWindowDrawList = function () return drawlist; end,
    TextWrapped = function (s) frame.text = s; end,
    Text = function (s) table.insert(frame.texts, s); end, Separator = function () end,
    SliderFloat = function (label, v) item(label); frame.values[label] = v[1]; if (ui.disabled) then return false; end if (ui.slide == label) then v[1] = 50; return true; end return false; end,
    SliderInt = function (label, v) if (ui.slide == label) then v[1] = 640; return true; end return false; end,
    RadioButton = function (label, on)
        if (label:find('##map')) then item(label:sub(1, -6)); if (on) then frame.source = label:sub(1, -6); end end
        return ui.click == label;
    end,
    SameLine = function (x) frame.at, frame.same = x, true; end,
    GetStyle = function () return { FramePadding = { x = 4 }, ItemSpacing = { x = 8 }, ItemInnerSpacing = { x = 4 } }; end,
    GetFrameHeight = function () return 21; end, SetCursorPosX = function (x) frame.at, frame.wrapped = x, true; end,
    BeginTooltip = function () depth = depth + 1; frame.in_tip = true; end, EndTooltip = function () depth = depth - 1; frame.in_tip = false; end,
    IsMouseClicked = function (b) return (ui.right and b == 1) or (ui.left and b == 0); end, SetKeyboardFocusHere = function () end,
    InputText = function (label, buffer) if (ui.note) then buffer[1] = ui.note; end end,
    InputTextMultiline = function (label, buffer) frame.pad, frame.pad_id = buffer[1], label; if (ui.pad) then buffer[1] = ui.pad; end end,
    TextUnformatted = function (s) if (frame.in_tip) then frame.tip = s; return; end item(s); end,
    BeginDisabled = function (on) depth = depth + 1; frame.disabled, ui.disabled = on, on; end,
    EndDisabled = function () depth = depth - 1; ui.disabled = false; end,
    CollapsingHeader = function (name) table.insert(frame.headers, name); return true; end,
    Selectable = function (label, on) frame.entries[label] = on; return ui.click == label; end,
    SetNextItemOpen = function () end, SetNextWindowFocus = function () frame.focused = true; end,
    AlignTextToFramePadding = function () end,
    CalcTextSize = function (s) return #s * 7, 13; end,
    SetNextItemWidth = function (w) frame.slider = frame.slider or w; end,
    ColorEdit4 = function (label, c) if (ui.slide == label) then c[1], c[2], c[3], c[4] = 1, 0, 0, 1; return true; end return false; end,
    Checkbox = function (label, v)
        item(label);
        if (label == 'Follow me') then frame.follow, frame.follow_x = v[1], frame.at; end
        if (ui.click == label) then v[1] = not v[1]; return true; end return false; end,
    Button = function (label)
        if (ui.disabled) then item(label); return false; end
        if (label == 'Settings') then frame.settings_x = frame.at; elseif (label == 'Notepad') then frame.notepad_x = frame.at; end
        item(label);
        return ui.click == label;
    end,
    col32 = function (a, r, g, b) return bit.bor(bit.lshift(a, 24), bit.lshift(b, 16), bit.lshift(g, 8), r); end,
};
package.preload['imgui'] = function () return imgui; end

local function present(seconds)
    clock = clock + (seconds or 1);
    frame = { texts = {}, rows = {}, circles = {}, labels = {}, rects = {}, values = {}, headers = {}, entries = {}, extra = {}, images = {} };
    events.d3d_present();
    assert(depth == 0, 'unbalanced ImGui calls');
    return frame;
end

-- Tests -------------------------------------------------------------------------------------------
local view = require 'view';
local x, y = view.world_to_map({ scale = 4, offset_x = -256, offset_y = -256 }, 100, 50);
near(x, 336, 'map x'); near(y, 216, 'map y');
local tip = view.arrow(0, 0, math.pi / 2, 10);
near(tip[1], 0, 'arrow x'); near(tip[2], 10, 'heading south points down');

local v, area = view.new(1), { x = 10, y = 20, w = 300, h = 200 };
v.follow = false;
local bx, by = view.screen_to_map(v, area, 200, 150);
view.zoom_at(v, area, 3, 200, 150);
local ax, ay = view.screen_to_map(v, area, 200, 150);
near(ax, bx, 'zoom keeps x under the cursor'); near(ay, by, 'zoom keeps y under the cursor');
view.zoom_at(v, area, 100, 200, 150);
near(v.zoom, view.MAX_ZOOM, 'zoom limit');

-- Following keeps the player centered, unless the whole map is in view.
v = view.new(2);
view.follow(v, area, 200, 300); near(v.x, 200); near(v.y, 300);
view.follow(v, area, 5, 510); near(v.x, 5, 'also near an edge'); near(v.y, 510);
view.fit(v, area); view.follow(v, area, 5, 510);
near(v.x, 256, 'the whole map is centered'); near(v.y, 256); assert(v.follow);

dofile('cartographyxi/cartographyxi.lua');
events.load();
assert(#printed == 0);
me.zoning = 1; events.d3d_present(); assert(#printed == 0, 'not before the character is in the game'); me.zoning = 0;

local f = present();
assert(f.circle == 4 and not f.arrow, 'the default marker is a small circle');
assert(f.image, 'the map is open the first time');
assert(#printed == 1 and printed[1]:find('Press M to show or hide the map.', 1, true));
present(0); assert(#printed == 1, 'said once'); printed = {};
saved.marker.shape, saved.marker.size = 'Arrow', 9;
f = present(0);
near(ui.win[3], 700, 'default width'); near(ui.win[4], 600, 'default height');
ui.win[3], ui.win[4] = 500, 500; f = present();
assert(saved.zoom_mode == 'same' and f.image.id == 1000 and f.rects[2].alpha == 89);
near(f.arrow[1][1], 100 + 250 + 9, 'player is centred, facing east');
near((f.image.b[1] - f.image.a[1]), 512 * 1.5, 'map width on screen');
assert(bit.rshift(f.image.col, 24) == math.floor(0.8 * 255), 'map opacity');
assert(floor_args[2] == 5, 'height goes second to the floor lookup');
local t = fake_textures[1];
assert(t.bits[t.pitch] == 10 and t.bits[t.pitch + 2] == 30 and t.bits[t.pitch + 3] == 255, 'bitmap is flipped the right way up');
assert(t.bits[3] == 255, 'every pixel is solid');

-- Dragging pans and stops following the player.
ui.active, ui.mouse = true, { 300, 300 }; present();
ui.mouse = { 330, 300 };
f = present();
near(f.arrow[1][1], 100 + 250 + 9 + 30, 'drag moves the map');
ui.active = false;
assert(not f.settings);
ui.click = 'Settings'; f = present(); assert(f.settings, 'the button opens the settings window');
ui.click = 'Follow me'; present(); ui.click = nil; f = present();
near(f.arrow[1][1], 359, 'follow again');
ui.slide = '##opacity'; present(); ui.slide = nil;
f = present(); near(saved.map_opacity, 0.5); assert(bit.rshift(f.image.col, 24) == 127);
ui.slide = 'Width'; present(); ui.slide = nil; present(); near(ui.win[3], 640, 'width slider'); near(ui.win[4], 500, 'height is kept');
ui.slide = '##zoom'; present(); ui.slide = nil; near(saved.zoom, view.MAX_ZOOM, 'zoom slider is limited');
for _, n in ipairs({ 1, 3, 5 }) do ui.click = n .. 'x'; present(); near(saved.zoom, n, 'zoom button'); end
ui.click = 'Show whole map'; present(); ui.click = nil; near(saved.zoom, 500 / 512, 'whole map fits');
ui.click = 'Settings'; assert(not present().settings, 'the button closes it again'); ui.click = nil;
saved.zoom, saved.zooms = 1.5, {}; on_settings(saved);
ui.wheel = 1; present(); ui.wheel = 0; near(saved.zoom, 1.5 * 1.15);

-- Settings are written once things settle.
local before = saves; present(3); assert(saves == before + 1); present(3); assert(saves == before + 1);

-- Changing zone and floor swaps the map and frees the old one.
me.zoning = 1; assert(not present().drawn); me.zoning = 0;
me.zone, floor_now = 101, 1; f = present();
t = fake_textures[#fake_textures]; assert(f.image.id == t.addr and alive == 1);
assert(t.bits[8] == 65 and t.bits[24] == 66, 'compressed colors are copied');
assert(t.bits[0] == 255 and t.bits[7] == 255 and t.bits[16] == 255, 'and made solid');
floor_now = 2; f = present(); assert(f.image == nil and not f.text:find('%z') and f.text:find('cut short') and alive == 0);
floor_now = 9; f = present(); assert(f.text:find('no map for this area'));
floor_now = 1; f = present(); assert(f.image ~= nil and alive == 1);

-- Player marker.
local red, black = 0xFF0000FF, 0xFF000000;
local function same(a, b) return bit.tobit(a) == bit.tobit(b); end
assert(same(f.line, black) and f.width == 2, 'outlined by default');
events.command({ command = '/cxi settings' });
ui.slide = 'Fill color'; present(); ui.slide = nil; f = present(); assert(same(f.fill, red), 'fill color');
ui.slide = 'Outline color'; present(); ui.slide = nil; f = present(); assert(same(f.line, red), 'outline color');
ui.click = 'Circle'; present(); f = present(); assert(f.circle == 9 and not f.arrow);
ui.click = 'Square'; present(); f = present(); assert(f.quad);
ui.click = 'Diamond'; present(); f = present(); assert(f.quad);
ui.click = 'Fill'; present(); ui.click = nil; f = present(); assert(f.fill == nil and f.line, 'outline only');
ui.click = 'Outline'; present(); ui.click = nil; f = present(); assert(f.fill == nil and f.line == nil);
ui.slide = 'Marker size'; present(); ui.slide = nil; assert(saved.marker.size == 40, 'size is limited');
assert(defaults.marker.shape == 'Circle' and defaults.marker.fill_color[2] == 0.85, 'defaults are untouched');

-- Key binds.
local CTRL, M, N = 0x11, 0x4D, 0x4E;
local function key_down(k, held)
    local e = { wparam = k, lparam = held and 0x40000001 or 1, blocked = false };
    events.key(e); pressed[k] = true; return e;
end
local function key_up(k) pressed[k] = nil; events.key({ wparam = k, lparam = -1073741823, blocked = false }); end
local function bind(action, ...)
    ui.click = 'Set##keys_' .. action; present(); ui.click = nil;
    for _, k in ipairs({ ... }) do key_down(k); end
    for _, k in ipairs({ ... }) do key_up(k); end
end
local function shows(text)
    for _, t in ipairs(present(0).texts) do if (t == text) then return true; end end
    return false;
end
assert(shows('Show or hide: M') and shows('Zoom in: Not set'), 'M is the default');
assert(shows('Zoom in: .') and shows('Zoom out: /') and defaults.keys.zoom_in == '190' and defaults.keys.zoom_out == '191', 'period and slash zoom');
key_down(M); key_up(M); assert(not present().drawn, 'M hides the map'); key_down(M); key_up(M);
bind('toggle', M, 0xA2); assert(shows('Show or hide: Ctrl + M'), 'recorded in any order, left Ctrl counts as Ctrl');
bind('zoom_in', M); bind('zoom_out', M, N);
assert(shows('Zoom in: M') and shows('Zoom out: M + N'));
key_down(CTRL); assert(key_down(M).blocked); assert(not present().drawn, 'Ctrl + M hides the map');
key_down(M, true); assert(not present().drawn, 'holding does not toggle again');
key_up(M); key_down(M); assert(present().drawn); key_up(M); key_up(CTRL);
local z = saved.zoom;
key_down(M); near(saved.zoom, z * 1.15, 'M zooms in'); key_down(M, true); near(saved.zoom, z * 1.15 ^ 2, 'holding keeps zooming');
key_down(N); near(saved.zoom, z * 1.15, 'M + N zooms out'); key_up(N); key_up(M);
ui.chat = 0x11; assert(not key_down(M).blocked, 'ignored while typing'); key_up(M); ui.chat = 0; near(saved.zoom, z * 1.15);
bind('zoom_out', M); assert(shows('Zoom in: Not set') and shows('Zoom out: M'), 'the same keys move to the new action');
ui.click = 'Set##keys_toggle'; present(); ui.click = nil; key_down(0x1B); key_up(0x1B);
assert(shows('Show or hide: Ctrl + M'), 'Escape keeps the old bind');
ui.click = 'Clear##keys_toggle'; present(); ui.click = nil; assert(shows('Show or hide: Not set'));
assert(saved.keys.toggle == '' and saved.keys.zoom_out == '77' and defaults.keys.toggle == '77', 'a cleared bind stays cleared');

-- The game plays from DirectInput, so bound keys are removed from that too. 50 is M, 29 Ctrl, 49 N.
local state_data = ffi.new('uint8_t[256]');
local function game_sees(...)
    ffi.fill(state_data, 256);
    for _, code in ipairs({ ... }) do state_data[code] = 0x80; end
    events.key_state({ data_raw = state_data, size = 256 });
    local seen = {};
    for i = 0, 255 do if (state_data[i] ~= 0) then table.insert(seen, i); end end
    return table.concat(seen, ',');
end
local function press_data(code, down) local e = { key = code, down = down ~= false, blocked = false }; events.key_data(e); return e.blocked; end
bind('toggle', M); ui.chat = 0;
assert(press_data(50) and not press_data(49), 'the bound key is kept from the game');
assert(game_sees(50, 49) == '49', 'and stays kept while held'); assert(not press_data(50, false));
ui.chat = 0x11; assert(not press_data(50) and game_sees(50) == '50', 'typing still works'); ui.chat = 0; game_sees();
-- With M alone bound, M with Ctrl, Alt or Shift is the game's, even when only DirectInput knows they are held.
game_sees();
for _, mod in ipairs({ 29, 157, 56, 184, 42, 54 }) do
    assert(not press_data(mod) and not press_data(50), 'the combination reaches the game');
    assert(game_sees(mod, 50) == table.concat(mod < 50 and { mod, 50 } or { 50, mod }, ','));
    assert(not key_down(M).blocked and present().drawn, 'and leaves the map alone'); key_up(M);
    press_data(mod, false); press_data(50, false); game_sees();
end
assert(press_data(50), 'M alone is still the addon\'s'); press_data(50, false); game_sees();
bind('toggle', CTRL, M);
assert(game_sees(50) == '50', 'M without Ctrl is the game\'s');
game_sees(); assert(game_sees(29, 50) == '29', 'the combination takes M');
assert(game_sees(50) == '', 'until M is let go, even if Ctrl goes first'); game_sees(); assert(game_sees(50) == '50');
pressed[CTRL] = true; assert(press_data(50) and not press_data(29)); press_data(50, false); pressed[CTRL] = nil;
bind('zoom_out', N); game_sees();
assert(game_sees(49) == '');
game_sees(); events.command({ command = '/cxi' }); assert(game_sees(49) == '49' and not press_data(49), 'zoom keys are the game\'s while the map is hidden');
assert(not key_down(N).blocked); key_up(N); events.command({ command = '/cxi' }); present();
ui.click = 'Set##keys_toggle'; present(); ui.click = nil;
assert(press_data(30) and game_sees(30, 50) == '', 'the game gets nothing while a bind is being set');
key_down(0x1B); key_up(0x1B); game_sees(); assert(game_sees(30) == '30');
ui.click = 'Clear##keys_toggle'; present(); ui.click = nil; ui.click = 'Clear##keys_zoom_out'; present(); ui.click = nil;
bind('zoom_out', M);

-- Controller binds. Xbox: 5 is Back, 15 is Y, 8 is LB, 16 is LT. DirectInput: 32 is the D-pad, 48 is button 1.
local function pad(event, button, value)
    local e = { button = button, state = value, blocked = false };
    events[event](e); return e.blocked;
end
local function x(button, value) return pad('xinput_button', button, value); end
local function d(button, value) return pad('dinput_button', button, value); end
local function record_pad(action) ui.click = 'Set##buttons_' .. action; present(0); ui.click = nil; end
record_pad('toggle');
assert(shows('Show or hide: Hold your buttons, then let go...'));
assert(x(5, 1) and x(15, 1) and x(15, 0) and x(5, 0), 'the game sees nothing while recording');
assert(shows('Show or hide: Y + Back') or shows('Show or hide: Back + Y'));
assert(not x(5, 1) and x(15, 1), 'the press that completes a bind is kept from the game');
assert(not present(0).drawn, 'Back + Y hides the map');
assert(x(15, 1), 'a repeat stays blocked'); assert(not present(0).drawn);
assert(x(15, 0) and not x(5, 0));
x(5, 1); x(15, 1); x(15, 0); x(5, 0); assert(present(0).drawn, 'and shows it again');
assert(not x(15, 1)); assert(present(0).drawn, 'Y alone does nothing'); x(15, 0);

record_pad('zoom_in'); x(16, 200); x(16, 10); assert(shows('Zoom in: LT'), 'triggers work, with some slack');
record_pad('zoom_out'); d(32, 4500); d(32, -1); d(48, 128); d(48, 0);
assert(shows('Zoom out: D-pad Up + D-pad Right') or shows('Zoom out: D-pad Right + D-pad Up'));
record_pad('zoom_out'); d(48, 128); d(48, 0); assert(shows('Zoom out: Button 1'));
assert(not x(18, 30000) and not d(0, 255), 'sticks are ignored');
z = saved.zoom;
x(16, 255); near(saved.zoom, z * 1.15); present(0.3); near(saved.zoom, z * 1.15, 'no repeat straight away');
present(0.6); near(saved.zoom, z * 1.15 ^ (1 + 0.5 * 8), 'holding keeps zooming');
x(16, 0); z = saved.zoom; present(1); near(saved.zoom, z, 'and stops when let go');
x(8, 1); x(16, 255); near(saved.zoom, z, 'not with another button held'); x(16, 0); x(8, 0);
d(48, 128); near(saved.zoom, z / 1.15); d(48, 0);
record_pad('toggle'); key_down(0x1B); key_up(0x1B); 
assert(saved.buttons.toggle == '1005,1015', 'Escape cancels a controller bind too');
-- Settings saved by 0.5: an empty bind gets the new default, and binds the player set are kept.
local function from_05(toggle, zoom_in)
    saved.keys = { toggle = '77', zoom_in = '', zoom_out = '' };
    saved.binds = { toggle = toggle, zoom_in = zoom_in, zoom_out = {} };
    on_settings(saved);
    assert(saved.binds == nil);
end
saved.marker.shape, saved.marker.size = 'Arrow', 9;
from_05({}, { N }); assert(saved.marker.shape == 'Circle' and saved.marker.size == 4, 'an untouched marker gets the new default');
saved.marker.shape = 'Square'; from_05({}, { N }); assert(saved.marker.shape == 'Square', 'a chosen marker is kept');
assert(shows('Show or hide: M') and shows('Zoom in: N'));
from_05({ CTRL, M }, {}); assert(shows('Show or hide: Ctrl + M'));
from_05({}, { M }); assert(shows('Show or hide: Not set') and shows('Zoom in: M'));
events.command({ command = '/cxi settings' });

-- XIPivot overlays are used, whatever the size of their image, and the marker stays in place.
local mapimage = require 'mapimage';
assert(mapimage.game_path('C:\\A ROM\\FINAL FANTASY XI\\ROM2\\17\\42.DAT') == 'C:\\A ROM\\FINAL FANTASY XI//ROM2/17/42.DAT');
assert(mapimage.game_path('C:\\XI\\\\ROM\\1\\2.DAT') == 'C:\\XI//ROM/1/2.DAT');
local function reload(with)
    overlay = with; me.zone, floor_now = 101, 9; present(); me.zone, floor_now = 100, 0; f = present();
    return fake_textures[#fake_textures], f;
end
local before_t, before_f = reload(nil); assert(before_t.w == 2 and opened:find('//ROM/17/42.DAT', 1, true));
local hd, hd_f = reload(header(8, 8, 24, 0x0A) .. ('\9'):rep(8 * 8 * 3));
assert(hd.w == 8 and hd.bits[0] == 9, 'the overlay image is used');
near(hd_f.image.b[1] - hd_f.image.a[1], before_f.image.b[1] - before_f.image.a[1], 'at the same size on screen');
assert(reload('broken').w == 2, 'a broken overlay falls back to the game file');
assert(closed > 0);

-- The original map can be picked for every map, or for one map only.
hd = header(8, 8, 24, 0x0A) .. ('\9'):rep(8 * 8 * 3);
local function width() present(); return fake_textures[#fake_textures].w; end
local function pick(label) ui.click = label .. '##map'; present(); ui.click = nil; return width(); end
reload(hd); f = present(); assert(f.source == 'Default');
if (f.follow) then ui.click = 'Follow me'; present(); ui.click = nil; end
ui.active, ui.mouse = true, { 0, 0 }; present(); ui.mouse = { 25, 0 }; present(); ui.active = false;
local seen = present().image.a[1];
assert(pick('Original') == 2); f = present(); assert(f.source == 'Original'); near(f.image.a[1], seen, 'the view stays put');
assert(saved.map_sources['100_0'] == 'game');
events.command({ command = '/cxi settings' });
ui.click = 'Original'; present(); ui.click = nil;
assert(pick('XIPivot') == 8, 'a map keeps its own choice over the global one');
assert(pick('Default') == 2 and saved.map_sources['100_0'] == nil, 'and can follow the global one again');
ui.click = 'XIPivot'; present(); ui.click = nil; assert(width() == 8, 'the global choice applies at once');
events.command({ command = '/cxi settings' });
ui.click = 'Follow me'; present(); ui.click = nil;
assert(alive == 1); reload(nil);

-- The controls above the map fit the window, wrapping onto more rows when it is narrow.
present(); ui.win[3] = 500; f = present();
assert(f.rows[1] == '##zoom 1x 3x 5x Show whole map Settings', f.rows[1]); near(f.settings_x, 500 - 64, 'Settings hugs the right side');
assert(f.rows[2] == '##opacity Default XIPivot Original Notepad', f.rows[2]); near(f.notepad_x, 500 - 64, 'Notepad is under Settings');
assert(f.rows[3] == 'Indicators: Party Alliance Markers Follow me', f.rows[3]); near(f.follow_x, 500 - 88, 'Follow me is under Notepad, against the right side');
ui.win[3] = 320; f = present(); assert(f.rows[3] == '##opacity Notepad' and f.rows[4] == 'Default XIPivot Original', 'the choices stay together');
ui.win[3] = 150; f = present(); assert(f.rows[1] == '##zoom Settings', f.rows[1]); assert(table.concat(f.rows, ' | '):find('Follow me'), 'still there'); near(f.settings_x, 150 - 64, 'Settings stays');

-- The reminder of how to close the map, over its top right corner.
local function hint(keys, buttons)
    saved.keys.toggle, saved.buttons.toggle = keys, buttons;
    on_settings(saved); ui.win[3] = 500;
    present(0); ui.win[3] = 500; return present(0);
end
f = hint('77', '');
local at = f.labels['Press M to close'];
near(at[1], ui.win[1] + 500 - 16 * 7 - 6); near(at[2], ui.win[2] + 4);
local tip_at = f.labels['Right click to add or edit markers'];
near(tip_at[1], ui.win[1] + 500 - 34 * 7 - 20, 'bottom right'); near(f.labels['Other maps'][1], ui.win[1] + 8, 'bottom left'); near(tip_at[2], ui.win[2] + ui.win[4] - 13 - 4);
ui.win[3] = 300; f = present(); assert(f.labels['Right click to add or edit markers'][2] < f.labels['Other maps'][2] - 13, 'above it when narrow'); ui.win[3] = 500;
assert(hint('17,77', '1005,1015').labels['Press Ctrl + M or Back + Y to close']);
assert(hint('', '1005').labels['Press Back to close']);
for label in pairs(hint('', '').labels) do assert(not label:find('to close'), 'nothing bound, nothing shown'); end
-- The zoom binds are listed under it, and only the ones that are set.
local zoom_binds = { saved.keys.zoom_in, saved.keys.zoom_out, saved.buttons.zoom_in, saved.buttons.zoom_out };
saved.keys.zoom_out, saved.buttons.zoom_in = '', '';
saved.keys.zoom_in, saved.buttons.zoom_out = '33', '1009'; f = hint('77', '');
local close_at, in_at, out_at = f.labels['Press M to close'];
for label, at in pairs(f.labels) do if (label:find('to zoom in$')) then in_at = at; elseif (label:find('to zoom out$')) then out_at = at; end end
assert(in_at and out_at and close_at[2] < in_at[2] and in_at[2] < out_at[2], 'close, zoom in, zoom out');
saved.keys.zoom_in, saved.buttons.zoom_out = '', '';
for label in pairs(hint('77', '').labels) do assert(not label:find('to zoom'), 'unbound zoom is not listed'); end
saved.keys.zoom_in, saved.keys.zoom_out, saved.buttons.zoom_in, saved.buttons.zoom_out = unpack(zoom_binds);
hint('77', '');

-- Each map, and each floor of it, remembers its own zoom.
local function zoom_on(zone, floor) me.zone, floor_now = zone, floor; f = present(); return (f.image.b[1] - f.image.a[1]) / 512; end
files[54298] = files[5313];
saved.zooms = {}; on_settings(saved); present(); ui.win[3] = 500;
saved.zoom_mode = 'saved';
local function press(n) ui.click = n .. 'x'; present(); ui.click = nil; end
zoom_on(100, 0); press(1);
near(zoom_on(101, 1), 1, 'a new map starts at the last zoom used'); press(3);
near(zoom_on(101, 2), 3); press(5);
near(zoom_on(100, 0), 1); near(zoom_on(101, 1), 3); near(zoom_on(101, 2), 5, 'floors are separate');
near(saved.zooms['101_2'], 5, 'and it is saved'); assert(next(defaults.zooms) == nil);
on_settings(saved); near(zoom_on(101, 2), 5, 'loading settings keeps it');
zoom_on(101, 1);

-- Or a new map matches the previous one, so a yalm stays the same size on screen.
-- Real maps differ as much: Mhaura has scale 4 and Buburimu Peninsula scale 1, so 1.4x becomes 5.6x.
-- Here zone 100 has scale 4 and zone 101 floor 1 has scale 8, so the same distance needs half the zoom there.
assert(not present().settings); events.command({ command = '/cxi settings' });
zoom_on(100, 0); press(3);
ui.click = 'Match real distances (the zoom number changes)'; present(); ui.click = nil;
near(zoom_on(100, 0), 3, 'nothing changes until the map does');
near(zoom_on(101, 1), 1.5, 'matched'); near(zoom_on(100, 0), 3, 'and back');
near(saved.zooms['101_1'], 3, 'the saved zoom of the map is kept');
saved.pixels_per_yalm = 0.1; zoom_on(101, 1); near(zoom_on(100, 0), view.MIN_ZOOM, 'limited');
near(saved.pixels_per_yalm, 0.1, 'the limit does not carry over');
press(5); near(zoom_on(101, 1), 2.5, 'zooming by hand sets the new size');
ui.click = 'Keep the same zoom number'; present(); ui.click = nil;
press(3); near(zoom_on(100, 0), 3, 'same number'); near(zoom_on(101, 2), 3); near(zoom_on(101, 1), 3);
near(saved.zooms['101_2'], 5, 'saved zooms are kept here too');
saved.match_zoom = true; on_settings(saved); assert(saved.zoom_mode == 'scale' and saved.match_zoom == nil, 'choice from 0.14 is kept');
ui.click = 'Use the zoom saved for that map'; present(); ui.click = nil;
near(zoom_on(101, 2), 5); near(zoom_on(101, 1), 3);
events.command({ command = '/cxi settings' });

-- Only the checkbox and dragging turn following off.
saved.marker.shape, saved.marker.size = 'Arrow', 9;
saved.marker.fill = true;
ui.win[3], ui.win[4] = 500, 500; me.x, me.y = 20, 30;
if (not present().follow) then ui.click = 'Follow me'; present(); ui.click = nil; end
local function following() return present().follow; end
assert(following());
ui.click = 'Show whole map'; present(); ui.click = nil; assert(following(), 'whole map');
ui.click = '5x'; present(); ui.click = nil; assert(following(), 'zoom buttons');
ui.wheel, ui.mouse = 1, { 10, 10 }; present(); ui.wheel = 0; assert(following(), 'mouse wheel');
f = present(); near(f.arrow[1][1], ui.win[1] + 250 + 9, 'zoomed in on the player');
ui.active = true; ui.mouse = { 50, 50 }; present(); ui.active = false; assert(following(), 'a plain click');
ui.active = true; ui.mouse = { 50, 50 }; present(); ui.mouse = { 60, 50 }; present(); ui.active = false; assert(not following(), 'dragging');
me.zone, floor_now = 100, 0; present(); assert(not following(), 'changing zone leaves it off');
f = present(); assert(f.arrow, 'but starts at the player');
ui.click = 'Follow me'; present(); ui.click = nil; assert(following());
me.zone, floor_now = 101, 1; present(); assert(following(), 'changing zone leaves it on');
me.x, me.y = 0, 0;

-- Party and alliance members show up while the game has them loaded, on the same map.
present(); ui.mouse = { -100, -100 };
local function dots() return #present().circles; end
local alone = dots();
members = { [1] = { name = 'Ann', x = 10, y = 0, z = 0 }, [6] = { name = 'Bob', x = 20, y = 0, z = 0 } };
assert(dots() == alone + 2);
local ann = present().circles[1]; assert(ann.col == imgui.col32(255, 77, 191, 255), 'party color');
ui.mouse = { ann.at[1], ann.at[2] }; assert(present().tip == 'Ann', 'the name shows under the mouse'); ui.mouse = { -100, -100 };
near(ann.at[1], present().arrow[1][1] - 9 + (10 * 8 / 5) * saved.zoom, 'at their position');
ui.click = 'Alliance'; present(); ui.click = nil; assert(dots() == alone + 1 and not saved.show_alliance);
ui.click = 'Party'; present(); ui.click = nil; assert(dots() == alone);
ui.click = 'Alliance'; present(); ui.click = nil; assert(dots() == alone + 1);
ui.click = 'Party'; present(); ui.click = nil;
members[6] = nil;
for key, value in pairs({ zone = 5, gone = true, id = 9, flags = 0, x = 77 }) do
    local old = members[1][key]; members[1][key] = value; assert(dots() == alone, key); members[1][key] = old;
end
assert(dots() == alone + 1);

members = {};

-- Right-clicking the map adds a marker, and right-clicking a marker changes it.
local function click(label) ui.click = label; present(); ui.click = nil; end
local function right_click(x, y) ui.mouse = { x, y }; ui.right = true; local r = present(); ui.right = false; return r; end
local function stored(kind, id) local h = io.open(folder .. '/config/addons/cartographyxi/' .. kind .. '/' .. id .. '.txt'); if (h) then local s = h:read('*a'); h:close(); return s; end end
local px, py = ui.win[1] + 280, ui.win[2] + 270;
f = right_click(px, py); assert(f.editor and f.editor_at[2][1] == 1 and f.editor_at[2][2] == 1, 'opens towards the middle');
click('Cancel##note'); f = present(); assert(not f.editor and #f.circles == alone and not f.quad); present(3); assert(stored('markers', '101_1') == nil, 'nothing saved');
right_click(px, py); ui.note = 'Rare 100% spawn\there'; present(); ui.note = nil; click('Add marker');
f = present(); assert(not f.editor and f.labels['Rare 100% spawn\there'] and f.quad and #f.circles == alone, "a new marker is a diamond");
near(f.quad[1], px); near(f.quad[2], py - 6); assert(f.tip:find('Rare'));
present(3); assert(stored('markers', '101_1'):find('Diamond\tFF4D40\t1\tRare 100%% spawn here\n$'), 'saved');
right_click(px + 3, py); assert(present().quad); click('Circle##note'); f = present(); assert(not f.quad and #f.circles == alone + 1); click('Diamond##note'); click('Show the note on the map'); click('Done');
f = present(); assert(f.quad and not f.labels['Rare 100% spawn\there'] and f.tip:find('Rare'), 'the hidden note still shows under the mouse');
local z = saved.zoom; click('1x'); f = present(); near(f.quad[1], ui.win[1] + 250 + (px - ui.win[1] - 250) / z, 'stays in place on the map');
me.zone, floor_now = 100, 0; f = present(); assert(not f.quad, 'other maps have their own');
me.zone, floor_now = 101, 1; f = present(); assert(f.quad and not f.labels['Rare 100% spawn\there'], 'loaded back from the file');
click('Markers'); assert(not present().quad and not saved.show_markers); click('Markers');
right_click(f.quad[1], f.quad[2] + 6); click('Delete marker'); present(3);
assert(not present().quad and stored('markers', '101_1') == '', 'deleted');

-- The notepad keeps a text file for each map.
click('Notepad'); f = present(); assert(f.notepad == 'Notepad - Zone 101 (map 1)' and f.pad == '');
local first_box = f.pad_id;
ui.pad = 'Line 1\nLine 2'; present(0.1); ui.pad = nil;
me.zone, floor_now = 100, 0; f = present(); assert(f.pad == '' and f.pad_id ~= first_box, 'the next map has its own box');
assert(stored('notepad', '101_1') == 'Line 1\nLine 2', 'saved when leaving the map');
me.zone, floor_now = 101, 1; f = present(); assert(f.pad == 'Line 1\nLine 2');
ui.pad = 'More'; present(0.1); ui.pad = nil; assert(stored('notepad', '101_1') ~= 'More'); present(3); assert(stored('notepad', '101_1') == 'More', 'saved after a pause');
events.command({ command = '/cxi' }); f = present(); assert(f.notepad and not f.drawn, 'open while the map is hidden'); events.command({ command = '/cxi' });
events.command({ command = '/cxi notepad' }); assert(not present().notepad);
local h = io.open(folder .. '/config/addons/cartographyxi/notepad/101_1.txt', 'w'); h:write('Outside'); h:close();
events.command({ command = '/cxi notepad' }); assert(present().pad == 'Outside', 'picks up changes made outside the game');
ui.pad = 'Last'; present(0.1); ui.pad = nil; ui.mouse = { 0, 0 };

-- Follow me comes back on when the map is opened, unless the player would rather it stayed off.
local function reopen() events.command({ command = '/cxi' }); present(); events.command({ command = '/cxi' }); return present().follow; end
local function stop_following() if (present().follow) then click('Follow me'); end assert(not present().follow); end
assert(saved.follow_on_open == true);
stop_following(); assert(reopen(), 'on again after reopening');
stop_following(); ui.close = true; present(); ui.close = false; events.command({ command = '/cxi' }); assert(present().follow, 'also after the close button');
events.command({ command = '/cxi settings' }); click('Leave it as I left it'); assert(saved.follow_on_open == false);
stop_following(); assert(not reopen(), 'stays off');
click('Follow me'); assert(reopen(), 'and stays on');
click('Always turn it back on'); assert(saved.follow_on_open == true); events.command({ command = '/cxi settings' });

-- The toolbar and the map have their own background opacity.
local function alpha(v) return math.floor(v * 255 + 0.5); end
ui.toolbar = 80; present(); f = present();
local bar, back = f.rects[1], f.rects[2];
local backgrounds = 0; -- Every rect but the ones behind labels.
for _, rect in ipairs(f.rects) do if (rect.alpha ~= alpha(0.3)) then backgrounds = backgrounds + 1; end end
assert(f.bg == 0 and backgrounds == 6 and bar.a[2] == ui.win[2] and bar.b[2] == ui.win[2] + 80 and back.a[2] == ui.win[2] + 80, 'toolbar, then map');
assert(bar.alpha == alpha(0.35) and back.alpha == alpha(0.35));
events.command({ command = '/cxi settings' });
ui.slide = 'Toolbar background opacity'; present(); ui.slide = nil; f = present();
assert(saved.same_as_toolbar and f.rects[1].alpha == alpha(0.5) and f.rects[2].alpha == alpha(0.5), 'the map follows the toolbar by default');
assert(f.disabled and f.values['Map background opacity'] == 50, 'the greyed slider shows the value in use');
ui.slide = 'Map background opacity'; present(); ui.slide = nil; click('Default##background');
assert(saved.background_opacity == 0.35 and saved.toolbar_opacity == 0.5, 'and cannot be changed');
click('Same as toolbar'); f = present(); assert(not saved.same_as_toolbar and f.rects[2].alpha == alpha(0.35), 'its own value is kept');
assert(not f.disabled and f.values['Map background opacity'] == 35);
click('Same as toolbar'); assert(present().rects[2].alpha == alpha(0.5));
click('Default##toolbar'); assert(saved.toolbar_opacity == 0.35);
events.command({ command = '/cxi settings' }); ui.toolbar = nil;

-- The toolbar can be hidden from the map, or put under it.
ui.toolbar = 80; ui.win = { 0, 0, 500, 500 }; present(); f = present();
assert(f.labels['Hide toolbar'] and f.rows[1]:find('Settings$') and f.rows[#f.rows]:find('Follow me$'), f.rows[1]);
click('Hide toolbar'); f = present(); assert(not saved.show_toolbar and #f.rows == 0 and f.labels['Show toolbar'] and f.image);
click('Show toolbar'); f = present(); assert(saved.show_toolbar and #f.rows > 0);

-- With the toolbar hidden, a button over the map turns following back on.
if (not present().follow) then click('Follow me'); end
click('Hide toolbar'); assert(not present().labels['Follow me'], 'no button while following');
ui.active, ui.mouse = true, { 50, 50 }; present(); ui.mouse = { 80, 50 }; present(); ui.active = false;
f = present(); assert(f.labels['Follow me'] and f.labels['Follow me'][2] > f.labels['Show toolbar'][2], 'under Show toolbar');
click('Follow me'); assert(not present().labels['Follow me'], 'it goes away');
click('Show toolbar'); f = present(); assert(f.follow and not f.labels['Follow me']);
events.command({ command = '/cxi settings' }); click('Bottom'); events.command({ command = '/cxi settings' }); present(); f = present();
assert(saved.toolbar_bottom and f.rows[1]:find('Follow me$') and f.rows[2]:find('Notepad$') and f.rows[3]:find('Settings$'), table.concat(f.rows, ' | '));
local bar
for _, rect in ipairs(f.rects) do if (rect.a[2] == 420 and rect.b[2] == 500) then bar = rect; end end
assert(bar, 'the toolbar is under the map');
near(f.labels['Hide toolbar'][1], 8, 'the button stays at the top left of the map'); assert(f.labels['Hide toolbar'][2] < 40);
click('Hide toolbar'); f = present(); assert(#f.rows == 0 and f.labels['Show toolbar']); click('Show toolbar');
events.command({ command = '/cxi settings' }); click('Top'); events.command({ command = '/cxi settings' }); assert(not saved.toolbar_bottom);
ui.toolbar = nil; present();

-- Other maps are listed by region, and can be viewed in place of the player's or in a window of their own.
me.zone, floor_now = 101, 1; ui.win = { 0, 0, 500, 500 }; saved.zoom_mode = 'same'; present(); f = present();
local home_zoom, home_saved = (f.image.b[1] - f.image.a[1]) / 512, saved.zoom;
assert(f.labels['Other maps'] and not f.labels['My map'] and not f.menu);
click('Other maps'); f = present(); assert(f.menu and #f.headers == 1 and f.headers[1] == 'Ronfaure');
assert(f.entries['Zone 101##101'] == true and f.entries['Zone 100##100'] == false, 'one entry for each zone');
local count = 0; for _ in pairs(f.entries) do count = count + 1; end assert(count == 2);
click('Zone 100##100'); present(); f = present();
assert(not f.menu and f.labels['My map'] and f.labels['Zone 100'] and not f.follow, 'browsing another map');
assert(not f.labels['Map 1'], 'no buttons for a zone with one map');
near(f.image.b[1] - f.image.a[1], math.min(ui.win[3], ui.win[4]), 'shown whole');
assert(not f.arrow and #f.circles == 0, 'the player is not on it');
click('1x'); assert(saved.zoom == home_saved and saved.zooms['100_0'] ~= 1, 'zooming it is not remembered');
click('My map'); present(); f = present();
assert(not f.labels['My map'] and f.follow and f.arrow); near((f.image.b[1] - f.image.a[1]) / 512, home_zoom, 'back as it was');
click('Other maps'); click('Zone 100##100'); click('Other maps'); present(); click('Follow me'); present(); f = present();
assert(not f.labels['My map'] and f.follow, 'Follow me goes back too');
click('Other maps'); click('Zone 100##100'); events.command({ command = '/cxi' }); events.command({ command = '/cxi' }); present();
assert(not present().labels['My map'], 'reopening the map shows your own');

-- A zone with several maps has a button for each over the top middle, counted from 1. Floors sharing a map share one.
f = present();
assert(f.labels['Map 1'] and f.labels['Map 2'] and not f.labels['Map 3']);
near((f.labels['Map 1'][1] - 4 + f.labels['Map 2'][1] - 4 + 43) / 2, 250, 'centred'); assert(f.labels['Map 1'][2] < 30);
click('Map 2##main'); present(); f = present();
assert(f.labels['My map'] and f.labels['Zone 101 (map 2)'] and #f.images == 1, 'the other map of this zone');
click('Map 1##main'); present(); f = present(); assert(not f.labels['My map'] and f.arrow, 'picking your own map goes home');
floor_now = 3; present(); f = present();
assert(f.arrow and f.labels['Map 1'] and not f.labels['My map']);
click('Map 1##main'); present(); assert(not present().labels['My map'], 'a floor sharing the map is the same map');
floor_now = 1; present();
ui.win[3] = 260; f = present(); assert(f.labels['Map 1'][2] > 60, 'below the other buttons when narrow'); ui.win[3] = 500; present();
printed = {}; events.command({ command = '/cxi maps' });
assert(#printed == 5 and printed[1]:find('zone 101') and printed[2]:find('floor 1:') and printed[5]:find('floor 3:.*map 1'));

-- Clicking outside the list closes it.
local function press_mouse(where) ui[where], ui.left = true, true; present(); ui[where], ui.left = nil, nil; return present(); end
click('Other maps'); assert(present().menu);
assert(press_mouse('in_menu').menu, 'clicks in the list leave it open');
assert(press_mouse('on_button').menu, 'its own button does not close and reopen it');
ui.left = true; present(); ui.left = nil; assert(not present().menu);
click('Other maps'); ui.right = true; present(); ui.right = false; assert(not present().menu, 'right clicks too');
-- Labels on the map have a faint backing: the two reminders, and a marker's note.
local function backings()
    local n = 0;
    for _, rect in ipairs(present().rects) do if (rect.alpha == 76 or rect.alpha == 77) then n = n + 1; end end
    return n;
end
assert(backings() >= 2, 'reminders are backed');
-- A member too far off to be loaded is asked for, at most every five seconds, and drawn from the answer.
local ffi_ = require 'ffi';
struct = { unpack = function (kind, data, at)
    local types = { L = 'uint32_t', H = 'uint16_t', f = 'float' };
    local value = ffi_.new(types[kind] .. '[1]');
    ffi_.copy(value, data:sub(at, at + ffi_.sizeof(value) - 1), ffi_.sizeof(value));
    return tonumber(value[0]);
end };
local function answer(id, zone, x, height, y)
    local data = ffi_.new('uint8_t[24]');
    ffi_.cast('uint32_t*', data + 4)[0] = id; ffi_.cast('uint16_t*', data + 8)[0] = zone;
    local at = ffi_.cast('float*', data + 12); at[0], at[1], at[2] = x, height, y;
    events.packet_in({ id = 0x0A0, data = ffi_.string(data, 24) });
end
sent = {}; members = { [1] = { name = 'Ann', x = 10, y = 0, z = 0, gone = true } };
present(10); answer(501, me.zone, me.x + 10, me.z, me.y);
assert(saved.far_members == false and #sent == 0, 'off by default: nothing sent');
local alone = dots(); -- Nor is an answer to the game's own request used.
events.command({ command = '/cxi settings' }); click('Show members anywhere in the zone'); events.command({ command = '/cxi settings' });
assert(saved.far_members == true);
members = {}; sent = {}; present(10); assert(#sent == 0, 'nobody is far off');
members = { [1] = { name = 'Ann', x = 10, y = 0, z = 0, gone = true } };
present(10); assert(#sent == 1 and sent[1].id == 0x0D2);
assert(table.concat(sent[1].data, ',') == ('210,4,0,0,%d,0,0,0'):format(me.zone), 'the current zone');
present(1); present(1); assert(#sent == 1, 'not again within five seconds'); present(4); assert(#sent == 2);
assert(dots() == alone, 'nothing to draw before an answer');
answer(501, me.zone, me.x + 10, me.z, me.y); assert(dots() == alone + 1);
answer(501, me.zone + 1, me.x, me.z, me.y); assert(dots() == alone, 'an answer for another zone');
answer(501, me.zone, me.x + 10, me.z, me.y); present(20); assert(dots() == alone, 'old answers are dropped');
sent = {}; click('Party'); click('Alliance'); present(10); present(10); assert(#sent <= 1, 'not asked while unticked');
sent = {}; present(10); assert(#sent == 0); click('Party'); click('Alliance');
events.command({ command = '/cxi' }); present(); sent = {}; present(10); assert(#sent == 0, 'not asked with the map closed');
events.command({ command = '/cxi' }); present();
members = {};
local textures = alive;
click('Other maps'); click('##window_100'); present(); f = present();
assert(f.menu and f.extra['1'] == 'Zone 100' and #f.images == 2 and alive == textures + 1, 'its own window and image');
ui.click = '##window_100'; f = present(); ui.click = nil; assert(f.focused); present(); assert(#present().images == 2, 'not opened twice');
click('Other maps'); assert(not present().menu);
events.command({ command = '/cxi' }); f = present(); assert(not f.drawn and f.extra['1'], 'stays while the main map is hidden'); events.command({ command = '/cxi' });
ui.close_extra = '1'; present(); ui.close_extra = nil; f = present(); assert(not f.extra['1'] and #f.images == 1 and alive == textures, 'closing frees the image');

-- An extra window switches between the maps of its zone too.
click('Other maps'); click('##window_101'); click('Other maps'); present(); f = present();
assert(f.extra['1'] == 'Zone 101 (map 1)' and #f.images == 2);
-- Its zoom buttons sit over the top middle, with the buttons for the zone's maps below them.
f = present();
assert(f.labels['Show whole map'] and f.labels['5x'] and f.labels['Show whole map'][2] < 30);
local function extra_width() local image = present().images[2]; return (image.b[1] - image.a[1]) / 512; end
local main_zoom, before_zoom = (present().images[1].b[1] - present().images[1].a[1]) / 512, saved.zoom;
for _, n in ipairs({ 1, 3, 5 }) do click(n .. 'x##window_1'); near(extra_width(), n, 'preset in the window'); end
click('Show whole map##window_1'); near(extra_width(), math.min(ui.win[3], ui.win[4]) / 512, 'whole map in the window');
near((present().images[1].b[1] - present().images[1].a[1]) / 512, main_zoom); assert(saved.zoom == before_zoom, 'the main map is left alone');
assert(present().labels['Map 1'][2] > present().labels['Show whole map'][2] + 13, 'no overlap');
click('Map 2##window_1'); present(); f = present(); assert(f.extra['1'] == 'Zone 101 (map 2)' and #f.images == 2 and not f.labels['My map']);
click('Map 1##window_1'); present(); assert(#present().images == 2);
ui.close_extra = '1'; present(); ui.close_extra = nil; present();

-- Default buttons put back one thing at a time.
events.command({ command = '/cxi settings' });
ui.win[3], ui.win[4] = 700, 400; saved.background_opacity, saved.map_opacity = 0.9, 0.5; present();
saved.marker.shape, saved.marker.size, saved.marker.fill_color[1] = 'Arrow', 20, 0;
click('Default##w'); present(); assert(saved.window.w == 700 and saved.window.h == 400 and ui.win[3] == 700);
click('Default##h'); present(); assert(saved.window.h == 600 and ui.win[4] == 600 and saved.background_opacity == 0.9);
click('Same as toolbar'); click('Default##background'); click('Same as toolbar'); assert(saved.background_opacity == 0.35 and saved.marker.size == 20);
click('Default##marker'); f = present();
assert(saved.marker.shape == 'Circle' and saved.marker.size == 4 and saved.marker.fill_color[1] == 1 and saved.map_opacity == 0.5);
assert(saved.marker ~= defaults.marker and saved.marker.fill_color ~= defaults.marker.fill_color, 'its own copy');
events.command({ command = '/cxi settings' });

-- A window of another map has its own markers.
click('Other maps'); click('##window_100'); click('Other maps'); present();
events.command({ command = '/cxi' }); present();
ui.mouse, ui.right = { 250, 250 }, true; present(); ui.right = false; ui.note = 'Far away'; present(); ui.note = nil; click('Add marker'); present(3);
assert(stored('markers', '100_0'):find('Far away'), 'saved for that map'); assert(not stored('markers', '101_1'):find('Far away'));
ui.close_extra = '1'; present(); ui.close_extra = nil; events.command({ command = '/cxi' }); ui.mouse = { -100, -100 };

-- Window size, closing, commands.
ui.win = { 5, 6, 700, 400 }; present(); assert(saved.window.w == 700);
ui.close = true; present(); ui.close = false; assert(not present().drawn);
local cmd = { command = '/cxi' }; events.command(cmd); assert(cmd.blocked and present().drawn);
events.command({ command = '/CXI reset' }); present(); assert(saved.window.w == 700 and saved.window.h == 600 and saved.window.x == 100 and saved.window ~= defaults.window);
cmd = { command = '/other' }; events.command(cmd); assert(not cmd.blocked);
on_settings(saved); present();
events.command({ command = '/cxi' }); events.command({ command = '/cxi settings' });
f = present(); assert(f.settings and not f.drawn, 'settings open while the map is hidden');
ui.click = 'Reset to defaults'; present(); ui.click = nil; f = present();
assert(f.drawn and f.rects[2].alpha == 89 and saved.zoom_mode == 'same' and bit.rshift(f.image.col, 24) == 204, 'defaults are back');
assert(f.circle == 4 and f.line, 'default marker is back');
events.unload(); assert(alive == 0, 'textures freed on unload');
assert(stored('notepad', '101_1') == 'Last', 'resetting the settings keeps notes, and unloading saves them');

-- A game update that moves the data gives a message, not a crash.
events.command({ command = '/cxi settings' }); assert(not present().settings);
printed = {}; signatures = {}; events.load(); assert(#printed == 1);
f = present(); assert(f.text:find('game update'));

os.execute('rm -r ' .. folder);
io.write('All tests passed.\n');
