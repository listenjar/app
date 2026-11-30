-- Clones the release's tag, and refuses one that isn't at the commit mise.toml
-- gives (`commit`): a tag can be moved. The CLI downloads its own binary for
-- that commit, checked, the first time it runs.
function PLUGIN:PostInstall(ctx)
    local cmd = require("cmd")
    local file = require("file")
    local commit = ctx.options and ctx.options.commit
    if not commit then
        error("mise.toml's shorebird needs the commit its version is at")
    end
    local root = ctx.rootPath
    if not file.exists(file.join_path(root, ".git")) then
        cmd.exec('git clone --quiet --depth 1 -c advice.detachedHead=false -c core.longpaths=true --branch "v'
            .. ctx.runtimeVersion .. '" https://github.com/shorebirdtech/shorebird.git "' .. root .. '"')
    end
    local head = cmd.exec("git rev-parse HEAD", { cwd = root }):gsub("%s+", "")
    if head ~= commit then
        error("Shorebird " .. ctx.runtimeVersion .. " is at " .. head .. ", not " .. commit)
    end
end
