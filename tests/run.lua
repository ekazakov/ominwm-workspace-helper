package.path = "./?.lua;./?/init.lua;" .. package.path
local F, Mock = require("tests.fixtures"), require("tests.mock_hs")
local N, OmniWM, Icons, Cache = require("normalize"), require("omniwm"), require("icons"), require("cache")
local Project = assert(loadfile("init.lua"))()
local passed, failed = 0, 0
local function eq(actual, expected) assert(actual == expected, tostring(actual) .. " ~= " .. tostring(expected)) end
local function rejects(fn, pattern)
    local ok, err = pcall(fn)
    assert(not ok and tostring(err):find(pattern), "expected rejection: " .. pattern .. "; got " .. tostring(err))
end
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then passed = passed + 1; print("ok - " .. name)
    else failed = failed + 1; print("FAIL - " .. name .. ": " .. tostring(err)) end
end
local function cli()
    local e = Mock.new()
    local config = F.copy(require("config"))
    local api = OmniWM.new(e.hs, config, e.hs.logger.new())
    api.ready = true
    local source = N.column(F.windows, N.focused(F.focused))
    return e, api, source
end
local function app(overrides)
    local e = Mock.new()
    _G.hs = e.hs
    overrides = overrides or {}
    if overrides.previewRefreshInterval == nil then overrides.previewRefreshInterval = 0 end
    local instance = Project.new(overrides):start()
    e.chooser = instance.ui.chooser
    e:flush()
    return e, instance
end

test("nested protocol envelopes and explicit server errors", function()
    eq(N.unwrap(F.envelope("workspaces", F.workspaces), "workspaces"), F.workspaces)
    rejects(function() N.unwrap({ ok = false, message = "IPC disabled" }) end, "IPC disabled")
    rejects(function() N.unwrap(F.envelope("windows", {}), "workspaces") end, "Unexpected result kind")
end)
test("workspace UUIDs survive duplicate Unicode labels and numbers above 9", function()
    local rows = N.workspaces(F.workspaces)
    eq(rows[1].id, "uuid-source"); eq(rows[2].number, 12); eq(rows[1].name, rows[2].name)
    local invalid = F.copy(F.workspaces); invalid.workspaces[2].number = 12
    rejects(function() N.workspaces(invalid) end, "Duplicate workspace identity")
    rejects(function() N.workspaces({}) end, "Unexpected workspaces")
end)
test("workspace bar deduplicates apps and retains empty workspaces", function()
    local rows = N.workspaces(F.workspaces)
    eq(N.mergeBar(rows, F.bar), true); eq(#rows[1].apps, 1); eq(#rows[2].apps, 0)
    eq(N.mergeBar(rows, { monitors = {} }), false)
    N.mergeWindows(rows, F.windows); eq(#rows[1].apps, 1)
end)
test("missing bundles remain neutral distinct apps", function()
    local rows = N.workspaces(F.workspaces)
    N.mergeWindows(rows, { windows = {
        { workspace = { id = "uuid-source" }, app = { name = "Unknown A" } },
        { workspace = { id = "uuid-source" }, app = { name = "Unknown B" } },
    } })
    eq(#rows[1].apps, 2); eq(rows[1].apps[1].bundleId, nil)
end)
test("compatible features work with unknown or absent version and without workspace-bar", function()
    local caps = F.copy(F.capabilities)
    caps.appVersion, caps.protocolVersion = "1.5.0", 99
    table.remove(caps.queries, 3)
    eq(N.capabilities(caps), true)
    caps.appVersion, caps.protocolVersion = nil, nil
    caps.windowActions[1] = { name = "focus", arguments = { "opaque-id" } }
    eq(N.capabilities(caps), true)
end)
test("incompatible commands, actions and queries identify the missing feature", function()
    for i, command in ipairs(F.capabilities.commands) do
        local caps = F.copy(F.capabilities)
        caps.commands[i].arguments[1].kind = "string"
        rejects(function() N.capabilities(caps) end, command.name:gsub("%-", "%%-"))
    end
    local caps = F.copy(F.capabilities)
    caps.windowActions[1].arguments = { "number" }
    rejects(function() N.capabilities(caps) end, "window focus")
    caps = F.copy(F.capabilities)
    caps.queries[1].selectors = {}
    rejects(function() N.capabilities(caps) end, "query windows %-%-workspace")
    table.remove(caps.queries, 1)
    rejects(function() N.capabilities(caps) end, "query windows")
end)
test("source rejects missing focus, floating windows and missing column data", function()
    rejects(function() N.focused({}) end, "no managed window")
    local rows = F.copy(F.windows); rows.windows[1].mode = "floating"
    rejects(function() N.column(rows, N.focused(F.focused)) end, "not in a Niri column")
    rows.windows[1].mode, rows.windows[1].columnIndex = "tiling", nil
    rejects(function() N.column(rows, N.focused(F.focused)) end, "not in a Niri column")
end)
test("LRU evicts oldest and stores negative results", function()
    local cache = Cache.new(2)
    cache:put("a", false); cache:put("b", 2); eq(cache:get("a"), false)
    cache:put("c", 3); eq(cache:get("b"), nil); eq(cache.size, 2)
    cache:clear(); eq(cache.size, 0)
end)
test("icons reuse one canvas, composites and application misses", function()
    local e = Mock.new(); local config = F.copy(require("config")); config.maxIcons = 1
    local icons = Icons.new(e.hs, config)
    local apps = { { key = "missing", bundleId = "missing" }, { key = "other", bundleId = "other" } }
    local image = icons:composite(apps)
    eq(icons:composite(apps), image); eq(icons.builds, 1); eq(e.iconLoads.missing, 1)
    eq(image.elements[2].text, "+1")
    icons:app("missing"); eq(e.iconLoads.missing, 1); eq(e.canvases, 1)
    icons:composite({}); eq(e.canvases, 1)
    icons:stop(); eq(e.canvases, 0)
end)
test("successful column move restores and verifies focus then sends current numeric destination", function()
    local e, api, source = cli(); local result
    e.nativeId = 999
    api:move(source, "uuid-dest", function(ok) result = ok end); e:flush()
    eq(result, true); eq(#e:moves(), 1); eq(e:moves()[1][2], "move-column-to-workspace")
    eq(e:moves()[1][3], "12"); eq(e.calls[3][1], "window"); eq(e.calls[5][2], "windows")
end)
test("same workspace is a no-op and deleted destination cancels", function()
    local e, api, source = cli(); local result
    api:move(source, source.workspaceId, function(ok) result = ok end); e:flush()
    eq(result, true); eq(#e:moves(), 0); eq(#e.calls, 1)
    api:move(source, "deleted", function(ok) result = ok end); e:flush()
    eq(result, nil); eq(#e:moves(), 0)
end)
test("closed source and changed column cancel without focusing anything else", function()
    for _, mutation in ipairs({
        function(e) table.remove(e.records.windows.windows, 1) end,
        function(e) e.records.windows.windows[2].columnIndex = 2 end,
        function(e) e.records.windows.windows[1].workspace.id = "moved" end,
        function(e) e.records.workspaces.workspaces[1].layout = "dwindle" end,
    }) do
        local e, api, source = cli(); local err
        mutation(e)
        api:move(source, "uuid-dest", function(_, why) err = why end); e:flush()
        assert(err); eq(#e:moves(), 0)
        for _, args in ipairs(e.calls) do assert(args[1] ~= "window") end
    end
end)
test("failed restore and native focus mismatch never dispatch a move", function()
    local e, api, source = cli(); local err
    e.refuseFocus, e.nativeId = true, 999
    api:move(source, "uuid-dest", function(_, why) err = why end); e:flush()
    assert(err); eq(#e:moves(), 0)
end)
test("source closes between restore and final verification", function()
    local e, api, source = cli(); local err
    api:move(source, "uuid-dest", function(_, why) err = why end)
    e:step(); e:step(); e:step(); table.remove(e.records.windows.windows, 1); e:flush()
    assert(err); eq(#e:moves(), 0)
end)
test("destination removed after focus restoration cancels before move", function()
    local e, api, source = cli(); local err
    api:move(source, "uuid-dest", function(_, why) err = why end)
    e:step(); e:step(); e:step(); table.remove(e.records.workspaces.workspaces, 1); e:flush()
    assert(err); eq(#e:moves(), 0)
end)
test("destination number is resolved again after focus restoration", function()
    local e, api, source = cli()
    api:move(source, "uuid-dest", function(ok, err) assert(ok, err) end)
    e:step(); e:step(); e:step(); e.records.workspaces.workspaces[1].number = 14; e:flush()
    eq(e:moves()[1][3], "14")
end)
test("invalid JSON and nonzero task exits propagate errors", function()
    local e, api = cli(); local err
    api:query("windows", function(_, why) err = why end)
    e:step(function() return "broken-json" end); assert(err:find("Invalid CLI JSON"))
    api:query("windows", function(_, why) err = why end)
    e:step(function() return { ok = false, message = "IPC unavailable" }, 2 end)
    assert(err:find("IPC unavailable"))
end)
test("task constructor rejects an explicit nil stream callback", function()
    local e = Mock.new()
    local callback = function() end
    local args = { "--version" }
    local task = e.hs.task.new("/usr/bin/true", callback, args)
    eq(task.launchArgs, args); eq(task.streamCallback, nil)
    local stream = function() return true end
    task = e.hs.task.new("/usr/bin/true", callback, stream, args)
    eq(task.launchArgs, args); eq(task.streamCallback, stream)
    rejects(function() e.hs.task.new("/usr/bin/true", callback, nil, args) end,
        "expected table or function for argument 3")
end)
test("large CLI responses are read intact from files without streaming callbacks", function()
    local e, api = cli(); local result, err
    api:query("capabilities", function(value, why) result, err = value, why end)
    local task = e.tasks[1]
    eq(task.path, "/bin/sh"); eq(task.streamCallback, nil)
    local output = string.rep(" ", 150000) .. e:token(F.envelope("capabilities", F.capabilities))
    local decode = e.hs.json.decode
    e.hs.json.decode = function(value) return decode(value:match("^%s*(.*)$")) end
    task:output(output, ""); task.callback(0, "", "")
    eq(err, nil); eq(N.capabilities(result), true)
    eq(io.open(task.stdoutPath, "rb"), nil); eq(io.open(task.stderrPath, "rb"), nil)
    eq(e.timers[1].active, false); eq(next(api.tasks), nil)
end)
test("file capture preserves stderr and raw stdout and reports completion only once", function()
    local e, api = cli(); local result, err, count = nil, nil, 0
    api:query("windows", function(value, why) result, err = value, why; count = count + 1 end)
    local task = e.tasks[1]
    task:output("", "permission denied"); task.callback(2, "", "")
    assert(err:find("permission denied")); eq(count, 1); eq(result, nil)
    task.callback(2, "ignored", "ignored"); eq(count, 1)
    api:run({ "version" }, function(value) result = value end, true)
    task = e.tasks[2]
    task:output("OmniWM", ""); task.callback(0, "", "")
    eq(result, "OmniWM")
end)
test("missing output files fail once and clean up both files", function()
    local e, api = cli(); local err
    api:query("focused-window", function(_, why) err = why end)
    local task = e.tasks[1]
    os.remove(task.stdoutPath)
    task.callback(0, "", "")
    assert(err:find("Cannot read CLI output"))
    eq(io.open(task.stderrPath, "rb"), nil); eq(next(api.tasks), nil)
end)
test("stop removes output files and ignores late process completion", function()
    local e, api = cli(); local count = 0
    api:query("windows", function() count = count + 1 end)
    local task = e.tasks[1]
    local late = task.callback
    api:stop()
    -- A child cancelled before exec can still open its output files before it exits.
    task:output("late output", "late error")
    late(0, "", "")
    eq(count, 0); eq(io.open(task.stdoutPath, "rb"), nil); eq(io.open(task.stderrPath, "rb"), nil)
    for _, timer in ipairs(e.timers) do eq(timer.active, false) end
end)
test("timeout reports once; late callbacks and stop cannot continue a transaction", function()
    local e, api = cli(); local count = 0
    api:query("windows", function() count = count + 1 end)
    local task = e.tasks[1]
    e.timers[1].callback(); eq(count, 1); eq(task.terminated, true)
    eq(io.open(task.stdoutPath, "rb"), nil); eq(io.open(task.stderrPath, "rb"), nil)
    e:step(); eq(count, 1)
    api:query("windows", function() count = count + 1 end)
    api:stop(); e:flush(); eq(count, 1); eq(next(api.tasks), nil)
end)
test("task launch failure releases timeout and pending references", function()
    local e, api = cli(); e.failStart = true; local err
    api:query("windows", function(_, why) err = why end)
    assert(err); eq(next(api.tasks), nil); eq(e.timers[1].active, false)
    eq(io.open(e.tasks[1].stdoutPath, "rb"), nil); eq(io.open(e.tasks[1].stderrPath, "rb"), nil)
end)
test("refresh falls back from incomplete workspace-bar to windows", function()
    local e, api = cli(); local rows
    e.records["workspace-bar"] = { monitors = {} }
    api:refresh(function(value) rows = value end); e:flush()
    eq(#rows, 2); eq(#rows[1].apps, 1); eq(e.calls[3][2], "windows")
end)
test("capture aborts if native focus changes during async lookup", function()
    local e, api = cli(); local err
    api:capture(function(_, why) err = why end)
    e:step(); e.nativeId = 202; e:flush(); assert(err:find("Focus changed"))
end)
test("start, warm chooser, Escape, repeat start and stop free resources", function()
    local e, instance = app()
    eq(e.hotkeys, 1); instance:start(); eq(e.hotkeys, 1)
    instance:toggle(); e:flush(); eq(e.chooser.visible, true); eq(#e.chooser.items, 2)
    local builds = instance.icons.builds
    e.chooser:cancel(); eq(#e:moves(), 0)
    instance:toggle(); e:flush(); eq(instance.icons.builds, builds)
    assert(instance:diagnostics().metrics.warmOpenMs)
    instance:stop(); instance:stop(); eq(e.hotkeys, 0); eq(e.canvases, 0); eq(e.chooser.canvas.deleted, true)
end)
test("new instance stops previous hotkey even after module reload", function()
    local e, first = app()
    local second = Project.new():start(); e:flush()
    eq(first.running, false); eq(e.hotkeys, 1); second:stop(); eq(e.hotkeys, 0)
end)
test("rapid toggle cancels pending capture and ignores old callbacks", function()
    local e, instance = app()
    instance:toggle(); instance:toggle(); e:flush(); eq(e.chooser.visible, false)
    instance:toggle(); e:flush(); eq(e.chooser.visible, true)
    instance:toggle(); eq(e.chooser.visible, false); eq(#e:moves(), 0); instance:stop()
end)
test("late refresh updates cache without reopening cancelled chooser", function()
    local e, instance = app()
    instance:toggle(); e:step(); e:step(); eq(e.chooser.visible, true)
    e.chooser:cancel(); e:flush(); eq(e.chooser.visible, false); eq(#e:moves(), 0); instance:stop()
end)
test("background refresh preserves query, selection and captured source", function()
    local e, instance = app()
    instance:toggle(); e:step(); e:step()
    e.chooser:query("12"):selectedRow(1)
    e:flush()
    local source = instance.ui.chooser.sourceWindow.id
    e.records.workspaces.workspaces[1].displayName = "Renamed 🧪"
    e:flush()
    eq(e.chooser:query(), "12"); eq(e.chooser:selectedRowContents().workspaceId, "uuid-dest")
    eq(instance.ui.chooser.sourceWindow.id, source); instance:stop()
end)
local function commandKey(ui, code)
    ui.tap.callback({ getType = function() return 10 end, getFlags = function() return { cmd = true } end,
        getKeyCode = function() return code end })
end

test("Command Enter and Command digits move only the opening window to workspace 12", function()
    for _, codes in ipairs({ { 36 }, { 18, 19 } }) do
        local e, instance = app()
        instance:toggle(); e:flush()
        local ui = e.chooser
        ui:selectedRow(2)
        for _, code in ipairs(codes) do commandKey(ui, code) end
        eq(instance.ui.moving, true)
        instance:toggle(); eq(ui.visible, false)
        e:flush()
        local actions = 0
        for _, args in ipairs(e.calls) do
            if args[1] == "window" or args[1] == "command" then
                actions = actions + 1
                eq(args[1], "window"); eq(args[2], "move-to-workspace")
                eq(args[3], "ow_source"); eq(args[4], "12")
            end
        end
        eq(actions, 1); eq(#e.alerts, 0)
        assert(instance:diagnostics().metrics.moveMs); instance:stop()
    end
end)
test("a lost focus before the move leaves all windows alone", function()
    local e, instance = app()
    instance:toggle(); e:flush()
    local ui = e.chooser
    ui:selectedRow(2); commandKey(ui, 36)
    e.nativeId = nil
    e:flush()
    for _, args in ipairs(e.calls) do assert(args[1] ~= "window" and args[1] ~= "command") end
    eq(#e.alerts, 0); instance:stop()
end)
test("cold loading row cannot move a column", function()
    local e, instance = app()
    instance.ui.cache = nil
    instance:toggle()
    -- Drain all bootstrap/capture work, observing the disabled loading state.
    local sawLoading = false
    while #e.pending > 0 do
        e:step()
        if e.chooser.visible and e.chooser.items[1].valid == false then
            sawLoading = true; e.chooser:select(1); eq(#e:moves(), 0)
        end
    end
    eq(sawLoading, true); eq(#e.chooser.items, 2); instance:stop()
end)

test("switch panel opens without a focused window and never captures or moves a column", function()
    local e, instance = app()
    e.nativeId = nil
    e.calls = {}
    instance:toggleSwitch(); e:flush()
    eq(e.chooser.visible, true)
    commandKey(e.chooser, 36); commandKey(e.chooser, 18)
    eq(e.chooser.visible, true); eq(e.chooser.pendingNumber, ""); eq(#e.alerts, 0)
    e.chooser:query("12"):select(1); e:flush()
    eq(#e:moves(), 1)
    eq(e:moves()[1][2], "switch-workspace")
    eq(e:moves()[1][3], "12")
    for _, args in ipairs(e.calls) do
        assert(args[1] ~= "window")
        assert(args[2] ~= "focused-window")
    end
    assert(instance.ui.metrics.switchMs)
    instance:stop()
end)
test("switch resolves the selected identity against fresh workspace numbers", function()
    local e, api = cli(); local result
    e.records.workspaces.workspaces[1].number = 17
    e.records.workspaces.workspaces[1].layout = "dwindle"
    api:switch("uuid-dest", function(ok) result = ok end); e:flush()
    eq(result, true); eq(e:moves()[1][3], "17")
    e.calls = {}
    api:switch("deleted", function(ok, err) result = ok; assert(err) end); e:flush()
    eq(result, nil); eq(#e:moves(), 0)
end)
test("both shortcuts toggle the same panel", function()
    local e, instance = app()
    instance:toggle(); e:flush()
    instance:toggleSwitch(); e:flush()
    eq(e.chooser.visible, false)
    instance:toggleSwitch(); e:flush()
    eq(e.chooser.visible, true); eq(#e:moves(), 0)
    instance:stop()
end)

local function picker(count, mode, overrides)
    local e = Mock.new()
    local selected
    local configuration = F.copy(require("config"))
    for key, value in pairs(overrides or {}) do configuration[key] = value end
    local ui = require("canvas_picker").new(e.hs, configuration,
        { text = function(_, key) return key end }, function(choice) selected = choice end)
    local items = {}
    for i = 1, count do
        items[i] = { workspaceId = "ws" .. i, text = "Workspace " .. i, displayId = "display", displayName = "Display", number = i, windows = { { id = "ws" .. i, windowId = i } } }
    end
    ui:begin(mode or "switch"):choices(items):show()
    local function key(code, flags, value, kind, repeated)
        return ui.tap.callback({ getType = function() return kind or 10 end,
            getKeyCode = function() return code end, getFlags = function() return flags or {} end,
            getUnicodeString = function() return value or "" end,
            getProperty = function() return repeated and 1 or 0 end })
    end
    return e, ui, key, function() return selected end, items
end
local function hasText(ui, value)
    for _, element in ipairs(ui.canvas.elements) do if element.text == value then return true end end
    return false
end
test("switch letters follow display grouping and physical key positions", function()
    local _, ui, key, selected, items = picker(3)
    items[1].displayId, items[2].displayId, items[3].displayId = "one", "two", "one"
    ui:begin("switch"):choices(items)
    eq(ui.shortcuts["window:ws1:1"], "a"); eq(ui.shortcuts["window:ws3:3"], "s"); eq(ui.shortcuts["window:ws2:2"], "d")
    eq(hasText(ui, "A"), true); eq(hasText(ui, "⌘1"), false)
    key(1, {}, "ы")
    eq(selected().workspaceId, "ws3"); eq(ui.visible, false)
end)
test("switch ignores modifiers, key-up and Command-number but passes opening hotkeys", function()
    local _, ui, key, selected = picker(3)
    for _, flag in ipairs({ "cmd", "ctrl", "alt", "shift", "fn" }) do key(0, { [flag] = true }, "a") end
    key(0, {}, "a", 11); key(18, { cmd = true }, "1")
    eq(selected(), nil); eq(ui:query(), "")
    eq(key(13, { ctrl = true, alt = true, shift = true }), false)
    key(0, {}, "a"); eq(selected().workspaceId, "ws1")
end)
test("26 windows use single letters and 27 use two letters", function()
    local _, ui, key, selected = picker(26)
    eq(ui.shortcuts["window:ws26:26"], "m"); key(46); eq(selected().workspaceId, "ws26")
    local _, two, press, choice = picker(27)
    eq(two.shortcuts["window:ws1:1"], "aa"); eq(two.shortcuts["window:ws26:26"], "am"); eq(two.shortcuts["window:ws27:27"], "sa")
    press(1); eq(choice(), nil); eq(two.pendingPrefix, "s")
    eq(hasText(two, "switchPrefix s…"), false)
    press(0); eq(choice().workspaceId, "ws27")
end)
test("invalid prefixes and Escape clear pending input without closing", function()
    local _, ui, key, selected = picker(27)
    key(1); key(1); eq(selected(), nil); eq(ui.pendingPrefix, "")
    key(0); key(53); eq(ui.visible, true); eq(ui.pendingPrefix, "")
    key(53); eq(ui.visible, false)
end)
test("switch panel has no search bar or search mode", function()
    local _, ui, key = picker(3)
    eq(hasText(ui, "switchLetters"), false)
    eq(hasText(ui, "switchPlaceholder"), false)
    key(44); eq(ui.searching, false); eq(ui:query(), "")
end)
test("refresh reserves removed letters and assigns new identities without remapping", function()
    local _, ui, key, _, items = picker(3)
    ui:query("Workspace 3")
    ui:choices({ items[3], items[1], { workspaceId = "new", text = "New", displayId = "display", windows = { { id = "new", windowId = 1000 } } } })
    eq(ui.shortcuts["window:ws3:3"], "d"); eq(ui.shortcuts["window:ws1:1"], "a")
    eq(ui.shortcuts["window:ws2:2"], "s"); eq(ui.shortcuts["window:new:1000"], "f")
    eq(ui:query(), "Workspace 3"); eq(ui.searching, false)
    ui:begin("switch"):choices({ items[3], items[1] })
    eq(ui.shortcuts["window:ws3:3"], "a"); eq(ui.pendingPrefix, ""); eq(ui.searching, false)
end)
test("loading rows do not allocate shortcuts and later refresh increases shortcut length when needed", function()
    local _, ui, key, selected, items = picker(27)
    ui:begin("switch"):choices({ { text = "Loading", valid = false } })
    eq(ui.shortcutLength, nil); eq(ui.shortcutCount, 0)
    ui:choices({ items[1] }); eq(ui.shortcuts["window:ws1:1"], "a")
    ui:choices(items); eq(ui.shortcutLength, 2); eq(ui.shortcuts["window:ws27:27"], "sa")
    key(125); eq(ui.visible, true); eq(selected(), nil)
    ui:selectedRow(27); key(36); eq(selected().workspaceId, "ws27")
end)
test("shortcuts expand to three letters above 676 targets", function()
    local _, ui, key, selected = picker(677)
    eq(ui.shortcutCount, 677); eq(ui.shortcuts["window:ws676:676"], "amm"); eq(ui.shortcuts["window:ws677:677"], "saa")
    ui:selectedRow(100); eq(ui.shortcuts["window:ws1:1"], "aaa")
    key(0); key(46); key(46); eq(selected().workspaceId, "ws676")
    local _, extra, press, choice = picker(677)
    extra:selectedRow(677); press(36)
    eq(choice().workspaceId, "ws677")
end)
test("Command number keeps move intent through the numeric timeout", function()
    local _, ui, key, selected = picker(12)
    ui.sourceWindow = ui.items[3].windows[1]
    key(18, { cmd = true })
    ui.numberTimer.callback()
    eq(selected().workspaceId, "ws1"); eq(selected().moveWindow, ui.sourceWindow)
end)

test("switch keyboard selection dispatches a workspace switch and reopening resets input", function()
    local e, instance = app()
    instance:toggleSwitch(); e:flush()
    local ui = instance.ui.chooser
    local function press(code)
        return ui.tap.callback({ getType = function() return 10 end,
            getKeyCode = function() return code end, getFlags = function() return {} end,
            getUnicodeString = function() return "" end })
    end
    ui:selectedRow(3); press(36); e:flush()
    eq(e:moves()[1][2], "switch-workspace"); eq(e:moves()[1][3], "12")
    instance:toggleSwitch(); e:flush(); press(44)
    eq(ui.searching, false)
    instance:toggle(); e:flush()
    eq(ui.visible, false)
    instance:toggleSwitch(); e:flush()
    eq(ui.visible, true); eq(ui.pendingPrefix, "")
    instance:stop()
end)

test("window normalization preserves duplicate-app windows, IDs, geometry and CLI order", function()
    local rows = N.workspaces(F.workspaces)
    local windows = F.copy(F.windows)
    windows.windows[1].frame = { width = 1600, height = 900 }
    N.mergeWindows(rows, windows)
    eq(#rows[1].windows, 2); eq(#rows[1].apps, 1)
    eq(rows[1].windows[1].windowId, 101); eq(rows[1].windows[2].windowId, 102)
    eq(rows[1].windows[1].frame.w, 1600)
    eq(rows[1].windows[1].bundleId, "com.example.Editor")
    eq(#rows[2].windows, 0)
end)
test("switch refresh queries windows even when workspace-bar already supplies icons", function()
    local e, api = cli(); local rows
    api:refresh(function(value) rows = value end, true); e:flush()
    eq(e.calls[2][2], "windows"); eq(#rows[1].windows, 2)
    e.calls = {}
    api:refresh(function(value) rows = value end); e:flush()
    eq(e.calls[2][2], "workspace-bar")
end)
test("snapshot queue captures one window per turn with proportional image dimensions", function()
    local e = Mock.new(); local changed = 0
    local previews
    local windows = { { id = "one", windowId = 1 }, { id = "two", windowId = 2 } }
    previews = require("window_previews").new(e.hs, function()
        changed = changed + 1; previews:update(windows)
    end)
    e.snapshots[1] = { w = 1600, h = 900 }; e.snapshots[2] = { w = 600, h = 1200 }
    previews:update(windows); eq(#e.captures, 0)
    e:previewFrame(); eq(#e.captures, 1); eq(changed, 0)
    assert(math.abs(previews:get(windows[1]).width - 90 * 1600 / 900) < 0.001)
    eq(previews:get(windows[1]).image:size().h, 90)
    e:flushPreviews(); eq(#e.captures, 2); eq(changed, 1); eq(previews:get(windows[2]).width, 45)
    previews:update(windows); e:flushPreviews(); eq(#e.captures, 2)
end)
test("failed snapshots use icons and dimensions or a square without retrying", function()
    local e = Mock.new(); local fallbacks = 0
    local windows = { { id = "gone", windowId = 1, frame = { w = 800, h = 400 }, bundleId = "app" },
        { id = "invalid", windowId = 2 }, { id = "missing" } }
    local previews
    previews = require("window_previews").new(e.hs, function() previews:update(windows) end,
        function() fallbacks = fallbacks + 1; return { icon = true } end)
    e.snapshots[1] = "throw"
    previews:update(windows); e:flushPreviews()
    eq(fallbacks, 3); eq(previews:get(windows[1]).width, 180)
    eq(previews:get(windows[2]).width, 90); eq(previews:get(windows[1]).fallback, true)
    previews:update(windows); e:flushPreviews(); eq(fallbacks, 3)
end)
test("snapshot queue reprioritizes visible windows and ignores cancelled callbacks", function()
    local e = Mock.new(); local changed = 0
    local previews = require("window_previews").new(e.hs, function() changed = changed + 1 end)
    local one, two = { id = "one", windowId = 1 }, { id = "two", windowId = 2 }
    previews:update({ one }); previews:update({ two })
    e:previewFrame(); eq(e.captures[1], 2)
    previews:update({ one }); local late = previews.timer.callback
    previews:clear(); late()
    eq(#e.captures, 1); eq(changed, 1); eq(next(previews.images), nil)
    previews:update({ two }); e:previewFrame(); eq(#e.captures, 2)
end)
test("missing visible previews take priority and publish in one redraw", function()
    local e, redraws = Mock.new(), 0
    local previews = require("window_previews").new(e.hs, function() redraws = redraws + 1 end)
    local one, two, three = { id = "one", windowId = 1 },
        { id = "two", windowId = 2 }, { id = "three", windowId = 3 }
    previews:sync({ one }, true); e:flushPreviews(); redraws = 0
    previews:sync({ one, two, three }, true)
    previews:update({ one, two, three })
    e:previewFrame(); eq(e.captures[2], 2); eq(redraws, 0)
    e:previewFrame(); eq(e.captures[3], 3); eq(redraws, 0)
    e:previewFrame(); eq(e.captures[4], 1); eq(redraws, 1)
    e:flushPreviews(); eq(redraws, 1)
end)

local function previewRows(ui, items, count)
    for i, item in ipairs(items) do
        item.windows = {}
        for j = 1, count do
            item.windows[j] = { id = i .. ":" .. j, windowId = i * 100 + j, frame = { w = 2000, h = 500 } }
        end
    end
    ui:choices(items)
end
test("Command hides badges, moves the insertion line across rows and cycles through every gap", function()
    local _, ui, key, selected, items = picker(3)
    previewRows(ui, items, 4)
    for _, item in ipairs(items) do
        item.layout = "niri"
        for j, window in ipairs(item.windows) do window.columnIndex, window.mode = j, "tiling" end
    end
    items[2].windows[2].columnIndex = 1
    items[3].windows = {}
    ui.sourceWindow = items[1].windows[1]
    ui:choices(items)
    local function marker()
        for _, el in ipairs(ui.canvas.elements) do
            if el.action == "fill" and el.frame.w == 2 and el.fillColor.white == 1 then return el.frame end
        end
    end
    local function hasBadge()
        for _, el in ipairs(ui.canvas.elements) do
            if type(el.text) == "string" and el.text:match("^[A-Z]$") then return true end
        end
        return false
    end
    local cmd = { cmd = true }
    key(55, cmd, "", 12)
    eq(hasBadge(), false); eq(marker().h, 81)
    key(125, cmd)
    eq(marker().y, ui.hitRows[2].top + 6 + 4.5)
    local arrowFlags = { cmd = true, fn = true }
    local lastX = marker().x
    key(124, arrowFlags); eq(ui.beforeWindowId, "2:1"); assert(marker().x < lastX)
    key(123, arrowFlags); eq(ui.beforeWindowId, nil); eq(marker().x, lastX)
    key(125, cmd); eq(marker().y, ui.hitRows[3].top + 6 + 4.5)
    key(55, {}, "", 12); eq(marker(), nil); eq(hasBadge(), true)
    key(55, cmd, "", 12); key(126, cmd); key(124, cmd); key(124, cmd)
    key(36, cmd)
    eq(selected().placement.before, "2:2"); eq(selected().placement.inside, true)
end)

test("position resolves against live column indexes after the window changes workspace", function()
    local e, api, source = cli()
    local windows = e.records.windows.windows
    windows[2].workspace.id, windows[2].columnIndex = "uuid-dest", 1
    local ok
    api:moveWindow(source, "uuid-dest", function(value) ok = value end, { before = "ow_second" })
    e:step(); e:step(); e:step()
    windows[1].workspace.id, windows[1].columnIndex = "uuid-dest", 2
    e:flush()
    eq(ok, true)
    local command = e.calls[#e.calls]
    eq(command[2], "move-column-to-index"); eq(command[3], "ow_source"); eq(command[4], "1")
end)

test("insertion inside a column gathers its members in preview order", function()
    local e, api, source = cli()
    local windows = e.records.windows.windows
    windows[2].workspace.id = "uuid-dest"
    windows[3] = F.copy(windows[2]); windows[3].id, windows[3].windowId = "third", 300
    api:moveWindow(source, "uuid-dest", function(ok) eq(ok, true) end, { before = "third", inside = true })
    e:step(); e:step(); e:step()
    windows[1].isFocused, windows[3].isFocused = false, true
    e:flush()
    local command = e.calls[#e.calls]
    eq(table.concat(command, " ", 1, 7), "window gather --from all ow_second ow_source third")
end)

local function scrollPreview(ui, hit, xDelta, yDelta, shift, x)
    local properties = { [1] = yDelta or 0, [2] = xDelta or 0 }
    return ui.tap.callback({ getType = function() return 22 end,
        getProperty = function(_, id) return properties[id] end,
        getFlags = function() return { shift = shift or false } end,
        location = function() return { x = x or (ui.frame.x + ui.previewColumn.x + 10),
            y = ui.frame.y + hit.top + 20 } end })
end
test("preview layout has 90px images and clips only the middle column", function()
    local e, ui, _, _, items = picker(8)
    previewRows(ui, items, 2)
    e.snapshots[101] = { w = 2000, h = 500 }
    e:flushPreviews()
    eq(ui.frame.w, 2 * 360 + 6 + 100 + 25); eq(ui.frame.h, 820)
    eq(ui.hitRows[1].bottom - ui.hitRows[1].top, 101)
    local clipCount, resets, images = 0, 0, 0
    for _, el in ipairs(ui.canvas.elements) do
        if el.action == "clip" then
            clipCount = clipCount + 1; eq(el.frame.w, ui.previewColumn.w); eq(el.frame.h, 90)
        elseif el.type == "resetClip" then resets = resets + 1
        elseif el.type == "image" and el.image.snapshotId then
            eq(el.frame.h, 90); eq(el.frame.w, 360); images = images + 1
        end
    end
    eq(clipCount, #ui.hitRows); eq(resets, clipCount); eq(images, 1)
    eq(#e.captures, #ui.hitRows * 2)
    local captures = #e.captures
    ui:selectedRow(8); e:flushPreviews()
    assert(#e.captures > captures)
    ui:query("Workspace 1"); e:flushPreviews(); assert(ui.shortcuts["window:1:1:101"])
    ui:cancel(); assert(next(ui.previews.images)); eq(#ui.canvas.elements, 0)
end)
test("horizontal preview scrolling is per workspace and clamps without changing selection", function()
    local e, ui, _, _, items = picker(3)
    previewRows(ui, items, 4)
    local first, second = ui.hitRows[1], ui.hitRows[2]
    scrollPreview(ui, first, -10, 0); eq(ui.previews.offsets.ws1, 200); eq(ui.row, 1)
    scrollPreview(ui, second, 0, -5, true); eq(ui.previews.offsets.ws2, 100)
    eq(ui.previews.offsets.ws1, 200)
    scrollPreview(ui, first, -100000, 0); eq(ui.previews.offsets.ws1, first.maxPreviewOffset)
    scrollPreview(ui, first, 100000, 0); eq(ui.previews.offsets.ws1, 0)
    scrollPreview(ui, first, -10, 0, false, ui.frame.x + 5); eq(ui.previews.offsets.ws1, 0)
    scrollPreview(ui, first, 0, -1); eq(ui.row, 2)
    ui:cancel(); e:flushPreviews(); eq(#e.captures, 0)
end)
test("empty workspace rows have no letter badges and accept clicks", function()
    local _, ui, _, selected, items = picker(2)
    previewRows(ui, items, 0); eq(hasText(ui, "A"), false)
    local hit = ui.hitRows[2]
    ui.tap.callback({ getType = function() return 1 end,
        location = function() return { x = ui.frame.x + ui.previewColumn.x + 10, y = ui.frame.y + hit.top + 15 } end })
    eq(selected().workspaceId, "ws2")
end)
test("switch preview refresh includes new windows even when refreshOnOpen is false", function()
    local e, instance = app({ refreshOnOpen = false })
    instance:toggleSwitch(); e:flush(); e:flushPreviews()
    eq(#instance.ui.cache[1].windows, 2)
    eq(#e.captures, 2)
    instance:toggleSwitch(); e:flush(); assert(next(instance.ui.chooser.previews.images))
    instance:toggleSwitch(); e:flush(); e:flushPreviews(); eq(#e.captures, 2)
    instance:stop()
end)

test("refresh captures only new window identities and retains snapshots on panel changes", function()
    local e, ui, _, _, items = picker(2)
    previewRows(ui, items, 1)
    e:flushPreviews(); eq(#e.captures, 2)
    ui:query("Workspace 1"):query(""); ui:choices(items); e:flushPreviews()
    eq(#e.captures, 2)
    items[1].windows[2] = { id = "added", windowId = 500 }
    ui:choices(items); e:flushPreviews(); eq(#e.captures, 3); eq(e.captures[3], 500)
    items[1].windows = {}; ui:choices(items); e:flushPreviews(); eq(#e.captures, 3)
    local width, height = ui.frame.w, ui.frame.h
    local previewLeft = ui.hitRows[2].previews[1].left
    ui:begin("move"):choices(items):show()
    assert(next(ui.previews.images)); eq(ui.frame.w, width); eq(ui.frame.h, height)
    eq(ui.hitRows[2].previews[1].left, previewLeft)
    for _, element in ipairs(ui.canvas.elements) do assert(element.action ~= "stroke") end
end)
test("a switch opened during an icon refresh receives a follow-up window refresh", function()
    local e, instance = app()
    instance.ui:refresh()
    instance:toggleSwitch(); e:flush(); e:flushPreviews()
    eq(#instance.ui.cache[1].windows, 2)
    eq(#e.captures, 2)
    instance:stop()
end)

test("mixed preview rows give empty workspaces the same height", function()
    local _, ui, _, _, items = picker(9)
    previewRows(ui, items, 0)
    items[2].windows = { { id = "window", windowId = 101 } }
    ui:choices(items)
    local first, second, third = ui.hitRows[1], ui.hitRows[2], ui.hitRows[3]
    eq(first.bottom - first.top + 1, 102)
    eq(second.bottom - second.top + 1, 102)
    eq(second.top - first.top, 102); eq(third.top - second.top, 102)
    eq(#ui.hitRows, 7)
    for _, el in ipairs(ui.canvas.elements) do
        if el.text == "Workspace 1" then
            eq(el.frame.w, items[1].labelWidth)
            eq(ui.previewColumn.x - (el.frame.x + el.frame.w), 5)
            eq(el.frame.y, first.top + 6)
        elseif el.text == "A" then eq(el.frame.y, first.top + (31 - 36) / 2 + 7) end
    end
    items[2].windows = {}; ui:choices(items)
    eq(ui.hitRows[2].bottom - ui.hitRows[2].top + 1, 102)
    ui:selectedRow(9); eq(ui.hitRows[#ui.hitRows].index, 9)
end)

local function backgroundTick(e, instance)
    local timer = assert(instance.ui.backgroundTimer)
    eq(timer.delay, instance.config.previewRefreshInterval)
    timer.active = false
    timer.callback()
end

test("background cache warms closed panels and repeats without overlapping work", function()
    local e, instance = app({ previewRefreshInterval = 30 })
    local previews = instance.ui.chooser.previews
    eq(instance.ui.chooser:isVisible(), false)
    eq(#instance.ui.cache[1].windows, 2)
    backgroundTick(e, instance) -- Startup capture queue is still pending.
    eq(#e.pending, 0)
    e:flushPreviews(); eq(#e.captures, 2)
    backgroundTick(e, instance)
    local pending = #e.pending
    backgroundTick(e, instance); eq(#e.pending, pending)
    e:flush(); e:flushPreviews(); eq(#e.captures, 4)
    instance:toggleSwitch(); e:flush(); e:flushPreviews(); eq(#e.captures, 4)
    instance.ui.chooser:query("12")
    local query = instance.ui.chooser:query()
    local selected = instance.ui.chooser:selectedRowContents().workspaceId
    backgroundTick(e, instance); e:flush(); e:flushPreviews()
    eq(instance.ui.chooser:query(), query)
    eq(instance.ui.chooser:selectedRowContents().workspaceId, selected)
    local late = instance.ui.backgroundTimer.callback
    instance:stop(); late(); e:flushPreviews()
    eq(next(previews.images), nil)
    for _, timer in ipairs(e.timers) do eq(timer.active, false) end
end)

test("background snapshots preserve images on failure and prune closed windows", function()
    local e = Mock.new()
    local previews = require("window_previews").new(e.hs, function() end)
    local one, two = { id = "one", windowId = 1 }, { id = "two", windowId = 2 }
    e.snapshots[1] = { w = 800, h = 400 }
    previews:sync({ one, two }, true)
    previews:update({ two }); e:previewFrame(); eq(e.captures[1], 2)
    e:flushPreviews()
    local image = previews:get(one).image
    e.snapshots[1] = "throw"
    previews:sync({ one }, true); e:flushPreviews()
    eq(previews:get(one).image, image)
    eq(previews.images["two:2"], nil)
    previews:sync({}, true); e:flushPreviews(); eq(next(previews.images), nil)
end)

test("failed background queries retain previews and retry on the next tick", function()
    local e, instance = app({ previewRefreshInterval = 30 })
    e:flushPreviews()
    local images = instance.ui.chooser.previews.images
    backgroundTick(e, instance)
    e:step(function() return "failure", 1, "offline" end); e:flush()
    eq(instance.ui.chooser.previews.images, images)
    eq(#e.alerts, 0); eq(instance.ui.backgroundCapture, false)
    backgroundTick(e, instance); e:flush(); e:flushPreviews()
    eq(#e.captures, 4)
    instance:stop()
end)

test("preview refresh interval rejects invalid values and zero disables scheduling", function()
    for _, interval in ipairs({ -1, "30", math.huge, 0/0 }) do
        rejects(function() Project.new({ previewRefreshInterval = interval }) end, "Invalid previewRefreshInterval")
    end
    local e, instance = app({ previewRefreshInterval = 0 })
    eq(instance.ui.backgroundTimer, nil); e:flushPreviews(); eq(#e.captures, 0)
    instance:stop()
end)

local function windowKey(window)
    return "window:" .. window.id .. ":" .. window.windowId
end
local function typeSequence(key, sequence)
    local codes = { a = 0, s = 1, d = 2, f = 3, g = 5, h = 4, j = 38, k = 40, l = 37,
        q = 12, w = 13, e = 14, r = 15, t = 17, y = 16, u = 32, i = 34, o = 31, p = 35,
        z = 6, x = 7, c = 8, v = 9, b = 11, n = 45, m = 46 }
    for letter in sequence:gmatch(".") do key(codes[letter]) end
end
test("every window gets a distinct shortcut and selection returns both window identities", function()
    local _, ui, key, selected, items = picker(2)
    previewRows(ui, items, 2)
    local first, second = items[1].windows[1], items[1].windows[2]
    assert(ui.shortcuts[windowKey(first)] ~= ui.shortcuts[windowKey(second)])
    typeSequence(key, ui.shortcuts[windowKey(second)])
    eq(selected().window.id, second.id); eq(selected().window.windowId, second.windowId)
end)
test("window activation validates native identity and never switches or moves workspaces", function()
    local e, api = cli(); local ok, err
    api:focusWindow({ id = "ow_second", windowId = 102 }, function(value, why) ok, err = value, why end)
    e:flush(); eq(ok, true); eq(err, nil); eq(e.calls[2][1], "window"); eq(e.calls[2][2], "focus")
    eq(e.calls[2][3], "ow_second"); eq(#e:moves(), 0)
    e.calls = {}
    api:focusWindow({ id = "ow_second", windowId = 999 }, function(value, why) ok, err = value, why end)
    e:flush(); eq(ok, nil); assert(err:find("identity changed")); eq(#e.calls, 1)
    api:focusWindow({ id = "closed", windowId = 102 }, function(value, why) ok, err = value, why end)
    e:flush(); eq(ok, nil); assert(err:find("closed")); eq(#e.calls, 2)
end)
test("switch panel letters focus a specific window through the CLI", function()
    local e, instance = app()
    instance:toggleSwitch(); e:flush()
    local ui = instance.ui.chooser
    local label = ui.shortcuts["window:ow_second:102"]
    for letter in label:gmatch(".") do ui:letter(letter) end
    e:flush()
    eq(#e:moves(), 0)
    local focused
    for _, args in ipairs(e.calls) do if args[1] == "window" then focused = args end end
    eq(focused[2], "focus"); eq(focused[3], "ow_second")
    instance:stop()
end)
test("partial input hides typed characters and unrelated badges until timeout", function()
    local _, ui, key = picker(27)
    key(0); eq(ui.pendingPrefix, "a")
    local matching, unrelated = {}, {}
    ui:badge(matching, "window:ws2:2", 100, 100); ui:badge(unrelated, "window:ws27:27", 100, 100)
    eq(matching[2].text, "S"); eq(#unrelated, 0)
    eq(ui.sequenceTimer.delay, 0.3)
    ui.sequenceTimer.callback()
    eq(ui.pendingPrefix, ""); eq(ui.sequenceTimer, nil)
    local restored = {}; ui:badge(restored, "window:ws2:2", 100, 100); eq(restored[2].text, "AS")
end)
test("three-letter shortcuts restart the configurable timer after each correct letter", function()
    local e, ui, key, selected = picker(677, "switch", { shortcutSequenceTimeoutMs = 500 })
    key(0); local first = ui.sequenceTimer
    eq(first.delay, 0.5)
    e.now = e.now + 400000000
    key(0); local second = ui.sequenceTimer
    eq(ui.pendingPrefix, "aa"); eq(first.active, false); eq(second.delay, 0.5)
    first.callback(); eq(ui.pendingPrefix, "aa")
    e.now = e.now + 400000000
    key(1); eq(selected().workspaceId, "ws2"); eq(second.active, false)
end)
test("a letter after the deadline starts a fresh sequence even before the timer callback", function()
    local e, ui, key, selected = picker(27)
    key(0); local late = ui.sequenceTimer
    e.now = e.now + 301000000
    key(1); eq(selected(), nil); eq(ui.pendingPrefix, "s")
    late.callback(); eq(ui.pendingPrefix, "s")
    key(0); eq(selected().workspaceId, "ws27")
end)
test("repeated key-down events cannot finish a shortcut", function()
    local _, ui, key, selected = picker(27)
    key(0); local timer = ui.sequenceTimer
    key(0, {}, "a", 10, true)
    eq(ui.pendingPrefix, "a"); eq(selected(), nil); eq(ui.sequenceTimer, timer)
    key(0); eq(selected().workspaceId, "ws1")
end)
test("navigation and closing reset prefixes and cancel pending timers", function()
    for _, code in ipairs({ 123, 124, 125, 126, 53 }) do
        local _, ui, key = picker(27)
        key(0); local timer = ui.sequenceTimer
        key(code); eq(ui.pendingPrefix, ""); eq(timer.active, false)
        timer.callback(); eq(ui.pendingPrefix, "")
    end
    local _, ui, key = picker(27)
    key(0); local timer = ui.sequenceTimer
    ui:cancel(); eq(timer.active, false); timer.callback(); eq(ui.visible, false)
    ui:begin("move"); eq(ui.pendingPrefix, "")
end)
test("window arrows clamp and reveal the selected preview while rows wrap", function()
    local _, ui, key, selected, items = picker(3)
    previewRows(ui, items, 5)
    items[2].windows = { items[2].windows[1] }; items[3].windows = {}; ui:choices(items)
    key(123); eq(ui.windowIndex, 1)
    for _ = 1, 6 do key(124) end
    eq(ui.windowIndex, 5); assert(ui.previews.offsets.ws1 > 0)
    key(125); eq(ui.row, 2); eq(ui.windowIndex, 1)
    key(125); eq(ui.row, 3); eq(ui.windowIndex, 1)
    key(125); eq(ui.row, 1); key(124); key(36)
    eq(selected().workspaceId, "ws1"); eq(selected().window.id, items[1].windows[2].id)
end)
test("preview clicks activate that window but workspace label clicks only highlight", function()
    local _, ui, _, selected, items = picker(2)
    previewRows(ui, items, 2)
    local function click(x, y)
        ui.tap.callback({ getType = function() return 1 end,
            location = function() return { x = ui.frame.x + x, y = ui.frame.y + y } end })
    end
    local hit = ui.hitRows[2]
    click(12, hit.top + 25); eq(ui.row, 2); eq(selected(), nil)
    local preview = ui.hitRows[2].previews[2]
    click(preview.left + 10, hit.top + 25)
    eq(selected().window.id, items[2].windows[2].id)
end)
test("badges center on previews and empty placeholders with unchanged style", function()
    local _, ui, _, _, items = picker(2)
    items[1].windows = { { id = "one", windowId = 1, frame = { w = 500, h = 500 } } }
    ui:choices(items)
    local label = ui.shortcuts[windowKey(items[1].windows[1])]:upper()
    local hit = ui.hitRows[1]; local preview = hit.previews[1]
    local found = false
    for i, element in ipairs(ui.canvas.elements) do
        if element.text == label then
            found = true
            eq(element.frame.x + element.frame.w / 2, (preview.left + preview.right) / 2)
            eq(element.frame.y + element.frame.h / 2, hit.top + 6 + 90 / 2)
            local square = ui.canvas.elements[i - 1]
            eq(square.fillColor.alpha, 0.4); eq(square.roundedRectRadii.xRadius, 8)
        end
    end
    eq(found, true); eq(ui.previewColumn.x, 115)
end)
test("capacity growth rebuilds uniform shortcuts and resets pending input", function()
    local _, ui, key, _, items = picker(676)
    key(0); local timer = ui.sequenceTimer
    items[677] = { workspaceId = "added", text = "New", displayId = "display", windows = { { id = "added", windowId = 1000 } } }
    ui:choices(items)
    eq(ui.shortcutLength, 3); eq(ui.shortcuts["window:ws1:1"], "aaa"); eq(ui.shortcuts["window:added:1000"], "saa")
    eq(ui.pendingPrefix, ""); eq(timer.active, false)
end)
test("window shortcuts and selection survive reordering without swapping window identity", function()
    local _, ui, key, _, items = picker(1)
    previewRows(ui, items, 3)
    key(124); local second = items[1].windows[2]
    local label = ui.shortcuts[windowKey(second)]
    local refreshed = F.copy(items)
    refreshed[1].windows = { second, items[1].windows[1], items[1].windows[3] }
    ui:choices(refreshed)
    eq(ui.windowIndex, 1); eq(ui.shortcuts[windowKey(second)], label)
end)
test("shortcut sequence timeout accepts only positive integer milliseconds", function()
    for _, value in ipairs({ 0, -1, 1.5, math.huge, "300" }) do
        rejects(function() Project.new({ shortcutSequenceTimeoutMs = value }) end, "Invalid shortcutSequenceTimeoutMs")
    end
    eq(Project.new({ shortcutSequenceTimeoutMs = 450 }).config.shortcutSequenceTimeoutMs, 450)
end)

test("switch width fits preview rows and labels and caps at 80 percent", function()
    local e, ui, _, _, items = picker(2)
    items[1].windows = { { id = "wide", windowId = 1, frame = { w = 1000, h = 500 } } }
    items[2].windows = { { id = "portrait", windowId = 2, frame = { w = 500, h = 1000 } } }
    ui:choices(items)
    eq(ui.frame.w, 180 + 100 + 25)
    eq(ui.frame.x, (1440 - ui.frame.w) / 2)
    eq(ui.previewColumn.w, 180)
    items[1].windows[2] = { id = "huge", windowId = 3, frame = { w = 10000, h = 500 } }
    ui:choices(items)
    eq(ui.frame.w, 1440 * 0.8)
    assert(ui.hitRows[1].maxPreviewOffset > 0)
    ui:query("Workspace 2"); eq(ui.frame.w, 1440 * 0.8)
    ui:query("")
    items[1].windows = {}; ui:choices(items)
    eq(ui.frame.w, 144 + 100 + 25)
    e.snapshots[2] = { w = 1000, h = 500 }
    e:flushPreviews()
    eq(ui.frame.w, 180 + 100 + 25)
    eq(ui.frame.x, (1440 - ui.frame.w) / 2)
end)

local function gesture(configuration)
    local e, count = Mock.new(), 0
    local controller = require("double_press").new(e.hs,
        configuration or { modifiers = { "ctrl", "alt", "shift" }, intervalMs = 200 },
        function() count = count + 1 end):start()
    local function event(flags, kind, code)
        return controller.tap.callback({ getType = function() return kind or 12 end,
            getFlags = function() return flags or {} end, getKeyCode = function() return code or 54 end })
    end
    local function tap()
        event({ ctrl = true }); event({ ctrl = true, alt = true })
        event({ ctrl = true, alt = true, shift = true })
        event({ ctrl = true, alt = true }); event({ ctrl = true }); event({})
    end
    return e, controller, event, tap, function() return count end
end
test("two complete Hyper taps toggle once without consuming events", function()
    local _, controller, event, tap, count = gesture()
    tap(); eq(count(), 0)
    tap(); eq(count(), 1); eq(controller.lastTap, nil)
    eq(event({}), false)
    tap(); eq(count(), 1)
    controller:stop(); eq(controller.tap.enabled, false)
end)
test("ordinary typing before Hyper does not invalidate its first tap", function()
    local _, _, event, tap, count = gesture()
    event({}, 10); tap(); tap(); eq(count(), 1)
end)
test("slow taps long holds and timer expiry do not trigger", function()
    local e, controller, event, tap, count = gesture()
    tap(); e.now = e.now + 201000000; tap(); eq(count(), 0)
    controller.timer.callback(); tap(); eq(count(), 0)
    event({ ctrl = true, alt = true, shift = true })
    e.now = e.now + 201000000; event({}); eq(count(), 0)
end)
test("keys mouse input and extra modifiers cancel a pending double press", function()
    for _, kind in ipairs({ 10, 1, 3, 25, 22 }) do
        local _, _, event, tap, count = gesture()
        tap(); event({}, kind); tap(); eq(count(), 0)
        tap(); eq(count(), 1)
    end
    local _, _, event, tap, count = gesture()
    tap(); event({ ctrl = true, alt = true, shift = true, cmd = true }); event({})
    tap(); eq(count(), 0); tap(); eq(count(), 1)
end)
test("Hyper plus W remains a shortcut rather than a tap", function()
    local _, _, event, tap, count = gesture()
    local hyper = { ctrl = true, alt = true, shift = true }
    event(hyper); event(hyper, 10); event({})
    tap(); eq(count(), 0); tap(); eq(count(), 1)
end)
test("double-press timeout is configurable and stop ignores expired timers", function()
    local e, controller, _, tap, count = gesture({ modifiers = { "ctrl", "alt", "shift" }, intervalMs = 350 })
    tap(); eq(controller.timer.delay, 0.35)
    e.now = e.now + 180000000; tap(); eq(count(), 1)
    tap(); local timer = controller.timer
    controller:stop(); eq(timer.active, false); timer.callback(); eq(count(), 1)
end)
test("application binds only Hyper-W by default and double press toggles the switcher", function()
    local e, instance = app()
    eq(e.hotkeys, 1); eq(instance.switchHotkey, nil)
    local controller = instance.doublePress
    local function tap()
        controller.tap.callback({ getType = function() return 12 end,
            getFlags = function() return { cmd = true } end, getKeyCode = function() return 54 end })
        controller.tap.callback({ getType = function() return 12 end, getFlags = function() return {} end,
            getKeyCode = function() return 54 end })
    end
    tap(); tap(); e:flush(); eq(instance.ui.chooser.visible, true)
    tap(); tap(); e:flush(); eq(instance.ui.chooser.visible, false)
    instance:stop(); eq(controller.tap.enabled, false)
end)
test("panel input cancels a pending tap even if the picker consumes its event", function()
    local e, instance = app()
    instance:toggleSwitch(); e:flush()
    instance.doublePress.lastTap = e.hs.timer.absoluteTime() / 1e6
    instance.ui.chooser.tap.callback({ getType = function() return 10 end,
        getFlags = function() return {} end, getKeyCode = function() return 44 end,
        getProperty = function() return 0 end })
    eq(instance.doublePress.lastTap, nil)
    instance:stop()
end)
test("legacy switch hotkey is available when double press is disabled", function()
    local e, instance = app({ switchDoublePress = { enabled = false, modifiers = { "ctrl" }, intervalMs = 200 } })
    eq(e.hotkeys, 2); eq(instance.doublePress, nil)
    instance.switchHotkey.callback(); e:flush(); eq(instance.ui.chooser.visible, true)
    instance:stop()
end)
test("double-press configuration rejects invalid modifiers and timing", function()
    for _, configuration in ipairs({
        { enabled = true, modifiers = {}, intervalMs = 200 },
        { enabled = true, modifiers = { "bad" }, intervalMs = 200 },
        { enabled = true, modifiers = { "ctrl", "ctrl" }, intervalMs = 200 },
        { enabled = true, modifiers = { "ctrl" }, intervalMs = 0 },
        { enabled = true, modifiers = { "ctrl" }, intervalMs = 2.5 },
        { enabled = true, modifiers = { "ctrl" }, intervalMs = math.huge },
    }) do rejects(function() Project.new({ switchDoublePress = configuration }) end, "Invalid switchDoublePress") end
end)

test("physical Right Command double press ignores Left Command and mixed sides", function()
    local _, _, event, _, count = gesture({ modifiers = { "cmd" }, keyCode = 54, intervalMs = 200 })
    local function tap(code)
        eq(event({ cmd = true }, 12, code), false); eq(event({}, 12, code), false)
    end
    tap(55); tap(55); eq(count(), 0)
    tap(54); tap(55); tap(54); eq(count(), 0)
    tap(54); eq(count(), 1)
    event({ cmd = true }, 12, 55)
    event({ cmd = true }, 12, 54)
    event({ cmd = true }, 12, 54)
    event({}, 12, 55)
    tap(54); eq(count(), 1); tap(54); eq(count(), 2)
end)
test("second Command press can finish after the inter-tap deadline", function()
    local e, controller, event, _, count = gesture({ modifiers = { "cmd" }, keyCode = 54, intervalMs = 200 })
    event({ cmd = true }); event({})
    local expiry = controller.timer
    e.now = e.now + 100000000
    event({ cmd = true })
    eq(expiry.active, false)
    expiry.callback() -- A queued callback must not clear the second press.
    e.now = e.now + 150000000
    event({}); eq(count(), 1)
end)
test("late second Command presses and long second holds do not toggle", function()
    for _, latePress in ipairs({ true, false }) do
        local e, _, event, _, count = gesture({ modifiers = { "cmd" }, keyCode = 54, intervalMs = 200 })
        event({ cmd = true }); event({})
        e.now = e.now + (latePress and 210000000 or 100000000)
        event({ cmd = true })
        e.now = e.now + (latePress and 10000000 or 210000000)
        event({}); eq(count(), 0)
    end
end)
test("Right Command shortcuts and extra modifiers cannot count as taps", function()
    local _, _, event, _, count = gesture({ modifiers = { "cmd" }, keyCode = 54, intervalMs = 200 })
    local function tap()
        event({ cmd = true }, 12, 54); event({}, 12, 54)
    end
    event({ cmd = true }, 12, 54); event({ cmd = true }, 10, 0); event({}, 12, 54)
    tap(); eq(count(), 0)
    event({ cmd = true, shift = true }, 12, 54); event({}, 12, 54)
    tap(); eq(count(), 0); tap(); eq(count(), 1)
end)

test("empty workspaces have no letters and numbers use workspace numbers", function()
    local _, ui, key, selected, items = picker(3)
    items[1].windows = {}; items[1].number = 7
    items[2].number = 12; items[3].number = 2
    ui:begin("switch"):choices(items)
    eq(ui.shortcuts.ws1, nil); eq(ui.shortcutCount, 2)
    key(26); eq(selected().workspaceId, "ws1"); eq(selected().window, nil)
end)
test("number sequences switch to double digit workspaces", function()
    local _, ui, key, selected, items = picker(12)
    key(18); eq(selected(), nil)
    key(19); eq(selected().workspaceId, "ws12"); eq(selected().window, nil)
end)
test("ambiguous number commits after timeout and navigation cancels it", function()
    local _, ui, key, selected = picker(12)
    key(18); ui.numberTimer.callback()
    eq(selected().workspaceId, "ws1"); eq(selected().window, nil)
    local _, other, press, choice = picker(12)
    press(18); local timer = other.numberTimer
    press(125); eq(timer.active, false); timer.callback(); eq(choice(), nil)
end)
test("Enter and Space activate windows or switch empty workspaces", function()
    for _, code in ipairs({36, 49, 76}) do
        for _, empty in ipairs({false, true}) do
            local _, ui, key, selected, items = picker(3)
            if empty then items[2].windows = {}; ui:choices(items) end
            ui:selectedRow(2); key(code)
            eq(selected().workspaceId, "ws2")
            if empty then eq(selected().window, nil)
            else eq(selected().window.windowId, items[2].windows[1].windowId) end
        end
    end
end)
test("display names appear only with multiple connected displays", function()
    local e, ui, _, _, items = picker(3)
    e.hs.screen.allScreens = function() return { {} } end
    ui:show(); eq(hasText(ui, "Display"), false)
    eq(ui.hitRows[1].top, 6)
    e.hs.screen.allScreens = function() return { {}, {} } end
    ui:show(); eq(hasText(ui, "Display"), true)
end)

test("both panels show workspace names after numbers", function()
    local e, instance = app()
    e.records.workspaces.workspaces[1].displayName = "12"
    for _, toggle in ipairs({ instance.toggle, instance.toggleSwitch }) do
        toggle(instance); e:flush()
        local ui = instance.ui.chooser
        eq(ui.items[1].text, "1 — Разработка 🚀"); eq(hasText(ui, ui.items[1].text), true)
        eq(ui.items[2].text, "12"); eq(hasText(ui, "12"), true)
        ui:cancel()
    end
    instance:stop()
end)

test("empty rows show gray placeholders without borders", function()
    local _, panel, _, _, items = picker(2)
    items[1].windows = {}; panel:choices(items)
    local empty = panel.hitRows[1]
    local borders = 0
    for _, element in ipairs(panel.canvas.elements) do
        if element.action == "stroke" and element.strokeColor.white == 0.5 then
            borders = borders + 1
            eq(element.frame.y, empty.top + 0.5)
            eq(element.strokeWidth, 1)
        end
    end
    eq(borders, 0); eq(hasText(panel, "Empty"), false)
    local placeholders = 0
    for _, element in ipairs(panel.canvas.elements) do
        if element.type == "rectangle" and element.action == "fill" and element.fillColor.alpha == 0.3 then
            placeholders = placeholders + 1
            eq(element.frame.w, 144); eq(element.frame.h, 90)
            eq(element.frame.y, empty.top + 6)
        end
    end
    eq(placeholders, 1)
end)

test("switch height fits content and updates after filtering and refresh", function()
    local _, ui, _, _, items = picker(3)
    eq(ui.frame.h, 12 + 3 * 102)
    eq(ui.hitRows[1].top, 6)
    ui:query("Workspace 2"); eq(ui.frame.h, 12 + 102)
    ui:query(""); eq(ui.frame.h, 12 + 3 * 102)
    items[2].windows = {}; ui:choices(items)
    eq(ui.frame.h, 12 + 3 * 102)
    ui:choices({}); eq(ui.frame.h, 42)
end)
test("content height includes display headings and keeps overflowing rows reachable", function()
    local e, ui, _, _, items = picker(2)
    e.hs.screen.allScreens = function() return { {}, {} } end
    items[2].displayId = "other"
    ui:choices(items):show(); eq(ui.frame.h, 12 + 2 * 102 + 2 * 24)
    local _, large = picker(100)
    eq(large.frame.h, 820)
    large:selectedRow(100)
    eq(large.hitRows[#large.hitRows].index, 100)
    assert(large.hitRows[#large.hitRows].bottom <= large.frame.h - 6)
end)

test("empty placeholders use the workspace display full aspect ratio", function()
    local e, ui, _, _, items = picker(1)
    items[1].windows = {}; items[1].displayId = "display:2"
    e.hs.screen.allScreens = function() return {
        { id = function() return 1 end, fullFrame = function() return { w = 1920, h = 1080 } end },
        { id = function() return 2 end, fullFrame = function() return { w = 900, h = 1800 } end },
    } end
    ui:choices(items)
    local found = false
    for _, element in ipairs(ui.canvas.elements) do
        if element.type == "rectangle" and element.action == "fill" and element.fillColor.alpha == 0.3 then
            eq(element.frame.w, 45); eq(element.frame.h, 90); found = true
        end
    end
    eq(found, true)
end)
test("window icons sit five pixels inside the preview bottom left", function()
    local e, instance = app()
    instance:toggleSwitch(); e:flush()
    local ui, found = instance.ui.chooser, false
    for _, hit in ipairs(ui.hitRows) do
        for _, preview in ipairs(hit.previews or {}) do
            for _, element in ipairs(ui.canvas.elements) do
                if element.type == "image" and element.frame.w == 16
                    and element.frame.x == preview.left + 5 then
                    eq(element.frame.y, hit.top + 6 + 90 - 16 - 5)
                    eq(element.frame.h, 16); eq(element.imageAlignment, "bottomLeft")
                    found = true
                end
            end
        end
    end
    eq(found, true); instance:stop()
end)

test("switch opening selects the focused native window on warm and cold opens", function()
    for _, cold in ipairs({ false, true }) do
        local e, instance
        if cold then
            e = Mock.new(); _G.hs = e.hs
            instance = Project.new({ previewRefreshInterval = 0 }):start()
        else e, instance = app() end
        e.nativeId = 102
        instance:toggleSwitch(); e:flush()
        local ui = instance.ui.chooser
        eq(ui:selectedRowContents().windows[ui.windowIndex].windowId, 102)
        ui:moveWindow(-1); instance.ui:refresh(); e:flush()
        eq(ui:selectedRowContents().windows[ui.windowIndex].windowId, 101)
        local colored = 0
        for _, element in ipairs(ui.canvas.elements) do
            if element.action == "stroke" and element.strokeColor.red then
                colored = colored + 1
                eq(element.frame.x, ui.hitRows[1].previews[2].left + 1)
            end
        end
        eq(colored, 1); instance:stop()
    end
end)

test("preview captions retain Unicode titles and fit beside icons with a shadow", function()
    local e, instance = app()
    local title = "Long window title with Unicode 🧪 " .. string.rep("text ", 50)
    e.records.windows.windows[1].title = title .. "\nnext line"
    instance:toggleSwitch(); e:flush()
    local ui, caption = instance.ui.chooser
    for _, element in ipairs(ui.canvas.elements) do
        if element.type == "text" and type(element.text) == "table" and element.text.value:find(title, 1, true) then
            local attributes = element.text.attributes
            eq(attributes.font.size, 11); eq(attributes.paragraphStyle.lineBreak, "truncateTail")
            eq(attributes.color.white, 1); eq(attributes.shadow.blurRadius, 3)
            assert(not element.text.value:find("\n", 1, true))
            caption = element
        end
    end
    assert(caption)
    local matched = false
    for _, hit in ipairs(ui.hitRows) do
        for _, preview in ipairs(hit.previews or {}) do
            if caption.frame.x == preview.left + 10 + 16 then
                eq(caption.frame.x + caption.frame.w, preview.right - 5)
                eq(caption.frame.y + caption.frame.h / 2, hit.top + 6 + 90 - 5 - 16 / 2)
                matched = true
            end
        end
    end
    eq(matched, true); instance:stop()
end)

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
