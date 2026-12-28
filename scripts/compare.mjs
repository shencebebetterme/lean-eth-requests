// Compare one input with pinned upstream validators, codecs and local EVMs.
import {readFileSync} from "node:fs";
import {isDeepStrictEqual} from "node:util";
import {lean} from "../tests/helpers.mjs";
import {reference} from "../tests/reference.mjs";

try {
  if (process.argv.length !== 3) throw Error("usage: node scripts/compare.mjs FILE.json");
  const input = JSON.parse(readFileSync(process.argv[2],"utf8"));
  const [actual] = lean([input]);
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
