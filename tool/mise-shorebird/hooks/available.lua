-- Only the version lib/pin.lua pins, as no other can be installed: so latest,
-- which mise installs on Windows, is that one too.
function PLUGIN:Available(ctx)
    return { { version = require("pin").version } }
end
