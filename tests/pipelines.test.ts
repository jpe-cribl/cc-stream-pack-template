/**
 * Pipeline tests — auto-discovered + parametrized over tests/fixtures/.
 *
 * GENERIC: copied verbatim from the template into every pack repo.
 *
 * Convention:
 *     tests/fixtures/<pipeline-name>/<case>.json          -- input event(s)
 *     tests/fixtures/<pipeline-name>/<case>.expected.json -- required output assertions
 *     tests/fixtures/.skip-required-fields                -- (optional) marker;
 *         when present, the required-fields assertion is bypassed for this pack
 *         (use for pass-through packs whose downstream sets sourcetype/index)
 *
 * For each fixture:
 * 1. Save the input as a Cribl sample.
 * 2. Run it through the named pipeline (within this pack's namespace).
 * 3. Partial-match-assert each output event has the expected fields and values.
 *    Extra fields in actual output are OK.
 * 4. Unless `.skip-required-fields` is present, assert every output event
 *    has the canonical fields for this pack type.
 *
 * Every pack pipeline must have a registered data sample and matching input
 * and expected fixture files.
 */

import { existsSync, readdirSync, readFileSync } from "node:fs";
import * as path from "node:path";
import { describe, expect, it } from "vitest";
import { parse as yamlParse } from "yaml";
import { CriblClient, type CriblEvent } from "./cribl-client.js";
import {
  assertPartialMatch,
  getInstalledPackId,
  makeClient,
} from "./test-helpers.js";

const FIXTURES = path.join(import.meta.dirname, "fixtures");
const PACK_ROOT = path.resolve(FIXTURES, "..", "..");
const PIPELINES = path.join(PACK_ROOT, "default", "pipelines");
const SAMPLES_YML = path.join(PACK_ROOT, "default", "samples.yml");
const SAMPLES_DIR = path.join(PACK_ROOT, "data", "samples");
const SKIP_REQUIRED_FIELDS_MARKER = path.join(
  FIXTURES,
  ".skip-required-fields",
);

interface FixtureCase {
  pipeline: string;
  inputFile: string;
  expectedFile: string;
  id: string;
}

interface RegisteredSample {
  id: string;
  inputFile: string;
  pipeline: string;
}

function discoverCases(): FixtureCase[] {
  if (!existsSync(FIXTURES)) return [];
  const cases: FixtureCase[] = [];
  for (const entry of readdirSync(FIXTURES, { withFileTypes: true }).sort(
    (a, b) => a.name.localeCompare(b.name),
  )) {
    if (!entry.isDirectory()) continue;
    const pipelineDir = path.join(FIXTURES, entry.name);
    const files = readdirSync(pipelineDir).sort();
    for (const file of files) {
      if (!file.endsWith(".json") || file.endsWith(".expected.json")) continue;
      const stem = file.slice(0, -".json".length);
      cases.push({
        pipeline: entry.name,
        inputFile: path.join(pipelineDir, file),
        expectedFile: path.join(pipelineDir, `${stem}.expected.json`),
        id: `${entry.name}/${stem}`,
      });
    }
  }
  return cases;
}

function discoverPipelines(): string[] {
  if (!existsSync(PIPELINES)) return [];
  return readdirSync(PIPELINES, { withFileTypes: true })
    .filter(
      (entry) =>
        entry.isDirectory() &&
        existsSync(path.join(PIPELINES, entry.name, "conf.yml")),
    )
    .map((entry) => entry.name)
    .sort();
}

function discoverRegisteredSamples(): RegisteredSample[] {
  if (!existsSync(SAMPLES_YML)) return [];
  const registry = yamlParse(readFileSync(SAMPLES_YML, "utf-8")) as Record<
    string,
    unknown
  >;
  return Object.entries(registry).flatMap(([id, value]) => {
    if (
      value === null ||
      typeof value !== "object" ||
      !("sampleName" in value)
    ) {
      return [];
    }
    const metadata = value as { pipelineId?: unknown };
    return [
      {
        id,
        inputFile: path.join(SAMPLES_DIR, `${id}.json`),
        pipeline:
          typeof metadata.pipelineId === "string" ? metadata.pipelineId : "",
      },
    ];
  });
}

function loadEvents(filePath: string): CriblEvent[] {
  const raw = JSON.parse(readFileSync(filePath, "utf-8")) as unknown;
  return Array.isArray(raw) ? (raw as CriblEvent[]) : [raw as CriblEvent];
}

const CASES = discoverCases();
const PACK_PIPELINES = discoverPipelines();
const REGISTERED_SAMPLES = discoverRegisteredSamples();
const SAMPLE_FILES = existsSync(SAMPLES_DIR)
  ? readdirSync(SAMPLES_DIR).filter((file) => file.endsWith(".json"))
  : [];
const SKIP_REQUIRED_FIELDS = existsSync(SKIP_REQUIRED_FIELDS_MARKER);

describe("pipeline behavior (fixture-driven)", () => {
  it("every pack pipeline has registered samples and asserted fixtures", () => {
    expect(
      PACK_PIPELINES.length,
      "Pack must contain at least one pipeline with a conf.yml",
    ).toBeGreaterThan(0);

    for (const pipeline of PACK_PIPELINES) {
      const samples = REGISTERED_SAMPLES.filter(
        (sample) => sample.pipeline === pipeline,
      );
      expect(
        samples.length,
        `Pipeline '${pipeline}' has no registered sample in default/samples.yml`,
      ).toBeGreaterThan(0);

      for (const sample of samples) {
        const fixture = CASES.find(
          (candidate) =>
            candidate.pipeline === pipeline &&
            path.basename(candidate.inputFile, ".json") === sample.id,
        );
        expect(
          fixture,
          `Registered sample '${sample.id}' for pipeline '${pipeline}' has no tests/fixtures input and expected fixture`,
        ).toBeDefined();
        expect(
          existsSync(sample.inputFile),
          `Registered sample '${sample.id}' is missing data/samples/${sample.id}.json`,
        ).toBe(true);
        if (fixture === undefined) continue;
        expect(
          existsSync(fixture.expectedFile),
          `Fixture '${fixture.id}' has no expected output assertion`,
        ).toBe(true);
        if (!existsSync(sample.inputFile)) continue;
        expect(loadEvents(sample.inputFile)).toEqual(
          loadEvents(fixture.inputFile),
        );
      }
    }

    for (const fixture of CASES) {
      expect(
        REGISTERED_SAMPLES.some(
          (sample) =>
            sample.pipeline === fixture.pipeline &&
            sample.id === path.basename(fixture.inputFile, ".json"),
        ),
        `Fixture '${fixture.id}' is not registered as a sample for its pipeline`,
      ).toBe(true);
      expect(
        existsSync(fixture.expectedFile),
        `Fixture '${fixture.id}' has no expected output assertion`,
      ).toBe(true);
    }

    for (const file of SAMPLE_FILES) {
      const sampleId = path.basename(file, ".json");
      expect(
        REGISTERED_SAMPLES.some((sample) => sample.id === sampleId),
        `Pack sample 'data/samples/${file}' is missing from default/samples.yml`,
      ).toBe(true);
    }
  });

  for (const fixture of CASES) {
    it(`${fixture.id} processes its sample`, async () => {
      expect(
        existsSync(fixture.expectedFile),
        `Fixture '${fixture.id}' must provide expected output assertions`,
      ).toBe(true);
      if (!existsSync(fixture.expectedFile)) return;
      const events = loadEvents(fixture.inputFile);
      const client = makeClient();
      const packId = getInstalledPackId();
      const sampleId = await client.saveSample(
        path.basename(fixture.inputFile, ".json"),
        events,
      );
      try {
        const result = await client.runPipeline(fixture.pipeline, sampleId, {
          pack: packId,
        });

        expect(
          result.length,
          `Pipeline '${fixture.pipeline}' produced no output for ${path.basename(fixture.inputFile)}. Check the pipeline's filter/drop conditions.`,
        ).toBeGreaterThan(0);

        const expected = loadEvents(fixture.expectedFile);
        assertPartialMatch(result, expected, path.basename(fixture.inputFile));

        if (!SKIP_REQUIRED_FIELDS) {
          CriblClient.assertRequiredFields(result);
        }
      } finally {
        await client.deleteSample(sampleId);
      }
    });
  }
});
