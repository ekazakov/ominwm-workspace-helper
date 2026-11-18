-- Installed separately from the workspace chooser configuration.
if omniwmQuakeFocus then omniwmQuakeFocus:stop() end
omniwmQuakeFocus = require("omniwm-workspace-chooser.quake_focus").new({
    enabled = true,
    debug = false,
    -- cliPath = "/Applications/OmniWM.app/Contents/MacOS/omniwmctl",
}):start()
