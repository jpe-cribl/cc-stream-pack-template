// Install a built Cribl pack, send its packaged samples through its routes,
// and compare the routed output with the matching test fixtures.
//
// Usage: node --experimental-strip-types e2e/run.ts <pack.crbl>

import { execFileSync } from "node:child_process";
import {
  cpSync,
  existsSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import net from "node:net";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { isDeepStrictEqual } from "node:util";
import { parse as parseYaml } from "yaml";
import { parseSimpleFilter } from "../tests/parse-filter.ts";

const IMAGE = process.env.CRIBL_IMAGE ?? "cribl/cribl:latest";
const CONTAINER = "cribl-e2e";
const API_PORT = 19000;
const TCP_PORT = 10070;
const REPO_ROOT = resolve(import.meta.dirname, "..");
const FIXTURES_DIR = join(REPO_ROOT, "tests", "fixtures");

const docker = (...args: string[]): string =>
  execFileSync("docker", args, { encoding: "utf8" });
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

export type EventShape = Record<string, unknown>;

function loadEvents(filePath: string): EventShape[] {
  const raw = readFileSync(filePath, "utf8");
  try {
    const parsed = JSON.parse(raw) as unknown;
    return Array.isArray(parsed)
      ? (parsed as EventShape[])
      : [parsed as EventShape];
  } catch {
    return raw
      .split(/\r?\n/)
      .filter(Boolean)
      .map((line) => JSON.parse(line) as EventShape);
  }
}

function sampleFiles(packRoot: string): string[] {
  const dir = join(packRoot, "data", "samples");
  if (!existsSync(dir)) return [];
  return readdirSync(dir)
    .filter((name) => name.endsWith(".json"))
    .sort()
    .map((name) => join(dir, name));
}

function findExpectedEvents(
  sampleFile: string,
  input: EventShape[],
): { pipeline: string; events: EventShape[] } {
  const sampleId = basename(sampleFile, ".json");
  const matchingFixtures: string[] = [];
  for (const entry of readdirSync(FIXTURES_DIR, { withFileTypes: true }).sort(
    (a, b) => a.name.localeCompare(b.name),
  )) {
    if (!entry.isDirectory()) continue;
    const inputFile = join(FIXTURES_DIR, entry.name, `${sampleId}.json`);
    if (!existsSync(inputFile)) continue;
    if (!isDeepStrictEqual(loadEvents(inputFile), input)) {
      throw new Error(
        `Pack sample '${sampleId}' does not match its fixture input at ${inputFile}`,
      );
    }
    matchingFixtures.push(
      join(FIXTURES_DIR, entry.name, `${sampleId}.expected.json`),
    );
  }

  if (matchingFixtures.length !== 1) {
    throw new Error(
      `Pack sample '${sampleId}' must match exactly one fixture input; found ${matchingFixtures.length}`,
    );
  }
  const expectedFile = matchingFixtures[0];
  if (expectedFile === undefined || !existsSync(expectedFile)) {
    throw new Error(`Pack sample '${sampleId}' has no expected output fixture`);
  }
  const fixturePipeline = basename(dirname(expectedFile));
  return { pipeline: fixturePipeline, events: loadEvents(expectedFile) };
}

interface PackRoute {
  id: string;
  name: string;
  filter: string;
  pipeline: string;
  disabled: boolean;
}

export function loadPackRoutes(routeFile: string): PackRoute[] {
  const parsed = parseYaml(readFileSync(routeFile, "utf8")) as {
    routes?: unknown;
  };
  if (!Array.isArray(parsed.routes) || parsed.routes.length === 0) {
    throw new Error(`Built pack contains no routes in ${routeFile}`);
  }
  return parsed.routes.map((value, index) => {
    if (value === null || typeof value !== "object" || Array.isArray(value)) {
      throw new Error(`Pack route ${index} is invalid in ${routeFile}`);
    }
    const route = value as Record<string, unknown>;
    if (
      typeof route.id !== "string" ||
      typeof route.filter !== "string" ||
      typeof route.pipeline !== "string" ||
      (route.name !== undefined && typeof route.name !== "string") ||
      (route.disabled !== undefined && typeof route.disabled !== "boolean")
    ) {
      throw new Error(
        `Pack route ${index} is missing a valid id, name, filter, pipeline, or disabled flag in ${routeFile}`,
      );
    }
    return {
      id: route.id,
      name: typeof route.name === "string" ? route.name : route.id,
      filter: route.filter,
      pipeline: route.pipeline,
      disabled: route.disabled === true,
    };
  });
}

function routeMatches(route: PackRoute, event: EventShape): boolean {
  if (route.filter === "true") return true;
  const parsed = parseSimpleFilter(route.filter);
  if (parsed.kind === "unsupported") {
    throw new Error(
      `Route '${route.id}' uses unsupported E2E filter '${parsed.expression}'`,
    );
  }
  const value = event[parsed.field];
  return value !== undefined && String(value) === parsed.value;
}

export function assertSampleRoutes(
  routes: PackRoute[],
  input: EventShape[],
  expectedPipeline: string,
  sampleId: string,
): PackRoute {
  let selected: PackRoute | undefined;
  for (const [index, event] of input.entries()) {
    const route = routes.find(
      (candidate) =>
        candidate.disabled !== true && routeMatches(candidate, event),
    );
    if (route === undefined) {
      throw new Error(
        `Sample '${sampleId}' event ${index} matched no Pack route`,
      );
    }
    if (route.id === "default") {
      throw new Error(
        `Sample '${sampleId}' event ${index} fell through to Pack route '${route.id}'`,
      );
    }
    if (route.pipeline !== expectedPipeline) {
      throw new Error(
        `Sample '${sampleId}' event ${index} matched Pack route '${route.id}' and pipeline '${route.pipeline}', expected pipeline '${expectedPipeline}'`,
      );
    }
    if (selected !== undefined && selected.id !== route.id) {
      throw new Error(
        `Sample '${sampleId}' event ${index} matched Pack route '${route.id}', but earlier events matched '${selected.id}'`,
      );
    }
    selected = route;
  }
  if (selected === undefined) {
    throw new Error(`Sample '${sampleId}' has no input events to route`);
  }
  return selected;
}

export function assertRoutedMetadata(
  actual: EventShape[],
  expectedRoute: PackRoute,
  expectedPipeline: string,
  sampleId: string,
): void {
  for (const [index, event] of actual.entries()) {
    const route = event.cribl_route;
    if (route !== expectedRoute.id && route !== expectedRoute.name) {
      throw new Error(
        `Sample '${sampleId}' output ${index} reports route '${String(route)}', expected Pack route '${expectedRoute.id}'`,
      );
    }
    if (event.cribl_pipe !== expectedPipeline) {
      throw new Error(
        `Sample '${sampleId}' output ${index} reports pipeline '${String(event.cribl_pipe)}', expected '${expectedPipeline}'`,
      );
    }
    if (event.cribl_output !== "fs-out") {
      throw new Error(
        `Sample '${sampleId}' output ${index} reports destination '${String(event.cribl_output)}', expected 'fs-out'`,
      );
    }
  }
}

// Cribl persists configuration via rename(), which fails over bind-mounted
// files. Copy the worker config into the container before it starts.
export function startCribl(configDir: string, outDir: string): void {
  try {
    docker("rm", "-f", CONTAINER);
  } catch {
    /* not running */
  }
  docker(
    "create",
    "--name",
    CONTAINER,
    "-p",
    `${API_PORT}:9000`,
    "-p",
    `${TCP_PORT}:10070`,
    "-v",
    `${outDir}:/tmp/out`,
    IMAGE,
  );
  const stage = mkdtempSync(join(tmpdir(), "cribl-local-"));
  try {
    cpSync(configDir, join(stage, "cribl"), { recursive: true });
    docker("cp", stage, `${CONTAINER}:/opt/cribl/local`);
    docker("start", CONTAINER);
  } finally {
    rmSync(stage, { recursive: true, force: true });
  }
}

export async function waitHealthy(timeoutSec = 90): Promise<void> {
  const deadline = Date.now() + timeoutSec * 1000;
  while (Date.now() < deadline) {
    try {
      const res = await fetch(`http://localhost:${API_PORT}/api/v1/health`);
      if (res.ok) {
        await sleep(6000);
        return;
      }
    } catch {
      /* not up yet */
    }
    await sleep(2000);
  }
  throw new Error(`Cribl not healthy after ${timeoutSec}s`);
}

async function login(): Promise<string> {
  const response = await fetch(
    `http://localhost:${API_PORT}/api/v1/auth/login`,
    {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        username: "admin",
        password: process.env.CRIBL_PASSWORD ?? "admin",
      }),
    },
  );
  if (!response.ok)
    throw new Error(`Cribl API login failed: HTTP ${response.status}`);
  const body = (await response.json()) as { token: string };
  return body.token;
}

async function installPack(
  artifactPath: string,
  packId: string,
): Promise<void> {
  const token = await login();
  const tarball = readFileSync(artifactPath);
  const filename = basename(artifactPath);
  const upload = await fetch(
    `http://localhost:${API_PORT}/api/v1/packs?filename=${encodeURIComponent(filename)}&size=${tarball.length}`,
    {
      method: "PUT",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/octet-stream",
      },
      body: new Uint8Array(tarball),
    },
  );
  if (!upload.ok)
    throw new Error(`Cribl pack upload failed: HTTP ${upload.status}`);
  const uploadBody = (await upload.json()) as unknown;
  const install = await fetch(`http://localhost:${API_PORT}/api/v1/packs`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(uploadBody),
  });
  if (!install.ok) {
    throw new Error(`Cribl pack installation failed: HTTP ${install.status}`);
  }

  const deadline = Date.now() + 30_000;
  while (Date.now() < deadline) {
    const response = await fetch(`http://localhost:${API_PORT}/api/v1/packs`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!response.ok) {
      throw new Error(`Cribl pack listing failed: HTTP ${response.status}`);
    }
    const body = (await response.json()) as { items?: { id?: string }[] };
    if (body.items?.some((pack) => pack.id === packId)) return;
    await sleep(500);
  }
  throw new Error(`Cribl pack '${packId}' did not register within 30s`);
}

function setSourcePack(packId: string): void {
  // Source pre-processing attaches the installed Pack, so its packaged route
  // table runs before the unchanged group route sends __group output to fs-out.
  const inputFile = join(import.meta.dirname, "cribl", "inputs.yml");
  const template = readFileSync(inputFile, "utf8");
  const marker =
    "    # e2e attaches the installed Pack as this source's pre-processing Pack\n";
  if (template.split(marker).length !== 2) {
    throw new Error(`Expected one source Pack marker in ${inputFile}`);
  }
  const configured = template.replace(
    marker,
    `    pipeline: ${JSON.stringify(`pack:${packId}`)}\n`,
  );
  const stage = mkdtempSync(join(tmpdir(), "cribl-input-"));
  const inputPath = join(stage, "inputs.yml");
  try {
    writeFileSync(inputPath, configured);
    docker("cp", inputPath, `${CONTAINER}:/opt/cribl/local/cribl/inputs.yml`);
  } finally {
    rmSync(stage, { recursive: true, force: true });
  }
}

async function commitCriblConfig(message: string): Promise<void> {
  const token = await login();
  const response = await fetch(
    `http://localhost:${API_PORT}/api/v1/version/commit`,
    {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ message }),
    },
  );
  if (!response.ok) {
    throw new Error(`Cribl config commit failed: HTTP ${response.status}`);
  }
}

function sendOnce(events: EventShape[]): Promise<void> {
  return new Promise((resolvePromise, reject) => {
    const socket = net.connect(TCP_PORT, "127.0.0.1", () => {
      for (const event of events) socket.write(`${JSON.stringify(event)}\n`);
      socket.end();
    });
    socket.on("close", (hadError) =>
      hadError
        ? reject(new Error("socket closed with error"))
        : resolvePromise(),
    );
    socket.on("error", reject);
  });
}

async function sendEvents(events: EventShape[], retries = 10): Promise<void> {
  for (let attempt = 1; ; attempt++) {
    try {
      await sendOnce(events);
      return;
    } catch (error) {
      if (attempt >= retries) throw error;
      await sleep(3000);
    }
  }
}

function ndjsonFiles(dir: string): string[] {
  let entries: string[];
  try {
    entries = readdirSync(dir).sort();
  } catch {
    return [];
  }
  return entries.flatMap((name) => {
    const filePath = join(dir, name);
    if (statSync(filePath).isDirectory()) return ndjsonFiles(filePath);
    return name.startsWith("events") && name.endsWith(".json")
      ? [filePath]
      : [];
  });
}

function readDest(outDir: string): EventShape[] {
  return ndjsonFiles(join(outDir, "main")).flatMap((filePath) =>
    readFileSync(filePath, "utf8")
      .split("\n")
      .filter(Boolean)
      .map((line) => JSON.parse(line) as EventShape),
  );
}

async function waitForEventCount(
  outDir: string,
  expectedCount: number,
  timeoutSec = 60,
): Promise<void> {
  const deadline = Date.now() + timeoutSec * 1000;
  while (Date.now() < deadline) {
    if (readDest(outDir).length >= expectedCount) return;
    await sleep(1000);
  }
  throw new Error(`Cribl output did not reach ${expectedCount} events`);
}

async function waitForFlush(outDir: string, timeoutSec = 60): Promise<void> {
  const deadline = Date.now() + timeoutSec * 1000;
  let previous = -1;
  while (Date.now() < deadline) {
    await sleep(5000);
    const count = readDest(outDir).length;
    if (count === previous) return;
    previous = count;
  }
  throw new Error(`Cribl output did not flush within ${timeoutSec}s`);
}

function assertPartialMatch(
  actual: EventShape[],
  expected: EventShape[],
  sampleId: string,
): void {
  if (actual.length !== expected.length) {
    throw new Error(
      `Sample '${sampleId}' produced ${actual.length} events; expected ${expected.length}`,
    );
  }
  for (const [index, expectedEvent] of expected.entries()) {
    const actualEvent = actual[index];
    if (actualEvent === undefined) continue;
    for (const [key, value] of Object.entries(expectedEvent)) {
      if (!Object.hasOwn(actualEvent, key)) {
        throw new Error(
          `Sample '${sampleId}' event ${index} is missing '${key}'`,
        );
      }
      if (!isDeepStrictEqual(actualEvent[key], value)) {
        throw new Error(
          `Sample '${sampleId}' event ${index} field '${key}' expected ${JSON.stringify(value)}, got ${JSON.stringify(actualEvent[key])}`,
        );
      }
    }
  }
}

interface SampleResult {
  sample: string;
  sent: number;
  output: number;
  expected: number;
}

export function reportMarkdown(results: SampleResult[]): string {
  return [
    "# End-to-end pack results",
    "",
    "| Sample | Sent | Output | Expected | Result |",
    "| --- | ---: | ---: | ---: | --- |",
    ...results.map(
      (result) =>
        `| ${result.sample} | ${result.sent} | ${result.output} | ${result.expected} | ✅ pass |`,
    ),
    "",
  ].join("\n");
}

export async function runPack(artifactPath: string): Promise<SampleResult[]> {
  const packRoot = mkdtempSync(join(tmpdir(), "cribl-pack-e2e-"));
  const outDir = mkdtempSync(join(tmpdir(), "cribl-e2e-output-"));
  execFileSync("tar", ["-xzf", artifactPath, "-C", packRoot]);
  const packageJson = JSON.parse(
    readFileSync(join(packRoot, "package.json"), "utf8"),
  ) as { name?: string };
  const packId = packageJson.name;
  if (packId === undefined || packId.length === 0) {
    throw new Error("Built pack is missing package.json name");
  }
  const samples = sampleFiles(packRoot);
  if (samples.length === 0) {
    throw new Error("Built pack contains no data/samples/*.json files");
  }

  const results: SampleResult[] = [];
  const routes = loadPackRoutes(
    join(packRoot, "default", "pipelines", "route.yml"),
  );
  try {
    startCribl(join(import.meta.dirname, "cribl"), outDir);
    await waitHealthy();
    await installPack(artifactPath, packId);
    setSourcePack(packId);
    docker("restart", CONTAINER);
    await waitHealthy();
    await commitCriblConfig("e2e install built pack and route sample events");

    for (const sampleFile of samples) {
      const sampleId = basename(sampleFile, ".json");
      const input = loadEvents(sampleFile);
      const fixture = findExpectedEvents(sampleFile, input);
      const expectedRoute = assertSampleRoutes(
        routes,
        input,
        fixture.pipeline,
        sampleId,
      );
      const previousCount = readDest(outDir).length;
      await sendEvents(input);
      await waitForEventCount(outDir, previousCount + fixture.events.length);
      await waitForFlush(outDir);
      const actual = readDest(outDir).slice(previousCount);
      assertPartialMatch(actual, fixture.events, sampleId);
      assertRoutedMetadata(actual, expectedRoute, fixture.pipeline, sampleId);
      results.push({
        sample: `${sampleId} (${expectedRoute.id} → ${fixture.pipeline})`,
        sent: input.length,
        output: actual.length,
        expected: fixture.events.length,
      });
    }
  } finally {
    if (process.env.KEEP === "1") {
      console.error(
        `container ${CONTAINER} kept alive — Cribl UI: http://localhost:${API_PORT}`,
      );
    } else {
      try {
        docker("rm", "-f", CONTAINER);
      } catch {
        /* already gone */
      }
    }
    rmSync(packRoot, { recursive: true, force: true });
  }
  return results;
}

const isMain = process.argv[1]?.endsWith("run.ts");
if (isMain) {
  const artifacts = process.argv.slice(2);
  if (artifacts.length !== 1) {
    throw new Error(
      "Usage: node --experimental-strip-types e2e/run.ts <pack.crbl>",
    );
  }
  const results = await runPack(resolve(artifacts[0] ?? ""));
  const markdown = reportMarkdown(results);
  console.log(markdown);
  if (process.env.GITHUB_STEP_SUMMARY) {
    const { appendFileSync } = await import("node:fs");
    appendFileSync(process.env.GITHUB_STEP_SUMMARY, `${markdown}\n`);
  }
}
