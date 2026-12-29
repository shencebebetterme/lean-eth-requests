// Shared in-memory Prague contract fixtures. All EVM operations are local.
import assert from "node:assert/strict";
import {execFileSync} from "node:child_process";
import {Common, Mainnet} from "@ethereumjs/common";
import {createEVM} from "@ethereumjs/evm";
import {Account, createAddressFromString as address, unpadBytes} from "@ethereumjs/util";
import {hex,raw,deserialize} from "./helpers.mjs";

export const system = address("0xfffffffffffffffffffffffffffffffffffffffe");
export const depositor = address("0x" + "12".repeat(20));
export const deposit = address("0x00000000219ab540356cbb839cbe05303d7705fa");
export const queues = [
  {name:"withdrawals", tag:1, width:56, cap:16,
   to:address("0x00000961Ef480Eb55e80D19ad83579A64c007002")},
  {name:"consolidations", tag:2, width:96, cap:2,
   to:address("0x0000BBdDc7CE488642fb579F8B00f3a590007251")}
];

export async function boot() {
  const bytecode = JSON.parse(execFileSync("python3", ["tests/upstream.py"], {encoding:"utf8"}));
  const vm = await createEVM({common:new Common({chain:Mainnet, hardfork:"prague"})});
  for (const [to, file] of [[deposit,"deposit_contract.bin"],
    [queues[0].to,"withdrawal_request.bin"], [queues[1].to,"consolidation_request.bin"]]) {
    await vm.stateManager.putAccount(to, new Account());
    await vm.stateManager.putCode(to, new Uint8Array(Buffer.from(bytecode[file], "hex")));
  }
  return vm;
}

// runCall models a message. A new top-level transaction needs a fresh
// original-storage cache and journal while retaining committed balances/slots.
export async function transaction(vm, options) {
  try {
    return await vm.runCall(options);
  } finally {
    vm.stateManager.originalStorageCache.clear();
    await vm.journal.cleanup();
  }
}

export const word = n => Buffer.from(n.toString(16).padStart(64, "0"), "hex");

export function record(q) {
  return ({source_address, data}) => {
    source_address = source_address.toLowerCase();
    data = data.toLowerCase();
    return q.tag === 1
      ? {source_address,validator_pubkey:data.slice(0,98),amount:String(raw(data).readBigUInt64BE(48))}
      : {source_address,source_pubkey:data.slice(0,98),target_pubkey:"0x"+data.slice(98)};
  };
}

// The initialization transaction writes EXCESS_INHIBITOR. An arbitrary live
// pre-state can instead be sampled directly by setting slot 0 in an empty VM.
const inhibitor = (1n << 256n) - 1n;

async function slotValue(vm, q, slot) {
  const value = await vm.stateManager.getStorage(q.to,word(slot));
  return value.length ? BigInt(hex(value)) : 0n;
}

// Read the ordered live slots, including zero-padded words and the original
// big-endian uint64. The two bytecodes use strides of 3 and 4 respectively.
export async function stored(vm, q) {
  const read = slot => slotValue(vm,q,slot);
  const head = await read(2), tail = await read(3);
  const stride = q.tag === 1 ? 3n : 4n;
  const calls = [];
  for (let i = head; i < tail; i++) {
    const base = 4n + i * stride;
    const src = word(await read(base));
    const chunks = [];
    for (let k=1n; k<stride; k++) chunks.push(word(await read(base+k)));
    const data = Buffer.concat(chunks);
    assert.ok(src.subarray(0,12).every(x => x === 0));
    assert.ok(data.subarray(q.width).every(x => x === 0));
    calls.push({source_address:hex(src.subarray(12)),data:hex(data.subarray(0,q.width))});
  }
  return calls;
}

export async function observeQueues(doc, deposits, generate, onQueue) {
  const vm = await boot();
  const expected = {valid:true,blocks:[],remaining:{withdrawals:[],consolidations:[]}};
  const pending = {withdrawals:[],consolidations:[]};
  for (const q of queues) {
    const e = q.tag === 1 ? doc.withdrawalExcess : doc.consolidationExcess;
    await vm.stateManager.putStorage(q.to, word(0), unpadBytes(word(e === null ? inhibitor : BigInt(e))));
  }
  for (const [index,row] of doc.blocks.entries()) {
    const result = {executionRequests:[...deposits[index]]};
    for (const q of queues) {
      const buffer = pending[q.name];
      const results = [];
      const events = [];
      const read = slot => slotValue(vm,q,slot);
      const invoke = async (caller, data, value) => (await transaction(vm,{
        to:q.to, caller, data:new Uint8Array(data), value, gasLimit:30_000_000n, skipBalance:true
      })).execResult;
      // Read the current price even if this block contains no explicit query.
      const view = await invoke(depositor, [], 0n);
      if (view.exceptionError) assert.equal(view.exceptionError.error,"revert");
      else assert.equal(view.returnValue.length,32);
      const quoted = view.exceptionError ? null : BigInt(hex(view.returnValue));
      if (generate) row[q.name] = generate(q,index,quoted);
      const before = buffer.length;
      for (const input of row[q.name]) {
        const r = await invoke(address(input.source_address),raw(input.data),BigInt(input.value));
        if (r.exceptionError) {
          assert.equal(r.exceptionError.error,"revert");
          assert.equal(r.returnValue.length,0);
          assert.equal(r.logs?.length ?? 0,0);
          results.push("revert");
        } else if (r.returnValue.length) {
          assert.equal(r.returnValue.length,32);
          assert.equal(BigInt(hex(r.returnValue)),quoted);
          assert.equal(r.logs?.length ?? 0,0);
          results.push("fee");
        } else {
          assert.equal(r.logs.length,1);
          const [emitter,topics,data] = r.logs[0];
          assert.equal(hex(emitter),q.to.toString());
          assert.deepEqual(topics,[]);
          assert.equal(hex(data),input.source_address.toLowerCase()+input.data.slice(2).toLowerCase());
          events.push({source_address:hex(data.subarray(0,20)),data:hex(data.subarray(20))});
          results.push("added");
          buffer.push(input);
        }
      }
      const admitted = Number(await read(1));
      assert.equal(admitted,buffer.length-before);
      assert.equal(admitted,events.length);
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
      const waiting = await stored(vm,q);
      expected.remaining[q.name] = waiting.map(record(q));
      assert.deepEqual(expected.remaining[q.name],buffer.map(record(q)));
      if (onQueue) onQueue(index,q,events,waiting);
      result[q.name] = {
        fee:quoted === null ? null : String(quoted), results, admitted,
        emitted:body.length / (q.width+20), waiting:waiting.length, nextExcess:String(await read(0))
      };
    }
    expected.blocks.push(result);
  }
  return expected;
}
