-- Run explicitly from the Hammerspoon Console. Never loaded by the installer.
local source = debug.getinfo(1, "S").source:sub(2)
local root = assert(source:match("^(.*)/tests/[^/]+$"))
local originalPath = package.path
package.path = root .. "/?.lua;" .. package.path
local ok, modules = pcall(function()
    return { require("quake_focus"), require("omniwm") }
end)
package.path = originalPath
assert(ok, modules)
if omniwmQuakeLive then omniwmQuakeLive:stop() end

local Live = { reportPath = "/private/tmp/omniwm-quake-live-01a1eeae.json", timers = {}, tasks = {} }
local runtime = setmetatable({ logger = { new = function(name) return hs.logger.new(name, "warning") end } }, { __index = hs })
Live.helper = modules[1].new({ debug = rawget(_G, "omniwmQuakeProfile") == true }, runtime)
Live.cli = modules[2].new(hs, { taskTimeout = 3 }, hs.logger.new("quake-live", "warning"))

local function focus()
    local w = hs.window.focusedWindow()
    if not w then return {} end
    local a, s = w:application(), w:screen()
    return { id = w:id(), pid = a and a:pid(), screenUUID = s and s:getUUID() }
end

local function panels()
    local result, onScreen = {}, {}
    for _, entry in ipairs(hs.window.list(true) or {}) do
        if type(entry.kCGWindowAlpha) == "number" and entry.kCGWindowAlpha > 0 then
            onScreen[entry.kCGWindowNumber] = entry.kCGWindowOwnerPID
        end
    end
    for _, app in ipairs(hs.application.applicationsForBundleID("com.barut.OmniWM")) do
        for _, w in ipairs(app:allWindows()) do
            if w:role() == "AXWindow" and w:subrole() == "AXFloatingWindow" then
                local screen = w:screen()
                local ax = hs.axuielement.windowElement(w)
                result[#result + 1] = { id = w:id(), pid = app:pid(), visible = w:isVisible(),
                    onScreen = onScreen[w:id()] == app:pid(), screenUUID = screen and screen:getUUID(),
                    identifier = ax and ax:attributeValue("AXIdentifier") }
            end
        end
    end
    return result
end

function Live:save()
    local file = assert(io.open(self.reportPath .. ".new", "w"))
    file:write(hs.json.encode(self.report, true))
    file:close()
    assert(os.rename(self.reportPath .. ".new", self.reportPath))
end

function Live:after(delay, fn)
    local timer
    timer = hs.timer.doAfter(delay, function()
        self.timers[timer] = nil
        local success, why = xpcall(fn, debug.traceback)
        if not success then
            self.report.error, self.report.status = tostring(why), "failed"
            self.helper:stop()
            self:save()
        end
    end)
    self.timers[timer] = true
end

function Live:stop()
    for timer in pairs(self.timers) do timer:stop() end
    self.timers = {}
    self.helper:stop()
    if self.keyboardTap then self.keyboardTap:stop(); self.keyboardTap = nil end
    self.cli:stop()
    if self.report then
        self.report.status = "stopped"
        self.report.diagnostics = self.helper:diagnostics()
        self.report.helperStopped = not self.report.diagnostics.running
        self:save()
    end
end

function Live:run(count, expectedVisible)
    assert(not self.report or self.report.status ~= "running", "A live test is already running")
    assert(type(count) == "number" and count >= 1 and count <= 100, "Invalid switch count")
    self.report = { status = "running", expectedVisible = expectedVisible, count = count, samples = {},
        initialFocus = focus(), initialPanels = panels(), started = os.date("!%Y-%m-%dT%H:%M:%SZ") }
    self:save()
    self.helper:start()
    local function finish(why)
        self.report.error = why
        self.report.status = why and "failed" or "complete"
        self.report.finalPanels = panels()
        self.report.diagnostics = self.helper:diagnostics()
        self.helper:stop()
        self.report.helperStopped = not self.helper:diagnostics().running
        self:save()
        print("QUAKE_LIVE_RESULT", self.report.status, #self.report.samples, self.reportPath)
    end
    local function step()
        if #self.report.samples >= count then finish(); return end
        local before = focus()
        local metrics = self.helper:diagnostics().metrics
        local started = hs.timer.absoluteTime()
        self.cli:run({ "command", "focus-monitor", "next" }, function(_, err)
            if err then finish(err); return end
            self:after(0.12, function()
                self.cli:query("focused-monitor", function(payload, why)
                    if not payload then finish(why); return end
                    local current = self.helper:diagnostics()
                    self.report.samples[#self.report.samples + 1] = {
                        before = before, focused = focus(), display = payload.display,
                        commandToObservationMs = (hs.timer.absoluteTime() - started) / 1e6,
                        focusAttempts = current.metrics.attempts - metrics.attempts,
                        confirmedFocus = current.metrics.focused - metrics.focused,
                        helperLatencyMs = current.metrics.focused > metrics.focused and current.metrics.lastLatencyMs or nil,
                    }
                    self:save()
                    self:after(0.04, step)
                end)
            end)
        end)
    end
    self:after(0.5, function()
        if not self.helper:diagnostics().connected then finish("Subscription did not connect"); return end
        step()
    end)
    return self.reportPath
end

function Live:behavior(disabled, rapidCount)
    assert(not self.report or self.report.status ~= "running", "A live test is already running")
    local initial = panels()
    assert(#initial == 1 and initial[1].onScreen, "One visible Quake panel is required")
    local quake = initial[1]
    rapidCount = rapidCount or 10
    assert(type(rapidCount) == "number" and rapidCount >= 1 and rapidCount <= 20, "Invalid rapid switch count")
    self.reportPath = "/private/tmp/omniwm-quake-behavior-01a1eeae.json"
    self.report = { status = "running", initialPanels = initial, helperEnabled = not disabled }
    self:save()
    if not disabled then self.helper:start() end
    local mapping = {}
    local function finish(why)
        self.report.error = why
        self.report.status = why and "failed" or "complete"
        self.report.finalPanels = panels()
        self.report.diagnostics = self.helper:diagnostics()
        self.helper:stop()
        self.report.helperStopped = not self.helper:diagnostics().running
        self:save()
        print("QUAKE_BEHAVIOR_RESULT", self.report.status, self.reportPath)
    end
    local function rapid(remaining)
        if remaining == 0 then
            self:after(0.25, function()
                self.cli:query("focused-monitor", function(payload, why)
                    if not payload then finish(why); return end
                    local display = payload.display and payload.display.id
                    local destination = display and mapping[display]
                    local current = focus()
                    self.report.rapidFocused, self.report.rapidDisplay = current, display
                    self.report.rapidPassed = destination ~= nil and current.screenUUID ~= nil
                        and current.screenUUID:lower() == destination
                        and (disabled or destination ~= quake.screenUUID:lower() or current.id == quake.id)
                    finish(not self.report.rapidPassed and "Final focus disagrees with the latest monitor" or nil)
                end)
            end)
            return
        end
        self.cli:run({ "command", "focus-monitor", "next" }, function(_, why)
            if why then finish(why); return end
            rapid(remaining - 1)
        end)
    end
    local function sameMonitor()
        local target
        for _, window in ipairs(hs.window.allWindows()) do
            local screen = window:screen()
            if window:isStandard() and screen and screen:getUUID() == quake.screenUUID then
                target = window
                break
            end
        end
        if not target then finish("No ordinary window exists on the Quake monitor"); return end
        local attempts = self.helper:diagnostics().metrics.attempts
        self.report.sameMonitorSelected = target:id()
        target:focus()
        self:after(0.2, function()
            self.report.sameMonitorPassed = focus().id == target:id()
                and self.helper:diagnostics().metrics.attempts == attempts
            if not self.report.sameMonitorPassed then finish("Same-monitor focus was overridden"); return end
            self.report.rapidSwitches = rapidCount
            rapid(rapidCount)
        end)
    end
    self:after(0.5, function()
        self.cli:query("displays", function(inventory, failure)
            if not inventory then finish(failure); return end
            for _, display in ipairs(inventory.displays) do mapping[display.id] = display.uuid:lower() end
        self.cli:query("focused-monitor", function(payload, why)
            if not payload then finish(why); return end
            local id = payload.display and payload.display.id
            if id and mapping[id] == quake.screenUUID:lower() then sameMonitor(); return end
            self.cli:run({ "command", "focus-monitor", "next" }, function(_, err)
                if err then finish(err); return end
                self:after(0.2, sameMonitor)
            end)
        end)
        end)
    end)
    return self.reportPath
end

function Live:manual(duration)
    assert(not self.report or self.report.status ~= "running", "A live test is already running")
    duration = duration or 120
    assert(type(duration) == "number" and duration >= 10 and duration <= 180, "Invalid manual test duration")
    self.reportPath = "/private/tmp/omniwm-quake-manual-01a1eeae.json"
    self.report = { status = "running", phase = "connecting", samples = {}, duration = duration,
        initialPanels = panels(), initialFocus = focus() }
    local started, signature = hs.timer.absoluteTime(), nil
    self.helper:start()
    local system = hs.axuielement.systemWideElement()
    local function sample()
        if self.report.status ~= "running" then return end
        local app = system:attributeValue("AXFocusedApplication")
        local element = system:attributeValue("AXFocusedUIElement")
        local current = focus()
        local diagnostics = self.helper:diagnostics()
        local entry = { elapsedMs = (hs.timer.absoluteTime() - started) / 1e6, focused = current,
            focusedApplicationPID = app and app:pid(), focusedElementPID = element and element:pid(),
            focusedElementRole = element and element:attributeValue("AXRole"),
            monitorID = diagnostics.monitorID, attempts = diagnostics.metrics.attempts,
            windowFocusObservations = diagnostics.metrics.focused }
        local nextSignature = hs.json.encode({ focused = current,
            applicationPID = entry.focusedApplicationPID, elementPID = entry.focusedElementPID,
            elementRole = entry.focusedElementRole, monitorID = entry.monitorID,
            attempts = entry.attempts, observations = entry.windowFocusObservations })
        if signature ~= nextSignature then
            self.report.samples[#self.report.samples + 1] = entry
            signature = nextSignature
        end
        self.report.phase = diagnostics.connected and "active" or "connecting"
        self.report.diagnostics = diagnostics
        self:save()
        self:after(0.25, sample)
    end
    self:after(0.5, sample)
    self:after(duration, function()
        self.report.status = "complete"
        self.report.finalPanels = panels()
        self.report.diagnostics = self.helper:diagnostics()
        self.helper:stop()
        self.report.helperStopped = not self.helper:diagnostics().running
        self:save()
        hs.alert.show("Quake focus test stopped", 3)
    end)
    self:save()
    hs.alert.show("Quake focus test active for " .. duration .. " seconds", 5)
    return self.reportPath
end

function Live:keyboard()
    assert(not self.report or self.report.status ~= "running", "A live test is already running")
    self.reportPath = "/private/tmp/omniwm-quake-keyboard-live-01a1eeae.json"
    self.report = { status = "running", phase = "connecting", initialPanels = panels() }
    local attempts = self.helper:diagnostics().metrics.attempts
    self.helper:start()
    self:save()
    local function finish(why)
        if self.keyboardTap then self.keyboardTap:stop(); self.keyboardTap = nil end
        self.report.error, self.report.status = why, why and "failed" or "complete"
        self.report.focused = focus()
        self.report.diagnostics = self.helper:diagnostics()
        self.report.newAttempts = self.report.diagnostics.metrics.attempts - attempts
        self.helper:stop()
        self.report.helperStopped = not self.helper:diagnostics().running
        self:save()
        print("QUAKE_KEYBOARD_RESULT", self.report.status)
    end
    self:after(0.5, function()
        if not self.helper:diagnostics().connected then finish("Subscription did not connect"); return end
        self.report.initialFocus = focus()
        self.report.phase = "ready"
        self.keyboardTap = hs.eventtap.new({ hs.eventtap.event.types.keyDown }, function(event)
            local flags = event:getFlags()
            if event:getKeyCode() == hs.keycodes.map.p and flags.ctrl and flags.alt and flags.shift and flags.cmd then
                self.keyboardTap:stop()
                self.keyboardTap = nil
                self.report.phase = "pressed"
                self:after(0.5, function() finish() end)
            end
            return false
        end):start()
        self:save()
    end)
    local function observeTransition()
        if self.report.status ~= "running" or self.report.phase == "pressed" then return end
        if self.helper:diagnostics().metrics.attempts > attempts then
            self.report.phase = "monitor-transition-observed"
            self:after(0.5, function() finish() end)
        else self:after(0.1, observeTransition) end
    end
    self:after(0.6, observeTransition)
    self:after(90, function()
        if self.report.status == "running" then finish("The global monitor shortcut was not observed") end
    end)
    return self.reportPath
end

omniwmQuakeLive = Live
return Live
