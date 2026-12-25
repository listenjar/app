// Says which version is out and what waits on master, asking four places at once
// (`moon run app:out`):
//
//   internal    the newest release published on GitHub: what Mac, Windows, Linux
//               and Android installs update to, and what the web app runs
//   testflight  the build the Public group's testers have, the newest Apple
//               approved, and the one Apple is yet to decide on
//               (tool/testflight.ts tested)
//   shorebird   the patch each platform's installs of the newest release run,
//               and the one iPhones and iPads on TestFlight's build run when
//               that's an older release
//   master      what waits there for a release: pushing a
//               fix ships nothing (tool/ships.sh, whose first line this is)
//
// A fix is with listeners on a platform only once it's in what that platform
// has here: on an iPhone or iPad, in TestFlight's build or a patch of it.
//
// Needs gh and shorebird signed in, and tool/testflight.ts's key.
import { execFile } from "node:child_process"
import path from "node:path"
import { promisify } from "node:util"

const root = path.join(import.meta.dirname, "..")
// moon tells a task's commands to colour what they print, and gh then colours its JSON.
const { CLICOLOR_FORCE, FORCE_COLOR, GH_FORCE_TTY, ...plain } = process.env
const run = async (command: string, args: string[], cwd = root) =>
  (await promisify(execFile)(command, args, { cwd, encoding: "utf8", maxBuffer: 1 << 26, env: { ...plain, NO_COLOR: "1" } })).stdout

async function internal(): Promise<string[]> {
  const { tagName, publishedAt, assets } = JSON.parse(await run("gh", ["release", "view", "--json", "tagName,publishedAt,assets"])) as
    { tagName: string; publishedAt: string; assets: { name: string }[] }
  const missing = ["macos", "windows", "linux", "android"].filter(platform => !assets.some(each => each.name.includes(`-${platform}`)))
  return [`${tagName.slice(1)}, published ${publishedAt.slice(0, 16).replace("T", " ")} UTC`
    + (missing.length ? `, without ${missing.join(", ")}` : "")]
}

const testflight = async () => (await run("node", ["tool/testflight.ts", "tested"])).trim().split("\n")

type Patch = { number: number; channel: string; platform: string; is_rolled_back: boolean; rollout_percentage: number }
const shorebird = async (...args: string[]) => {
  const said = await run("shorebird", [...args, "--json"], path.join(root, "packages/desktop"))
  return JSON.parse(said.slice(said.search(/^\{/m))).data
}

/** The newest patch on stable for each platform of a release, as "2 on macos, android; 1 on ios". */
async function patches(release: string, only?: string): Promise<string> {
  const all = (await shorebird("patches", "list", `--release-version=${release}`)).patches as Patch[]
  const newest = new Map<string, Patch>()
  for (const each of all) {
    if (each.channel !== "stable" || each.is_rolled_back || (only && each.platform !== only)) continue
    if (each.number > (newest.get(each.platform)?.number ?? 0)) newest.set(each.platform, each)
  }
  if (newest.size === 0) return `${release}: no patch`
  const numbered = new Map<string, string[]>()
  for (const [platform, each] of newest) {
    const patch = `patch ${each.number}${each.rollout_percentage < 100 ? ` (${each.rollout_percentage}% of installs)` : ""}`
    numbered.set(patch, [...(numbered.get(patch) ?? []), platform])
  }
  return `${release}: ${[...numbered].map(([patch, platforms]) => `${patch} on ${platforms.sort().join(", ")}`).join("; ")}`
}

/** A release's names at Shorebird by its build number: X.Y.Z+N, and iOS's X.Y.0+N (tool/build.ts). */
const numbered = (releases: string[], build: number) => releases.filter(each => Number(each.split("+")[1]) === build)
const ofIos = (names: string[]) => names.find(each => /\.0\+/.test(each)) ?? names[0]

async function shorebirdNewest(): Promise<{ releases: string[]; build: number; lines: string[] }> {
  const releases = ((await shorebird("releases", "list")).releases as { version: string }[]).map(each => each.version)
  const build = Math.max(...releases.map(each => Number(each.split("+")[1])))
  return { releases, build, lines: await Promise.all(numbered(releases, build).map(each => patches(each))) }
}

const master = async () => (await run("sh", ["tool/ships.sh"])).split("\n", 1)

const [github, tested, patched, waits] = await Promise.allSettled([internal(), testflight(), shorebirdNewest(), master()])
const failed = (e: unknown) => [`can't tell: ${String((e as { stderr?: string }).stderr || e).trim().split("\n").at(-1)}`]
const lines = {
  internal: github.status === "fulfilled" ? github.value : failed(github.reason),
  testflight: tested.status === "fulfilled" ? tested.value : failed(tested.reason),
  shorebird: patched.status === "fulfilled" ? patched.value.lines : failed(patched.reason),
  master: waits.status === "fulfilled" ? waits.value : failed(waits.reason),
}

// What TestFlight's testers run takes patches of its own release.
const build = Number(/^in testing: \S+ \((\d+)\)/.exec(lines.testflight[0])?.[1])
if (build && patched.status === "fulfilled" && build !== patched.value.build) {
  const release = ofIos(numbered(patched.value.releases, build))
  lines.shorebird.push(release
    ? await patches(release, "ios").then(line => `${line} (TestFlight's)`, e => failed(e)[0])
    : `build ${build}, TestFlight's, takes no patches`)
}

for (const [name, said] of Object.entries(lines)) {
  said.forEach((line, index) => console.log(`${(index ? "" : name).padEnd(12)}${line}`))
}
if ([github, tested, patched, waits].some(each => each.status === "rejected")) process.exit(1)
