// Execute the three upstream Prague runtimes with in-memory state. No RPC or signing.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {Common, Mainnet} from "@ethereumjs/common";
import {createEVM} from "@ethereumjs/evm";
import {Account, createAddressFromString as address} from "@ethereumjs/util";
import {ssz} from "@lodestar/types";
import {hex, lean, samples, serialize, deserialize, raw} from "./helpers.mjs";

const bytecode = JSON.parse(execFileSync("python3", ["tests/upstream.py"], {encoding:"utf8"}));
const bytes = samples(70027251);
const system = address("0xfffffffffffffffffffffffffffffffffffffffe");
const depositor = address("0x" + "12".repeat(20));
const deposit = address("0x00000000219ab540356cbb839cbe05303d7705fa");
const queues = [
  {name:"withdrawals", tag:1, width:56, cap:16, pending:[],
   to:address("0x00000961Ef480Eb55e80D19ad83579A64c007002")},
  {name:"consolidations", tag:2, width:96, cap:2, pending:[],
   to:address("0x0000BBdDc7CE488642fb579F8B00f3a590007251")}
];

async function boot() {
  const vm = await createEVM({common:new Common({chain:Mainnet, hardfork:"prague"})});
  for (const [to, file] of [[deposit,"deposit_contract.bin"],
    [queues[0].to,"withdrawal_request.bin"], [queues[1].to,"consolidation_request.bin"]]) {
    await vm.stateManager.putAccount(to, new Account());
    await vm.stateManager.putCode(to, new Uint8Array(Buffer.from(bytecode[file], "hex")));
  }
  return vm;
}

const evm = await boot();

async function call(to, caller, data = [], value = 0n, revert = false) {
  const {execResult:r} = await evm.runCall({
    to, caller, data:new Uint8Array(data), value, gasLimit:30_000_000n, skipBalance:true
  });
  assert.equal(r.exceptionError?.error, revert ? "revert" : undefined, hex(r.returnValue));
  return r;
}

const word = n => Buffer.from(n.toString(16).padStart(64, "0"), "hex");
let index = 0n;
async function makeDeposit() {
  const d = {
    pubkey:bytes(48), withdrawalCredentials:bytes(32),
    signature:bytes(96), amount:1_000_000_000 + bytes(4).readUInt32BE()
  };
  const root = ssz.phase0.DepositData.hashTreeRoot(d);
  // deposit(bytes,bytes,bytes,bytes32) with dynamic fields starting after four ABI words.
  const data = Buffer.concat([raw("0x22895118"), word(128), word(224), word(288), root,
    word(48), d.pubkey, Buffer.alloc(16), word(32), d.withdrawalCredentials,
    word(96), d.signature]);
  const result = await call(deposit, depositor, data, BigInt(d.amount)*1_000_000_000n);
  assert.equal(result.logs.length, 1);
  const [emitter, topics, body] = result.logs[0];
  return {
    log:{address:hex(emitter), topics:topics.map(hex), data:hex(body)},
    request:ssz.electra.DepositRequest.toJson({...d, index:index++})
  };
}

async function fee(q) {
  const result = await call(q.to, depositor);
  assert.equal(result.returnValue.length, 32);
  return BigInt(hex(result.returnValue));
}

let accepted = 0;
async function submit(q, i) {
  const caller = address(hex(bytes(20)));
  const data = bytes(q.width);
  if (q.tag === 1) {
    const amounts = [0n, 1n, 0x0102030405060708n, (1n<<64n)-1n];
    if (i < amounts.length) data.writeBigUInt64BE(amounts[i], 48);
  } else if (i === 0) {
    data.copy(data, 48, 0, 48); // switching credentials can use identical keys
  }
  await call(q.to, caller, data, await fee(q));
  q.pending.push({source_address:caller.toString(), data:hex(data)});
  accepted++;
}

// Nonempty inputs of the wrong size revert. Zero-length input is the fee query above.
const malformed = [];
for (const q of queues) {
  for (const width of [1,8,20,32,48,q.width-1,q.width+1,116,192]) {
    const data = bytes(width);
    await call(q.to, depositor, data, await fee(q), true);
    malformed.push({mode:"produce", logs:[], withdrawals:[], consolidations:[],
      [q.name]:[{source_address:depositor.toString(),data:hex(data)}]});
  }
}
for (const [i, result] of lean(malformed).entries()) {
  const kind = malformed[i].withdrawals.length ? "Withdrawal" : "Consolidation";
  assert.deepEqual(result, {valid:false,reason:"Invalid"+kind+"Calldata"});
}

function record(q) {
  return ({source_address, data}) => q.tag === 1
    ? {source_address,validator_pubkey:data.slice(0,98),amount:String(raw(data).readBigUInt64BE(48))}
    : {source_address,source_pubkey:data.slice(0,98),target_pubkey:"0x"+data.slice(98)};
}

let blocks = 0;
async function block(d, w, c) {
  const input = {mode:"produce", logs:[]};
  const payload = {deposits:[], withdrawals:[], consolidations:[]};
  const expected = [];
  const remaining = {};
  for (let j = 0; j < d; j++) {
    const {log,request} = await makeDeposit();
    input.logs.push(log);
    payload.deposits.push(request);
  }
  expected.push(...serialize(payload));
  for (const q of queues) {
    for (let i = 0; i < (q.tag === 1 ? w : c); i++) await submit(q, i);
    input[q.name] = [...q.pending];
    const body = (await call(q.to, system)).returnValue;
    const served = q.pending.splice(0, q.cap);
    remaining[q.name] = [...q.pending];
    assert.equal(body.length, (q.width+20)*served.length);
    if (body.length) expected.push(hex(Buffer.concat([Buffer.of(q.tag),body])));
    // Independently check caller binding, key order, and economic amount.
    payload[q.name] = served.map(record(q));
  }
  const [made, decoded] = lean([input, {mode:"electra",executionRequests:expected}]);
  assert.deepEqual(made, {valid:true, executionRequests:expected, remaining});
  assert.deepEqual(decoded, {valid:true, requests:payload});
  assert.deepEqual(deserialize(expected), payload);
  assert.deepEqual(serialize(payload), expected);
  blocks++;
}

for (const plan of [[0,0,0], [1,1,1], [3,16,2], [5,19,4], [2,36,7], [4,1,0],
                     [0,0,0], [0,0,0], [0,0,0], [0,0,0], [2,0,2], [0,16,0], [0,0,0]]) {
  await block(...plan);
}
assert.ok(queues.every(q => !q.pending.length));
console.log(`Prague EVM and Lean agree over ${blocks} blocks, ${index} deposits, ${accepted} queued calls and ${malformed.length} bad lengths`);

// The initialization transaction writes EXCESS_INHIBITOR. An arbitrary live
// pre-state can instead be sampled directly by setting slot 0 in an empty VM.
const inhibitor = (1n << 256n) - 1n;
const totals = {blocks:0, added:0, fee:0, revert:0};
async function history(w, c, plan) {
  const vm = await boot();
  const doc = {mode:"queues", withdrawalExcess:w, consolidationExcess:c, blocks:[]};
  const expected = {valid:true, blocks:[], remaining:{}};
  const pending = {withdrawals:[], consolidations:[]};
  for (const q of queues) {
    const e = q.tag === 1 ? w : c;
    await vm.stateManager.putStorage(q.to, word(0), word(e === null ? inhibitor : BigInt(e)));
  }
  for (const counts of plan) {
    const row = {logs:[]};
    const result = {executionRequests:[]};
    for (const q of queues) {
      const buffer = pending[q.name];
      const calls = row[q.name] = [];
      const results = [];
      const read = async slot => {
        const value = await vm.stateManager.getStorage(q.to, word(slot));
        return value.length ? BigInt(hex(value)) : 0n;
      };
      const invoke = async (caller, data, value) => (await vm.runCall({
        to:q.to, caller, data:new Uint8Array(data), value, gasLimit:30_000_000n, skipBalance:true
      })).execResult;
      async function send(data, value) {
        const actor = address(hex(bytes(20)));
        const input = {source_address:actor.toString(), data:hex(data), value:String(value)};
        calls.push(input);
        const r = await invoke(actor, data, value);
        if (r.exceptionError) {
          assert.equal(r.exceptionError.error, "revert");
          results.push("revert");
          return null;
        }
        if (r.returnValue.length) {
          assert.equal(r.returnValue.length, 32);
          results.push("fee");
          return BigInt(hex(r.returnValue));
        }
        results.push("added");
        buffer.push(input);
        return null;
      }

      const before = buffer.length;
      const quoted = await send([], 0n);
      const price = quoted ?? 1n;
      await send([], 1n);
      await send(bytes(q.width), price - 1n);
      await send(bytes(q.width-1), price);
      await send(bytes(q.width+1), price);
      for (let i = 0; i < counts[q.tag-1]; i++) {
        await send(bytes(q.width), price + BigInt(i%2));
      }
      assert.equal(await send([], 0n), quoted);
      const admitted = buffer.length - before;
      assert.equal(await read(1), BigInt(admitted));
      const end = await invoke(system, [], 0n);
      assert.equal(end.exceptionError, undefined);
      assert.equal(await read(1), 0n);
      const body = end.returnValue;
      if (body.length) {
        const entry = hex(Buffer.concat([Buffer.of(q.tag), body]));
        const records = deserialize([entry])[q.name];
        assert.deepEqual(records, buffer.splice(0,q.cap).map(record(q)));
        result.executionRequests.push(entry);
      } else {
        assert.equal(buffer.length, 0);
      }
      assert.equal((await read(3)) - (await read(2)), BigInt(buffer.length));
      result[q.name] = {
        fee:quoted === null ? null : String(quoted), results, admitted,
        emitted:body.length / (q.width+20), waiting:buffer.length, nextExcess:String(await read(0))
      };
      for (const code of results) totals[code]++;
      expected.remaining[q.name] = buffer.map(record(q));
    }
    doc.blocks.push(row);
    expected.blocks.push(result);
    totals.blocks++;
  }
  const [actual] = lean([doc]);
  assert.deepEqual(actual, expected);
}

await history(null, null, [[1,1], [1,1], [2,1], [0,0]]);
await history("0", "0", [[0,0], [17,3], [30,6], [2,1], [0,0], [0,0], [0,0], [0,0]]);
await history("17", "255", [[2,1], [1,2], [20,5]]);
await history("1024", "2048", [[2,1], [0,0], [3,2]]);
await history("2048", "1024", [[2,1], [0,0], [3,2]]);
assert.ok(Object.values(totals).every(n => n > 0));
console.log("Prague EVM and Lean agree on fee histories", totals);
