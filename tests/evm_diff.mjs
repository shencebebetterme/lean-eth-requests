// Execute the three upstream Prague runtimes with in-memory state. No RPC or signing.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {mkdtempSync,readFileSync,rmSync,writeFileSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {createAddressFromString as address} from "@ethereumjs/util";
import {boot,deposit,depositor,observeQueues,queues as specs,record,stored,system,transaction,word} from "./evm_driver.mjs";
import {ssz} from "@lodestar/types";
import {hex, lean, samples, serialize, deserialize, raw} from "./helpers.mjs";

const capture = process.argv[2] === "--capture";
const production = process.argv[2] === "--capture-production";
const certify = process.argv[2] === "--certify";
const logResult = capture || production ? console.error : console.log;
const bytes = samples(70027251);
const queues = specs.map(q=>({...q,pending:[]}));
const evm = await boot();

let checked = 0;
function prove(input,observed) {
  if (!certify) return;
  const dir = mkdtempSync(join(tmpdir(),"prague-evm-"));
  const doc = join(dir,"input.json"), trace = join(dir,"recorded.json"), proof = join(dir,"Report.lean");
  try {
    writeFileSync(doc,JSON.stringify(input));
    writeFileSync(trace,JSON.stringify({input,observed}));
    const report = execFileSync(".lake/build/bin/requests",["--certificate",proof,doc,"--observed",trace]);
    assert.deepEqual(JSON.parse(report),observed);
    const verified = execFileSync("python3",["-I","scripts/verify.py",doc,proof,"--observed",trace],
      {encoding:"utf8",timeout:120000});
    assert.ok(verified.startsWith("verified mode="+input.mode+" "));
    checked++;
  } finally {
    rmSync(dir,{recursive:true,force:true});
  }
}

async function call(to, caller, data = [], value = 0n, revert = false) {
  const {execResult:r} = await transaction(evm,{
    to, caller, data:new Uint8Array(data), value, gasLimit:30_000_000n, skipBalance:true
  });
  assert.equal(r.exceptionError?.error, revert ? "revert" : undefined, hex(r.returnValue));
  return r;
}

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

let blocks = 0;
let sample;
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
    remaining[q.name] = await stored(evm,q);
    assert.deepEqual(remaining[q.name],q.pending);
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
  if (certify || blocks === 1) {
    // Keep one block from actual runtime outputs. The deposit entry comes
    // from the EELS parser over EVM logs, the other two from system returns.
    const [deposits] = JSON.parse(execFileSync("python3", ["tests/eels_bridge.py"], {
      input:JSON.stringify({receipts:[input.logs]}),encoding:"utf8"
    }));
    const entries = [...deposits,...expected.filter(e=>!e.startsWith("0x00"))];
    assert.deepEqual(entries,expected);
    prove(input,{valid:true,executionRequests:entries,remaining});
    prove({mode:"encode",requests:payload},{valid:true,executionRequests:serialize(payload)});
    if (blocks === 1) {
      sample = {input,entries};
      assert.deepEqual(entries.map(x=>raw(x)[0]),[0,1,2]);
      const fixture = JSON.stringify({mode:"electra",executionRequests:entries},null,2)+"\n";
      if (capture) process.stdout.write(fixture);
      else assert.equal(readFileSync("examples/evm-electra.json","utf8"),fixture);
    }
  }
  blocks++;
}

for (const plan of [[0,0,0], [1,1,1], [3,16,2], [5,19,4], [2,36,7], [4,1,0],
                     [0,0,0], [0,0,0], [0,0,0], [0,0,0], [2,0,2], [0,16,0], [0,0,0]]) {
  await block(...plan);
}
assert.ok(queues.every(q => !q.pending.length));
logResult(`Prague EVM and Lean agree over ${blocks} blocks, ${index} deposits, ${accepted} queued calls and ${malformed.length} bad lengths`);

const totals = {blocks:0, added:0, fee:0, revert:0};
async function history(w, c, plan) {
  const doc = {mode:"queues",withdrawalExcess:w,consolidationExcess:c,blocks:plan.map(()=>({logs:[]}))};
  const expected = await observeQueues(doc,plan.map(()=>[]),(q,i,quoted) => {
    const price = quoted ?? 1n;
    const calls = [];
    const send = (data,value) => calls.push({
      source_address:hex(bytes(20)),data:hex(data),value:String(value)
    });
    send([],0n);
    send([],1n);
    send(bytes(q.width),price-1n);
    send(bytes(q.width-1),price);
    send(bytes(q.width+1),price);
    for (let k=0;k<plan[i][q.tag-1];k++) send(bytes(q.width),price+BigInt(k%2));
    send([],0n);
    return calls;
  });
  for (const b of expected.blocks) {
    for (const q of queues) for (const code of b[q.name].results) totals[code]++;
    totals.blocks++;
  }
  const [actual] = lean([doc]);
  assert.deepEqual(actual, expected);
  prove(doc,expected);
}

await history(null, null, [[1,1], [1,1], [2,1], [0,0]]);
await history("0", "0", [[0,0], [17,3], [30,6], [2,1], [0,0], [0,0], [0,0], [0,0]]);
await history("17", "255", [[2,1], [1,2], [20,5]]);
await history("1024", "2048", [[2,1], [0,0], [3,2]]);
await history("2048", "1024", [[2,1], [0,0], [3,2]]);
assert.ok(Object.values(totals).every(n => n > 0));
logResult("Prague EVM and Lean agree on fee histories", totals);

// Use the real deposit event and user inputs from the captured block. Replay
// in fresh queue runtimes with an inhibitor, underpayment, a duplicate, and
// both capacities exceeded. Every output below comes from EVM, EELS or SSZ.
const caller = depositor.toString();
const query = {source_address:caller, data:"0x", value:"0"};
const w = sample.input.withdrawals[0], c = sample.input.consolidations[0];
const randomCall = (width, value) => ({
  source_address:hex(bytes(20)),data:hex(bytes(width)),value
});
const historyInput = {mode:"queues",withdrawalExcess:"17",consolidationExcess:null,blocks:[
  {logs:[],withdrawals:[query,{...w,value:"1"}],consolidations:[query,{...c,value:"1"}]},
  {logs:sample.input.logs,withdrawals:[query,{...w,value:"2"}],
    consolidations:[query,{...c,value:"1"},randomCall(96,"3"),randomCall(96,"1")]},
  {logs:[],withdrawals:[{...w,value:"5"},{...w,value:"5"},
      ...Array.from({length:15},()=>randomCall(56,"8"))],
    consolidations:[randomCall(96,"2"),randomCall(96,"2"),{...query,value:"3"}]}
]};
const ds = JSON.parse(execFileSync("python3", ["tests/eels_bridge.py"], {
  input:JSON.stringify({receipts:historyInput.blocks.map(row=>row.logs)}),encoding:"utf8"
}));
const producer = {mode:"produce",logs:sample.input.logs};
const tails = {};
const report = await observeQueues(historyInput,ds,null,(i,q,events,waiting)=>{
  if (i===1) {
    producer[q.name] = events;
    tails[q.name] = waiting;
  }
});
assert.equal(report.remaining.withdrawals.length,1);
assert.equal(report.remaining.consolidations.length,1);
const entries = report.blocks[1].executionRequests;
assert.deepEqual(entries.slice(0,2),sample.entries.slice(0,2));
const typed = deserialize(entries);
const bindings = [
  {input:{mode:"encode",requests:typed},observed:{valid:true,executionRequests:serialize(typed)}},
  {input:producer,observed:{valid:true,executionRequests:entries,remaining:tails}},
  {input:historyInput,observed:report},
];
assert.deepEqual(bindings[0].observed.executionRequests,entries);
assert.deepEqual(lean(bindings.map(x=>x.input)),bindings.map(x=>x.observed));
if (production) process.stdout.write(JSON.stringify(bindings)+"\n");
else for (const binding of bindings) {
  const base = "examples/evm-"+binding.input.mode;
  for (const [name,value] of [[base,binding.input],[base+".observed",binding]]) {
    assert.equal(readFileSync(name+".json","utf8"),JSON.stringify(value,null,2)+"\n");
  }
}
logResult("Replayed 3 production recordings from EVM logs, live storage, system returns and Lodestar");
if (certify) {
  for (const {input,observed} of bindings) prove(input,observed);
  assert.equal(checked,34);
  logResult("Kernel checked",checked,"production certificates from the independent adapters");
}
