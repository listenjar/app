-- Nothing to download: PostInstall clones.
function PLUGIN:PreInstall(ctx)
    return { version = ctx.version }
end
