-- Clones the release's tag, and refuses one that isn't at its commit. The CLI
-- downloads its own binary for that commit, checked, the first time it runs.
function PLUGIN:PostInstall(ctx)
    local cmd = require("cmd")
    local file = require("file")
    local pin = require("pin")
    local version = ctx.runtimeVersion
    if version ~= pin.version then
        error("Shorebird " .. version .. " was asked for, but tool/mise-shorebird/lib/pin.lua pins "
            .. pin.version .. ": change it and mise.toml together")
    end
    local root = ctx.rootPath
    if not file.exists(file.join_path(root, ".git")) then
        cmd.exec('git clone --quiet --depth 1 -c advice.detachedHead=false -c core.longpaths=true --branch "v'
            .. version .. '" https://github.com/shorebirdtech/shorebird.git "' .. root .. '"')
    end
    local head = cmd.exec("git rev-parse HEAD", { cwd = root }):gsub("%s+", "")
    if head ~= pin.commit then
        error("Shorebird " .. version .. " is at " .. head .. ", not " .. pin.commit)
    end
end
