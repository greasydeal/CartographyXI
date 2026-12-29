addon.name      = 'cartographyxi';
addon.author    = 'greasydeal';
addon.version   = '0.6';
addon.desc      = 'Shows the current zone\'s map and your position in a resizable, zoomable, see-through window.';
addon.link      = 'https://github.com/greasydeal/CartographyXI';

require 'common';

local bit = require 'bit';
local ffi = require 'ffi';
local chat = require 'chat';
local imgui = require 'imgui';
local settings = require 'settings';
local keybinds = require 'keybinds';
local mapdata = require 'mapdata';
local mapimage = require 'mapimage';
local view = require 'view';

ffi.cdef[[ short __stdcall GetKeyState(int key); ]];

local FLOOR_CHECK_SECONDS = 0.5;
local SAVE_DELAY_SECONDS = 2;
local SHAPES = { 'Arrow', 'Circle', 'Square', 'Diamond' };
local MIN_WINDOW = 150;
local ACTIONS = {
    { key = 'toggle', label = 'Show or hide' },
    { key = 'zoom_in', label = 'Zoom in' },
    { key = 'zoom_out', label = 'Zoom out' },
};

local defaults = T{
    visible = true,
    map_opacity = 0.8,
    background_opacity = 0.3,
    zoom = 1.5,
    window = T{ x = 100, y = 100, w = 500, h = 500 },
    marker = T{
        shape = 'Circle',
        size = 4,
        fill = true,
        fill_color = T{ 1.0, 0.85, 0.1, 1.0 },
        outline = true,
        outline_color = T{ 0.0, 0.0, 0.0, 1.0 },
        outline_width = 2,
    },
    keys = T{ toggle = '77', zoom_in = '', zoom_out = '' }, -- Virtual key codes. 77 is M.
};

local function copy(value)
    if (type(value) ~= 'table') then
        return value;
    end
    local result = T{ };
    for k, v in pairs(value) do
        result[k] = copy(v);
    end
    return result;
end

---Gives settings their own nested tables. Settings files from older versions borrow the missing ones from
---the defaults, so changing a setting would change its default too.
local function own(s)
    for k, v in pairs(s) do
        s[k] = copy(v);
    end

    -- Version 0.5 saved binds as lists, with none set by default. Keep the ones the player set.
    if (s.binds ~= nil) then
        for name, keys in pairs(s.binds) do
            if (#keys > 0) then
                s.keys[name] = keybinds.to_text(keys);
            end
        end
        if (#s.binds.toggle == 0 and (s.keys.zoom_in == s.keys.toggle or s.keys.zoom_out == s.keys.toggle)) then
            s.keys.toggle = '';
        end
        s.binds = nil;

        -- The default marker changed at the same time. Update it only if the player had left it alone.
        if (s.marker.shape == 'Arrow' and s.marker.size == 9) then
            s.marker.shape, s.marker.size = defaults.marker.shape, defaults.marker.size;
        end
    end
    return s;
end

local config = own(settings.load(defaults));

local state = {
    ready = false,
    error = nil,
    entry = nil,
    image = nil,
    message = nil,
    map_key = nil,
    next_check = 0,
    save_at = nil,
    place_window = true,
    mouse = nil,
    area = nil,
    settings_open = { false },
    recording = nil, -- While a bind is being set: { action, keys }.
    view = view.new(config.zoom),
};

local function say(text)
    print(chat.header(addon.name):append(chat.message(text)));
end

local function load_binds()
    local binds = {};
    for _, action in ipairs(ACTIONS) do
        binds[action.key] = keybinds.from_text(config.keys[action.key]);
    end
    return binds;
end

local binds = load_binds();

local function queue_save()
    state.save_at = os.clock() + SAVE_DELAY_SECONDS;
end

---Swaps to another map. Must run before the window is drawn: a texture already queued for drawing can't be freed.
local function set_map(entry, image, message)
    mapimage.release(state.image);
    state.entry, state.image, state.message = entry, image, message;
    state.view.follow = true;
end

---Loads the right map when the zone or floor changes.
local function update_map(player)
    local now = os.clock();
    if (now < state.next_check) then
        return;
    end
    state.next_check = now + FLOOR_CHECK_SECONDS;

    local floor = mapdata.floor(player);
    if (floor == nil) then
        return;
    end

    local key = player.zone * 65536 + floor;
    if (key == state.map_key) then
        return;
    end
    state.map_key = key;

    local entry = mapdata.entry(player.zone, floor);
    if (entry == nil) then
        set_map(nil, nil, ('The game has no map for this area. (zone %d, floor %d)'):format(player.zone, floor));
        return;
    end

    local image, err = mapimage.load(entry.dat);
    set_map(image ~= nil and entry or nil, image, err);
end

local function opacity_slider(label, key)
    local value = { config[key] * 100 };
    if (imgui.SliderFloat(label, value, 0, 100, '%.0f%%')) then
        config[key] = math.max(0, math.min(1, value[1] / 100));
        queue_save();
    end
end

local function size_slider(label, key)
    local value = { config.window[key] };
    if (imgui.SliderInt(label, value, MIN_WINDOW, 2000)) then
        config.window[key] = math.max(MIN_WINDOW, value[1]);
        state.place_window = true;
        queue_save();
    end
end

---A checkbox with a color swatch beside it. Clicking the swatch opens a color picker.
local function color_setting(label, key)
    local marker = config.marker;
    local on = { marker[key] };
    if (imgui.Checkbox(label, on)) then
        marker[key] = on[1];
        queue_save();
    end
    imgui.SameLine();
    if (imgui.ColorEdit4(label .. ' color', marker[key .. '_color'], ImGuiColorEditFlags_NoInputs)) then
        queue_save();
    end
end

local function marker_slider(label, key, low, high)
    local value = { config.marker[key] };
    if (imgui.SliderInt(label, value, low, high)) then
        config.marker[key] = math.max(low, math.min(high, value[1]));
        queue_save();
    end
end

local function draw_marker_settings()
    imgui.Text('Player marker');
    for i, shape in ipairs(SHAPES) do
        if (i > 1) then
            imgui.SameLine();
        end
        if (imgui.RadioButton(shape, config.marker.shape == shape)) then
            config.marker.shape = shape;
            queue_save();
        end
    end
    marker_slider('Marker size', 'size', 3, 40);
    color_setting('Fill', 'fill');
    color_setting('Outline', 'outline');
    marker_slider('Outline width', 'outline_width', 1, 10);
end

local function set_bind(action, keys)
    binds[action] = keys;
    config.keys[action] = keybinds.to_text(keys);
    queue_save();
end

local function draw_keybind_settings()
    imgui.Text('Key binds');
    for _, action in ipairs(ACTIONS) do
        local recording = state.recording ~= nil and state.recording.action == action.key;
        if (imgui.Button((recording and 'Cancel##' or 'Set##') .. action.key)) then
            state.recording = not recording and { action = action.key, keys = {} } or nil;
        end
        imgui.SameLine();
        if (imgui.Button('Clear##' .. action.key)) then
            set_bind(action.key, {});
            state.recording = nil;
        end
        imgui.SameLine();
        local text = keybinds.describe(binds[action.key]);
        if (recording) then
            text = #state.recording.keys > 0 and keybinds.describe(state.recording.keys) or 'Hold your keys, then let go...';
        end
        imgui.Text(action.label .. ': ' .. text);
    end
end

---Draws the separate settings window.
local function draw_settings()
    if (not state.settings_open[1]) then
        state.recording = nil;
        return;
    end
    if (imgui.Begin('CartographyXI Settings', state.settings_open, ImGuiWindowFlags_AlwaysAutoResize)) then
        imgui.Text('Transparency');
        opacity_slider('Map opacity', 'map_opacity');
        opacity_slider('Background opacity', 'background_opacity');

        imgui.Separator();
        imgui.Text('Window size');
        size_slider('Width', 'w');
        size_slider('Height', 'h');

        imgui.Separator();
        imgui.Text('View');
        local zoom = { state.view.zoom };
        if (imgui.SliderFloat('Zoom', zoom, view.MIN_ZOOM, view.MAX_ZOOM, '%.2fx')) then
            view.set_zoom(state.view, zoom[1]);
            config.zoom = state.view.zoom;
            queue_save();
        end
        local follow = { state.view.follow };
        if (imgui.Checkbox('Follow me', follow)) then
            state.view.follow = follow[1];
        end
        if (imgui.Button('Show whole map') and state.area ~= nil) then
            view.fit(state.view, state.area);
            config.zoom = state.view.zoom;
            queue_save();
        end

        imgui.Separator();
        draw_marker_settings();

        imgui.Separator();
        draw_keybind_settings();

        imgui.Separator();
        if (imgui.Button('Reset to defaults')) then
            -- Raises the settings event below, which swaps in the new settings.
            settings.reset();
            state.view.follow = true;
        end
    end
    imgui.End();
end

---Pans with a left drag and zooms with the wheel. Runs right after the invisible button covering the map.
local function handle_mouse(area)
    local mx, my = imgui.GetMousePos();
    if (imgui.IsItemActive()) then
        if (state.mouse ~= nil) then
            view.pan(state.view, mx - state.mouse.x, my - state.mouse.y);
        end
        state.mouse = { x = mx, y = my };
    else
        state.mouse = nil;
    end

    local wheel = imgui.GetIO().MouseWheel;
    if (wheel ~= 0 and imgui.IsItemHovered()) then
        view.zoom_at(state.view, area, wheel, mx, my);
        config.zoom = state.view.zoom;
        queue_save();
    end
end

local function to_color(c)
    local function byte(v)
        return math.floor(math.max(0, math.min(1, v)) * 255 + 0.5);
    end
    return imgui.col32(byte(c[4]), byte(c[1]), byte(c[2]), byte(c[3]));
end

---Draws the player marker. Only the arrow turns with the player.
local function draw_marker(draw, x, y, yaw)
    local m = config.marker;
    local fill = m.fill and to_color(m.fill_color) or nil;
    local line = m.outline and to_color(m.outline_color) or nil;
    local size, width = m.size, m.outline_width;

    if (m.shape == 'Circle') then
        if (fill) then draw:AddCircleFilled({ x, y }, size, fill); end
        if (line) then draw:AddCircle({ x, y }, size, line, 0, width); end
    elseif (m.shape == 'Square' or m.shape == 'Diamond') then
        local a, b, c, d = view.quad(x, y, size, m.shape == 'Diamond');
        if (fill) then draw:AddQuadFilled(a, b, c, d, fill); end
        if (line) then draw:AddQuad(a, b, c, d, line, width); end
    else
        local a, b, c = view.arrow(x, y, yaw, size);
        if (fill) then draw:AddTriangleFilled(a, b, c, fill); end
        if (line) then draw:AddTriangle(a, b, c, line, width); end
    end
end

local function draw_map(area, player)
    local draw = imgui.GetWindowDrawList();
    local v = state.view;
    local px, py;
    if (player ~= nil and player.zone == state.entry.zone) then
        px, py = view.world_to_map(state.entry, player.x, player.y);
        if (v.follow) then
            view.center_on(v, px, py);
        end
    end

    draw:PushClipRect({ area.x, area.y }, { area.x + area.w, area.y + area.h }, true);

    local x1, y1 = view.map_to_screen(v, area, 0, 0);
    local x2, y2 = view.map_to_screen(v, area, view.MAP_SIZE, view.MAP_SIZE);
    local tint = imgui.col32(math.floor(config.map_opacity * 255), 255, 255, 255);
    draw:AddImage(state.image.id, { x1, y1 }, { x2, y2 }, { 0, 0 }, { 1, 1 }, tint);

    if (px ~= nil) then
        local sx, sy = view.map_to_screen(v, area, px, py);
        draw_marker(draw, sx, sy, player.yaw);
    end

    draw:PopClipRect();
end

---Remembers where the window is, so it opens there next time.
local function remember_window()
    local x, y = imgui.GetWindowPos();
    local w, h = imgui.GetWindowSize();
    local win = config.window;
    if (x ~= win.x or y ~= win.y or w ~= win.w or h ~= win.h) then
        win.x, win.y, win.w, win.h = x, y, w, h;
        queue_save();
    end
end

local function draw_window(player)
    if (state.place_window) then
        imgui.SetNextWindowPos({ config.window.x, config.window.y }, ImGuiCond_Always);
        imgui.SetNextWindowSize({ config.window.w, config.window.h }, ImGuiCond_Always);
        state.place_window = false;
    end
    imgui.SetNextWindowSizeConstraints({ MIN_WINDOW, MIN_WINDOW }, { 10000, 10000 });
    imgui.SetNextWindowBgAlpha(config.background_opacity);
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 });

    local open = { true };
    local flags = bit.bor(ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoScrollWithMouse, ImGuiWindowFlags_NoCollapse);
    local shown = imgui.Begin('CartographyXI', open, flags);
    imgui.PopStyleVar();
    if (shown) then
        remember_window();
        if (imgui.Button('Settings')) then
            state.settings_open[1] = not state.settings_open[1];
        end
        local x, y = imgui.GetCursorScreenPos();
        local w, h = imgui.GetContentRegionAvail();
        if (w > 0 and h > 0) then
            local area = { x = x, y = y, w = w, h = h };
            state.area = area;
            imgui.InvisibleButton('cartographyxi_map', { w, h });
            handle_mouse(area);
            if (state.image ~= nil) then
                draw_map(area, player);
            else
                imgui.SetCursorScreenPos({ x + 10, y + 10 });
                imgui.TextWrapped(state.error or state.message or 'Waiting for the map...');
            end
        end
    end
    imgui.End();

    if (not open[1]) then
        config.visible = false;
        queue_save();
    end
end

settings.register('settings', 'cartographyxi_settings', function (s)
    if (s ~= nil) then
        config = own(s);
        binds = load_binds();
        state.view.zoom = view.new(config.zoom).zoom;
        state.place_window = true;
    end
end);

ashita.events.register('load', 'cartographyxi_load', function ()
    state.ready, state.error = mapdata.init();
    if (not state.ready) then
        say(state.error);
    end
end);

ashita.events.register('unload', 'cartographyxi_unload', function ()
    settings.save();
    mapimage.release(state.image);
    state.image = nil;
end);

ashita.events.register('command', 'cartographyxi_command', function (e)
    local args = e.command:args();
    if (#args == 0 or (args[1]:lower() ~= '/cartographyxi' and args[1]:lower() ~= '/cxi')) then
        return;
    end
    e.blocked = true;

    if (#args == 1) then
        config.visible = not config.visible;
        queue_save();
    elseif (args[2]:lower() == 'reset') then
        config.window.x, config.window.y, config.window.w, config.window.h = 100, 100, 500, 500;
        config.visible = true;
        state.place_window = true;
        state.view.follow = true;
        queue_save();
    elseif (args[2]:lower() == 'settings') then
        state.settings_open[1] = not state.settings_open[1];
    else
        say('/cxi shows or hides the map. /cxi settings opens the settings. /cxi reset puts the window back where it started.');
    end
end);

local function is_down(key)
    return bit.band(ffi.C.GetKeyState(key), 0x8000) ~= 0;
end

---Stores a recorded bind. Another action using the same keys loses them.
local function finish_recording()
    local action, keys = state.recording.action, state.recording.keys;
    for _, other in ipairs(ACTIONS) do
        if (keybinds.same(binds[other.key], keys)) then
            set_bind(other.key, {});
        end
    end
    set_bind(action, keys);
    state.recording = nil;
end

local function typing()
    local open = AshitaCore:GetChatManager():IsInputOpen();
    return (open ~= 0 and open ~= false) or imgui.GetIO().WantTextInput;
end

ashita.events.register('key', 'cartographyxi_key', function (e)
    local key, down, held = keybinds.read_event(e.wparam, e.lparam);

    if (state.recording ~= nil) then
        e.blocked = true;
        local result = keybinds.record(state.recording.keys, key, down);
        if (result == 'done') then
            finish_recording();
        elseif (result == 'cancel') then
            state.recording = nil;
        end
        return;
    end

    if (e.blocked or not down or typing()) then
        return;
    end
    local action = keybinds.find(binds, key, is_down);
    if (action == nil) then
        return;
    end
    e.blocked = true;

    if (action == 'toggle') then
        -- Holding the keys must not make the map flicker.
        if (not held) then
            config.visible = not config.visible;
            queue_save();
        end
    elseif (config.visible) then
        view.set_zoom(state.view, state.view.zoom * view.ZOOM_STEP ^ (action == 'zoom_in' and 1 or -1));
        config.zoom = state.view.zoom;
        queue_save();
    end
end);

ashita.events.register('d3d_present', 'cartographyxi_present', function ()
    if (state.save_at ~= nil and os.clock() >= state.save_at) then
        state.save_at = nil;
        settings.save();
    end
    if (not config.visible and not state.settings_open[1]) then
        return;
    end

    -- Nothing to show while zoning or logged out.
    local player = mapdata.player();
    if (player == nil) then
        return;
    end
    if (config.visible) then
        if (state.ready) then
            update_map(player);
        end
        draw_window(player);
    end
    draw_settings();
end);
