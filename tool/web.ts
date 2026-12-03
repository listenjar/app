// Turns `flutter build web`'s output (packages/desktop/build/web) into
// build/site/, what app.listenjar.com serves (`moon run app:web`).
//
// Flutter names its files the same in every build (main.dart.wasm,
// flutter_bootstrap.js), so a browser or the edge could pair one build's file
// with another's. Here everything goes into /b/<hash>/, a folder named after
// what is in it: an address there never means anything else, so it is cached
// for a year (its _headers). Only what must keep its address stays outside:
// index.html, which names the folder and is asked for every time; sw.js,
// whose scope is the site and which keeps the folder for when there is no
// network; and what browsers ask for by name.
import { createHash } from "node:crypto"
import { cp, mkdir, readFile, readdir, rm, writeFile } from "node:fs/promises"
import { join, relative, resolve } from "node:path"

// `node tool/web.ts <flutter's output> <site>` makes another from another
// build: the one the monorepo's apps/app-web tests against its mocks.
const [from, into] = process.argv.slice(2)
const built = from
  ? `${resolve(from)}/`
  : new URL("../packages/desktop/build/web/", import.meta.url).pathname
const site = into
  ? `${resolve(into)}/`
  : new URL("../build/site/", import.meta.url).pathname

/**
 * What stays at the site's root: version.json too, which package_info_plus asks
 * for there (with a query of its own, so never a stale copy) for the version
 * analytics counts.
 */
const ROOT = new Set([
  "index.html",
  "sw.js",
  "version.json",
  "favicon.png",
  "manifest.json",
  "icons",
])
/**
 * What the app doesn't use: Flutter's deprecated service worker, source maps;
 * media_kit's hls.js, since a browser plays with its own players (sound_web,
 * picture_web) and HLS only where they do.
 */
const DROPPED = [
  /^flutter_service_worker\.js$/,
  /^flutter\.js(\.map)?$/,
  /\.symbols$/,
  /^\.last_build_id$/,
  /^assets\/packages\/media_kit\/assets\/web\//,
]
/**
 * What only a browser without WebAssembly garbage collection loads: Flutter's
 * JavaScript build and the renderers it draws with. Served, but not fetched
 * ahead for offline: the service worker keeps them if they're ever asked for.
 */
const FALLBACK = [
  /^main\.dart\.js(\.map)?$/,
  /^canvaskit\/(?!skwasm\.(js|wasm)$)/,
]

async function files(dir: string): Promise<string[]> {
  const found: string[] = []
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    const path = join(dir, entry.name)
    if (entry.isDirectory()) found.push(...(await files(path)))
    else found.push(path)
  }
  return found.sort()
}

const all = (await files(built))
  .map(path => relative(built, path))
  .filter(path => !DROPPED.some(dropped => dropped.test(path)))
const versioned = all.filter(path => !ROOT.has(path.split("/")[0]!))

const hash = createHash("sha256")
for (const path of versioned) {
  hash.update(path)
  hash.update(await readFile(join(built, path)))
}
const folder = `/b/${hash.digest("hex").slice(0, 16)}/`

await rm(site, { recursive: true, force: true })
await mkdir(join(site, folder), { recursive: true })
for (const path of all) {
  const to = ROOT.has(path.split("/")[0]!)
    ? join(site, path)
    : join(site, folder, path)
  await cp(join(built, path), to, { recursive: true })
}

// Flutter's loader takes where its files are; the app's own (sqlite3.wasm,
// libcurl.js, the YouTube.js worker) read `listenjarAssets`.
const bootstrap = join(site, folder, "flutter_bootstrap.js")
const loader = await readFile(bootstrap, "utf8")
const load = "_flutter.loader.load();"
if (!loader.includes(load))
  throw new Error(`flutter_bootstrap.js has no ${load}`)
await writeFile(
  bootstrap,
  loader.replace(
    load,
    `_flutter.loader.load({config: {entrypointBaseUrl: ${JSON.stringify(folder)}, assetBase: ${JSON.stringify(folder)}, canvasKitBaseUrl: ${JSON.stringify(`${folder}canvaskit/`)}}});`,
  ),
)

const index = join(site, "index.html")
const html = await readFile(index, "utf8")
const script = '<script src="flutter_bootstrap.js" async></script>'
if (!html.includes(script)) throw new Error(`index.html has no ${script}`)
await writeFile(
  index,
  html.replace(
    script,
    `<script>window.listenjarAssets = ${JSON.stringify(folder.slice(1))};</script>\n  <script src="${folder}flutter_bootstrap.js" async></script>`,
  ),
)

const worker = join(site, "sw.js")
const sw = await readFile(worker, "utf8")
const slot = "/*BUILD*/null/*BUILD*/"
if (!sw.includes(slot)) throw new Error(`sw.js has no ${slot}`)
await writeFile(
  worker,
  sw.replace(
    slot,
    JSON.stringify({
      folder,
      files: versioned
        .filter(path => !FALLBACK.some(fallback => fallback.test(path)))
        .map(path => folder + path),
    }),
  ),
)

// Only this build's own folder, never all of /b/: while a deploy spreads, an
// edge still on the deploy before answers the new folder's files with the
// site's fallback page, which kept for a year would leave the new build blank
// there, at the edge and in browsers alike.
await writeFile(
  join(site, "_headers"),
  `# Written by tool/web.ts. This build's folder is named after its contents: kept
# for a year, never asked about again.
${folder}*
  Cache-Control: public, max-age=31536000, immutable

# What names the build: asked for each time, so a new build shows on the next visit.
/
  Cache-Control: no-cache
/index.html
  Cache-Control: no-cache
/sw.js
  Cache-Control: no-cache
`,
)

console.log(`${versioned.length} files in ${folder}`)
