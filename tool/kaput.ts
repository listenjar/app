// Tells Listenjar's error tracker (kaput.listenjar.com, github.com/meoyawn/kaput)
// of a build, so the errors that build reports (lib/diagnostics.dart) link to
// their lines at its commit, and a web build's stacks can be read at all:
//
//   node tool/kaput.ts web                 the build in packages/desktop/build/web, and its source maps
//   node tool/kaput.ts macos|ios|…         pubspec.yaml's release for that platform
//   node tool/kaput.ts macos|ios|… <patch> that release's patch
//
// A web build is known by its commit, which it is built with (app:web); a
// release by its platform and version, and a patch by its number too, which
// are all an installed app knows of itself (no define tells it its commit:
// tool/build.ts). Each is of the commit checked out.
//
// It needs KAPUT_KEY, a key that can only add builds, which only release.yaml
// has: without one it says so and does nothing. The tracker's command line is
// its release's binary, pinned here with its checksum.
import { spawnSync } from "node:child_process"
import { createHash } from "node:crypto"
import { chmodSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs"
import path from "node:path"

const root = path.join(import.meta.dirname, "..")
const built = path.join(root, "packages/desktop/build/web")
const server = process.env.KAPUT_URL ?? "https://kaput.listenjar.com"
const repository = "https://github.com/listenjar/app"

const RELEASE = "v0.4.0"
const BINARIES: Record<string, string> = {
  "darwin-arm64": "5051dec746ed630c31586f4a4f0f60daece7453d13b6d3e8e817fc74b994595d",
  "linux-amd64": "1553abbddf0dcd2a601a20b70e4dfff4e653e65c87b0b66e297c0cf165c968b3",
  "linux-arm64": "f46e7ab748fc97b3eda363a4e7ea8986ca197aa83a7fe88a8918bd29bc0aaaca",
}

/**
 * Where the app's own files are in the repository, by how a stack or a source
 * map names them: these frames are the app's own, and link to their lines. A
 * Dart stack says the package; dart2wasm's map the file on the machine that
 * built it; dart2js's the way there from the folder it compiled in
 * (packages/desktop/.dart_tool/flutter_build/<hash>/).
 */
const ROOTS = [
  "package:desktop/=packages/desktop/lib/",
  "package:youtubei/=packages/youtubei/lib/",
  `file://${root}/packages/=packages/`,
  "../../../../youtubei/=packages/youtubei/",
  "../../../lib/=packages/desktop/lib/",
]

async function binary(): Promise<string> {
  const target = `${process.platform}-${{ x64: "amd64", arm64: "arm64" }[process.arch as string]}`
  const sum = BINARIES[target]
  if (!sum) throw new Error(`kaput ${RELEASE} has no binary for ${target}`)
  const file = path.join(root, "build/tools", `kaput-${RELEASE}-${target}`)
  if (!existsSync(file)) {
    const response = await fetch(`https://github.com/meoyawn/kaput/releases/download/${RELEASE}/kaput-${target}`)
    if (!response.ok) throw new Error(`kaput ${RELEASE} for ${target}: ${response.status}`)
    const bytes = Buffer.from(await response.arrayBuffer())
    const got = createHash("sha256").update(bytes).digest("hex")
    if (got !== sum) throw new Error(`kaput ${RELEASE} for ${target} is ${got}, not ${sum}`)
    mkdirSync(path.dirname(file), { recursive: true })
    writeFileSync(file, bytes)
    chmodSync(file, 0o755)
  }
  return file
}

function git(...args: string[]): string {
  const { status, stdout } = spawnSync("git", args, { cwd: root, encoding: "utf8" })
  if (status !== 0) throw new Error(`git ${args.join(" ")} failed`)
  return stdout.trim()
}

const [platform, patch] = process.argv.slice(2)
if (!platform) throw new Error("Which platform?")
if (!process.env.KAPUT_KEY) {
  console.log("No KAPUT_KEY: the error tracker isn't told of this build")
  process.exit(0)
}

const version = /^version:\s*(\d+\.\d+\.\d+)\+\d+\s*$/m.exec(
  readFileSync(path.join(root, "packages/desktop/pubspec.yaml"), "utf8"),
)?.[1]
if (!version) throw new Error("packages/desktop/pubspec.yaml needs a version")
const commit = git("rev-parse", "HEAD")

// A map is kept under the name of the file it describes, which is what a
// frame names.
// Flutter doesn't name a map after it: main.dart.wasm.map, and a hash of the
// JavaScript's own map's.
function maps(): string[] {
  const names = readdirSync(built)
  const one = (pattern: RegExp) => {
    const found = names.filter(name => pattern.test(name))
    if (found.length !== 1) throw new Error(`${built} has ${found.length} of ${pattern}: moon run app:web first`)
    return found[0]
  }
  return [
    `${path.join(built, "main.dart.wasm.map")}=${one(/^main\.dart\.[0-9a-f]+\.wasm$/)}`,
    `${path.join(built, one(/^main\.dart\.[0-9a-f]+\.js\.map$/))}=${one(/^main\.dart\.[0-9a-f]+\.js$/)}`,
  ]
}

const id =
  platform === "web" ? commit : `${platform}-${version}${patch ? `-patch${patch}` : ""}`
const { status } = spawnSync(
  await binary(),
  [
    "build",
    id,
    `--platform=${platform}`,
    `--version=${version}`,
    ...(patch ? [`--patch=${patch}`] : []),
    `--revision=${commit}`,
    `--repository=${repository}`,
    ...ROOTS.map(root => `--root=${root}`),
    ...(platform === "web" ? maps() : []),
  ],
  { stdio: "inherit", env: { ...process.env, KAPUT_URL: server } },
)
process.exit(status ?? 1)
