import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {ssz} from "@lodestar/types";
import {ContainerType,ListCompositeType,UintBigintType} from "@chainsafe/ssz";
import * as params from "@lodestar/params";

export const hex = bytes => "0x" + Buffer.from(bytes).toString("hex");
export const raw = str => Buffer.from(str.slice(2), "hex");

export function lean(inputs) {
  const result = execFileSync(".lake/build/bin/requests", [], {
    encoding: "utf8", maxBuffer: 64 << 20,
    input: inputs.map(x => JSON.stringify(x)).join("\n") + "\n"
  }).trim().split("\n").map(x => JSON.parse(x));
  assert.equal(result.length, inputs.length);
  return result;
}

// Reproducible synthetic fields. No real keys or signatures are used.
export function samples(seed) {
  return n => Buffer.from(Array.from({length: n}, () => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return seed >>> 24;
  }));
}

export const types = ssz.electra.ExecutionRequests.fields;
// The stock DepositRequest represents amount as Number. This adapter swaps
// exactly one field for a full-width ChainSafe SSZ uint64 bigint.
const deposit = ssz.electra.DepositRequest;
const exactDeposit = new ContainerType({...deposit.fields,amount:new UintBigintType(8)},deposit.opts);
const wide = {...types,deposits:new ListCompositeType(exactDeposit,types.deposits.limit)};
assert.equal(exactDeposit.fixedSize,deposit.fixedSize);
const tags = {
  deposits: params.DEPOSIT_REQUEST_TYPE, withdrawals: params.WITHDRAWAL_REQUEST_TYPE,
  consolidations: params.CONSOLIDATION_REQUEST_TYPE,
};
assert.deepEqual(Object.keys(types), Object.keys(tags));
assert.deepEqual(Object.values(tags), [0, 1, 2]);
assert.deepEqual(Object.values(types).map(t => t.limit), [8192, 16, 2]);
assert.deepEqual(Object.values(types).map(t => t.elementType.fixedSize), [192, 76, 116]);

// Each Engine API entry contains one typed SSZ list. The outer container has no wire offsets.
export function serialize(payload, bigDeposits=false) {
  return Object.entries(bigDeposits ? wide : types).flatMap(([name, codec]) => {
    const records = payload[name];
    assert.ok(records.length <= codec.limit);
    if (!records.length) return [];
    const body = codec.serialize(codec.fromJson(records));
    return [hex(Buffer.concat([Buffer.of(tags[name]), body]))];
  });
}

export function deserialize(entries, bigDeposits=false) {
  const result = {deposits: [], withdrawals: [], consolidations: []};
  for (const entry of entries) {
    const bytes = raw(entry);
    const name = Object.keys(tags).find(key => tags[key] === bytes[0]);
    const codec = (bigDeposits ? wide : types)[name];
    result[name] = codec.toJson(codec.deserialize(bytes.subarray(1)));
    // Lodestar emits checksummed addresses. Normalize only this JSON rendering.
    for (const row of result[name]) {
      if ("source_address" in row) row.source_address = row.source_address.toLowerCase();
    }
  }
  return result;
}
