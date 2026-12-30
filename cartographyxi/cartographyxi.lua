addon.name      = 'cartographyxi';
addon.author    = 'greasydeal';
addon.version   = '0.47';
addon.desc      = 'Shows the current zone\'s map and your position in a resizable, zoomable, see-through window.';
addon.link      = 'https://github.com/greasydeal/CartographyXI';

require 'common';

local bit = require 'bit';
local ffi = require 'ffi';
local chat = require 'chat';
local controller = require 'controller';
local imgui = require 'imgui';
local settings = require 'settings';
local keybinds = require 'keybinds';
local mapdata = require 'mapdata';
local mapimage = require 'mapimage';
local notes = require 'notes';
local regions = require 'regions';
local view = require 'view';

ffi.cdef[[ short __stdcall GetKeyState(int key); ]];

local FLOOR_CHECK_SECONDS = 0.5;
local SAVE_DELAY_SECONDS = 2;
local SHAPES = { 'Arrow', 'Circle', 'Square', 'Diamond' };
local ZOOM_MODES = {
    { key = 'saved', label = 'Use the zoom saved for that map' },
    { key = 'same', label = 'Keep the same zoom number' },
    { key = 'scale', label = 'Match real distances (the zoom number changes)' },
};
local MAP_SOURCES = {
    { key = 'pivot', label = 'XIPivot' },
    { key = 'game', label = 'Original' },
};
local MARKER_SIZE = 6;
local LABEL_OPACITY = 0.3; -- The backing behind labels on a map.
local MARKER_COLOR = { 1.0, 0.3, 0.25, 1.0 };
local MARKER_SHAPES = { 'Circle', 'Square', 'Diamond' };
local NOTE_LENGTH = 200;
local NOTEPAD_LENGTH = 16384;
local ZOOM_PRESETS = { 1, 3, 5 };
local SLIDER_MIN, SLIDER_MAX = 95, 160;
local MIN_WINDOW = 150;
local HOLD_DELAY_SECONDS = 0.4;
local HOLD_ZOOM_PER_SECOND = 8;
local ACTIONS = {
    { key = 'toggle', label = 'Show or hide' },
    { key = 'zoom_in', label = 'Zoom in' },
    { key = 'zoom_out', label = 'Zoom out' },
};

local defaults = T{
    visible = true,
    map_opacity = 0.8,
    show_toolbar = true,
    toolbar_bottom = false, -- Put the toolbar under the map instead of over it.
    toolbar_opacity = 0.35, -- Background behind the controls above the map.
    background_opacity = 0.35, -- Background behind the map.
    same_as_toolbar = true, -- Use the toolbar's background opacity behind the map too.
    zoom = 1.5, -- The zoom of the last map shown.
    zooms = T{ }, -- Zoom of each map, by zone and floor.
    zoom_mode = 'same', -- How a new map gets its zoom. See ZOOM_MODES.
    map_source = 'pivot', -- Where map images come from. See MAP_SOURCES.
    map_sources = T{ }, -- Maps with a choice of their own, by zone and floor.
    pixels_per_yalm = 0, -- The size to match. 0 until a map has been shown.
    follow_on_open = true, -- Turn Follow me back on each time the map is opened.
    show_party = true,
    show_alliance = true,
    far_members = false, -- Ask the server where members are who are too far off to be loaded.
    show_markers = true,
    party_color = T{ 0.3, 0.75, 1.0, 1.0 },
    alliance_color = T{ 0.4, 0.95, 0.45, 1.0 },
    window = T{ x = 100, y = 100, w = 700, h = 600 },
    marker = T{
        shape = 'Circle',
        size = 4,
        fill = true,
        fill_color = T{ 1.0, 0.85, 0.1, 1.0 },
        outline = true,
        outline_color = T{ 0.0, 0.0, 0.0, 1.0 },
        outline_width = 2,
    },
    keys = T{ toggle = '77', zoom_in = '188', zoom_out = '190' }, -- Virtual key codes: M, comma and period.
    buttons = T{ toggle = '', zoom_in = '', zoom_out = '' }, -- Controller button codes.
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

    -- Version 0.14 had only two zoom modes.
    if (s.match_zoom ~= nil) then
        s.zoom_mode = s.match_zoom and 'scale' or 'saved';
        s.match_zoom = nil;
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
    find_player = true,
    mouse = nil,
    area = nil,
    settings_open = { false },
    notepad_open = { false },
    notes = nil, -- What is written on the map being shown: { id, text, markers, unsaved_text, unsaved_markers }.
    notes_save_at = nil,
    editor = nil, -- While a marker is being added or edited: { marker, is_new, note, place }.
    hover = nil, -- Where the mouse is over the map: { x, y }.
    toolbar_height = 0, -- How tall the controls above the map were last drawn.
    note_cache = {}, -- What is written on each map opened so far, shared by every window showing it.
    browse = nil, -- The map the main window shows in place of the player's, when the player picked another.
    live_view = nil, -- While browsing, the view of the player's own map, to go back to.
    fit = false, -- Fit the whole map in the window when it is next drawn.
    windows = {}, -- The extra map windows, each with the same fields as the ones above that the map is drawn from.
    menu_open = { false },
    menu_place = nil,
    on_menu_button = false, -- Whether the mouse is over the button that opens the list of maps.
    menu = nil, -- Every map, grouped by region. Built the first time it is needed.
    announced = false, -- Whether the chat line saying how to open the map has been printed.
    recording = nil, -- While a bind is being set: { kind, action, keys }.
    held_zoom = nil, -- While a controller zoom bind is held: { action, last, starts }.
    view = view.new(config.zoom),
};

local function map_id(entry)
    return ('%d_%d'):format(entry.zone, entry.floor);
end

---Stores how large a yalm is on screen, for matching the zoom of the next map.
local function remember_scale()
    if (state.entry ~= nil) then
        config.pixels_per_yalm = state.view.zoom * view.units_per_yalm(state.entry);
    end
end

---Picks the zoom for the map being shown, in the way the player chose.
local function restore_zoom()
    if (state.browse ~= nil) then
        return;
    end
    local entry = state.entry;
    if (entry ~= nil and config.zoom_mode == 'scale' and config.pixels_per_yalm > 0) then
        -- The stored size stays as it is, so a map that hits a zoom limit does not affect the ones after it.
        view.set_zoom(state.view, config.pixels_per_yalm / view.units_per_yalm(entry));
    else
        local saved = entry ~= nil and config.zoom_mode == 'saved' and config.zooms[map_id(entry)];
        view.set_zoom(state.view, saved or config.zoom);
        remember_scale();
    end
    config.zoom = state.view.zoom;
end

local function say(text)
    print(chat.header(addon.name):append(chat.message(text)));
end

---Reads the saved binds of one kind: 'keys' for the keyboard or 'buttons' for a controller.
local function load_binds(kind)
    local result = {};
    for _, action in ipairs(ACTIONS) do
        result[action.key] = keybinds.from_text(config[kind][action.key]);
    end
    return result;
end

local binds = { keys = load_binds('keys'), buttons = load_binds('buttons') };

local function queue_save()
    state.save_at = os.clock() + SAVE_DELAY_SECONDS;
end

---Saves the current zoom for the map being shown.
local function remember_zoom()
    if (state.browse ~= nil) then
        return;
    end
    config.zoom = state.view.zoom;
    if (state.entry ~= nil) then
        config.zooms[map_id(state.entry)] = state.view.zoom;
    end
    remember_scale();
    queue_save();
end

local function set_zoom(zoom)
    view.set_zoom(state.view, zoom);
    remember_zoom();
end

---Loads the image of every map on screen again on the next frame, without moving the views.
local function reload_image()
    state.map_key = nil;
    state.next_check = 0;
    for _, window in ipairs(state.windows) do
        window.reload = true;
    end
end

---Shows another map in the main window, whole, until the player goes back to their own.
local function browse(entry)
    if (state.browse == nil) then
        state.live_view = state.view;
    end
    state.view = view.new(config.zoom);
    state.view.follow = false;
    state.browse, state.fit = entry, true;
    reload_image();
end

---Goes back to the player's own map.
local function go_home()
    if (state.browse == nil) then
        return;
    end
    state.view, state.live_view = state.live_view, nil;
    state.browse, state.fit = nil, false;
    state.find_player = true;
    reload_image();
end

---Shows a map in the main window. Picking the one the player is on goes back to following them there.
local function view_map(entry, player)
    local floor = entry.zone == player.zone and mapdata.floor(player) or nil;
    if (floor ~= nil and mapdata.entry(player.zone, floor) == entry) then
        go_home();
    elseif (entry ~= state.browse) then
        browse(entry);
    end
end

local function toggle_map()
    config.visible = not config.visible;
    if (config.visible) then
        go_home();
        if (config.follow_on_open) then
            state.view.follow = true;
        end
    end
    queue_save();
end

local function save_notes()
    state.notes_save_at = nil;
    local function save(n, flag, func, value)
        if (n[flag]) then
            local ok, err = func(n.id, value);
            n[flag] = false;
            if (not ok) then
                say(err);
            end
        end
    end
    for _, n in pairs(state.note_cache) do
        save(n, 'unsaved_text', notes.save_text, n.text);
        save(n, 'unsaved_markers', notes.save_markers, n.markers);
    end
end

---`flag` says what changed: 'unsaved_text' or 'unsaved_markers'.
local function queue_notes(n, flag)
    n[flag] = true;
    state.notes_save_at = os.clock() + SAVE_DELAY_SECONDS;
end

---Returns the notes of a map, read from its files unless they hold changes not yet written or being made.
local function notes_for(entry)
    local id = map_id(entry);
    local n = state.note_cache[id] or { id = id };
    state.note_cache[id] = n;
    if (not n.unsaved_text) then
        n.text = notes.load_text(id);
    end
    if (not n.unsaved_markers and not (state.editor ~= nil and state.editor.notes == n)) then
        n.markers = notes.load_markers(id);
    end
    return n;
end

---Swaps the main window to the notes of another map.
local function load_notes(entry)
    save_notes();
    if (state.editor ~= nil and state.editor.popup == nil) then
        state.editor = nil;
    end
    state.notes = entry ~= nil and notes_for(entry) or nil;
end

local function toggle_notepad()
    state.notepad_open[1] = not state.notepad_open[1];
    -- The file may have been edited outside the game.
    if (state.notepad_open[1] and state.notes ~= nil and not state.notes.unsaved_text) then
        state.notes.text = notes.load_text(state.notes.id);
    end
end

---Swaps to another map. Must run before the window is drawn: a texture already queued for drawing can't be freed.
local function set_map(entry, image, message)
    mapimage.release(state.image);
    local same_map = entry ~= nil and entry == state.entry;
    state.entry, state.image, state.message = entry, image, message;
    if (not same_map) then
        -- Another map the player picked is shown as a whole, not at their position.
        state.find_player = state.browse == nil;
        restore_zoom();
        load_notes(entry);
    end
end

local function load_image(entry)
    local source = config.map_sources[map_id(entry)] or config.map_source;
    return mapimage.load(entry.dat, source == 'pivot');
end

---Loads the right map when the zone or floor changes.
local function update_map(player)
    local now = os.clock();
    if (now < state.next_check) then
        return;
    end
    state.next_check = now + FLOOR_CHECK_SECONDS;

    local entry, key, floor = state.browse, nil, nil;
    if (entry ~= nil) then
        key = 'other ' .. map_id(entry);
    else
        floor = mapdata.floor(player);
        if (floor == nil) then
            return;
        end
        key = player.zone * 65536 + floor;
    end
    if (key == state.map_key) then
        return;
    end
    state.map_key = key;

    entry = entry or mapdata.entry(player.zone, floor);
    if (entry == nil) then
        set_map(nil, nil, ('The game has no map for this area. (zone %d, floor %d)'):format(player.zone, floor));
        return;
    end

    local image, err = load_image(entry);
    set_map(entry, image, err);
end

local function opacity_slider(label, key, format)
    local value = { config[key] * 100 };
    if (imgui.SliderFloat(label, value, 0, 100, format)) then
        config[key] = math.max(0, math.min(1, value[1] / 100));
        queue_save();
    end
end

---A button that puts one setting back to its default. Returns true when pressed.
local function default_button(id)
    imgui.SameLine();
    return imgui.Button('Default##' .. id);
end

local function size_slider(label, key)
    local value = { config.window[key] };
    if (imgui.SliderInt(label, value, MIN_WINDOW, 2000)) then
        config.window[key] = math.max(MIN_WINDOW, value[1]);
        state.place_window = true;
        queue_save();
    end
    if (default_button(key)) then
        config.window[key] = defaults.window[key];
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
    if (imgui.Button('Default##marker')) then
        config.marker = copy(defaults.marker);
        queue_save();
    end
end

local function draw_party_settings()
    imgui.Text('Party and alliance markers');
    local far = { config.far_members };
    if (imgui.Checkbox('Show members anywhere in the zone', far)) then
        config.far_members = far[1];
        queue_save();
    end
    imgui.TextWrapped('Asks the server for positions, as the game\'s own map does, at most every 5 seconds.');
    for i, group in ipairs({ { 'Party color', 'party_color' }, { 'Alliance color', 'alliance_color' } }) do
        if (i > 1) then
            imgui.SameLine();
        end
        if (imgui.ColorEdit4(group[1], config[group[2]], ImGuiColorEditFlags_NoInputs)) then
            queue_save();
        end
    end
end

local function set_bind(kind, action, keys)
    binds[kind][action] = keys;
    config[kind][action] = keybinds.to_text(keys);
    queue_save();
end

local function draw_binds(kind, title, prompt)
    imgui.Text(title);
    for _, action in ipairs(ACTIONS) do
        local id = '##' .. kind .. '_' .. action.key;
        local r = state.recording;
        local recording = r ~= nil and r.kind == kind and r.action == action.key;
        if (imgui.Button((recording and 'Cancel' or 'Set') .. id)) then
            state.recording = not recording and { kind = kind, action = action.key, keys = {} } or nil;
        end
        imgui.SameLine();
        if (imgui.Button('Clear' .. id)) then
            set_bind(kind, action.key, {});
            state.recording = nil;
        end
        imgui.SameLine();
        local text = keybinds.describe(binds[kind][action.key]);
        if (recording) then
            text = #r.keys > 0 and keybinds.describe(r.keys) or prompt;
        end
        imgui.Text(action.label .. ': ' .. text);
    end
end

local function draw_zoom_slider()
    local zoom = { state.view.zoom };
    if (imgui.SliderFloat('##zoom', zoom, view.MIN_ZOOM, view.MAX_ZOOM, 'Zoom %.2fx')) then
        set_zoom(zoom[1]);
    end
end

local function draw_follow()
    local follow = { state.view.follow };
    if (imgui.Checkbox('Follow me', follow)) then
        state.view.follow = follow[1];
    end
end

local function draw_whole_map()
    if (imgui.Button('Show whole map') and state.area ~= nil) then
        view.fit(state.view, state.area);
        remember_zoom();
    end
end

local function tooltip(text)
    imgui.BeginTooltip();
    imgui.TextUnformatted(text);
    imgui.EndTooltip();
end

local function show_checkbox(label, key)
    local show = { config[key] };
    if (imgui.Checkbox(label, show)) then
        config[key] = show[1];
        queue_save();
    end
end

---Lets the player pick the image for just the map being shown. Default follows the settings window.
---`place` makes room for each button, given its label.
local function draw_map_source(place)
    local id = map_id(state.entry);
    local function option(label, choice)
        place(label);
        if (imgui.RadioButton(label .. '##map', config.map_sources[id] == choice) and config.map_sources[id] ~= choice) then
            config.map_sources[id] = choice;
            queue_save();
            reload_image();
        end
    end
    option('Default', nil);
    for _, source in ipairs(MAP_SOURCES) do
        option(source.label, source.key);
    end
end

---Returns what is bound to an action, such as 'M or Back', or nil when nothing is.
local function bound_to(action)
    local names = {};
    for _, kind in ipairs({ 'keys', 'buttons' }) do
        if (#binds[kind][action] > 0) then
            table.insert(names, keybinds.describe(binds[kind][action]));
        end
    end
    return #names > 0 and table.concat(names, ' or ') or nil;
end

---The reminders for the map's top right corner: how to close it and zoom it, leaving out what nothing is bound to.
local function bind_hints()
    local hints = {};
    for _, hint in ipairs({ { 'toggle', 'close' }, { 'zoom_in', 'zoom in' }, { 'zoom_out', 'zoom out' } }) do
        local names = bound_to(hint[1]);
        if (names ~= nil) then
            table.insert(hints, ('Press %s to %s'):format(names, hint[2]));
        end
    end
    return hints;
end

---Draws the controls above the map: Settings on the right, everything else on the left.
---Controls that don't fit beside each other in a narrow window continue on the next row.
local function draw_toolbar(width)
    local style = imgui.GetStyle();
    local gap = style.ItemSpacing.x;
    local function text_width(text)
        return (imgui.CalcTextSize(text));
    end
    local function button_width(text)
        return text_width(text) + style.FramePadding.x * 2;
    end
    ---The width of a checkbox or radio button.
    local function check_width(text)
        return imgui.GetFrameHeight() + style.ItemInnerSpacing.x + text_width(text);
    end

    local settings_width = button_width('Settings');
    local right, used = width, 0; -- Where the current row has to end, and how much of it is taken.
    local right_item = nil;

    ---Keeps the right end of the current row for one item, which is drawn once the row is full.
    local function reserve_right(item_width, draw)
        right = width - item_width - gap;
        right_item = function ()
            imgui.SameLine(width - item_width);
            draw();
        end
    end

    local function end_row()
        if (right_item ~= nil) then
            right_item();
        end
        right_item, right, used = nil, width, 0;
    end

    ---Makes room for the next control, on this row if it fits.
    local function place(item_width)
        if (used > 0 and used + gap + item_width <= right) then
            imgui.SameLine();
            used = used + gap + item_width;
            return;
        elseif (used > 0) then
            end_row();
        end
        used = item_width;
    end

    ---The width of checkboxes or radio buttons side by side.
    local function group_width(labels)
        local group = 0;
        for i, label in ipairs(labels) do
            group = group + check_width(label) + (i > 1 and gap or 0);
        end
        return group;
    end

    ---Starts a new row if a group of this width would be split, unless one row can't hold it at all.
    local function keep_together(group)
        if (used > 0 and used + gap + group > right) then
            end_row();
        end
    end

    -- Down the right side: Settings, Notepad and Follow me, with the ends swapped when the toolbar is at the bottom.
    local follow_width = check_width('Follow me');
    local first = { width = settings_width, draw = function ()
        if (imgui.Button('Settings', { settings_width, 0 })) then
            state.settings_open[1] = not state.settings_open[1];
        end
    end };
    local last = { width = follow_width, draw = draw_follow };
    if (config.toolbar_bottom and SLIDER_MIN + gap + follow_width <= width) then
        first, last = last, first;
    end
    reserve_right(first.width, first.draw);

    -- The two sliders share the space that the buttons leave.
    local buttons_width = gap + button_width('Show whole map');
    for _, preset in ipairs(ZOOM_PRESETS) do
        buttons_width = buttons_width + gap + button_width(preset .. 'x');
    end
    local slider = math.max(SLIDER_MIN, math.min(SLIDER_MAX, (right - buttons_width - gap) / 2));
    slider = math.min(slider, right);

    place(slider);
    imgui.SetNextItemWidth(slider);
    draw_zoom_slider();
    for _, preset in ipairs(ZOOM_PRESETS) do
        place(button_width(preset .. 'x'));
        if (imgui.Button(preset .. 'x')) then
            set_zoom(preset);
        end
    end
    place(button_width('Show whole map'));
    draw_whole_map();

    end_row();

    -- Opacity and the choice of map images have a row of their own, with Notepad under Settings.
    reserve_right(settings_width, function ()
        if (imgui.Button('Notepad', { settings_width, 0 })) then
            toggle_notepad();
        end
    end);
    place(slider);
    imgui.SetNextItemWidth(slider);
    opacity_slider('##opacity', 'map_opacity', 'Opacity %.0f%%');
    if (state.entry ~= nil) then
        local labels = { 'Default' };
        for _, source in ipairs(MAP_SOURCES) do
            table.insert(labels, source.label);
        end
        keep_together(group_width(labels));
        draw_map_source(function (label) place(check_width(label)); end);
    end
    end_row();

    -- The last one goes under Notepad, unless the window is too narrow to share that row.
    if (text_width('Indicators:') + gap + last.width <= width) then
        reserve_right(last.width, last.draw);
    else
        place(last.width);
        last.draw();
    end

    local indicators = 'Indicators:';
    keep_together(text_width(indicators) + gap + group_width({ 'Party', 'Alliance', 'Markers' }));
    place(text_width(indicators));
    imgui.AlignTextToFramePadding();
    imgui.TextUnformatted(indicators);
    place(check_width('Party'));
    show_checkbox('Party', 'show_party');
    place(check_width('Alliance'));
    show_checkbox('Alliance', 'show_alliance');
    place(check_width('Markers'));
    show_checkbox('Markers', 'show_markers');
    if (imgui.IsItemHovered()) then
        tooltip('Your own markers. Right-click the map to add one, or right-click a marker to change it.');
    end

    end_row();
end

---Draws the separate settings window.
local function draw_settings()
    if (not state.settings_open[1]) then
        state.recording = nil;
        return;
    end
    if (imgui.Begin('CartographyXI Settings', state.settings_open, ImGuiWindowFlags_AlwaysAutoResize)) then
        local function background_setting(label, key, id)
            opacity_slider(label, key, '%.0f%%');
            if (default_button(id)) then
                config[key] = defaults[key];
                queue_save();
            end
        end
        background_setting('Toolbar background opacity', 'toolbar_opacity', 'toolbar');
        -- While it follows the toolbar, the map's slider is greyed out and shows the value in use.
        local follows = config.same_as_toolbar;
        imgui.BeginDisabled(follows);
        background_setting('Map background opacity', follows and 'toolbar_opacity' or 'background_opacity', 'background');
        imgui.EndDisabled();
        imgui.SameLine();
        local same = { config.same_as_toolbar };
        if (imgui.Checkbox('Same as toolbar', same)) then
            config.same_as_toolbar = same[1];
            queue_save();
        end

        imgui.Separator();
        imgui.Text('Toolbar position');
        for i, choice in ipairs({ { 'Top', false }, { 'Bottom', true } }) do
            if (i > 1) then
                imgui.SameLine();
            end
            if (imgui.RadioButton(choice[1], config.toolbar_bottom == choice[2])) then
                config.toolbar_bottom = choice[2];
                queue_save();
            end
        end

        imgui.Separator();
        imgui.Text('Window size');
        size_slider('Width', 'w');
        size_slider('Height', 'h');

        imgui.Separator();
        imgui.Text('Map images');
        for i, source in ipairs(MAP_SOURCES) do
            if (i > 1) then
                imgui.SameLine();
            end
            if (imgui.RadioButton(source.label, config.map_source == source.key)) then
                config.map_source = source.key;
                queue_save();
                reload_image();
            end
        end

        imgui.Separator();
        imgui.Text('Follow me when the map is opened');
        for _, choice in ipairs({ { 'Always turn it back on', true }, { 'Leave it as I left it', false } }) do
            if (imgui.RadioButton(choice[1], config.follow_on_open == choice[2])) then
                config.follow_on_open = choice[2];
                queue_save();
            end
        end

        imgui.Separator();
        imgui.Text('Zoom when the map changes');
        for _, mode in ipairs(ZOOM_MODES) do
            if (imgui.RadioButton(mode.label, config.zoom_mode == mode.key)) then
                config.zoom_mode = mode.key;
                queue_save();
            end
        end

        imgui.Separator();
        draw_marker_settings();

        imgui.Separator();
        draw_party_settings();

        imgui.Separator();
        draw_binds('keys', 'Key binds', 'Hold your keys, then let go...');

        imgui.Separator();
        draw_binds('buttons', 'Controller binds', 'Hold your buttons, then let go...');

        imgui.Separator();
        if (imgui.Button('Reset to defaults')) then
            -- Raises the settings event below, which swaps in the new settings.
            settings.reset();
            state.view.follow = true;
        end
    end
    imgui.End();
end

local function map_name(entry)
    local name = AshitaCore:GetResourceManager():GetString('zones.names', entry.zone);
    if (name == nil or name == '') then
        name = ('zone %d'):format(entry.zone);
    end
    if (#mapdata.zone_maps(entry.zone) > 1) then
        name = ('%s (map %d)'):format(name, entry.number);
    end
    return name;
end

local function zone_name(zone)
    local name = AshitaCore:GetResourceManager():GetString('zones.names', zone);
    return (name ~= nil and name ~= '') and name or ('zone %d'):format(zone);
end

---Draws the notepad: free text for the map being shown.
local function draw_notepad()
    if (not state.notepad_open[1]) then
        return;
    end
    local title = 'Notepad';
    if (state.entry ~= nil) then
        title = ('Notepad - %s'):format(map_name(state.entry));
    end
    imgui.SetNextWindowSize({ 380, 320 }, ImGuiCond_FirstUseEver);
    if (imgui.Begin(title .. '###cartographyxi_notepad', state.notepad_open)) then
        local n = state.notes;
        if (n == nil) then
            imgui.TextWrapped('There is no map here to write notes for.');
        else
            -- Each map needs its own box: one still being typed in when the map changes would keep the old text.
            local buffer = { n.text };
            local size = math.max(NOTEPAD_LENGTH, #n.text + 4096);
            imgui.InputTextMultiline('##notepad_' .. n.id, buffer, size, { -1, -1 }, ImGuiInputTextFlags_AllowTabInput);
            if (buffer[1] ~= n.text) then
                n.text = buffer[1];
                queue_notes(n, 'unsaved_text');
            end
        end
    end
    imgui.End();
end

---Returns the player's marker under a screen position, if any. The last one drawn is on top.
local function marker_at(pane, area, x, y)
    if (pane.notes == nil or not config.show_markers) then
        return nil;
    end
    for i = #pane.notes.markers, 1, -1 do
        local m = pane.notes.markers[i];
        local sx, sy = view.map_to_screen(pane.view, area, m.x, m.y);
        if (math.abs(x - sx) <= MARKER_SIZE + 2 and math.abs(y - sy) <= MARKER_SIZE + 2) then
            return m;
        end
    end
end

---Opens the marker editor for the marker under the mouse, or for a new one there.
local function edit_marker(pane, area, x, y)
    local marker = marker_at(pane, area, x, y);
    local is_new = marker == nil;
    if (is_new) then
        local mx, my = view.screen_to_map(pane.view, area, x, y);
        if (mx < 0 or my < 0 or mx > view.MAP_SIZE or my > view.MAP_SIZE) then
            return;
        end
        marker = { x = mx, y = my, shape = 'Diamond', color = { unpack(MARKER_COLOR) }, show = true, note = '' };
        config.show_markers = true;
    end
    -- Open towards the middle of the map, so the editor doesn't run off the screen.
    local place = {
        x = x, y = y,
        pivot = { x > area.x + area.w / 2 and 1 or 0, y > area.y + area.h / 2 and 1 or 0 },
    };
    state.editor = {
        marker = marker, is_new = is_new, place = place,
        notes = pane.notes, popup = pane ~= state and pane or nil,
    };
end

local function draw_marker_editor()
    local editor = state.editor;
    if (editor == nil) then
        return;
    end
    local m, place = editor.marker, editor.place;
    local open, changed = { true }, false;
    if (place ~= nil) then
        local dx, dy = place.pivot[1] == 1 and -15 or 15, place.pivot[2] == 1 and -15 or 15;
        imgui.SetNextWindowPos({ place.x + dx, place.y + dy }, ImGuiCond_Always, place.pivot);
        editor.place = nil;
    end

    if (imgui.Begin('Map marker', open, bit.bor(ImGuiWindowFlags_AlwaysAutoResize, ImGuiWindowFlags_NoCollapse))) then
        if (place ~= nil) then
            imgui.SetKeyboardFocusHere();
        end
        local buffer = { m.note };
        imgui.SetNextItemWidth(260);
        imgui.InputText('Note', buffer, NOTE_LENGTH);
        if (buffer[1] ~= m.note) then
            m.note, changed = buffer[1], true;
        end
        for i, shape in ipairs(MARKER_SHAPES) do
            if (i > 1) then
                imgui.SameLine();
            end
            if (imgui.RadioButton(shape .. '##note', m.shape == shape)) then
                m.shape, changed = shape, true;
            end
        end
        imgui.SameLine();
        if (imgui.ColorEdit4('Color##note', m.color, ImGuiColorEditFlags_NoInputs)) then
            changed = true;
        end
        local show = { m.show };
        if (imgui.Checkbox('Show the note on the map', show)) then
            m.show, changed = show[1], true;
        end

        if (editor.is_new) then
            if (imgui.Button('Add marker')) then
                table.insert(editor.notes.markers, m);
                changed, editor.is_new = true, false;
                open[1] = false;
            end
            imgui.SameLine();
            if (imgui.Button('Cancel##note')) then
                open[1] = false;
            end
        else
            if (imgui.Button('Done')) then
                open[1] = false;
            end
            imgui.SameLine();
            if (imgui.Button('Delete marker')) then
                for i, other in ipairs(editor.notes.markers) do
                    if (other == m) then
                        table.remove(editor.notes.markers, i);
                        break;
                    end
                end
                changed, open[1] = true, false;
            end
        end
    end
    imgui.End();

    if (changed and not editor.is_new) then
        queue_notes(editor.notes, 'unsaved_markers');
    end
    if (not open[1]) then
        state.editor = nil;
    end
end

---Pans with a left drag and zooms with the wheel. Runs right after the invisible button covering the map.
local function handle_mouse(pane, area)
    local mx, my = imgui.GetMousePos();
    if (imgui.IsItemActive()) then
        if (pane.mouse ~= nil) then
            view.pan(pane.view, mx - pane.mouse.x, my - pane.mouse.y);
        end
        pane.mouse = { x = mx, y = my };
    else
        pane.mouse = nil;
    end

    local hovered = imgui.IsItemHovered();
    pane.hover = hovered and { x = mx, y = my } or nil;
    if (hovered and pane.image ~= nil and imgui.IsMouseClicked(ImGuiMouseButton_Right)) then
        edit_marker(pane, area, mx, my);
    end

    local wheel = imgui.GetIO().MouseWheel;
    if (wheel ~= 0 and hovered) then
        view.zoom_at(pane.view, area, wheel, mx, my);
        if (pane == state) then
            remember_zoom();
        end
    end
end

local BLACK, WHITE = { 0, 0, 0, 1 }, { 1, 1, 1, 1 };

local function to_color(c)
    local function byte(v)
        return math.floor(math.max(0, math.min(1, v)) * 255 + 0.5);
    end
    return imgui.col32(byte(c[4]), byte(c[1]), byte(c[2]), byte(c[3]));
end

---Draws a marker with the look `m`, laid out like the player marker settings. Only the arrow turns.
local function draw_marker(draw, m, x, y, yaw)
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

---Writes a label on a map, on a faint backing so it can be read over any part of it.
local function draw_label(draw, x, y, text)
    local w, h = imgui.CalcTextSize(text);
    draw:AddRectFilled({ x - 3, y - 1 }, { x + w + 3, y + h + 1 }, to_color({ 0, 0, 0, LABEL_OPACITY }));
    draw:AddText({ x + 1, y + 1 }, to_color(BLACK), text);
    draw:AddText({ x, y }, to_color(WHITE), text);
end

local function draw_note_markers(draw, pane, area)
    local function one(m)
        local x, y = view.map_to_screen(pane.view, area, m.x, m.y);
        draw_marker(draw, {
            shape = m.shape, size = MARKER_SIZE, fill = true, fill_color = m.color,
            outline = true, outline_color = BLACK, outline_width = 2,
        }, x, y, 0);
        if (m.show and m.note ~= '') then
            local tx, ty = x + MARKER_SIZE + 4, y - select(2, imgui.CalcTextSize(m.note)) / 2;
            draw_label(draw, tx, ty, m.note);
        end
    end
    for _, m in ipairs(pane.notes.markers) do
        one(m);
    end
    -- A marker being added shows up right away.
    if (state.editor ~= nil and state.editor.is_new and state.editor.notes == pane.notes) then
        one(state.editor.marker);
    end
end

---Whether a player is on a map of the zone they are in.
local function on_map(position, entry)
    local floor = mapdata.floor(position);
    return floor ~= nil and mapdata.entry(entry.zone, floor) == entry;
end

---Draws party and alliance members who are on the map being shown. Returns the name of one under the mouse.
local function draw_members(draw, pane, area)
    if (not config.show_party and not config.show_alliance) then
        return nil;
    end
    local hovered = nil;
    local size = config.marker.size;
    for _, member in ipairs(mapdata.members(pane.entry.zone)) do
        local show = config.show_party;
        if (member.alliance) then
            show = config.show_alliance;
        end
        if (show and on_map(member, pane.entry)) then
            local x, y = view.map_to_screen(pane.view, area, view.world_to_map(pane.entry, member.x, member.y));
            draw_marker(draw, {
                shape = 'Circle', size = size, fill = true,
                fill_color = member.alliance and config.alliance_color or config.party_color,
                outline = true, outline_color = BLACK, outline_width = 2,
            }, x, y, 0);
            local mouse = pane.hover;
            if (mouse ~= nil and math.abs(mouse.x - x) <= size + 2 and math.abs(mouse.y - y) <= size + 2) then
                hovered = member.name;
            end
        end
    end
    return hovered;
end

local function draw_map(pane, area, player)
    local draw = imgui.GetWindowDrawList();
    local v, entry = pane.view, pane.entry;
    if (pane.fit) then
        view.fit(v, area);
        pane.fit = false;
    end
    local same_zone = player ~= nil and player.zone == entry.zone;
    local px, py;
    -- The player's own map is picked by their floor already. Any other map has to be checked against it.
    if (same_zone and ((pane == state and state.browse == nil) or on_map(player, entry))) then
        px, py = view.world_to_map(entry, player.x, player.y);
        -- A new map starts at the player even when not following, as the old position means nothing on it.
        if (v.follow or pane.find_player) then
            view.follow(v, area, px, py);
            pane.find_player = false;
        end
    end

    draw:PushClipRect({ area.x, area.y }, { area.x + area.w, area.y + area.h }, true);

    local x1, y1 = view.map_to_screen(v, area, 0, 0);
    local x2, y2 = view.map_to_screen(v, area, view.MAP_SIZE, view.MAP_SIZE);
    local tint = imgui.col32(math.floor(config.map_opacity * 255), 255, 255, 255);
    draw:AddImage(pane.image.id, { x1, y1 }, { x2, y2 }, { 0, 0 }, { 1, 1 }, tint);

    if (config.show_markers and pane.notes ~= nil) then
        draw_note_markers(draw, pane, area);
    end
    local name = same_zone and draw_members(draw, pane, area) or nil;
    if (px ~= nil) then
        local sx, sy = view.map_to_screen(v, area, px, py);
        draw_marker(draw, config.marker, sx, sy, player.yaw);
    end

    draw:PopClipRect();

    local mouse = pane.hover;
    local marker = mouse ~= nil and marker_at(pane, area, mouse.x, mouse.y) or nil;
    if (name ~= nil) then
        tooltip(name);
    elseif (marker ~= nil and marker.note ~= '') then
        tooltip(marker.note);
    end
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

---Writes a line over the map, `right` pixels in from its right edge.
local function draw_over_map(area, text, right, y)
    local x = math.max(area.x, area.x + area.w - (imgui.CalcTextSize(text)) - right);
    local draw = imgui.GetWindowDrawList();
    draw:PushClipRect({ area.x, area.y }, { area.x + area.w, area.y + area.h }, true);
    draw_label(draw, x, y, text);
    draw:PopClipRect();
end

---The reminders over the map: how to close and zoom it in the top right corner, and how to add markers in the bottom right.
local function draw_map_hints(area, buttons_right, buttons_top)
    for i, hint in ipairs(bind_hints()) do
        draw_over_map(area, hint, 6, area.y + 4 + (i - 1) * (select(2, imgui.CalcTextSize(hint)) + 4));
    end
    if (state.image ~= nil) then
        local text = 'Right click to add or edit markers';
        local tw, th = imgui.CalcTextSize(text);
        -- Kept clear of the window's resize grip, which shares this corner.
        local right, y = 20, area.y + area.h - th - 4;
        -- Above the buttons when the map is too narrow to have them beside it.
        if (area.x + area.w - right - tw < buttons_right + 8) then
            y = buttons_top - th - 4;
        end
        draw_over_map(area, text, right, y);
    end
    if (state.browse ~= nil and state.entry ~= nil) then
        -- Says which map this is, under the buttons in the top left corner.
        local text = map_name(state.entry);
        local y = area.y + 4 + 2 * (imgui.GetFrameHeight() + 4);
        draw_over_map(area, text, area.w - 4 - (imgui.CalcTextSize(text)), y);
    end
end

---Fills part of the map window with the theme's window color, as see-through as asked.
local function fill_background(x, y, w, h, opacity)
    local r, g, b = imgui.GetStyleColorVec4(ImGuiCol_WindowBg);
    imgui.GetWindowDrawList():AddRectFilled({ x, y }, { x + w, y + h }, to_color({ r, g, b, opacity }));
end

local centered_buttons, floor_buttons; -- Defined below, and used by the extra windows too.

---The size of a button over the map.
local function map_button_size(label)
    return (imgui.CalcTextSize(label)) + 8, imgui.GetFrameHeight();
end

---A button over the map. Its click area must be made before the map's, or the map takes the clicks, and it must be
---painted after the map, or the map covers it. Returns whether it was clicked, and the function that paints it.
local function map_button(x, y, label, id, chosen)
    local w, h = map_button_size(label);
    imgui.SetCursorScreenPos({ x, y });
    local clicked = imgui.InvisibleButton(label .. (id or ''), { w, h });
    local color = (chosen and ImGuiCol_ButtonActive)
        or (imgui.IsItemHovered() and ImGuiCol_ButtonHovered or ImGuiCol_Button);
    return clicked, function ()
        local r, g, b, a = imgui.GetStyleColorVec4(color);
        local draw = imgui.GetWindowDrawList();
        draw:AddRectFilled({ x, y }, { x + w, y + h }, to_color({ r, g, b, a }));
        draw:AddText({ x + 4, y + (h - select(2, imgui.CalcTextSize(label))) / 2 }, to_color(WHITE), label);
    end
end

---Buttons over the top middle of a map, each { label, value, chosen }, in as many rows as fit, the first at `top`.
---Returns the value of the one clicked, if any, the function that paints them, and how many rows they take.
centered_buttons = function (area, buttons, id, top)
    local rows = { { width = 0 } };
    for _, button in ipairs(buttons) do
        local w = map_button_size(button.label);
        local row = rows[#rows];
        if (#row > 0 and row.width + 4 + w > area.w - 8) then
            row = { width = 0 };
            table.insert(rows, row);
        end
        row.width = row.width + (#row > 0 and 4 or 0) + w;
        button.w = w;
        table.insert(row, button);
    end

    local picked, paints = nil, {};
    for i, row in ipairs(rows) do
        local x = area.x + math.floor((area.w - row.width) / 2);
        local y = top + (i - 1) * (imgui.GetFrameHeight() + 4);
        for _, button in ipairs(row) do
            local clicked, paint = map_button(x, y, button.label, '##' .. id, button.chosen);
            table.insert(paints, paint);
            if (clicked) then
                picked = button.value;
            end
            x = x + button.w + 4;
        end
    end
    return picked, function ()
        for _, paint in ipairs(paints) do
            paint();
        end
    end, #rows;
end

---A button over the top middle of a map for each map of its zone, when it has more than one. Returns as
---`centered_buttons`, with the map picked.
floor_buttons = function (area, entry, id, top)
    local buttons = {};
    local maps = entry ~= nil and mapdata.zone_maps(entry.zone) or {};
    if (#maps > 1) then
        for _, map in ipairs(maps) do
            table.insert(buttons, { label = ('Map %d'):format(map.number), value = map, chosen = map == entry });
        end
    end
    return centered_buttons(area, buttons, id, top);
end

---The buttons over the map. Top left: hiding or showing the toolbar and, while it is hidden and the map has stopped
---following the player, following again. Top middle: the maps of the zone. Bottom left: the list of other maps and,
---while another map is shown, the way back. Returns the function that paints them, and the right and top edges of the
---bottom ones.
local function map_buttons(area, player)
    local paints = {};
    local function add(x, y, label)
        local clicked, paint = map_button(x, y, label);
        table.insert(paints, paint);
        return clicked;
    end
    local left, top = area.x + 4, area.y + 4;
    local row = imgui.GetFrameHeight() + 4;
    local toggle = config.show_toolbar and 'Hide toolbar' or 'Show toolbar';
    if (add(left, top, toggle)) then
        config.show_toolbar = not config.show_toolbar;
        queue_save();
    end
    if (not config.show_toolbar and not state.view.follow) then
        if (add(left, top + row, 'Follow me')) then
            state.view.follow = true;
        end
    end

    if (state.entry ~= nil) then
        -- In the top row when they fit between the button on the left and the reminder on the right, else below.
        local width = -4;
        for _, map in ipairs(mapdata.zone_maps(state.entry.zone)) do
            width = width + map_button_size(('Map %d'):format(map.number)) + 4;
        end
        local side = (map_button_size(toggle));
        for _, hint in ipairs(bind_hints()) do
            side = math.max(side, (imgui.CalcTextSize(hint)));
        end
        side = side + 12;
        local picked, paint = floor_buttons(area, state.entry, 'main', width <= area.w - 2 * side and top or top + 3 * row);
        table.insert(paints, paint);
        if (picked ~= nil) then
            view_map(picked, player);
        end
    end

    local w, h = map_button_size('Other maps');
    local x, y = left, area.y + area.h - h - 4;
    if (add(x, y, 'Other maps')) then
        state.menu_open[1] = not state.menu_open[1];
        state.menu_place = { x, y - 4 };
    end
    state.on_menu_button = imgui.IsItemHovered();
    x = x + w;
    if (state.browse ~= nil) then
        if (add(x + 4, y, 'My map')) then
            go_home();
        end
        x = x + 4 + map_button_size('My map');
    end
    return function ()
        for _, paint in ipairs(paints) do
            paint();
        end
    end, x, y;
end

---Draws the toolbar at a height in the window, and measures how tall it is.
local function show_toolbar(x, y, width)
    -- The background goes under the controls, so its height comes from the frame before.
    fill_background(x, y, width, state.toolbar_height, config.toolbar_opacity);
    draw_toolbar(width);
    local _, after = imgui.GetCursorScreenPos();
    state.toolbar_height = after - y;
end

local function draw_window(player)
    if (state.place_window) then
        imgui.SetNextWindowPos({ config.window.x, config.window.y }, ImGuiCond_Always);
        imgui.SetNextWindowSize({ config.window.w, config.window.h }, ImGuiCond_Always);
        state.place_window = false;
    end
    imgui.SetNextWindowSizeConstraints({ MIN_WINDOW, MIN_WINDOW }, { 10000, 10000 });
    -- The toolbar and the map each have their own background, so the window itself has none.
    imgui.SetNextWindowBgAlpha(0);
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 });

    local open = { true };
    local flags = bit.bor(ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoScrollWithMouse, ImGuiWindowFlags_NoCollapse);
    local shown = imgui.Begin('CartographyXI', open, flags);
    imgui.PopStyleVar();
    if (shown) then
        remember_window();
        local top_x, top_y = imgui.GetCursorScreenPos();
        local width, height = imgui.GetContentRegionAvail();
        if (not config.show_toolbar) then
            state.toolbar_height = 0;
        end
        local bottom = config.show_toolbar and config.toolbar_bottom;
        local x, y, w, h;
        if (bottom) then
            x, y, w, h = top_x, top_y, width, height - state.toolbar_height;
        else
            if (config.show_toolbar) then
                show_toolbar(top_x, top_y, width);
            end
            x, y = imgui.GetCursorScreenPos();
            w, h = imgui.GetContentRegionAvail();
        end
        if (w > 0 and h > 0) then
            local area = { x = x, y = y, w = w, h = h };
            state.area = area;
            fill_background(x, y, w, h, config.same_as_toolbar and config.toolbar_opacity or config.background_opacity);
            local paint_buttons, buttons_right, buttons_top = map_buttons(area, player);
            imgui.SetCursorScreenPos({ x, y });
            imgui.InvisibleButton('cartographyxi_map', { w, h });
            handle_mouse(state, area);
            if (state.image ~= nil) then
                draw_map(state, area, player);
            else
                imgui.SetCursorScreenPos({ x + 10, y + h / 2 });
                imgui.TextWrapped(state.error or state.message or 'Waiting for the map...');
            end
            draw_map_hints(area, buttons_right, buttons_top);
            paint_buttons();
        end
        if (bottom) then
            imgui.SetCursorScreenPos({ top_x, top_y + h });
            show_toolbar(top_x, top_y + h, width);
        end
    end
    imgui.End();

    if (not open[1]) then
        config.visible = false;
        queue_save();
    end
end

local function open_window(entry)
    local used = {};
    for _, window in ipairs(state.windows) do
        if (window.entry == entry) then
            window.focus = true;
            return;
        end
        used[window.number] = true;
    end
    -- Numbers name the windows for ImGui, which remembers where each was, so they are reused.
    local number = 1;
    while (used[number]) do
        number = number + 1;
    end
    local v = view.new(1);
    v.follow = false;
    table.insert(state.windows, {
        number = number, id = map_id(entry), entry = entry, view = v, open = { true }, fit = true, reload = true,
    });
end

---Shows another map in an extra window.
local function change_window(window, entry)
    if (entry ~= window.entry) then
        window.id, window.entry, window.fit, window.reload = map_id(entry), entry, true, true;
    end
end

---Frees closed windows and loads the images of new ones. Must run before anything is drawn, like `set_map`.
local function update_windows()
    for i = #state.windows, 1, -1 do
        local window = state.windows[i];
        if (not window.open[1]) then
            mapimage.release(window.image);
            if (state.editor ~= nil and state.editor.popup == window) then
                state.editor = nil;
            end
            table.remove(state.windows, i);
        elseif (window.reload) then
            mapimage.release(window.image);
            window.image, window.message = load_image(window.entry);
            window.notes = notes_for(window.entry);
            window.reload = false;
        end
    end
end

local function draw_extra_window(window, player)
    local offset = 30 * window.number;
    imgui.SetNextWindowPos({ config.window.x + offset, config.window.y + offset }, ImGuiCond_FirstUseEver);
    imgui.SetNextWindowSize({ 400, 420 }, ImGuiCond_FirstUseEver);
    imgui.SetNextWindowSizeConstraints({ MIN_WINDOW, MIN_WINDOW }, { 10000, 10000 });
    imgui.SetNextWindowBgAlpha(config.same_as_toolbar and config.toolbar_opacity or config.background_opacity);
    if (window.focus) then
        imgui.SetNextWindowFocus();
        window.focus = false;
    end
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 });
    local flags = bit.bor(ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoScrollWithMouse, ImGuiWindowFlags_NoCollapse);
    local title = ('%s###cartographyxi_window_%d'):format(map_name(window.entry), window.number);
    local shown = imgui.Begin(title, window.open, flags);
    imgui.PopStyleVar();
    if (shown) then
        local x, y = imgui.GetCursorScreenPos();
        local w, h = imgui.GetContentRegionAvail();
        if (w > 0 and h > 0) then
            local area = { x = x, y = y, w = w, h = h };
            -- The buttons over the map come first, or the map takes their clicks.
            local id = 'window_' .. window.number;
            local tools = { { label = 'Show whole map', value = 'whole' } };
            for _, preset in ipairs(ZOOM_PRESETS) do
                table.insert(tools, { label = preset .. 'x', value = preset });
            end
            local tool, paint_tools, rows = centered_buttons(area, tools, id, area.y + 4);
            if (tool == 'whole') then
                view.fit(window.view, area);
            elseif (tool ~= nil) then
                view.set_zoom(window.view, tool);
            end
            local picked, paint = floor_buttons(area, window.entry, id, area.y + 4 + rows * (imgui.GetFrameHeight() + 4));
            if (picked ~= nil) then
                change_window(window, picked);
            end
            imgui.SetCursorScreenPos({ x, y });
            imgui.InvisibleButton('cartographyxi_window_map_' .. window.number, { w, h });
            handle_mouse(window, area);
            if (window.image ~= nil) then
                draw_map(window, area, player);
            else
                imgui.SetCursorScreenPos({ x + 10, y + h / 2 });
                imgui.TextWrapped(window.message or 'Waiting for the map...');
            end
            paint_tools();
            paint();
        end
    end
    imgui.End();
end

---Groups every map by region, the maps of each in order of name.
local function build_menu()
    local region_of = {};
    local groups = {};
    for _, region in ipairs(regions) do
        local group = { name = region.name, maps = {} };
        table.insert(groups, group);
        for _, zone in ipairs(region.zones) do
            region_of[zone] = group;
        end
    end
    local other = { name = 'Other', maps = {} };
    table.insert(groups, other);
    for _, zone in ipairs(mapdata.zones()) do
        table.insert((region_of[zone] or other).maps, { zone = zone, name = zone_name(zone) });
    end
    for _, group in ipairs(groups) do
        table.sort(group.maps, function (a, b)
            if (a.name == b.name) then
                return a.zone < b.zone;
            end
            return a.name < b.name;
        end);
    end
    return groups;
end

---The map of a zone to show first: the player's own when they are there.
local function first_map(zone, player)
    local floor = zone == player.zone and mapdata.floor(player) or nil;
    return floor ~= nil and mapdata.entry(zone, floor) or mapdata.zone_maps(zone)[1];
end

---A small button showing one window in front of another. Returns true when clicked.
local function window_button(id)
    local x, y = imgui.GetCursorScreenPos();
    local size = imgui.GetFrameHeight() - 4;
    local clicked = imgui.InvisibleButton('##window_' .. id, { size, size });
    local hovered = imgui.IsItemHovered();
    local draw = imgui.GetWindowDrawList();
    local color = to_color(WHITE);
    if (hovered) then
        draw:AddRectFilled({ x, y }, { x + size, y + size }, to_color({ imgui.GetStyleColorVec4(ImGuiCol_ButtonHovered) }));
    end
    local box, step = math.floor(size * 0.55), math.floor(size * 0.2);
    draw:AddRect({ x + 2 + step, y + 2 }, { x + 2 + step + box, y + 2 + box }, color);
    draw:AddRectFilled({ x + 2, y + 2 + step }, { x + 2 + box, y + 2 + step + box }, to_color({ 0.25, 0.25, 0.3, 1 }));
    draw:AddRect({ x + 2, y + 2 + step }, { x + 2 + box, y + 2 + step + box }, color);
    if (hovered) then
        tooltip('Open in a new window');
    end
    return clicked;
end

local function draw_map_menu(player)
    if (not state.menu_open[1]) then
        return;
    end
    state.menu = state.menu or build_menu();
    if (state.menu_place ~= nil) then
        imgui.SetNextWindowPos(state.menu_place, ImGuiCond_Appearing, { 0, 1 });
    end
    imgui.SetNextWindowSize({ 320, 400 }, ImGuiCond_FirstUseEver);
    if (imgui.Begin('Other maps###cartographyxi_menu', state.menu_open, ImGuiWindowFlags_NoCollapse)) then
        -- A click anywhere else closes the list. Its button is left to close it, or it would open it straight again.
        local hover = bit.bor(ImGuiHoveredFlags_ChildWindows, ImGuiHoveredFlags_AllowWhenBlockedByActiveItem);
        if ((imgui.IsMouseClicked(ImGuiMouseButton_Left) or imgui.IsMouseClicked(ImGuiMouseButton_Right))
            and not imgui.IsWindowHovered(hover) and not state.on_menu_button) then
            state.menu_open[1] = false;
        end
        for _, group in ipairs(state.menu) do
            if (#group.maps > 0) then
                for _, map in ipairs(group.maps) do
                    if (map.zone == player.zone) then
                        imgui.SetNextItemOpen(true, ImGuiCond_Appearing);
                        break;
                    end
                end
                if (imgui.CollapsingHeader(group.name)) then
                    for _, map in ipairs(group.maps) do
                        if (window_button(map.zone)) then
                            open_window(first_map(map.zone, player));
                        end
                        imgui.SameLine();
                        local shown = state.entry ~= nil and state.entry.zone == map.zone;
                        if (imgui.Selectable(map.name .. '##' .. map.zone, shown)) then
                            view_map(first_map(map.zone, player), player);
                            state.menu_open[1] = false;
                        end
                    end
                end
            end
        end
    end
    imgui.End();
end

settings.register('settings', 'cartographyxi_settings', function (s)
    if (s ~= nil) then
        config = own(s);
        binds = { keys = load_binds('keys'), buttons = load_binds('buttons') };
        go_home();
        restore_zoom();
        reload_image();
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
    save_notes();
    settings.save();
    mapimage.release(state.image);
    state.image = nil;
    for _, window in ipairs(state.windows) do
        mapimage.release(window.image);
    end
    state.windows = {};
end);

ashita.events.register('command', 'cartographyxi_command', function (e)
    local args = e.command:args();
    if (#args == 0 or (args[1]:lower() ~= '/cartographyxi' and args[1]:lower() ~= '/cxi')) then
        return;
    end
    e.blocked = true;

    if (#args == 1) then
        toggle_map();
    elseif (args[2]:lower() == 'reset') then
        go_home();
        config.window = copy(defaults.window);
        config.visible = true;
        state.place_window = true;
        state.view.follow = true;
        queue_save();
    elseif (args[2]:lower() == 'settings') then
        state.settings_open[1] = not state.settings_open[1];
    elseif (args[2]:lower() == 'maps') then
        -- What the game lists for this zone, for finding out why a map is missing.
        local player = mapdata.player();
        if (player ~= nil) then
            local rows = mapdata.rows(player.zone);
            say(('%s: zone %d, you are on floor %s.'):format(zone_name(player.zone), player.zone, tostring(mapdata.floor(player))));
            for _, row in ipairs(rows) do
                local entry = mapdata.entry(row.zone, row.floor);
                say(('floor %d: flags %02X, scale %d, file %d, offset %d %d, %s'):format(row.floor, row.flags, row.scale,
                    row.dat_offset, row.offset_x, row.offset_y, entry and ('map %d'):format(entry.number) or 'not shown'));
            end
        end
    elseif (args[2]:lower() == 'notepad') then
        toggle_notepad();
    else
        say('/cxi shows or hides the map. /cxi settings opens the settings. /cxi notepad opens the notepad. /cxi reset puts the window back where it started.');
    end
end);

local di_down = {}; -- DirectInput codes of the keys that input last reported as held.

---Whether a key is held. Windows can be behind DirectInput, so either one saying so counts: a Ctrl that is
---missed would turn the game's Ctrl + M into the addon's M.
local function is_down(key)
    for _, code in ipairs(keybinds.dik(key)) do
        if (di_down[code]) then
            return true;
        end
    end
    return bit.band(ffi.C.GetKeyState(key), 0x8000) ~= 0;
end

---Feeds a key or button to the bind being set, and stores the bind once it is complete.
local function record(key, down)
    local r = state.recording;
    local result = keybinds.record(r.keys, key, down);
    if (result == nil) then
        return;
    end
    state.recording = nil;
    if (result == 'done') then
        -- Another action using the same keys loses them.
        for _, other in ipairs(ACTIONS) do
            if (keybinds.same(binds[r.kind][other.key], r.keys)) then
                set_bind(r.kind, other.key, {});
            end
        end
        set_bind(r.kind, r.action, r.keys);
    end
end

local function zoom_by(action, notches)
    set_zoom(state.view.zoom * view.ZOOM_STEP ^ (action == 'zoom_in' and notches or -notches));
end

local function typing()
    local open = AshitaCore:GetChatManager():IsInputOpen();
    return (open ~= 0 and open ~= false) or imgui.GetIO().WantTextInput;
end

---The key binds that do something right now. Zoom binds are left to the game while the map is hidden.
local function live_binds()
    return config.visible and binds.keys or { toggle = binds.keys.toggle };
end

ashita.events.register('key', 'cartographyxi_key', function (e)
    local key, down, held = keybinds.read_event(e.wparam, e.lparam);

    if (state.recording ~= nil) then
        e.blocked = true;
        -- While a controller bind is being set, the keyboard can only cancel it.
        if (state.recording.kind == 'keys' or keybinds.is_cancel(key)) then
            record(key, down);
        end
        return;
    end

    if (e.blocked or not down or typing()) then
        return;
    end
    local action = keybinds.find(live_binds(), key, is_down);
    if (action == nil) then
        return;
    end
    e.blocked = true;

    if (action == 'toggle') then
        -- Holding the keys must not make the map flicker.
        if (not held) then
            toggle_map();
        end
    else
        zoom_by(action, 1);
    end
end);

-- The `key` event above only keeps keys from the chat line. The game plays from DirectInput, which reports each
-- press in `key_data` and, for as long as it lasts, in `key_state`, so bound keys are removed from both.
local taken = {}; -- DirectInput codes of the keys being kept from the game until they are released.

---True while a keyboard or controller bind is being set, when the game gets no keys at all.
local function recording()
    return state.recording ~= nil;
end

ashita.events.register('key_data', 'cartographyxi_key_data', function (e)
    if (e.down == false or e.down == 0) then
        taken[e.key], di_down[e.key] = nil, nil;
        return;
    end
    di_down[e.key] = true;
    local key = keybinds.from_dik(e.key);
    if (recording() or (not typing() and key ~= nil and keybinds.claims(live_binds(), key, is_down))) then
        taken[e.key] = true;
    end
    if (taken[e.key]) then
        e.blocked = true;
    end
end);

ashita.events.register('key_state', 'cartographyxi_key_state', function (e)
    local data = ffi.cast('uint8_t*', e.data_raw);
    local function held(key)
        for _, code in ipairs(keybinds.dik(key)) do
            if (data[code] ~= 0) then
                return true;
            end
        end
        return false;
    end
    local all = recording();
    local live = not all and not typing() and live_binds() or nil;
    -- Decide on every key before removing any, as a bind may need two of them.
    local remove = {};
    for code = 0, math.min(e.size, 256) - 1 do
        di_down[code] = data[code] ~= 0 or nil;
    end
    for code = 0, math.min(e.size, 256) - 1 do
        if (data[code] == 0) then
            taken[code] = nil;
        else
            local key = keybinds.from_dik(code);
            if (all or (live ~= nil and key ~= nil and keybinds.claims(live, key, held))) then
                taken[code] = true;
            end
            if (taken[code]) then
                table.insert(remove, code);
            end
        end
    end
    for _, code in ipairs(remove) do
        data[code] = 0;
    end
end);

---Returns true to keep a button press from the game.
local function on_button(code, down)
    state.held_zoom = nil;
    if (state.recording ~= nil and state.recording.kind == 'buttons') then
        record(code, down);
        return true;
    end
    if (not down) then
        return false;
    end

    local action = keybinds.find_held(binds.buttons, controller.held);
    if (action == nil or (action ~= 'toggle' and not config.visible)) then
        return false;
    end
    if (action == 'toggle') then
        toggle_map();
    else
        zoom_by(action, 1);
        local now = os.clock();
        state.held_zoom = { action = action, last = now, starts = now + HOLD_DELAY_SECONDS };
    end
    return true;
end

---Controllers don't repeat a held button the way a keyboard does, so keep zooming here.
local function update_held_zoom()
    local h, now = state.held_zoom, os.clock();
    if (h == nil) then
        return;
    end
    if (now >= h.starts) then
        zoom_by(h.action, (now - math.max(h.last, h.starts)) * HOLD_ZOOM_PER_SECOND);
    end
    h.last = now;
end

ashita.events.register('xinput_button', 'cartographyxi_xinput', function (e)
    controller.handle(e, true, on_button);
end);

ashita.events.register('dinput_button', 'cartographyxi_dinput', function (e)
    controller.handle(e, false, on_button);
end);

-- The game asks the server where members are when its own map is open, and the addon asks the same way for
-- members too far off to be loaded. No more often than this.
local MAP_REQUEST_SECONDS = 5;
local next_request = 0;

---Whether a map of the zone is on screen.
local function showing(zone)
    if (config.visible and state.entry ~= nil and state.entry.zone == zone) then
        return true;
    end
    for _, window in ipairs(state.windows) do
        if (window.entry ~= nil and window.entry.zone == zone) then
            return true;
        end
    end
    return false;
end

local function request_members(zone)
    if (not config.far_members or os.clock() < next_request or not showing(zone)
        or not mapdata.distant(zone, config.show_party, config.show_alliance)) then
        return;
    end
    next_request = os.clock() + MAP_REQUEST_SECONDS;
    -- Packet 0x0D2: four bytes of header, which Ashita completes, then the zone.
    local packet = { 0xD2, 0x04, 0x00, 0x00, bit.band(zone, 0xFF), bit.rshift(zone, 8), 0x00, 0x00 };
    AshitaCore:GetPacketManager():AddOutgoingPacket(0x0D2, packet);
end

-- Packet 0x0A0 answers it, one for each member. The server's second coordinate is height.
ashita.events.register('packet_in', 'cartographyxi_packet_in', function (e)
    -- The game's own map gets these answers too, so the setting decides whether they are used.
    if (e.id ~= 0x0A0 or not config.far_members) then
        return;
    end
    local id = struct.unpack('L', e.data, 0x04 + 1);
    local zone = struct.unpack('H', e.data, 0x08 + 1);
    local x = struct.unpack('f', e.data, 0x0C + 1);
    local height = struct.unpack('f', e.data, 0x10 + 1);
    local y = struct.unpack('f', e.data, 0x14 + 1);
    mapdata.report(id, zone, x, y, height);
end);

ashita.events.register('d3d_present', 'cartographyxi_present', function ()
    if (state.save_at ~= nil and os.clock() >= state.save_at) then
        state.save_at = nil;
        settings.save();
    end
    if (state.notes_save_at ~= nil and os.clock() >= state.notes_save_at) then
        save_notes();
    end
    update_held_zoom();
    -- Said once the character is in the game, where the chat log shows it and their own binds are loaded.
    if (not state.announced and mapdata.player() ~= nil) then
        state.announced = true;
        local names = bound_to('toggle');
        say(names ~= nil and ('Press %s to show or hide the map.'):format(names) or 'Type /cxi to show or hide the map.');
    end
    if (not config.visible and not state.settings_open[1] and not state.notepad_open[1] and #state.windows == 0) then
        return;
    end

    -- Nothing to show while zoning or logged out.
    local player = mapdata.player();
    if (player == nil) then
        return;
    end
    -- Following is about the player's own map, so turning it on while looking at another goes back there.
    if (state.browse ~= nil and state.view.follow) then
        go_home();
        state.view.follow = true;
    end
    update_windows();
    if (state.ready and (config.visible or state.notepad_open[1])) then
        update_map(player);
    end
    if (config.visible) then
        draw_window(player);
        draw_map_menu(player);
    end
    for _, window in ipairs(state.windows) do
        draw_extra_window(window, player);
    end
    request_members(player.zone);
    if (config.visible or (state.editor ~= nil and state.editor.popup ~= nil)) then
        draw_marker_editor();
    end
    draw_notepad();
    draw_settings();
end);
