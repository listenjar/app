// Builds the app's release for this machine's platform, or one it can target,
// and patches a release already out (DEVELOPMENT.md's Patches):
//
//   node tool/build.ts release macos|ios|windows|linux|android [arguments]
//   node tool/build.ts patch macos|ios|windows|linux|android [arguments]
//   node tool/build.ts promote <patch number>, one for each of the builds, iOS's last
//
// `release` builds with Shorebird when given SHOREBIRD_TOKEN, which only
// release.yaml has: that build takes patches, and what Shorebird compiled goes
// up to it as what they are made against. With no token it's `flutter build`,
// whose build is the same app but for the updater in its engine. Shorebird
// takes a version once on each platform: a release that fails after its build
// went up isn't rerun, the next push makes another.
//
// `patch` sends this code to the installs of pubspec.yaml's release, on the
// staging track, where none of them look, and gives the patch's number to
// GitHub Actions as `number`. `promote` puts every build's on the stable track,
// once there are all six: Windows' x64 and arm64 are one each, and Linux has x64's
// alone, as Shorebird has no arm64 Linux. It tries each three times, so a dropped
// connection doesn't leave some platforms on the patch and the rest without it:
// promoting a patch that's already on stable does nothing, and succeeds.
//
// An iPhone's and iPad's build is X.Y.0+N for every release X.Y.Z+N: TestFlight
// reviews the first build of a version in full, for about a day, and waves the
// rest of that version's through, so only a new minor version waits. The build
// is told its release (LISTENJAR_VERSION, lib/browser.dart), which Settings,
// support emails and analytics say. To Shorebird it is the release X.Y.0+N, as
// that's what the app says of itself there: iOS's patch goes to that one, the
// other platforms' to X.Y.Z+N.
//
// A release and its patches are built with the Flutter mise.toml pins and the
// same arguments: Shorebird refuses a patch whose --dart-defines differ, as when
// LISTENJAR_ANALYTICS changed since.
import { spawnSync } from "node:child_process"
import { appendFileSync, readFileSync } from "node:fs"
import path from "node:path"

const root = path.join(import.meta.dirname, "..")
const app = path.join(root, "packages/desktop")
const platforms = ["macos", "ios", "windows", "linux", "android"]
const builds = 6

function pinned(file: string, pattern: RegExp): string {
  const match = pattern.exec(readFileSync(path.join(root, file), "utf8"))
  if (!match) throw new Error(`${file} needs ${pattern}`)
  return match[1]
}

/** X.Y.Z+N: the release this builds, or patches. */
const version = () => pinned("packages/desktop/pubspec.yaml", /^version:\s*(\d+\.\d+\.\d+\+\d+)\s*$/m)
const flutter = () => pinned("mise.toml", /^flutter = "(.+)"$/m)
/** The release as Shorebird and the platform know it: X.Y.0+N on iOS. */
const versionOn = (platform: string) => (platform === "ios" ? version().replace(/\.\d+\+/, ".0+") : version())
/** What makes an iOS build X.Y.0, and tells it its release. */
const named = (platform: string) =>
  platform === "ios" ? [`--build-name=${versionOn("ios").split("+")[0]}`, `--dart-define=LISTENJAR_VERSION=${version().split("+")[0]}`] : []

// Windows' are .bat files, which only its shell runs. Nothing here needs quoting there.
// Failing, it exits as the command did, and doesn't say with what arguments, as
// Node's own error would: anyone can read the release's log.
// Given tries, it runs it again 15 s, then 30 s after a failure.
function run(command: string, args: string[], output: "inherit" | "pipe" = "inherit", tries = 1): string {
  for (let tried = 1; ; tried++) {
    const { status, stdout, error } = spawnSync(command, args, {
      cwd: app,
      shell: process.platform === "win32",
      stdio: ["inherit", output, "inherit"],
      encoding: "utf8",
      maxBuffer: 1 << 28,
    })
    if (status === 0) return stdout
    if (stdout) console.error(stdout)
    console.error(`${command} ${args[0]} failed (${status ?? (error as NodeJS.ErrnoException | undefined)?.code})`)
    if (tried >= tries) process.exit(status || 1)
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, tried * 15_000)
  }
}

/** Who the app counts its use as (lib/config.dart): no one, if not given. */
const defined = [`--dart-define=LISTENJAR_ANALYTICS=${process.env.LISTENJAR_ANALYTICS ?? ""}`]

function release(platform: string, args: string[]) {
  if (process.env.SHOREBIRD_TOKEN) {
    const artifact = platform === "android" ? ["--artifact=apk"] : []
    run("shorebird", ["release", platform, `--flutter-version=${flutter()}`, ...artifact, ...defined, ...named(platform), ...args])
  } else {
    const target = { ios: "ipa", android: "apk" }[platform] ?? platform
    run("flutter", ["build", target, "--release", ...defined, ...named(platform), ...args])
  }
}

/**
 * The least of an iOS patch that may run as the release's own machine code. The
 * rest runs in an interpreter, which iOS alone needs, as it runs no code Apple
 * hasn't signed.
 */
const linked = { ios: ["--min-link-percentage=95"] } as Record<string, string[]>

function patch(platform: string, args: string[]) {
  const said = run(
    "shorebird",
    ["patch", platform, `--release-version=${versionOn(platform)}`, "--track=staging", "--json", ...(linked[platform] ?? []), ...defined, ...named(platform), ...args],
    "pipe",
  )
  // Shorebird's first command on a machine says first that it installed its
  // shell completions: the JSON is what starts a line with "{".
  const number = (JSON.parse(said.slice(said.search(/^\{/m))) as Patched).data.patches[0].patch_number
  console.log(`Patch ${number} of ${versionOn(platform)} for ${platform}`)
  if (process.env.GITHUB_OUTPUT) appendFileSync(process.env.GITHUB_OUTPUT, `number=${number}\n`)
}

type Patched = { data: { patches: { patch_number: number }[] } }

// The last number is iOS's (release.yaml's promote), a patch of its own release.
function promote(numbers: string[]) {
  numbers.forEach((number, index) => {
    const release = versionOn(index === numbers.length - 1 ? "ios" : "macos")
    run("shorebird", ["patches", "promote", `--release-version=${release}`, `--patch-number=${number}`], "inherit", 3)
  })
}

const [command, ...rest] = process.argv.slice(2)
const [platform, ...args] = rest
if (command === "promote" && rest.length === builds && rest.every(n => /^\d+$/.test(n))) {
  promote(rest)
} else if (platforms.includes(platform) && command === "release") {
  release(platform, args)
} else if (platforms.includes(platform) && command === "patch") {
  patch(platform, args)
} else {
  console.error(`usage: node tool/build.ts release|patch ${platforms.join("|")} [arguments] | promote <number>, ${builds} of them`)
  process.exit(64)
}
