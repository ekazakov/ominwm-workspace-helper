-- Read roles, focus attributes and supported actions without reading terminal text.
local app = assert(hs.application.applicationsForBundleID("com.barut.OmniWM")[1], "OmniWM is unavailable")
local application = hs.axuielement.applicationElement(app)
local result = { pid = app:pid(), nodes = {}, accessibility = hs.accessibilityState(),
    running = app:isRunning(), appWindowCount = #app:allWindows() }
result.applicationValid, result.applicationError = application:isValid()
local windows, windowsError = application:attributeValue("AXWindows")
result.windowsError = windowsError
local function attributes(element)
    local values = {}
    for _, name in ipairs({ "AXFocused", "AXMain", "AXFocusedWindow", "AXFocusedUIElement" }) do
        local value, why = element:attributeValue(name)
        values[name] = { settable = element:isAttributeSettable(name),
            value = type(value) == "boolean" and value or nil, error = why }
    end
    return values
end
result.application = { attributes = attributes(application), actions = application:actionNames() }
local function visit(element, path, depth)
    if #result.nodes >= 40 then return end
    result.nodes[#result.nodes + 1] = { path = path, role = element:attributeValue("AXRole"),
        subrole = element:attributeValue("AXSubrole"), attributes = attributes(element),
        attributeNames = element:attributeNames(), actions = element:actionNames() }
    if depth == 0 then return end
    for index, child in ipairs(element:attributeValue("AXChildren") or {}) do
        visit(child, path .. "." .. index, depth - 1)
    end
end
for _, element in ipairs(windows or {}) do
    if element:attributeValue("AXIdentifier") == "com.omniwm.quakeTerminal" then
        result.windowID = element:asHSWindow():id()
        visit(element, "window", 4)
    end
end
local system = hs.axuielement.systemWideElement()
local focusedApp, appError = system:attributeValue("AXFocusedApplication")
local focusedUI, uiError = system:attributeValue("AXFocusedUIElement")
result.current = { applicationPID = focusedApp and focusedApp:pid(),
    elementPID = focusedUI and focusedUI:pid(), elementRole = focusedUI and focusedUI:attributeValue("AXRole"),
    appError = appError, uiError = uiError }
local file = assert(io.open("/private/tmp/omniwm-quake-accessibility-01a1eeae.json", "w"))
file:write(hs.json.encode(result, true))
file:close()
return "Quake accessibility inspection complete"
