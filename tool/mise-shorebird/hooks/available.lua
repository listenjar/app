-- Newest first: the vX.Y.Z tags, by git's listing, which has no hourly limit
-- as GitHub's API does.
function PLUGIN:Available(ctx)
    local cmd = require("cmd")
    local listing = cmd.exec('git ls-remote --tags --refs https://github.com/shorebirdtech/shorebird.git "v*"')
    local versions = {}
    for major, minor, patch in listing:gmatch("refs/tags/v(%d+)%.(%d+)%.(%d+)%s") do
        table.insert(versions, { tonumber(major), tonumber(minor), tonumber(patch) })
    end
    table.sort(versions, function(a, b)
        for i = 1, 3 do
            if a[i] ~= b[i] then return a[i] > b[i] end
        end
        return false
    end)
    local available = {}
    for _, v in ipairs(versions) do
        table.insert(available, { version = table.concat(v, ".") })
    end
    return available
end
