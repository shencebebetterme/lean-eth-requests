// Real Prague queue bytecode in two local EVM instances. The first executes
// both branches via checkpoint/revert. The second runs the canonical path
// from empty storage. No RPC endpoint, transaction signing or user accounts.
import assert from "node:assert/strict";
import {spawnSync} from "node:child_process";
import {mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {createAddressFromString as address} from "@ethereumjs/util";
import {boot, depositor, queues, record, stored, system, transaction, word} from "./evm_driver.mjs";
import {deserialize, hex, lean, raw, samples} from "./helpers.mjs";

const range = (start, length) => Array.from({length}, (_, i) => start + i);
const consolidation = {
  common: [[10, [1, 1, 2]]],
  abandoned: [[20, [3, 4, 5]], [21, [6]]],
  replacement: [[30, [3, 7, 8]], [31, [9]], [32, []], [33, [10, 11, 12]]]
};
const withdrawal = {
  common: [[100, []], [101, range(1, 17)]],
  abandoned: [[200, [18, 19]]],
  replacement: [[300, [20]], [301, []]]
};

function userCall(q, number) {
  const bytes = samples(number * 65537 + q.tag);
  const caller = address(hex(bytes(20)));
  const data = bytes(q.width);
  if (q.tag === 1) {
    if (number === 1) data.writeBigUInt64BE(0n, 48);
    if (number === 2) data.writeBigUInt64BE(0x0102030405060708n, 48);
    if (number === 3) data.writeBigUInt64BE((1n << 64n) - 1n, 48);
  }
  return {caller, data};
}

// Indexer under test. The live index is restored with the EVM in both modes.
// In the fault run the output memo uses (height, slot) instead of (block, slot)
// and reuses a source if the exact returned bytes also match.
class Index {
  tip = 0;
  height = 0;
  live = new Map();
  memo = new Map();

  constructor(stale) { this.stale = stale; }

  checkpoint() {
    return {tip: this.tip, height: this.height, live: new Map(this.live)};
  }

  dispatch(slot, body) {
    const id = this.stale ? this.height : this.tip;
    const key = id + "/" + slot;
    const source = this.live.get(slot).source;
    this.live.delete(slot);
    const previous = this.memo.get(key);
    if (previous?.body === body) return previous.source;
    this.memo.set(key, {body, source});
    return source;
  }
}

async function machine(q, stale) {
  const vm = await boot();
  const index = new Index(stale);
  const call = async (caller, data = [], value = 0n) => {
    const {execResult: result} = await transaction(vm, {
      to: q.to, caller, data: new Uint8Array(data), value, gasLimit: 30_000_000n, skipBalance: true
    });
    assert.equal(result.exceptionError, undefined);
    return result;
  };
  const read = async slot => {
    const bytes = await vm.stateManager.getStorage(q.to, word(slot));
    const n = bytes.length ? BigInt(hex(bytes)) : 0n;
    assert.ok(n <= BigInt(Number.MAX_SAFE_INTEGER));
    return Number(n);
  };
  async function snapshot() {
    const head = await read(2), tail = await read(3);
    const rows = await stored(vm, q); // reads the actual three/four consecutive storage words
    assert.equal(rows.length, index.live.size);
    const live = rows.map(({source_address, data}, i) => {
      const entry = source_address + data.slice(2);
      const fromLog = index.live.get(head + i);
      assert.equal(entry, fromLog.entry);
      return {entry, source: fromLog.source};
    });
    return {tip: index.tip, head, tail, live};
  }

  async function run(plan) {
    const frames = [];
    for (const [block, inputs] of plan) {
      const parent = index.tip;
      index.tip = block;
      index.height++;
      const events = [];
      const head = await read(2);
      const fee = BigInt(hex((await call(depositor)).returnValue));
      for (const number of inputs) {
        const slot = await read(3);
        const {caller, data} = userCall(q, number);
        const result = await call(caller, data, fee);
        assert.equal(result.logs.length, 1);
        const [[emitter, topics, payload]] = result.logs;
        assert.equal(hex(emitter), q.to.toString());
        assert.deepEqual(topics, []);
        const entry = hex(payload);
        assert.equal(entry, caller.toString() + data.toString("hex"));
        assert.equal(await read(3), slot + 1);
        assert.ok(!index.live.has(slot));
        index.live.set(slot, {entry, source: [block, events.length, slot]});
        events.push(entry);
      }
      assert.equal(await read(1), events.length);
      const body = Buffer.from((await call(system)).returnValue);
      assert.equal(await read(1), 0);
      const width = q.width + 20;
      assert.equal(body.length, width * Math.min(index.live.size, q.cap));
      const decoded = body.length ? deserialize([hex(Buffer.concat([Buffer.of(q.tag), body]))])[q.name] : [];
      const sources = decoded.map((actual, i) => {
        const slot = head + i;
        const bytes = raw(index.live.get(slot).entry);
        assert.deepEqual(actual, record(q)({
          source_address: hex(bytes.subarray(0, 20)), data: hex(bytes.subarray(20))
        }));
        return index.dispatch(slot, hex(body.subarray(i * width, (i + 1) * width)));
      });
      frames.push({parent, events, returns: hex(body), sources, after: await snapshot()});
    }
    return frames;
  }
  return {run, snapshot, state: vm.stateManager, index};
}

const wire = frames => frames.map(({parent, events, returns, after}) => ({parent, events, returns, after}));

async function capture(q, plan, stale = false) {
  const vm = await machine(q, stale);
  const clean = await machine(q, false);
  const common = await vm.run(plan.common);
  const checkpoint = vm.index.checkpoint();
  const before = await vm.snapshot();
  await vm.state.checkpoint();
  const abandoned = await vm.run(plan.abandoned);
  await vm.state.revert();
  Object.assign(vm.index, checkpoint);
  const restored = await vm.snapshot();
  assert.deepEqual(restored, before);
  const replacement = await vm.run(plan.replacement);
  const replay = await clean.run([...plan.common, ...plan.replacement]);
  assert.deepEqual(wire([...common, ...replacement]), wire(replay));
  assert.deepEqual(await vm.snapshot(), await clean.snapshot());
  if (stale) assert.notDeepEqual([...common, ...replacement], replay);
  else assert.deepEqual([...common, ...replacement], replay);
  return {kind: q.tag === 1 ? "withdrawal" : "consolidation", common, abandoned, restored, replacement};
}

// Compare raw type-prefixed groups and complete tails with the existing
// producer as well. This reference sees the bytes but no branch identities.
function compareProduction(doc) {
  const q = queues[doc.kind === "withdrawal" ? 0 : 1];
  const inputs = [], expected = [];
  const admitted = data => ({source_address: data.slice(0, 42), data: "0x" + data.slice(42)});
  function branch(snapshot, frames) {
    for (const f of frames) {
      const pending = snapshot.live.map(row => row.entry);
      const batch = [...pending, ...f.events].map(admitted);
      inputs.push({mode: "produce", logs: [], withdrawals: [], consolidations: [], [q.name]: batch});
      const remaining = {withdrawals: [], consolidations: []};
      remaining[q.name] = f.after.live.map(row => admitted(row.entry));
      const executionRequests = f.returns === "0x" ? [] : ["0x0" + q.tag + f.returns.slice(2)];
      expected.push({valid: true, executionRequests, remaining});
      snapshot = f.after;
    }
    return snapshot;
  }
  const base = branch({live: []}, doc.common);
  branch(base, doc.abandoned);
  branch(doc.restored, doc.replacement);
  assert.deepEqual(lean(inputs), expected);
  return inputs.length;
}

function check(path, stale = false) {
  const result = spawnSync("python3", ["-S", "scripts/fork.py", path], {encoding: "utf8", timeout: 120000});
  assert.equal(result.status, stale ? 1 : 0, result.stderr + result.stdout);
  const report = JSON.parse(result.stdout);
  assert.equal(report.valid, !stale);
  if (stale) assert.equal(report.error, "returnSource");
}

async function compare(directory) {
  let checks = 0, blocks = 0;
  for (const q of queues) {
    const n = q.cap;
    for (const [shared, old, first, second] of [
      [0, 0, 0, 0], [n, n, n, n], [n - 1, n + 1, n + 1, n - 1],
      [n + 1, 0, 2 * n + 1, 0], [2 * n + 1, n, 1, n + 1], [1, 1, 2, n]
    ]) {
      const plan = {
        common: [[1, range(1, shared)]],
        abandoned: [[2, range(30, old)], [3, []]],
        replacement: [[4, range(70, first)], [5, range(120, second)], [6, []]]
      };
      const doc = await capture(q, plan);
      const path = join(directory, "case-" + checks + ".json");
      writeFileSync(path, JSON.stringify(doc), {flag: "wx"});
      check(path);
      blocks += compareProduction(doc);
      checks++;
    }
  }
  return {checks, blocks};
}

const target = process.argv[2];
if (!target || process.argv.length !== 3) throw Error("usage: node tests/fork_capture.mjs OUT | --diff");
const diff = target === "--diff";
const output = diff ? mkdtempSync(join(tmpdir(), "prague-fork-")) : target;
try {
  if (!diff) {
    mkdirSync(output, {recursive: true});
    assert.equal(readdirSync(output).length, 0, "capture directory must be empty");
  }
  const good = await capture(queues[1], consolidation);
  const second = await capture(queues[0], withdrawal);
  const bad = await capture(queues[1], consolidation, true);
  const changes = bad.replacement.flatMap((frame, i) => frame.sources.flatMap((src, j) =>
    src[0] !== good.replacement[i].sources[j][0] ? [[i, j, src, good.replacement[i].sources[j]]] : []));
  assert.deepEqual(changes, [[0, 1, [20, 0, 3], [30, 0, 3]]]);
  assert.deepEqual(wire(good.replacement), wire(bad.replacement));
  let blocks = 0;
  for (const [name, value] of [["fork", good], ["fork-withdrawal", second], ["fork-stale", bad]]) {
    const filename = name + ".json";
    const body = JSON.stringify(value, null, 2) + "\n";
    writeFileSync(join(output, filename), body, {flag: "wx"});
    if (diff) {
      assert.equal(readFileSync(join("examples", filename), "utf8"), body);
      check(join(output, filename), value === bad);
      blocks += compareProduction(value);
    }
  }
  if (diff) {
    const extra = await compare(output);
    console.log("EVM fork replays verified against a clean EVM and Lean:", extra.checks + 3,
      "(one stale index),", blocks + extra.blocks, "blocks matched the byte-only producer");
  }
} finally {
  if (diff) rmSync(output, {recursive: true, force: true});
}
