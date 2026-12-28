import assert from "node:assert/strict";
import {hex, lean, samples, serialize, deserialize} from "./helpers.mjs";

const bytes = samples(75406110);
const uint = () => bytes(8).readBigUInt64LE();
const max = (1n << 64n) - 1n;
const safe = BigInt(Number.MAX_SAFE_INTEGER);
const edges = [0n, 1n, 255n, 256n, 2n**32n, safe, safe+1n, max];
const u64 = i => String(edges[i] ?? uint());
let index = 0;
const deposit = () => ({
  pubkey: hex(bytes(48)), withdrawal_credentials: hex(bytes(32)),
  // Lodestar models DepositRequest.amount as Number.
  amount: String((edges[index] ?? uint()) & safe),
  signature: hex(bytes(96)), index: u64(index++)
});
const withdrawal = i => ({
  source_address: hex(bytes(20)), validator_pubkey: hex(bytes(48)), amount: u64(i)
});
const consolidation = () => ({
  source_address: hex(bytes(20)), source_pubkey: hex(bytes(48)), target_pubkey: hex(bytes(48))
});
const payloads = [];
for (const d of [0,1,2,3,8,17]) {
  for (let w = 0; w <= 16; w++) {
    for (let c = 0; c <= 2; c++) {
      payloads.push({
        deposits: Array.from({length:d}, deposit),
        withdrawals: Array.from({length:w}, (_,i) => withdrawal(i)),
        consolidations: Array.from({length:c}, consolidation)
      });
    }
  }
}
payloads.push({deposits:Array.from({length:8192}, deposit),
  withdrawals:Array.from({length:16}, (_,i) => withdrawal(i)),
  consolidations:[consolidation(), consolidation()]});
const groups = payloads.map(serialize);
const encoded = lean(payloads.map(requests => ({mode:"encode", requests})));
const decoded = lean(groups.map(executionRequests => ({mode:"electra", executionRequests})));
let records = 0;
for (const [i, requests] of payloads.entries()) {
  assert.deepEqual(encoded[i], {valid:true, executionRequests:groups[i]}, "encode " + i);
  assert.deepEqual(deserialize(encoded[i].executionRequests), requests, "SSZ decode " + i);
  assert.deepEqual(decoded[i], {valid:true, requests}, "Lean decode " + i);
  records += Object.values(requests).reduce((n, items) => n + items.length, 0);
}
console.log(`Lodestar and Lean agree both ways on ${payloads.length} payloads, ${records} records`);

// Cross-check the adapted codec against every original payload, then make
// the high bits of the deposit amount observable at each uint64 boundary.
for (const [i,payload] of payloads.entries()) {
  assert.deepEqual(serialize(payload,true),groups[i]);
  assert.deepEqual(deserialize(groups[i],true),payload);
}
const amounts = new Set(edges);
for (let i=0n; i<64n; i++) {
  for (const delta of [-1n,0n,1n]) amounts.add((1n << i)+delta);
}
for (let i=0;i<512;i++) amounts.add(uint());
const all = {deposits:[...amounts].map(amount=>({...deposit(),amount:String(amount)})),
  withdrawals:[],consolidations:[]};
const wire = serialize(all,true);
const [bigEncoded,bigDecoded] = lean([{mode:"encode",requests:all},{mode:"electra",executionRequests:wire}]);
assert.deepEqual(bigEncoded,{valid:true,executionRequests:wire});
assert.deepEqual(bigDecoded,{valid:true,requests:all});
assert.deepEqual(deserialize(wire,true),all);
console.log(`ChainSafe bigint deposit adapter agrees with stock codecs on ${groups.length} blocks and Lean on ${amounts.size} distinct amounts`);
