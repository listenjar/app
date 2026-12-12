// Sends a release's iOS build to TestFlight: uploads the .ipa that
// tool/package-ios.sh exported, waits for App Store Connect to process it,
// sets its What to Test to the notes since the build the external "Public"
// group's testers last got (`tool/release.ts notes-since`), has TestFlight tell
// them of it, adds it to that group, whose public link takes up to 10,000
// testers, and submits it to Beta App Review, once past which it reaches them,
// unless Apple is yet to decide on a build before it (see `submit`).
// Each step it finds already done it skips, so a rerun picks up where a failed
// one stopped.
//
//   node tool/testflight.ts <ipa>
//   node tool/testflight.ts submit
//   node tool/testflight.ts reaches
//   node tool/testflight.ts tested
//
// `submit` sends the newest build to Beta App Review once Apple has decided on
// the one before it, and does nothing until then: a build that waits is never
// taken out of Apple's queue for a newer one, which put every release at the
// back of it and left testers days behind. testflight.yaml runs it every hour.
//
// `reaches` fails unless pubspec.yaml's release is on TestFlight, neither
// expired nor rejected: a patch of it (tool/build.ts) reaches no one otherwise.
// One not yet in Beta App Review passes: `submit` sends it, or a newer one.
//
// `tested` says which build the Public group's testers have, the newest Apple
// approved, and which one Apple is yet to decide on: every release after the
// first is one no iPhone or iPad runs yet (`moon run app:out` prints it).
//
//   APP_STORE_CONNECT_KEY_ID, APP_STORE_CONNECT_ISSUER_ID  an App Store Connect
//   APP_STORE_CONNECT_KEY_PATH                             API key (Admin) and its .p8
//
// Without them, on a Mac, the key is ~/.secrets/listenjar/desktop-signing/ios's.
import { execFileSync } from "node:child_process"
import { createPrivateKey, sign } from "node:crypto"
import { existsSync, readFileSync } from "node:fs"
import { homedir } from "node:os"

const bundleId = "com.listenjar.desktop"
const group = "Public"
const locale = "en-US"

const secrets = `${homedir()}/.secrets/listenjar/desktop-signing/ios`
const saved: Record<string, string> = existsSync(`${secrets}/config.json`) ? JSON.parse(readFileSync(`${secrets}/config.json`, "utf8")) : {}
const env = (name: string, ours?: string) => process.env[name] || ours || (() => { throw new Error(`Set ${name}`) })()
const keyId = env("APP_STORE_CONNECT_KEY_ID", saved.appStoreConnectKeyId)
const issuer = env("APP_STORE_CONNECT_ISSUER_ID", saved.appStoreConnectIssuerId)
const keyPath = env("APP_STORE_CONNECT_KEY_PATH", saved.appStoreConnectKeyId && `${secrets}/app-store-connect.p8`)
const key = createPrivateKey(readFileSync(keyPath))

function token(): string {
  const encode = (value: object) => Buffer.from(JSON.stringify(value)).toString("base64url")
  const now = Math.floor(Date.now() / 1000)
  const unsigned = `${encode({ alg: "ES256", kid: keyId, typ: "JWT" })}.${encode({ iss: issuer, iat: now, exp: now + 900, aud: "appstoreconnect-v1" })}`
  return `${unsigned}.${sign("sha256", Buffer.from(unsigned), { key, dsaEncoding: "ieee-p1363" }).toString("base64url")}`
}

type Resource = { id: string; attributes: Record<string, unknown> }
type Document = { data: Resource | Resource[] }

async function api(method: string, path: string, body?: object): Promise<Document | undefined> {
  const response = await fetch(`https://api.appstoreconnect.apple.com${path}`, {
    method,
    headers: { Authorization: `Bearer ${token()}`, "Content-Type": "application/json" },
    body: body && JSON.stringify(body),
  })
  const text = await response.text()
  if (!response.ok) throw new Error(`${method} ${path}: ${response.status} ${text}`)
  return text ? JSON.parse(text) : undefined
}
const list = async (path: string) => (await api("GET", path))!.data as Resource[]
const sleep = (ms: number) => new Promise(resolve => setTimeout(resolve, ms))

// A build VALID moments ago can be missing from TestFlight's own endpoints
// for a while: they answer 404, "no resource of type 'builds'", until they
// catch up.
async function once404sClear<T>(step: () => Promise<T>): Promise<T> {
  const deadline = Date.now() + 15 * 60_000
  for (;;) {
    try {
      return await step()
    } catch (e) {
      if (!String(e).includes(": 404 ") || Date.now() > deadline) throw e
      console.log("TestFlight doesn't list the build yet; trying again in 30 s")
      await sleep(30_000)
    }
  }
}

const ipa = process.argv[2] ?? (() => { throw new Error("Usage: node tool/testflight.ts <ipa>|submit|reaches|tested") })()
const node = (...args: string[]) => JSON.parse(execFileSync("node", ["tool/release.ts", ...args], { encoding: "utf8" }))
const { version: release, build } = node("identity")
// What an iPhone's build of the release says of itself: X.Y.0 (tool/build.ts).
// Apple reviews a version's first build in full and waves the rest through.
const version = (release as string).replace(/\.\d+$/, ".0")

const [app] = await list(`/v1/apps?filter[bundleId]=${bundleId}&fields[apps]=bundleId`)
if (!app) throw new Error(`No App Store Connect app for ${bundleId}`)

const find = async () => (await list(`/v1/builds?filter[app]=${app.id}&filter[version]=${build}`
  + `&filter[preReleaseVersion.version]=${version}&fields[builds]=processingState,version,expired`))[0]

// Sends the newest processed build to Beta App Review, unless Apple is yet to
// decide on one (it takes only a few at once, SUBMISSION_LIMIT_REACHED, and a
// build taken out of its queue for a newer one loses its place), or the newest
// was sent before.
async function submitNewest(): Promise<void> {
  type Reviewed = Resource & { relationships?: { betaAppReviewSubmission?: { data?: { id: string } | null } } }
  const document = (await api("GET", `/v1/builds?filter[app]=${app.id}&filter[expired]=false`
    + `&fields[builds]=version,processingState,betaAppReviewSubmission&include=betaAppReviewSubmission`
    + `&fields[betaAppReviewSubmissions]=betaReviewState&limit=200`))! as Document & { included?: Resource[] }
  const states = new Map((document.included ?? []).map(each => [each.id, each.attributes.betaReviewState as string]))
  const builds = (document.data as Reviewed[])
    .map(each => ({ id: each.id, number: Number(each.attributes.version), processed: each.attributes.processingState === "VALID",
      state: states.get(each.relationships?.betaAppReviewSubmission?.data?.id ?? "") }))
    .sort((a, b) => b.number - a.number)
  const undecided = builds.find(each => each.state === "WAITING_FOR_REVIEW" || each.state === "IN_REVIEW")
  if (undecided) {
    console.log(`Build ${undecided.number} is with Beta App Review (${undecided.state}): the newest build goes once Apple has decided on it`)
    return
  }
  const newest = builds.find(each => each.processed)
  if (!newest) return console.log("No processed build to submit")
  if (newest.state) return console.log(`Build ${newest.number}, the newest, has been to Beta App Review: ${newest.state}`)
  const external = (await list(`/v1/apps/${app.id}/betaGroups`))
    .find(each => each.attributes.name === group && each.attributes.isInternalGroup === false)
  if (!external) throw new Error(`No external TestFlight group named ${group}`)
  await once404sClear(() =>
    api("POST", `/v1/betaGroups/${external.id}/relationships/builds`, { data: [{ type: "builds", id: newest.id }] }))
  try {
    await once404sClear(() => api("POST", "/v1/betaAppReviewSubmissions",
      { data: { type: "betaAppReviewSubmissions", relationships: { build: { data: { type: "builds", id: newest.id } } } } }))
  } catch (e) {
    // Apple takes so many a day: the hourly `submit` sends the newest once it takes more.
    if (!String(e).includes("SUBMISSION_LIMIT_REACHED")) throw e
    return console.log(`Apple takes no more builds for review today: build ${newest.number} waits for the next \`submit\``)
  }
  console.log(`Submitted build ${newest.number} to Beta App Review`)
}

if (ipa === "submit") {
  await submitNewest()
  process.exit()
}

if (ipa === "reaches") {
  const released = await find()
  const submitted = released && (await api("GET", `/v1/builds/${released.id}/betaAppReviewSubmission`))?.data as Resource | null | undefined
  const state = submitted?.attributes.betaReviewState
  if (released?.attributes.expired !== false || state === "REJECTED") {
    throw new Error(`${release} (${build}) doesn't reach testers: ${released ? released.attributes.expired ? "expired" : state : "not on TestFlight"}`)
  }
  console.log(`${release} (${build}) on TestFlight: ${state ?? "not in Beta App Review yet"}`)
  process.exit()
}

// TestFlight gives an external group a build only by telling its testers of it:
// one Apple approved without that waits at Approved, behind App Store
// Connect's Notify Testers, and reaches no one. So every build tells them once
// approved. Apple reviews one build at a time (submitNewest), so that's about
// as often as Apple approves one, not every release, and testers skip the
// builds in between: What to Test lists everything since the one they last got.
type Linked = Resource & { type: string; relationships?: Record<string, { data?: { id: string } | null }> }

// Every build that hasn't expired, newest first, with what the Public group's
// testers see of it: IN_BETA_TESTING is one TestFlight gave them (one left at
// BETA_APPROVED never reached them), WAITING_FOR_BETA_REVIEW and
// IN_BETA_REVIEW one Apple is yet to decide on.
async function external(): Promise<{ number: number; version: string; state?: string }[]> {
  const document = (await api("GET", `/v1/builds?filter[app]=${app.id}&filter[expired]=false&sort=-uploadedDate`
    + `&fields[builds]=version,preReleaseVersion,buildBetaDetail&include=preReleaseVersion,buildBetaDetail`
    + `&fields[preReleaseVersions]=version&fields[buildBetaDetails]=externalBuildState&limit=200`))! as { data: Linked[]; included?: Linked[] }
  const included = new Map((document.included ?? []).map(each => [`${each.type}/${each.id}`, each.attributes]))
  const linked = (each: Linked, name: string, type: string) => included.get(`${type}/${each.relationships?.[name]?.data?.id}`)
  return document.data
    .map(each => ({ number: Number(each.attributes.version),
      version: linked(each, "preReleaseVersion", "preReleaseVersions")?.version as string,
      state: linked(each, "buildBetaDetail", "buildBetaDetails")?.externalBuildState as string | undefined }))
    .sort((a, b) => b.number - a.number)
}

if (ipa === "tested") {
  const builds = await external()
  // By its release where this checkout has the tag: every build of X.Y says X.Y.0.
  const name = (each: { number: number; version: string }) => {
    let tag: string | null = null
    try { tag = node("tag-of", String(each.number)) } catch {}
    return `${tag ? tag.slice(1) : each.version} (${each.number})`
  }
  const tested = builds.find(each => each.state === "IN_BETA_TESTING")
  const undecided = builds.find(each => each.state === "WAITING_FOR_BETA_REVIEW" || each.state === "IN_BETA_REVIEW")
  console.log(`in testing: ${tested ? name(tested) : "none"}`)
  console.log(`${undecided?.state === "IN_BETA_REVIEW" ? "in review" : "waiting for review"}: ${undecided ? name(undecided) : "none"}`)
  if (builds[0] && builds[0] !== tested && builds[0] !== undecided) {
    console.log(`not submitted: ${name(builds[0])}, the newest${undecided ? `, which goes once Apple has decided on build ${undecided.number}` : ""}`)
  }
  process.exit()
}

// The tag of the release the Public group's testers last got: the newest build
// before this one that TestFlight gave them, which names its release by its
// number alone.
async function lastTested(): Promise<string | undefined> {
  const tested = (await external()).find(each => each.number < Number(build) && each.state === "IN_BETA_TESTING")
  return (tested && node("tag-of", String(tested.number))) ?? undefined
}

// A lookup that fails costs What to Test some lines, never the release.
let changes: string[]
try {
  const tested = await lastTested()
  changes = tested ? node("notes-since", tested) : node("notes")
  console.log(tested ? `What to Test lists what's new since ${tested}, which testers last got` : "No tester has a build yet: What to Test lists this release's notes")
} catch (e) {
  console.log(`Can't tell which build testers last got, so What to Test lists this release's notes: ${e}`)
  changes = node("notes")
}

// TestFlight shows the version and build above What to Test, which takes 4,000
// characters: a long list keeps its newest lines.
const footer = "\n\nFound a bug or something confusing? Take a screenshot and send it as TestFlight feedback."
const whatsNewOf = (lines: string[]) =>
  `${lines.length ? `What's new:\n${lines.map(change => `• ${change}`).join("\n")}` : "Fixes behind the scenes, nothing new to try."}${footer}`
let kept = changes
while (kept.length > 1 && whatsNewOf(kept).length > 4000) kept = kept.slice(1)
const whatsNew = whatsNewOf(kept).slice(0, 4000)

let uploaded = await find()
if (uploaded) {
  console.log(`${release} (${version} build ${build}) is already on App Store Connect`)
} else {
  console.log(`Uploading ${ipa} (${release}, as ${version} build ${build})`)
  execFileSync("xcrun", ["altool", "--upload-package", ipa, "--api-key", keyId, "--api-issuer", issuer, "--p8-file-path", keyPath],
    { stdio: "inherit" })
}

// Processing usually takes 5–20 minutes.
const deadline = Date.now() + 90 * 60_000
for (;;) {
  uploaded = await find()
  const state = uploaded?.attributes.processingState
  console.log(`Build ${build}: ${state ?? "not listed yet"}`)
  if (state === "VALID") break
  if (state === "FAILED" || state === "INVALID") throw new Error(`App Store Connect could not process build ${build}: ${state}`)
  if (Date.now() > deadline) throw new Error(`Build ${build} still not processed after 90 minutes`)
  await sleep(30_000)
}
const buildId = uploaded!.id

// The relationship takes no filters.
const localization = (await list(`/v1/builds/${buildId}/betaBuildLocalizations`)).find(each => each.attributes.locale === locale)
if (localization) {
  await api("PATCH", `/v1/betaBuildLocalizations/${localization.id}`,
    { data: { type: "betaBuildLocalizations", id: localization.id, attributes: { whatsNew } } })
} else {
  await api("POST", "/v1/betaBuildLocalizations", { data: { type: "betaBuildLocalizations", attributes: { locale, whatsNew },
    relationships: { build: { data: { type: "builds", id: buildId } } } } })
}

await once404sClear(async () => {
  const details = (await api("GET", `/v1/builds/${buildId}/buildBetaDetail`))!.data as Resource
  await api("PATCH", `/v1/buildBetaDetails/${details.id}`,
    { data: { type: "buildBetaDetails", id: details.id, attributes: { autoNotifyEnabled: true } } })
})
console.log(`Testers get told of ${release} (${build}) once Apple approves it`)

await submitNewest()
