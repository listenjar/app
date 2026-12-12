// Tells Grafana which build listeners have: the one published on GitHub, and
// the one TestFlight's Public group tests. Two facts, each sent by what makes
// it true, so nothing has to run for iPhones to be seen falling behind:
// Grafana emails hello@listenjar.com when a build published two days ago is
// still newer than the testers' (listenjar's terraform/testflight.tf).
//
//   node tool/reach.ts published   pubspec.yaml's release, once it's the latest
//                                  (release.yaml's publish)
//
// tool/testflight.ts sends the testers' as it waits for Apple.
//
//   GRAFANA_OTLP  https://<instance>:<token>@<OTLP gateway>, which can only send
//                 (the desktop-release environment). Without it nothing is sent.
import { execFileSync } from "node:child_process"

export async function report(where: "published" | "testflight", build: number): Promise<void> {
  if (!process.env.GRAFANA_OTLP) return console.log(`No GRAFANA_OTLP: Grafana isn't told of build ${build} (${where})`)
  const { origin, pathname, username, password } = new URL(process.env.GRAFANA_OTLP)
  const named = (key: string, stringValue: string) => ({ key, value: { stringValue } })
  const response = await fetch(`${origin}${pathname.replace(/\/$/, "")}/v1/metrics`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Basic ${Buffer.from(`${username}:${decodeURIComponent(password)}`).toString("base64")}`,
    },
    body: JSON.stringify({
      resourceMetrics: [{
        resource: { attributes: [named("service.name", "listenjar-releases")] },
        scopeMetrics: [{
          metrics: [{
            name: "listenjar_build",
            gauge: { dataPoints: [{ asInt: String(build), timeUnixNano: `${Date.now()}000000`, attributes: [named("reach", where)] }] },
          }],
        }],
      }],
    }),
  })
  const said = await response.text()
  // It takes what it can and says what it refused.
  if (!response.ok || said.includes("rejectedDataPoints")) throw new Error(`Grafana refused build ${build} (${where}): ${response.status} ${said}`)
  console.log(`Told Grafana of build ${build} (${where})`)
}

if (import.meta.main) {
  if (process.argv[2] !== "published") throw new Error("Usage: node tool/reach.ts published")
  await report("published", JSON.parse(execFileSync("node", ["tool/release.ts", "identity"], { encoding: "utf8" })).build)
}
