// Tells Listenjar's error tracker (oops.listenjar.com, github.com/meoyawn/oops)
// of a build, so the errors that build reports (lib/diagnostics.dart) link to
// their lines at its commit, and a web build's stacks can be read at all:
//
//   node tool/oops.ts web                 the build in packages/desktop/build/web, and its source maps
//   node tool/oops.ts macos|ios|…         pubspec.yaml's release for that platform
//   node tool/oops.ts macos|ios|… <patch> that release's patch
//
// A web build is known by its commit, which it is built with (app:web); a
// release by its platform and version, and a patch by its number too, which
// are all an installed app knows of itself (no define tells it its commit:
// tool/build.ts). Each is of the commit checked out.
//
// It needs OOPS_KEY, a key that can only add builds, which only release.yaml
// has: without one it says so and does nothing. The tracker's command line is
// its release's binary, pinned here with its checksum.
import { spawnSync } from "node:child_process"
import { createHash } from "node:crypto"
import { chmodSync, existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs"
import path from "node:path"

const root = path.join(import.meta.dirname, "..")
const built = path.join(root, "packages/desktop/build/web")
const server = process.env.OOPS_URL ?? "https://oops.listenjar.com"
const repository = "https://github.com/listenjar/app"

const RELEASE = "v0.1.1"
const BINARIES: Record<string, string> = {
  "darwin-arm64": "17d49e4c7c052123e6f5ba355ee11b9fab1247d50dc14e56a960dcbb303d26c9",
  "linux-amd64": "945c54f0db3684108ac94ec2b1cbb5dc52fb5a0100be2b8e1cb7813283b26f9d",
  "linux-arm64": "fefb5b457f6a525b9622e4345a0f2a20984a593808caf6cfa55aa53c8674d798",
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
  if (!sum) throw new Error(`oops ${RELEASE} has no binary for ${target}`)
  const file = path.join(root, "build/tools", `oops-${RELEASE}-${target}`)
  if (!existsSync(file)) {
    const response = await fetch(`https://github.com/meoyawn/oops/releases/download/${RELEASE}/oops-${target}`)
    if (!response.ok) throw new Error(`oops ${RELEASE} for ${target}: ${response.status}`)
    const bytes = Buffer.from(await response.arrayBuffer())
    const got = createHash("sha256").update(bytes).digest("hex")
    if (got !== sum) throw new Error(`oops ${RELEASE} for ${target} is ${got}, not ${sum}`)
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
if (!process.env.OOPS_KEY) {
  console.log("No OOPS_KEY: the error tracker isn't told of this build")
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
  { stdio: "inherit", env: { ...process.env, OOPS_URL: server } },
)
process.exit(status ?? 1)
