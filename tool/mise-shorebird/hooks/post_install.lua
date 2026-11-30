-- What each version's tag is at: a tag can be moved. mise on Windows gives a
-- plugin no options of mise.toml's, so they're here.
local commits = {
    ["1.6.149"] = "eff09353ee106500fb520d516e129b35c42c6fed",
}

-- Clones the release's tag, and refuses one that isn't at its commit. The CLI
-- downloads its own binary for that commit, checked, the first time it runs.
function PLUGIN:PostInstall(ctx)
    local cmd = require("cmd")
    local file = require("file")
    local version = ctx.runtimeVersion
    local commit = commits[version]
    if not commit then
        error("tool/mise-shorebird needs the commit Shorebird " .. version .. " is at")
    end
    local root = ctx.rootPath
    if not file.exists(file.join_path(root, ".git")) then
        cmd.exec('git clone --quiet --depth 1 -c advice.detachedHead=false -c core.longpaths=true --branch "v'
            .. version .. '" https://github.com/shorebirdtech/shorebird.git "' .. root .. '"')
    end
    local head = cmd.exec("git rev-parse HEAD", { cwd = root }):gsub("%s+", "")
    if head ~= commit then
        error("Shorebird " .. version .. " is at " .. head .. ", not " .. commit)
    end
end
