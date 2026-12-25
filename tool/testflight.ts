// Takes a release's iOS build to TestFlight's testers, in two halves:
//
//   node tool/testflight.ts <ipa>     on a Mac: uploads the .ipa that
//                                     tool/package-ios.sh exported, waits for
//                                     App Store Connect to process it and sets
//                                     its What to Test
//   node tool/testflight.ts deliver   anywhere: stays until testers have it
//   node tool/testflight.ts reaches
//   node tool/testflight.ts tested
//
// `deliver` looks every five minutes at where Apple has the builds, and does
// the one thing that comes next for the newest: waits for Apple to decide on a
// build before it, adds it to the external "Public" group, whose public link
// takes up to 10,000 testers, has TestFlight tell them of it and submits it to
// Beta App Review, then sees it reach them. It keeps nothing between looks, so
// it can die anywhere and be started again, at any time and by anything:
// testflight.yaml says by what. Nothing else submits a build. What fails is
// tried again at the next look.
//
// It writes done=true to $GITHUB_OUTPUT once testers have the build, or once
// Apple has rejected it, which fails it: only another build helps then. After
// five and a half hours, as GitHub stops a job at six, it ends without, for
// another run to go on.
//
// `reaches` fails unless pubspec.yaml's release is on TestFlight, neither
// expired nor rejected: a patch of it (tool/build.ts) reaches no one otherwise.
// One not yet in Beta App Review passes: `deliver` sends it, or a newer one.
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
import { appendFileSync, existsSync, readFileSync } from "node:fs"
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
type Linked = Resource & { type: string; relationships?: Record<string, { data?: { id: string } | null }> }
type Document = { data: Resource | Resource[] }
/** What Apple answered to a request it won't take however often it's asked. */
class Refused extends Error {}

// Apple's side now and then answers 401 to a good key, 429 or 5xx, or not at
// all: each is asked again, for about a minute.
async function api(method: string, path: string, body?: object): Promise<Document | undefined> {
  for (let wait = 2; ; wait *= 2) {
    let said: string
    try {
      const response = await fetch(`https://api.appstoreconnect.apple.com${path}`, {
        method,
        headers: { Authorization: `Bearer ${token()}`, "Content-Type": "application/json" },
        body: body && JSON.stringify(body),
        signal: AbortSignal.timeout(60_000),
      })
      const text = await response.text()
      if (response.ok) return text ? JSON.parse(text) : undefined
      said = `${method} ${path}: ${response.status} ${text}`
      if (response.status !== 401 && response.status !== 429 && response.status < 500) throw new Refused(said)
    } catch (e) {
      if (e instanceof Refused) throw e
      said ??= `${method} ${path}: ${e}`
    }
    if (wait > 32) throw new Error(said)
    await sleep(wait * 1000)
  }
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

const ipa = process.argv[2] ?? (() => { throw new Error("Usage: node tool/testflight.ts <ipa>|deliver|reaches|tested") })()
const node = (...args: string[]) => JSON.parse(execFileSync("node", ["tool/release.ts", ...args], { encoding: "utf8" }))
const { version: release, build } = node("identity")
// What an iPhone's build of the release says of itself: X.Y.0 (tool/build.ts).
// Apple reviews a version's first build in full and waves the rest through.
const version = (release as string).replace(/\.\d+$/, ".0")

const [app] = await list(`/v1/apps?filter[bundleId]=${bundleId}&fields[apps]=bundleId`)
if (!app) throw new Error(`No App Store Connect app for ${bundleId}`)

const find = async () => (await list(`/v1/builds?filter[app]=${app.id}&filter[version]=${build}`
  + `&filter[preReleaseVersion.version]=${version}&fields[builds]=processingState,version,expired`))[0]

type Build = {
  id: string
  number: number
  version: string
  /** PROCESSING, VALID, or FAILED or INVALID, which no tester will get. */
  processing: string
  /** Beta App Review's word on it, if it was sent there: WAITING_FOR_REVIEW, IN_REVIEW, REJECTED or APPROVED. */
  review?: string
  /**
   * What the Public group's testers see of it: IN_BETA_TESTING is one
   * TestFlight gave them (one left at BETA_APPROVED never reached them).
   */
  external?: string
}

// The newest builds that haven't expired, newest first: 50, as Apple says what
// testers see of no more than that in one answer, and left out the newest's.
async function allBuilds(): Promise<Build[]> {
  const document = (await api("GET", `/v1/builds?filter[app]=${app.id}&filter[expired]=false&sort=-uploadedDate`
    + `&fields[builds]=version,processingState,preReleaseVersion,buildBetaDetail,betaAppReviewSubmission`
    + `&include=preReleaseVersion,buildBetaDetail,betaAppReviewSubmission&fields[preReleaseVersions]=version`
    + `&fields[buildBetaDetails]=externalBuildState&fields[betaAppReviewSubmissions]=betaReviewState&limit=50`))! as
    { data: Linked[]; included?: Linked[] }
  const included = new Map((document.included ?? []).map(each => [`${each.type}/${each.id}`, each.attributes]))
  const linked = (each: Linked, name: string, type: string) => included.get(`${type}/${each.relationships?.[name]?.data?.id}`)
  return document.data
    .map(each => ({
      id: each.id,
      number: Number(each.attributes.version),
      version: linked(each, "preReleaseVersion", "preReleaseVersions")?.version as string,
      processing: each.attributes.processingState as string,
      review: linked(each, "betaAppReviewSubmission", "betaAppReviewSubmissions")?.betaReviewState as string | undefined,
      external: linked(each, "buildBetaDetail", "buildBetaDetails")?.externalBuildState as string | undefined,
    }))
    .sort((a, b) => b.number - a.number)
}
const inTesting = (builds: Build[]) => builds.find(each => each.external === "IN_BETA_TESTING")
const undecided = (builds: Build[]) => builds.find(each => each.review === "WAITING_FOR_REVIEW" || each.review === "IN_REVIEW")

// Sets this checkout's build's What to Test to what's new since the build
// before it that testers last got, whose number alone names its release.
async function describe(buildId: string, builds: Build[]): Promise<void> {
  // A lookup that fails costs What to Test some lines, never the release.
  let changes: string[]
  try {
    const last = inTesting(builds.filter(each => each.number < Number(build)))
    const tested = last && node("tag-of", String(last.number))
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

  // The relationship takes no filters.
  const localization = (await list(`/v1/builds/${buildId}/betaBuildLocalizations`)).find(each => each.attributes.locale === locale)
  if (localization) {
    await api("PATCH", `/v1/betaBuildLocalizations/${localization.id}`,
      { data: { type: "betaBuildLocalizations", id: localization.id, attributes: { whatsNew } } })
  } else {
    await api("POST", "/v1/betaBuildLocalizations", { data: { type: "betaBuildLocalizations", attributes: { locale, whatsNew },
      relationships: { build: { data: { type: "builds", id: buildId } } } } })
  }
}

// TestFlight gives an external group a build only by telling its testers of it:
// one Apple approved without that waits at Approved, behind App Store
// Connect's Notify Testers, and reaches no one. So every build tells them once
// approved. Apple reviews one build at a time (`advance`), so that's about
// as often as Apple approves one, not every release, and testers skip the
// builds in between: What to Test lists everything since the one they last got.
async function tellTesters(buildId: string): Promise<void> {
  const details = (await api("GET", `/v1/builds/${buildId}/buildBetaDetail`))!.data as Resource
  if (details.attributes.autoNotifyEnabled === true) return
  await api("PATCH", `/v1/buildBetaDetails/${details.id}`,
    { data: { type: "buildBetaDetails", id: details.id, attributes: { autoNotifyEnabled: true } } })
}

// Approved builds that were still not with testers at the last look.
const held = new Set<number>()

// Does what comes next for the newest build, and says how it stands. A build
// that waits for Apple is never taken out of its queue for a newer one, which
// put every release at the back of it and left testers days behind. A build
// newer than this checkout's is its own release's to deliver.
async function advance(): Promise<"delivered" | "rejected" | "waiting"> {
  const builds = (await allBuilds()).filter(each => each.processing !== "FAILED" && each.processing !== "INVALID")
  const newest = builds.find(each => each.number <= Number(build))
  if (!newest) {
    console.log("No build on TestFlight to deliver")
    return "delivered"
  }
  if (newest.external === "IN_BETA_TESTING") {
    console.log(`Testers have build ${newest.number}, the newest`)
    return "delivered"
  }
  if (newest.review === "REJECTED") return "rejected"
  if (newest.review === "APPROVED") {
    console.log(`Apple approved build ${newest.number}, which testers don't have yet (${newest.external})`)
    await tellTesters(newest.id)
    // TestFlight does it within minutes. Left at Approved, it's asked to, as Notify Testers does.
    if (held.has(newest.number)) {
      await api("POST", "/v1/buildBetaNotifications",
        { data: { type: "buildBetaNotifications", relationships: { build: { data: { type: "builds", id: newest.id } } } } })
      console.log(`Told testers of build ${newest.number}`)
    }
    held.add(newest.number)
    return "waiting"
  }
  const waiting = undecided(builds)
  if (waiting) {
    console.log(`Build ${waiting.number} is with Beta App Review (${waiting.review})${waiting === newest ? "" : `: build ${newest.number} goes once Apple has decided on it`}`)
    return "waiting"
  }
  if (newest.processing !== "VALID") {
    console.log(`App Store Connect is still processing build ${newest.number}`)
    return "waiting"
  }

  const external = (await list(`/v1/apps/${app.id}/betaGroups`))
    .find(each => each.attributes.name === group && each.attributes.isInternalGroup === false)
  if (!external) throw new Error(`No external TestFlight group named ${group}`)
  // Testers may have got another build since this one was uploaded.
  if (newest.number === Number(build)) await describe(newest.id, builds)
  await tellTesters(newest.id)
  await api("POST", `/v1/betaGroups/${external.id}/relationships/builds`, { data: [{ type: "builds", id: newest.id }] })
  // Apple takes so many a day (SUBMISSION_LIMIT_REACHED): the next looks try again.
  await api("POST", "/v1/betaAppReviewSubmissions",
    { data: { type: "betaAppReviewSubmissions", relationships: { build: { data: { type: "builds", id: newest.id } } } } })
  console.log(`Submitted build ${newest.number} to Beta App Review`)
  return "waiting"
}

if (ipa === "deliver") {
  const done = () => process.env.GITHUB_OUTPUT && appendFileSync(process.env.GITHUB_OUTPUT, "done=true\n")
  const until = Date.now() + 5.5 * 3_600_000
  for (;;) {
    const stands = await advance().catch(e => console.log(`Trying again in five minutes: ${e}`))
    if (stands === "delivered") {
      done()
      process.exit()
    }
    if (stands === "rejected") {
      done()
      throw new Error("Apple rejected the newest build: App Store Connect's TestFlight tab says why")
    }
    if (Date.now() > until) {
      console.log("Another run goes on from here")
      process.exit()
    }
    await sleep(5 * 60_000)
  }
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

if (ipa === "tested") {
  const builds = await allBuilds()
  // As TestFlight names it, and by its release where this checkout has the tag:
  // every build of X.Y says X.Y.0.
  const name = (each: Build) => {
    let tag: string | null = null
    try { tag = node("tag-of", String(each.number)) } catch {}
    return `${each.version} (${each.number})${tag ? `, release ${tag.slice(1)}` : ""}`
  }
  const tested = inTesting(builds)
  const waiting = undecided(builds)
  console.log(`in testing: ${tested ? name(tested) : "none"}`)
  console.log(`${waiting?.review === "IN_REVIEW" ? "in review" : "waiting for review"}: ${waiting ? name(waiting) : "none"}`)
  if (builds[0] && builds[0] !== tested && builds[0] !== waiting) {
    console.log(`not submitted: ${name(builds[0])}, the newest${waiting ? `, which goes once Apple has decided on build ${waiting.number}` : ""}`)
  }
  process.exit()
}

let uploaded = await find()
if (uploaded) console.log(`${release} (${version} build ${build}) is already on App Store Connect`)
for (let attempt = 1; !uploaded; attempt++) {
  console.log(`Uploading ${ipa} (${release}, as ${version} build ${build})`)
  try {
    execFileSync("xcrun", ["altool", "--upload-package", ipa, "--api-key", keyId, "--api-issuer", issuer, "--p8-file-path", keyPath],
      { stdio: "inherit" })
    break
  } catch (e) {
    if (attempt === 3) throw e
    console.log("The upload failed; trying again in two minutes, unless it got there")
    await sleep(120_000)
    uploaded = await find()
  }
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

// The Internal group's testers have it from now on. `deliver` takes it to the Public group's,
// which writes What to Test again as it does: failing to here costs nobody the build.
await once404sClear(async () => describe(buildId, await allBuilds())).catch(e => console.log(`No What to Test yet: ${e}`))
console.log(`${release} (${version} build ${build}) is on TestFlight`)
