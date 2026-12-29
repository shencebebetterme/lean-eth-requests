// Compare one input with pinned upstream validators, codecs and local EVMs.
import {readFileSync} from "node:fs";
import {isDeepStrictEqual} from "node:util";
import {execFileSync} from "node:child_process";
import {reference} from "../tests/reference.mjs";

try {
  if (process.argv.length !== 3) throw Error("usage: node scripts/compare.mjs FILE.json");
  // Validate the original document before JSON.parse can collapse duplicate keys.
  const raw = readFileSync(process.argv[2]);
  const actual = JSON.parse(execFileSync(".lake/build/bin/requests", ["-"], {
    input:raw,encoding:"utf8",maxBuffer:64<<20
  }));
  const input = JSON.parse(raw.toString("utf8"));
  const report = await reference(input);
  const match = isDeepStrictEqual(actual,report.observed);
  if (!match) {
    report.lean = actual;
    report.commitments = null;
    process.exitCode = 1;
  }
  console.log(JSON.stringify({match,...report}));
} catch (error) {
  console.error(JSON.stringify({error:String(error.stdout || error.message).trim()}));
  process.exitCode = 2;
}
