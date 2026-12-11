-- The one Shorebird this plugin installs, and the commit its tag is at: a tag
-- can be moved. mise.toml asks for the same version. Change both together, to a
-- version Shorebird has the Flutter of mise.toml for.
--
-- Only this version is offered (hooks/available.lua): on Windows, mise installs
-- a bare `shorebird` argument as @latest, not as mise.toml's version, and gives
-- the plugin none of mise.toml's options. With one version on offer, latest is
-- this one, whatever Shorebird has released since.
return {
    version = "1.6.156",
    commit = "8e08e77b7ef3e2ce03c27f8da42d8c7972a91a21",
}
