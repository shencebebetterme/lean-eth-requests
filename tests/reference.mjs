// Independent reference for the CLI projections. All values have already
// passed Lean's JSON syntax and scalar-width checks at the command boundary.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {raw, serialize, deserialize, types} from "./helpers.mjs";
import {observeQueues,queues,record} from "./evm_driver.mjs";

const safe = BigInt(Number.MAX_SAFE_INTEGER);
const eels = data => python("eels_bridge",data);
const bad = (reason,more={}) => ({valid:false,reason,...more});
const wideRecords = records => records.some(r=>BigInt(r.amount)>safe);

function python(name,data) {
  const output = execFileSync("python3",["tests/"+name+".py","--stdin"],{
    encoding:"utf8",input:JSON.stringify(data),maxBuffer:64<<20
  });
  return JSON.parse(output);
}

function badGroup(entry) {
  const b = raw(entry), codec = Object.values(types)[b[0]];
  if (!codec) return true;
  const n = (b.length-1)/codec.elementType.fixedSize;
  return !Number.isInteger(n) || n < 1 || n > codec.limit;
}

function wideAmount(entries) {
  if (!entries[0]?.startsWith("0x00")) return false;
  const b = raw(entries[0]);
  for (let off=1; off<b.length; off+=types.deposits.elementType.fixedSize) {
    if (b.readBigUInt64LE(off+48+32)>safe) return true;
  }
  return false;
}

function inspect(entries,mode) {
  if (entries === null) return bad("NullExecutionRequests",{code:-32602});
  const [envelope] = python("reth_diff",[entries]);
  if (mode === "array")
    return {...envelope,commitmentEntries:entries.filter(x=>raw(x).length>1)};
  if (!envelope.valid) return envelope;
  const index = entries.findIndex(badGroup);
  if (index !== -1) return bad("InvalidElectraGroup",{index});
  if (mode === "check") return {valid:true};
  return {valid:true,requests:deserialize(entries,wideAmount(entries))};
}

function encode(requests) {
  if (Object.entries(types).some(([key,t])=>requests[key].length>t.limit))
    return bad("TooManyRequests");
  return {valid:true,executionRequests:serialize(requests,wideRecords(requests.deposits))};
}

function produce(doc) {
  const [deposits] = eels({receipts:[doc.logs]});
  if (!deposits) return bad("InvalidDepositEvent");
  const requests = {deposits:[]}, remaining = {};
  for (const q of queues) {
    const batch = doc[q.name];
    if (batch.some(x=>raw(x.data).length !== q.width))
      return bad(q.tag === 1 ? "InvalidWithdrawalCalldata" : "InvalidConsolidationCalldata");
    requests[q.name] = batch.slice(0,q.cap).map(record(q));
    remaining[q.name] = batch.slice(q.cap);
  }
  if (deposits.some(badGroup)) return bad("TooManyRequests");
  return {valid:true,executionRequests:[...deposits,...serialize(requests)],remaining};
}

async function simulate(doc) {
  const ds = eels({receipts:doc.blocks.map(b=>b.logs)});
  for (const [index,entries] of ds.entries()) {
    if (!entries) return bad("InvalidDepositEvent",{index});
    if (entries.some(badGroup)) return bad("TooManyRequests",{index});
  }
  return observeQueues(doc,ds);
}

export async function reference(doc) {
  const mode = doc === null || Array.isArray(doc) ? "array" : doc.mode;
  let observed;
  switch (mode) {
  case "array": observed = inspect(doc,mode); break;
  case "check": case "electra": observed = inspect(doc.executionRequests,mode); break;
  case "encode": observed = encode(doc.requests); break;
  case "produce": observed = produce(doc); break;
  case "queues": observed = await simulate(doc); break;
  default: throw Error("unknown input mode");
  }
  if (!observed.valid) return {mode,observed,commitments:null,codecs:[]};

  const groups = mode === "queues" ? observed.blocks.map(b=>b.executionRequests)
    : [mode === "array" ? doc : ["check","electra"].includes(mode) ? doc.executionRequests : observed.executionRequests];
  const codecs = [];
  if (mode !== "array") {
    for (const entries of groups) {
      const bigint = wideAmount(entries);
      const payload = deserialize(entries,bigint);
      assert.deepEqual(serialize(payload,bigint),entries.map(x=>x.toLowerCase()));
      codecs.push(bigint ? "chainsafe-deposit-bigint" : "lodestar");
    }
  }
  return {mode,observed,commitments:eels({groups}),codecs};
}
