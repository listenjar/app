# Contributing to Listenjar

Thanks for looking! Bug reports, ideas and pull requests are all welcome.

## Found a bug?

[Open an issue](https://github.com/listenjar/app/issues/new) and say:

- what you did, and what happened instead of what you expected
- your device, its system version, and the app's version

If it's about one podcast or video, a link to it helps a lot. If you'd rather keep that private,
write to [hello@listenjar.com](mailto:hello@listenjar.com).

Security problems go through [SECURITY.md](SECURITY.md), in private.

## Want to change something?

For a small fix, send a pull request. For anything bigger, open an issue first, so we can agree on it
before you spend an evening on it.

## Run it

You need [mise](https://mise.jdx.dev), which installs Flutter and the other tools at the right
versions. On a Mac, with Xcode:

```sh
git clone --recurse-submodules https://github.com/listenjar/app.git
cd app
mise trust && mise install
mise exec -- moon run app:dev
```

The first build takes a while, as it builds the sound and video library too. For Windows, Linux,
Android and iPhone, see [Run](DEVELOPMENT.md#run) in DEVELOPMENT.md.

Podcasts and YouTube videos play in your own build. Signing in needs our server, which is a separate,
private repo.

## Before you send it

```sh
mise exec -- moon run app:analyze
```

The UI tests need that private repo too, so we run them for you. If your change is one people can see,
add a screenshot.

## License

Listenjar is under the [Mozilla Public License 2.0](LICENSE), and so is what you contribute.
