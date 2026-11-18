package.path = "./?.lua;./?/init.lua;" .. package.path
local QuakeFocus = require("quake_focus")
local passed, failed = 0, 0
local active
local function eq(actual, expected)
    assert(actual == expected, tostring(actual) .. " ~= " .. tostring(expected))
end
local function test(name, fn)
    local ok, why = pcall(fn)
    if active then active:stop(); active = nil end
    if ok then passed = passed + 1; print("ok - " .. name)
    else failed = failed + 1; print("FAIL - " .. name .. ": " .. tostring(why)) end
end

local function environment(options)
    local e = { time = 0, timers = {}, tasks = {}, frames = {}, focuses = 0, windows = {}, onScreen = {} }
    local function watcher(callback)
        return { callback = callback, enabled = false,
            start = function(self) self.enabled = true; return self end,
            stop = function(self) self.enabled = false; return self end,
            isEnabled = function(self) return self.enabled end }
    end
    e.hs = {
        fs = { attributes = function() return { mode = "file" } end },
        logger = { new = function() return { d = function() end } end },
        json = { decode = function(line) return assert(e.frames[line], "Invalid JSON fixture") end },
        timer = {
            absoluteTime = function() return e.time * 1e9 end,
            doAfter = function(delay, fn)
                local timer = { due = e.time + delay, fn = fn, stopped = false,
                    stop = function(self) self.stopped = true end }
                e.timers[#e.timers + 1] = timer
                return timer
            end,
        },
        window = {
            focusedWindow = function() return e.focused end,
            list = function(all) eq(all, true); return e.onScreen end,
        },
        axuielement = { windowElement = function(window)
            return { pid = function() return window:application():pid() end }
        end, applicationElement = function(app)
            eq(app, e.app)
            return { isValid = function() return not e.terminated end, attributeValue = function(_, key)
                eq(key, "AXWindows")
                if e.noAXWindows then return nil end
                local elements = {}
                for _, window in ipairs(e.windows) do
                    elements[#elements + 1] = {
                        attributeValue = function(_, attribute)
                            if attribute == "AXIdentifier" then return window.identifier end
                            if attribute == "AXRole" then return window:role() end
                            if attribute == "AXSubrole" then return window:subrole() end
                            error("Unexpected AX attribute: " .. attribute)
                        end,
                        asHSWindow = function() return window end,
                    }
                end
                return elements
            end }
        end },
        application = {
            applicationsForBundleID = function(id)
                eq(id, "com.barut.OmniWM")
                e.applicationLookups = (e.applicationLookups or 0) + 1
                return e.apps
            end,
            watcher = { launched = 1, terminated = 2, new = watcher },
        },
        screen = { watcher = { new = watcher } },
        caffeinate = { watcher = { new = watcher, screensDidLock = 1, systemWillSleep = 2,
            sessionDidResignActive = 3, screensDidUnlock = 4, systemDidWake = 5, sessionDidBecomeActive = 6 } },
        eventtap = {
            new = function(_, callback) e.tap = watcher(callback); return e.tap end,
            isSecureInputEnabled = function() return e.secure == true end,
            event = { types = { keyDown = 1, leftMouseDown = 2, rightMouseDown = 3,
                otherMouseDown = 4, scrollWheel = 5 } },
        },
        task = { new = function(path, finish, stream, args)
            local task = { path = path, finish = finish, stream = stream, args = args }
            function task:start() self.started = true; return not e.startFailure and self or nil end
            function task:terminate() self.terminated = true; return self end
            function task:setCallback(fn) self.finish = fn; return self end
            function task:setStreamingCallback(fn) self.stream = fn; return self end
            e.tasks[#e.tasks + 1] = task
            return task
        end },
    }
    e.app = {
        pid = function() return e.pid or 80 end,
        bundleID = function() return "com.barut.OmniWM" end,
        isRunning = function() return not e.terminated end,
        isHidden = function() return e.appHidden == true end,
        allWindows = function() return e.windows end,
    }
    e.apps = { e.app }
    function e:window(id, screenUUID, properties)
        properties = properties or {}
        local window = { identifier = properties.identifier }
        function window:id() if self.closed then return nil end; return id end
        function window:application() return properties.app or e.app end
        function window:screen()
            if self.noScreen then return nil end
            return { getUUID = function() return self.uuid or screenUUID end }
        end
        function window:role() return "AXWindow" end
        function window:subrole() return properties.standard and "AXStandardWindow" or "AXFloatingWindow" end
        function window:isVisible() return not self.hidden end
        function window:isMinimized() return self.minimized == true end
        function window:focus()
            if self.failFocus then error("Stale accessibility element") end
            e.focuses = e.focuses + 1
            if not self.ignoreFocus then e.focused = self end
            return self
        end
        return window
    end
    e.quake = e:window(900, "UUID-B")
    e.source = e:window(100, "UUID-A", { standard = true })
    e.destination = e:window(200, "UUID-B", { standard = true })
    e.focused, e.windows = e.source, { e.quake }
    e.onScreen = { { kCGWindowNumber = 900, kCGWindowOwnerPID = 80, kCGWindowAlpha = 1 } }
    e.instance = QuakeFocus.new(options, e.hs):start()
    active = e.instance
    function e:line(message)
        self.frameCount = (self.frameCount or 0) + 1
        local line = string.format('{"fixture":%d}', self.frameCount)
        self.frames[line] = message
        return line .. "\n"
    end
    function e:stdout(text, task)
        task = task or self.tasks[#self.tasks]
        return task.stream(task, text, "")
    end
    function e:send(message) return self:stdout(self:line(message)) end
    function e:focus(id)
        return self:send({ kind = "event", ok = true, channel = "focused-monitor",
            result = { kind = "focused-monitor", payload = { display = id and { id = id } or nil } } })
    end
    function e:displays(displays)
        return self:send({ kind = "event", ok = true, channel = "display-changed",
            result = { kind = "displays", payload = { displays = displays or {
                { id = "display:1", uuid = "UUID-A" }, { id = "display:3", uuid = "UUID-B" },
            } } } })
    end
    function e:seed(focusFirst)
        self:send({ kind = "subscribe", ok = true, status = "subscribed" })
        if focusFirst then self:focus("display:1"); self:displays()
        else self:displays(); self:focus("display:1") end
    end
    function e:tick(seconds)
        self.time = self.time + (seconds or 0.001)
        local timers = self.timers
        self.timers = {}
        for _, timer in ipairs(timers) do
            if not timer.stopped then
                if timer.due <= self.time then timer.fn()
                else self.timers[#self.timers + 1] = timer end
            end
        end
    end
    function e:enter() self.focused = self.destination; self:focus("display:3") end
    return e
end

test("startup snapshots in either order never change focus", function()
    for _, focusFirst in ipairs({ false, true }) do
        local e = environment()
        e:seed(focusFirst); e:tick(); eq(e.focuses, 0)
        e:enter(); e:tick(); eq(e.focuses, 1)
        e.instance:stop()
    end
end)

test("one persistent subscription and one focus attempt without a fixed delay", function()
    local e = environment({ debug = true })
    eq(table.concat(e.tasks[1].args, " "), "subscribe focused-monitor,display-changed --format ndjson")
    e:seed(); e:enter(); eq(e.focuses, 0)
    eq(e.instance.focusTimer.due, e.time)
    e:tick(); eq(e.focuses, 1); eq(#e.tasks, 1)
    e:tick(); eq(e.instance:diagnostics().metrics.focused, 1)
    eq(e.instance:diagnostics().metrics.lastLatencyMs, 1)
    e:focus("display:3"); e:tick(); eq(e.focuses, 1)
end)

test("connection prewarms process discovery without retaining a stale window", function()
    local e = environment(); eq(e.applicationLookups, nil)
    e:seed(); eq(e.applicationLookups, 1); eq(e.focuses, 0)
    e.quake.closed = true
    e.windows = { e:window(901, "UUID-B") }; e.onScreen[1].kCGWindowNumber = 901
    e:enter(); e:tick(); eq(e.focuses, 1); eq(e.focused:id(), 901)
    eq(e.applicationLookups, 1)
end)

test("multiple frames and split lines decode only when complete", function()
    local e = environment()
    local line = e:line({ kind = "subscribe", ok = true, status = "subscribed" })
    e:stdout(line:sub(1, 5)); eq(e.instance.connected, false)
    e:stdout(line:sub(6)); eq(e.instance.connected, true)
    e:displays(); e:focus("display:1")
    local function event(id) return { kind = "event", ok = true, channel = "focused-monitor",
        result = { kind = "focused-monitor", payload = { display = { id = id } } } } end
    e:stdout(e:line(event("display:3")) .. e:line(event("display:1")))
    e:tick(); eq(e.focuses, 0)
end)

test("same-monitor focus never triggers restoration", function()
    local e = environment(); e:seed()
    e.quake.uuid = "UUID-A"
    e:focus("display:1"); e:tick(); eq(e.focuses, 0)
end)

test("panel on another monitor is left alone", function()
    local e = environment(); e:seed(); e.quake.uuid = "UUID-A"
    e:enter(); e:tick(); eq(e.focuses, 0)
end)

test("already focused Quake is left alone", function()
    local e = environment(); e:seed(); e.focused = e.quake
    e:focus("display:3"); e:tick(); eq(e.focuses, 0)
end)

test("hidden, minimized, closed, transparent and off-screen panels never receive focus", function()
    local cases = {
        function(e) e.quake.hidden = true end,
        function(e) e.quake.minimized = true end,
        function(e) e.quake.closed = true end,
        function(e) e.onScreen[1].kCGWindowAlpha = 0 end,
        function(e) e.onScreen = {} end,
        function(e) e.appHidden = true end,
        function(e) e.windows = {} end,
        function(e) e.quake.noScreen = true end,
        function(e) e.onScreen[1].kCGWindowOwnerPID = 123 end,
    }
    for _, change in ipairs(cases) do
        local e = environment(); e:seed(); e:enter(); change(e)
        e:tick(); eq(e.focuses, 0); e.instance:stop()
    end
end)

test("fresh discovery uses the reopened panel instead of a stale window ID", function()
    local e = environment(); e:seed(); e:enter()
    e.quake.closed = true
    e.windows = { e:window(901, "UUID-B") }
    e.onScreen[1].kCGWindowNumber = 901
    e:tick(); eq(e.focuses, 1); eq(e.focused:id(), 901)
end)

test("ambiguous floating windows fail safely", function()
    local e = environment(); e:seed()
    e.windows[2] = e:window(902, "UUID-B")
    e:enter(); e:tick(); eq(e.focuses, 0)
end)

test("explicit Quake identifier resolves floating-window ambiguity", function()
    local e = environment(); e:seed()
    e.quake.identifier = "com.omniwm.quakeTerminal"
    e.windows[2] = e:window(902, "UUID-B")
    e:enter(); e:tick(); eq(e.focuses, 1)
end)

test("duplicate Quake identifiers fail safely", function()
    local e = environment(); e:seed()
    e.quake.identifier = "com.omniwm.quakeTerminal"
    e.windows[2] = e:window(902, "UUID-B", { identifier = "com.omniwm.quakeTerminal" })
    e:enter(); e:tick(); eq(e.focuses, 0)
end)

test("another identified OmniWM panel is never treated as Quake", function()
    local e = environment(); e:seed(); e.quake.identifier = "settings-panel"
    e:enter(); e:tick(); eq(e.focuses, 0)
end)

test("rapid reversals only act on the latest destination", function()
    local e = environment(); e:seed()
    e:enter(); e.focused = e.source; e:focus("display:1")
    e:tick(); eq(e.focuses, 0)
    e:enter(); e:focus("display:1"); e:enter(); e:tick(0.06); eq(e.focuses, 1)
end)

test("rapid transitions wait for a quiet interval before dispatching native focus", function()
    local e = environment(); e:seed(); e:enter(); e:tick(); eq(e.focuses, 1)
    e.focused = e.source; e:focus("display:1")
    e:enter(); e:tick(0.049); eq(e.focuses, 1)
    e:focus("display:1"); e:tick(0.06); eq(e.focuses, 1)
    e:enter(); e:tick(0.06); eq(e.focuses, 2)
end)

test("user input cancels pending work without consuming the event", function()
    local e = environment(); e:seed(); e:enter()
    eq(e.tap.callback(), false)
    e:tick(); eq(e.focuses, 0)
end)

test("a later same-monitor native focus change supersedes the attempt", function()
    local e = environment(); e:seed(); e:enter()
    e.focused = e:window(201, "UUID-B", { standard = true })
    e:tick(); eq(e.focuses, 0)
end)

test("the first native focus arrival on the destination is accepted", function()
    local e = environment(); e:seed(); e:focus("display:3")
    e.focused = e.destination
    e:tick(); eq(e.focuses, 1)
end)

test("an empty destination can receive Quake focus without another native window", function()
    local e = environment(); e:seed(); e.focused = nil
    e:focus("display:3"); e:tick(); eq(e.focuses, 1)
end)

test("disabled input observation and Secure Input prevent focus", function()
    for _, secure in ipairs({ false, true }) do
        local e = environment(); e:seed(); e:enter()
        if secure then e.secure = true else e.tap:stop() end
        e:tick(); eq(e.focuses, 0); e.instance:stop()
    end
end)

test("an accessibility failure skips focus without throwing", function()
    local e = environment(); e:seed(); e:enter()
    e.quake.role = function() error("AX failure") end
    e:tick(); eq(e.focuses, 0)
end)

test("a failed focus attempt never schedules a retry", function()
    local e = environment(); e:seed(); e.quake.ignoreFocus = true
    e:enter(); e:tick(); e:tick(); e:tick(10)
    eq(e.focuses, 1); eq(e.instance:diagnostics().metrics.focused, 0)
end)

test("display snapshots for ordinary monitor switches do not cancel valid work", function()
    local e = environment(); e:seed(); e:enter(); e:displays()
    e:tick(); eq(e.focuses, 1)
end)

test("changed display UUIDs invalidate pending focus", function()
    local e = environment(); e:seed(); e:enter()
    e:displays({ { id = "display:1", uuid = "UUID-A" }, { id = "display:3", uuid = "UUID-C" } })
    e:tick(); eq(e.focuses, 0)
end)

test("unknown display IDs fail safely", function()
    local e = environment(); e:seed(); e:focus("display:99")
    e:tick(); eq(e.focuses, 0)
end)

test("disconnect cancels work and reconnect establishes a fresh baseline", function()
    local e = environment(); e:seed(); e:enter()
    local old = e.tasks[1]
    local late = old.stream
    old.finish(2)
    e:tick(); eq(e.focuses, 0); eq(e.instance.connected, false)
    e:tick(0.5); eq(#e.tasks, 2)
    eq(late(old, e:line({ kind = "subscribe", ok = true, status = "subscribed" }), ""), false)
    e:seed(); e:tick(); eq(e.focuses, 0)
    e:enter(); e:tick(); eq(e.focuses, 1)
end)

test("startup failures retry with bounded backoff", function()
    local e = environment()
    e.startFailure = true
    e.tasks[1].finish(2)
    e:tick(0.5); eq(#e.tasks, 2)
    e:tick(1); eq(#e.tasks, 3)
    e:tick(2); e:tick(4); e:tick(5)
    eq(e.instance.retryDelay, 5)
end)

test("malformed or oversized stream data invalidates pending focus", function()
    for _, text in ipairs({ "invalid\n", string.rep("x", 1024 * 1024 + 1) }) do
        local e = environment(); e:seed(); e:enter()
        e:stdout(text); e:tick(); eq(e.focuses, 0)
        eq(e.instance.connected, false); eq(e.tasks[1].terminated, true)
        e.instance:stop()
    end
end)

test("screen changes terminate the old subscription and cancel focus", function()
    local e = environment(); e:seed(); e:enter()
    e.instance.screenWatcher.callback(); e:tick()
    eq(e.focuses, 0); eq(e.tasks[1].terminated, true)
end)

test("OmniWM restart invalidates the old process and panel references", function()
    local e = environment(); e:seed(); e:enter()
    e.instance.appWatcher.callback("OmniWM", e.hs.application.watcher.terminated, e.app)
    e:tick(); eq(e.focuses, 0)
    e.pid = 81; e:tick(0.5); e:seed()
    e.onScreen[1].kCGWindowOwnerPID = 81
    e:enter(); e:tick(); eq(e.focuses, 1)
end)

test("lock suspends reconnection and unlock resets the baseline", function()
    local e = environment(); e:seed(); e:enter()
    e.instance.sessionWatcher.callback(e.hs.caffeinate.watcher.screensDidLock)
    e:tick(10); eq(e.focuses, 0); eq(#e.tasks, 1)
    eq(e.instance:diagnostics().suspended, true)
    e.instance.sessionWatcher.callback(e.hs.caffeinate.watcher.screensDidUnlock)
    e:tick(5); eq(#e.tasks, 2)
    e:seed(); e:tick(); eq(e.focuses, 0)
end)

test("repeated starts and replacement instances never duplicate subscriptions", function()
    local e = environment(); e:seed()
    e.instance:start(); eq(#e.tasks, 1)
    local old, tap = e.instance, e.tap
    active = QuakeFocus.new({}, e.hs):start()
    eq(old.running, false); eq(tap.enabled, false); eq(e.tasks[1].terminated, true)
    eq(#e.tasks, 2)
end)

test("stop removes watchers, timers and callbacks, including after a restart", function()
    local e = environment(); e:seed(); e:enter()
    local oldTimer = e.instance.focusTimer
    local screen = e.instance.screenWatcher
    e.instance:stop():stop(); e:tick(10)
    eq(e.focuses, 0); eq(screen.enabled, false); eq(e.tap.enabled, false)
    e.instance:start()
    oldTimer.fn(); eq(e.focuses, 0)
    e:seed(); e:enter(); e:tick(); eq(e.focuses, 1)
end)

test("disabled configuration starts no tasks or watchers", function()
    local e = environment({ enabled = false })
    eq(#e.tasks, 0); eq(e.tap, nil); eq(e.instance.running, false)
end)

test("diagnostics are bounded copies and logging defaults to off", function()
    local e = environment(); e:seed(); e:enter(); e:tick(); e:tick()
    eq(#e.instance:diagnostics().trace, 0)
    local snapshot = e.instance:diagnostics()
    snapshot.metrics.attempts = 500
    eq(e.instance:diagnostics().metrics.attempts, 1)
    e.instance:stop()
    e = environment({ debug = true }); e:seed()
    for _ = 1, 80 do e:enter(); e:focus("display:1") end
    snapshot = e.instance:diagnostics(); eq(#snapshot.trace, 64)
    snapshot.trace[1].event = "modified"
    assert(e.instance:diagnostics().trace[1].event ~= "modified")
end)

print(string.format("\n%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
