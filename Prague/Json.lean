import Prague.Producer
import Lean.Data.Json

namespace Prague.Cli
open Lean Electra

def nibble (c : Char) : Except String Nat := do
  if c.isDigit then return c.toNat - 48
  if 'a' ≤ c.toLower && c.toLower ≤ 'f' then return c.toLower.toNat - 87
  throw "expected hexadecimal digit"

def entry (s : String) : Except String Entry := do
  unless s.startsWith "0x" && s.length % 2 == 0 do throw "expected 0x-prefixed byte pairs"
  let mut out := []
  let mut hi := none
  for c in s.drop 2 do
    let d ← nibble c
    match hi with
    | none => hi := some d
    | some n =>
      out := (n * 16 + d).toUInt8 :: out
      hi := none
  return out.reverse

def reason : Fault → String
  | .empty => "EmptyExecutionRequest"
  | .reversed => "OutOfOrderExecutionRequest"
  | .duplicate => "DuplicatedExecutionRequestType"

def hex (xs : Entry) : String :=
  let digit := fun n => Char.ofNat (if n < 10 then 48 + n else 87 + n)
  xs.foldl (fun s b => (s.push (digit (b.toNat / 16))).push (digit (b.toNat % 16))) "0x"

def hexField {n : Nat} (bs : Bytes n) := toJson (hex bs.val)

def depositJson (d : Deposit) := Json.mkObj [
  ("pubkey", hexField d.pubkey), ("withdrawal_credentials", hexField d.withdrawalCredentials),
  ("amount", toJson (toString d.amount.val)), ("signature", hexField d.signature),
  ("index", toJson (toString d.index.val))]

def withdrawalJson (w : Withdrawal) := Json.mkObj [
  ("source_address", hexField w.sourceAddress), ("validator_pubkey", hexField w.validatorPubkey),
  ("amount", toJson (toString w.amount.val))]

def consolidationJson (c : Consolidation) := Json.mkObj [
  ("source_address", hexField c.sourceAddress), ("source_pubkey", hexField c.sourcePubkey),
  ("target_pubkey", hexField c.targetPubkey)]

def payloadJson (p : Payload) := Json.mkObj [
  ("deposits", toJson (p.deposits.map depositJson)),
  ("withdrawals", toJson (p.withdrawals.map withdrawalJson)),
  ("consolidations", toJson (p.consolidations.map consolidationJson))]

def bytes (s : String) (n : Nat) : Except String (Bytes n) := do
  let some bs := fixed? n (← entry s) | throw s!"expected exactly {n} bytes"
  return bs

def field (j : Json) (key : String) (n : Nat) : Except String (Bytes n) := do
  bytes (← j.getObjValAs? String key) n

def u64 (j : Json) (key : String) : Except String U64 := do
  let s ← j.getObjValAs? String key
  if s.length ≤ 20 then
    if let some n := s.toNat? then
      if h : n < 256^8 then
        if toString n == s then return ⟨n,h⟩
  throw s!"{key} must be a canonical decimal uint64 string"

def depositOf (j : Json) : Except String Deposit := do
  return ⟨← field j "pubkey" 48, ← field j "withdrawal_credentials" 32, ← u64 j "amount",
    ← field j "signature" 96, ← u64 j "index"⟩

def withdrawalOf (j : Json) : Except String Withdrawal := do
  return ⟨← field j "source_address" 20, ← field j "validator_pubkey" 48, ← u64 j "amount"⟩

def consolidationOf (j : Json) : Except String Consolidation := do
  return ⟨← field j "source_address" 20, ← field j "source_pubkey" 48, ← field j "target_pubkey" 48⟩

def array (j : Json) (key : String) := j.getObjValAs? (List Json) key

def payloadOf (j : Json) : Except String Payload := do
  return ⟨← (← array j "deposits").mapM depositOf,
          ← (← array j "withdrawals").mapM withdrawalOf,
          ← (← array j "consolidations").mapM consolidationOf⟩

def logOf (j : Json) : Except String DepositEvent.Log := do
  return ⟨← field j "address" 20,
    ← (← j.getObjValAs? (List String) "topics").mapM (bytes · 32),
    ← entry (← j.getObjValAs? String "data")⟩

def queueOf {α : Type} (parseCall : Bytes 20 → Entry → Option α) (j : Json) :
    Except String (Option α) := do
  return parseCall (← field j "source_address" 20) (← entry (← j.getObjValAs? String "data"))

def ok (fields : List (String × Json)) := Json.mkObj (("valid", .bool true) :: fields)

def rejected (why : String) (extra : List (String × Json) := []) :=
  Json.mkObj (("valid", .bool false) :: ("reason", toJson why) :: extra)

def encodeJson (p : Payload) (extra : List (String × Json) := []) :=
  if p.Fits then ok (("executionRequests", toJson (p.wire.map hex)) :: extra)
  else rejected "TooManyRequests"

def produce (j : Json) : Except String Json := do
  let logs ← (← array j "logs").mapM logOf
  let ws ← array j "withdrawals"
  let cs ← array j "consolidations"
  let some deposits := DepositEvent.collect logs | return rejected "InvalidDepositEvent"
  let some withdrawals := (← ws.mapM (queueOf fromWithdrawal)).mapM id
    | return rejected "InvalidWithdrawalCalldata"
  let some consolidations := (← cs.mapM (queueOf fromConsolidation)).mapM id
    | return rejected "InvalidConsolidationCalldata"
  let remaining := Json.mkObj [("withdrawals", toJson (dequeue withdrawalCap ws).2),
    ("consolidations", toJson (dequeue consolidationCap cs).2)]
  return encodeJson (blockPayload deposits withdrawals consolidations) [("remaining", remaining)]

def inspect (j : Json) (decodeRecords : Bool) : Except String Json := do
  if j == .null then return rejected "NullExecutionRequests" [("code", toJson (-32602 : Int))]
  let xs ← (← fromJson? (α := List String) j).mapM entry
  if let some (i, e) := scan none 0 xs then
    return rejected (reason e) [("code", toJson (-32602 : Int)), ("index", toJson i)]
  if !validate xs then
    let i := xs.findIdx (fun e => !recordShape e)
    return rejected "InvalidElectraGroup" [("index", toJson i)]
  if !decodeRecords then return ok []
  let some p := decodePayload xs | throw "internal validator/decoder disagreement"
  return ok [("requests", payloadJson p)]

def typed (j : Json) : Except String Json := do
  match ← j.getObjValAs? String "mode" with
  | "check" => inspect (← j.getObjVal? "executionRequests") false
  | "electra" => inspect (← j.getObjVal? "executionRequests") true
  | "encode" => return encodeJson (← payloadOf (← j.getObjVal? "requests"))
  | "produce" => produce j
  | _ => throw "expected check, electra, encode or produce"

end Prague.Cli
