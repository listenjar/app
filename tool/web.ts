// Turns `flutter build web --web-content-hash`'s output
// (packages/desktop/build/web) into build/site/, what app.listenjar.com serves
// (`moon run app:web`).
//
// Each file of the app has an address named after what is in it, so it never
// means anything else: it is cached for a year (its _headers), and a build
// that leaves a file as it was leaves its address too, so a browser that has
// it keeps it. Flutter names its entrypoints so (main.dart.<hash>.wasm and the
// like), which change with each build. Everything else goes into /b/<hash>/, a
// folder named after what is in it: Flutter's assets, its renderers
// (canvaskit/) and what the page serves beside the app, which have to keep
// their names; a build changes it only when one of them changes. Only what
// must keep its address stays outside: index.html, which names both, holds
// Flutter's loader and is asked for every time; sw.js, whose scope is the
// site and which keeps the build for when there is no network; and what
// browsers ask for by name.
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
/** Flutter's entrypoints, named after their contents (`--web-content-hash`). */
const ENTRYPOINT = /^main\.dart\.[0-9a-f]+\.(wasm|mjs|js)$/
/**
 * What the app doesn't use: Flutter's deprecated service worker, its loader,
 * which index.html holds instead, and the list a service worker of Flutter's
 * making would fetch; source maps; media_kit's hls.js, since a browser plays
 * with its own players (sound_web, picture_web) and HLS only where they do.
 */
const DROPPED = [
  /^flutter_service_worker\.js$/,
  /^flutter(_bootstrap)?\.js(\.map)?$/,
  // The app's own go to the error tracker instead (tool/kaput.ts).
  /\.map$/,
  /^precache_manifest\.json$/,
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
  /^main\.dart\.[0-9a-f]+\.js$/,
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
const entrypoints = all.filter(path => ENTRYPOINT.test(path))
if (!entrypoints.some(path => path.endsWith(".wasm")))
  throw new Error(
    `${built} has no main.dart.<hash>.wasm: flutter build web --wasm --web-content-hash`,
  )
const versioned = all.filter(
  path => !ROOT.has(path.split("/")[0]!) && !ENTRYPOINT.test(path),
)
const inFolder = new Set(versioned)

const hash = createHash("sha256")
for (const path of versioned) {
  hash.update(path)
  hash.update(await readFile(join(built, path)))
}
const folder = `/b/${hash.digest("hex").slice(0, 16)}/`

await rm(site, { recursive: true, force: true })
await mkdir(join(site, folder), { recursive: true })
for (const path of all) {
  const to = inFolder.has(path)
    ? join(site, folder, path)
    : join(site, path)
  await cp(join(built, path), to, { recursive: true })
}

// Flutter's loader takes where its assets and renderers are; its entrypoints
// are beside index.html, where it looks by default. The app's own files
// (sqlite3.wasm, libcurl.js, the YouTube.js worker) read `listenjarAssets`.
// Held in index.html: a file of its own would have to be asked for each time
// too, as it names this build's entrypoints.
const loader = await readFile(join(built, "flutter_bootstrap.js"), "utf8")
const load = "_flutter.loader.load();"
if (!loader.includes(load))
  throw new Error(`flutter_bootstrap.js has no ${load}`)
if (loader.includes("</script"))
  throw new Error("flutter_bootstrap.js would end index.html's <script>")
const index = join(site, "index.html")
let html = await readFile(index, "utf8")

// Flutter draws nothing before it has its default font, from Google's server,
// and asks for it only once the whole app is here and runs. Asked for with the
// page, it's on its way meanwhile. Flutter's build names it.
const compiled = entrypoints.find(path => path.endsWith(".js"))
if (!compiled) throw new Error(`${built} has no main.dart.<hash>.js`)
const font = /\broboto\/v\d+\/[\w-]+\.woff2/.exec(
  await readFile(join(built, compiled), "utf8"),
)?.[0]
if (!font) throw new Error(`${compiled} names no default font`)
if (!html.includes("</head>")) throw new Error("index.html has no </head>")
html = html.replace(
  "</head>",
  `  <link rel="preload" href="https://fonts.gstatic.com/s/${font}" as="fetch" type="font/woff2" crossorigin>
</head>`,
)

const script = '<script src="flutter_bootstrap.js" async></script>'
if (!html.includes(script)) throw new Error(`index.html has no ${script}`)
const page = html.replace(
  script,
  () => `<script>window.listenjarAssets = ${JSON.stringify(folder.slice(1))};</script>
  <script>
${loader.replace(
  load,
  `_flutter.loader.load({config: {assetBase: ${JSON.stringify(folder)}, canvasKitBaseUrl: ${JSON.stringify(`${folder}canvaskit/`)}}});`,
)}
  </script>`,
)
await writeFile(index, page)

const worker = join(site, "sw.js")
const sw = await readFile(worker, "utf8")
const slot = "/*BUILD*/null/*BUILD*/"
if (!sw.includes(slot)) throw new Error(`sw.js has no ${slot}`)
await writeFile(
  worker,
  sw.replace(
    slot,
    JSON.stringify({
      // The page names everything else, and changes with any of it.
      id: createHash("sha256").update(page).digest("hex").slice(0, 16),
      folder,
      entrypoints: entrypoints.map(path => `/${path}`),
      files: [...entrypoints, ...versioned.map(path => folder.slice(1) + path)]
        .filter(path => !FALLBACK.some(fallback => fallback.test(path)))
        .map(path => `/${path}`),
    }),
  ),
)

// Only this build's own folder and entrypoints, never all of /b/ or
// main.dart.*: while a deploy spreads, an edge still on the deploy before
// answers the new build's files with the site's fallback page, which kept for
// a year would leave the new build blank there, at the edge and in browsers
// alike.
const forGood = "  Cache-Control: public, max-age=31536000, immutable"
await writeFile(
  join(site, "_headers"),
  `# Written by tool/web.ts. This build's folder and entrypoints are named after
# their contents: kept for a year, never asked about again.
${[folder + "*", ...entrypoints.map(path => `/${path}`)]
  .map(path => `${path}\n${forGood}`)
  .join("\n")}

# What names the build: asked for each time, so a new build shows on the next visit.
/
  Cache-Control: no-cache
/index.html
  Cache-Control: no-cache
/sw.js
  Cache-Control: no-cache
`,
)

console.log(
  `${versioned.length} files in ${folder}, ${entrypoints.join(", ")} beside index.html`,
)
