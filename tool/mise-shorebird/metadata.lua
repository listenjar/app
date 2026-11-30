-- Shorebird's CLI for mise (mise.toml's [plugins]). It's a clone of its own
-- repository, which it runs from, so no mise backend installs it, and mise.lock
-- has no download to pin (`downloads`): mise.toml's commit pins it.
PLUGIN = {
    name = "shorebird",
    version = "1.0.0",
    description = "Shorebird's CLI, cloned at its release's commit",
    homepage = "https://github.com/shorebirdtech/shorebird",
    license = "MIT",
    downloads = false,
}
