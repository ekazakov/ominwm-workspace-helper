local prefix = (...):match("^(.*%.)") or ""
local OmniWM = require(prefix .. "omniwm")
local M = {}
local registryKey = "__omniwm_quake_focus_instance"
local bundleID = "com.barut.OmniWM"
local quakeIdentifier = "com.omniwm.quakeTerminal"
local maxLineBytes = 1024 * 1024

local function uuid(value)
    if type(value) == "string" and value ~= "" then return value:lower() end
end

local function sameMap(a, b)
    for key, value in pairs(a) do if b[key] ~= value then return false end end
    for key, value in pairs(b) do if a[key] ~= value then return false end end
    return true
end

local function sameWindow(a, b)
    if not a or not b then return a == b end
    return a.id == b.id and a.pid == b.pid
end

function M.new(options, runtime)
    local h = runtime or hs
    local config = { enabled = true, debug = false }
    for key, value in pairs(options or {}) do
        assert(config[key] ~= nil or key == "cliPath", "Unknown Quake focus option: " .. tostring(key))
        config[key] = value
    end
    assert(type(config.enabled) == "boolean", "Invalid enabled")
    assert(type(config.debug) == "boolean", "Invalid debug")
    assert(config.cliPath == nil or type(config.cliPath) == "string", "Invalid cliPath")
    local self = { running = false, config = config, generation = 0, session = 0,
        displayUUIDs = {}, metrics = { transitions = 0, attempts = 0, focused = 0, skipped = 0 }, trace = {} }

    local function record(event, reason, latency)
        if not config.debug then return end
        local entry = { event = event, reason = reason, time = h.timer.absoluteTime(), latencyMs = latency }
        self.trace[#self.trace + 1] = entry
        if #self.trace > 64 then table.remove(self.trace, 1) end
        if self.log then
            self.log.d(event .. (reason and ": " .. reason or "")
                .. (latency and string.format(" (%.2f ms)", latency) or ""))
        end
    end

    local function cancel(reason)
        self.generation = self.generation + 1
        if self.focusTimer then self.focusTimer:stop(); self.focusTimer = nil end
        if self.confirmTimer then self.confirmTimer:stop(); self.confirmTimer = nil end
        if self.pending then
            self.metrics.skipped = self.metrics.skipped + 1
            record("cancelled", reason)
        end
        self.pending = nil
    end

    local function reset(reason)
        cancel(reason)
        self.connected, self.focusSeen, self.displaysSeen = false, false, false
        self.monitorID, self.displayUUIDs = nil, {}
        self.application, self.axApplication = nil, nil
        self.lastTransitionTime = nil
    end

    local function nativeFocus(includeScreen)
        local window = h.window.focusedWindow()
        if not window then return nil end
        local element = h.axuielement.windowElement(window)
        local pid = element and element:pid()
        local screen = includeScreen ~= false and window:screen() or nil
        local id = window:id()
        if not id or not pid then error("Focused window is unavailable") end
        return { id = id, pid = pid, uuid = screen and uuid(screen:getUUID()) }
    end

    local function findQuake()
        local stage = h.timer.absoluteTime()
        local function timing(name)
            record("timing-discovery-" .. name, nil, (h.timer.absoluteTime() - stage) / 1e6)
            stage = h.timer.absoluteTime()
        end
        local app = self.application
        if not app then
            local apps = h.application.applicationsForBundleID(bundleID)
            if type(apps) ~= "table" or #apps ~= 1 then return nil, "OmniWM process is unavailable or ambiguous" end
            app = apps[1]
            self.application = app
            self.axApplication = h.axuielement.applicationElement(app)
        end
        if not self.axApplication or self.axApplication:isValid() ~= true or app:isHidden() then
            return nil, "OmniWM is unavailable or hidden"
        end
        timing("application")
        local application = self.axApplication
        local elements = application and application:attributeValue("AXWindows")
        if type(elements) ~= "table" then return nil, "OmniWM windows are unavailable" end
        timing("elements")
        local identified, unidentified = {}, {}
        -- Read identifiers first. Convert only the selected element to an hs.window.
        -- allWindows() constructs every window even though only one panel is needed.
        for _, element in ipairs(elements) do
            local identifier = element:attributeValue("AXIdentifier")
            if identifier == quakeIdentifier then
                identified[#identified + 1] = element
            elseif identifier == nil or identifier == "" then
                unidentified[#unidentified + 1] = element
            end
        end
        local matches = identified
        if #identified == 0 then
            matches = {}
            for _, element in ipairs(unidentified) do
                if element:attributeValue("AXRole") == "AXWindow"
                    and element:attributeValue("AXSubrole") == "AXFloatingWindow" then
                    matches[#matches + 1] = element
                end
            end
        end
        if #matches ~= 1 then return nil, "Quake window is unavailable or ambiguous" end
        timing("identity")
        local window = matches[1]:asHSWindow()
        if not window or window:subrole() ~= "AXFloatingWindow" then return nil, "Quake window is unavailable" end
        timing("wrapper")
        local id = window:id()
        if not id or not window:isVisible() or window:isMinimized() then return nil, "Quake is hidden or closed" end
        local screen = window:screen()
        if not screen then return nil, "Quake has no screen" end
        timing("visibility")
        local onScreen = false
        -- list(true) still uses OnScreenOnly, but includes panels above the Dock.
        for _, entry in ipairs(h.window.list(true) or {}) do
            if entry.kCGWindowNumber == id and entry.kCGWindowOwnerPID == app:pid()
                and type(entry.kCGWindowAlpha) == "number" and entry.kCGWindowAlpha > 0 then
                onScreen = true
                break
            end
        end
        if not onScreen then return nil, "Quake is not on screen" end
        timing("onscreen")
        return { window = window, id = id, pid = app:pid(), uuid = uuid(screen:getUUID()) }
    end

    local function attempt(pending)
        local ok, reason = pcall(function()
            if not self.connected or not self.displaysSeen or self.monitorID ~= pending.monitorID
                or self.displayUUIDs[pending.monitorID] ~= pending.uuid then
                return "Monitor state changed"
            end
            if not self.inputTap:isEnabled() or h.eventtap.isSecureInputEnabled() then
                return "Input observation is unavailable"
            end
            local stage = h.timer.absoluteTime()
            local current = nativeFocus()
            record("timing-current-focus", nil, (h.timer.absoluteTime() - stage) / 1e6)
            -- A first focus arrival on the destination belongs to the monitor switch.
            -- Once focus already reached that display, any further change supersedes us.
            if not sameWindow(current, pending.focus) then
                if not current or current.uuid ~= pending.uuid
                    or (pending.focus and pending.focus.uuid == pending.uuid) then
                    return "Native focus changed"
                end
            end
            stage = h.timer.absoluteTime()
            local quake, why = findQuake()
            record("timing-discovery", nil, (h.timer.absoluteTime() - stage) / 1e6)
            if not quake then return why end
            record("quake-found", tostring(quake.id) .. " on " .. tostring(quake.uuid))
            if quake.uuid ~= pending.uuid then return "Quake is on another monitor" end
            if sameWindow(current, quake) then return "Quake is already focused" end
            self.metrics.attempts = self.metrics.attempts + 1
            record("focus-attempt", nil, (h.timer.absoluteTime() - pending.started) / 1e6)
            stage = h.timer.absoluteTime()
            quake.window:focus()
            record("timing-focus-call", nil, (h.timer.absoluteTime() - stage) / 1e6)
            local function confirm()
                if not self.running or self.generation ~= pending.generation then return true end
                local success, focused = pcall(nativeFocus, false)
                if success and sameWindow(focused, quake) then
                    self.metrics.focused = self.metrics.focused + 1
                    self.metrics.lastLatencyMs = (h.timer.absoluteTime() - pending.started) / 1e6
                    record("focused", nil, self.metrics.lastLatencyMs)
                    return true
                end
                return false
            end
            if not confirm() then
                self.confirmTimer = h.timer.doAfter(0, function()
                    self.confirmTimer = nil
                    if not confirm() then record("focus-unconfirmed", "No retry") end
                end)
            end
        end)
        if not ok then reason = "Accessibility query failed: " .. tostring(reason) end
        if reason then
            self.metrics.skipped = self.metrics.skipped + 1
            record("skipped", reason)
        end
    end

    local function monitorChanged(id)
        local started = h.timer.absoluteTime()
        if id == self.monitorID and self.focusSeen then return end
        local previous = self.monitorID
        self.monitorID, self.focusSeen = id, true
        cancel("Monitor changed")
        if not previous or not self.displaysSeen or not self.connected then return end
        local rapid = self.lastTransitionTime and started - self.lastTransitionTime < 150e6
        self.lastTransitionTime = started
        self.metrics.transitions = self.metrics.transitions + 1
        record("monitor-changed", previous .. " -> " .. id)
        local destination = self.displayUUIDs[id]
        if not destination then record("skipped", "Unknown display UUID"); return end
        local ok, focused = pcall(nativeFocus)
        record("timing-baseline-focus", nil, (h.timer.absoluteTime() - started) / 1e6)
        if not ok then record("skipped", "Native focus is unavailable"); return end
        local pending = { generation = self.generation, monitorID = id, uuid = destination,
            focus = focused, started = started }
        self.pending = pending
        -- During a burst, wait for a quiet interval before issuing an irreversible
        -- native focus request. Once dispatched, macOS activation cannot be cancelled.
        self.focusTimer = h.timer.doAfter(rapid and 0.05 or 0, function()
            self.focusTimer = nil
            if not self.running or self.generation ~= pending.generation then return end
            self.pending = nil
            attempt(pending)
        end)
    end

    local connect, reconnect
    local function drop(reason)
        self.session = self.session + 1
        reset(reason)
        if self.task then
            local task = self.task
            self.task = nil
            task:setCallback(nil)
            task:setStreamingCallback(nil)
            task:terminate()
        end
    end

    local function receive(message)
        if type(message) ~= "table" or message.ok ~= true then error("Unsuccessful subscription response") end
        if message.kind == "subscribe" and message.status == "subscribed" then
            reset("Subscription initialized")
            self.connected = true
            self.retryDelay = 0.5
            record("connected")
            -- Resolve application and accessibility services before the first switch.
            -- This only reads window state and never changes focus or visibility.
            pcall(findQuake)
            return
        end
        if message.kind ~= "event" or not self.connected then error("Unexpected subscription message") end
        local result = message.result
        if type(result) ~= "table" or type(result.payload) ~= "table" then error("Missing event payload") end
        if message.channel == "focused-monitor" and result.kind == "focused-monitor" then
            local display = result.payload.display
            if display == nil then
                cancel("No focused monitor")
                self.monitorID, self.focusSeen = nil, false
            elseif type(display) == "table" and type(display.id) == "string" then
                monitorChanged(display.id)
            else error("Invalid focused monitor") end
        elseif message.channel == "display-changed" and result.kind == "displays" then
            local displays = result.payload.displays
            if type(displays) ~= "table" then error("Invalid display inventory") end
            local mapping = {}
            for _, display in ipairs(displays) do
                if type(display.id) ~= "string" or not uuid(display.uuid) or mapping[display.id] then
                    error("Invalid display identity")
                end
                mapping[display.id] = uuid(display.uuid)
            end
            if self.displaysSeen and not sameMap(mapping, self.displayUUIDs) then
                cancel("Display inventory changed")
                -- Inventory and focus snapshots are not atomic. Seed a new baseline.
                self.monitorID, self.focusSeen = nil, false
            end
            self.displayUUIDs, self.displaysSeen = mapping, true
        else error("Unexpected subscription channel") end
    end

    reconnect = function()
        if not self.running or self.retryTimer or self.suspended then return end
        local delay = self.retryDelay or 0.5
        self.retryDelay = math.min(delay * 2, 5)
        self.retryTimer = h.timer.doAfter(delay, function()
            self.retryTimer = nil
            if self.running and not self.suspended then connect() end
        end)
    end

    connect = function()
        if not self.running or self.task or self.suspended then return end
        reset("Connecting")
        self.session = self.session + 1
        local session, buffer = self.session, ""
        local task
        task = h.task.new(self.path, function(code)
            if not self.running or self.session ~= session then return end
            self.task = nil
            self.session = self.session + 1
            reset("Subscription exited")
            record("disconnected", "exit " .. tostring(code))
            reconnect()
        end, function(source, stdout, stderr)
            if not source or not self.running or self.session ~= session then return false end
            if stderr and stderr ~= "" then record("subscription-stderr", stderr:sub(1, 512)) end
            buffer = buffer .. (stdout or "")
            while true do
                local newline = buffer:find("\n", 1, true)
                if not newline then break end
                if newline > maxLineBytes then drop("Oversized subscription message"); reconnect(); return false end
                local line = buffer:sub(1, newline - 1)
                buffer = buffer:sub(newline + 1)
                if line:match("%S") then
                    local ok, why = pcall(function() receive(h.json.decode(line)) end)
                    if not ok then
                        record("protocol-error", tostring(why))
                        drop("Invalid subscription data")
                        reconnect()
                        return false
                    end
                end
            end
            if #buffer > maxLineBytes then drop("Oversized subscription message"); reconnect(); return false end
            return true
        end, { "subscribe", "focused-monitor,display-changed", "--format", "ndjson" })
        self.task = task
        if not task or not task:start() then
            drop("Cannot start subscription")
            reconnect()
        end
    end

    function self:start()
        if self.running or not config.enabled then return self end
        self.path, self.pathError = OmniWM.findCLI(h, config.cliPath)
        assert(self.path, self.pathError)
        local previous = rawget(_G, registryKey)
        if previous and previous ~= self then previous:stop() end
        self.log = h.logger.new("omniwm-quake", config.debug and "debug" or "warning")
        self.running, self.suspended = true, false
        rawset(_G, registryKey, self)
        local ok, why = pcall(function()
            local types = h.eventtap.event.types
            self.inputTap = h.eventtap.new({ types.keyDown, types.leftMouseDown, types.rightMouseDown,
                types.otherMouseDown, types.scrollWheel }, function()
                cancel("User input")
                return false
            end):start()
            self.screenWatcher = h.screen.watcher.new(function()
                drop("Screens changed")
                reconnect()
            end):start()
            self.appWatcher = h.application.watcher.new(function(name, event, app)
                if event ~= h.application.watcher.launched and event ~= h.application.watcher.terminated then return end
                if (app and app:bundleID() == bundleID) or name == "OmniWM" then
                    drop("OmniWM lifecycle changed")
                    reconnect()
                end
            end):start()
            local events = h.caffeinate.watcher
            self.sessionWatcher = events.new(function(event)
                if event == events.screensDidLock or event == events.systemWillSleep
                    or event == events.sessionDidResignActive then
                    self.suspended = true
                    if self.retryTimer then self.retryTimer:stop(); self.retryTimer = nil end
                    drop("Desktop session suspended")
                elseif event == events.screensDidUnlock or event == events.systemDidWake
                    or event == events.sessionDidBecomeActive then
                    self.suspended = false
                    drop("Desktop session resumed")
                    reconnect()
                end
            end):start()
            connect()
        end)
        if not ok then self:stop(); error(why) end
        return self
    end

    function self:stop()
        self.running = false
        drop("Stopped")
        if self.retryTimer then self.retryTimer:stop(); self.retryTimer = nil end
        for _, key in ipairs({ "inputTap", "screenWatcher", "appWatcher", "sessionWatcher" }) do
            if self[key] then self[key]:stop(); self[key] = nil end
        end
        if rawget(_G, registryKey) == self then rawset(_G, registryKey, nil) end
        return self
    end

    function self:diagnostics()
        local metrics, trace = {}, {}
        for key, value in pairs(self.metrics) do metrics[key] = value end
        for i, entry in ipairs(self.trace) do
            trace[i] = {}
            for key, value in pairs(entry) do trace[i][key] = value end
        end
        return { running = self.running, connected = self.connected, cliPath = self.path,
            monitorID = self.monitorID, pending = self.pending ~= nil, suspended = self.suspended,
            inputObserverEnabled = self.inputTap and self.inputTap:isEnabled() or false,
            metrics = metrics, trace = trace }
    end
    return self
end

return M
