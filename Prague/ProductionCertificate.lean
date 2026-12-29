import Prague.Certificate
import Prague.Production

/-!
Render only validated numbers and fixed syntax. Results come from the
submitted observation, or the CLI output when no recording is supplied.
The independent verifier also checks the JSON projections and the report.
-/
namespace Prague.Cli.ProductionCertificate
open Lean Electra

private def node (args : List String) := "⟨" ++ String.intercalate ", " args ++ "⟩"

private def vector (render : α → String) (xs : List α) :=
  "[" ++ String.intercalate ", " (xs.map render) ++ "]"

private def listM (xs : List Json) (render : Json → Except String String) :
    Except String String := do
  return vector id (← xs.mapM render)

private def size (j : Json) (n : Nat) : Except String Unit := do
  unless (← j.getObj?).size == n do throw "unexpected fields for production certificate"

private def fixed (data : Entry) :=
  let value := if data.isEmpty then "0x0" else hex data
  s!"(DepositEvent.be {data.length} {value})"

private def blob (data : Entry) := fixed data ++ ".val"

private def word (x : U64) := node [toString x.val, "by decide +kernel"]

private def deposit (j : Json) : Except String String := do
  size j 5
  let d ← depositOf j
  return node [fixed d.pubkey.val, fixed d.withdrawalCredentials.val, word d.amount,
    fixed d.signature.val, word d.index]

private def withdrawal (j : Json) : Except String String := do
  size j 3
  let w ← withdrawalOf j
  return node [fixed w.sourceAddress.val, fixed w.validatorPubkey.val, word w.amount]

private def consolidation (j : Json) : Except String String := do
  size j 3
  let c ← consolidationOf j
  return node [fixed c.sourceAddress.val, fixed c.sourcePubkey.val, fixed c.targetPubkey.val]

private def payload (j : Json) : Except String String := do
  size j 3
  return node [← listM (← array j "deposits") deposit,
    ← listM (← array j "withdrawals") withdrawal, ← listM (← array j "consolidations") consolidation]

private def event (j : Json) : Except String String := do
  size j 3
  let l ← logOf j
  return node [fixed l.emitter.val, vector (fixed ·.val) l.topics, blob l.data]

private def admitted (j : Json) : Except String String := do
  size j 2
  let sender ← field j "source_address" 20
  let data ← entry (← j.getObjValAs? String "data")
  return node [fixed sender.val, blob data]

private def call (j : Json) : Except String String := do
  size j 3
  let c ← userCall j
  return node [fixed c.sender.val, blob c.data, toString c.value]

private def batch (paid : Bool) (j : Json) : Except String String := do
  size j (if paid then 3 else 4)
  let render := if paid then call else admitted
  return node [← listM (← array j "logs") event, ← listM (← array j "withdrawals") render,
    ← listM (← array j "consolidations") render]

private def opt (j : Json) : Except String String := do
  if j == .null then return "none"
  return "(some " ++ toString (← decimal j) ++ ")"

private def history (j : Json) : Except String String := do
  size j 4
  return node [← opt (← j.getObjVal? "withdrawalExcess"),
    ← opt (← j.getObjVal? "consolidationExcess"), ← listM (← array j "blocks") (batch true)]

private def entries (j : Json) : Except String String := do
  let xs ← (← j.getObjValAs? (List String) "executionRequests").mapM entry
  return vector blob xs

private def status (j : Json) : Except String String := do
  match ← j.getStr? with
  | "revert" => return ".revert"
  | "added" => return ".added"
  | "fee" => return ".fee"
  | _ => throw "unknown reply"

private def summary (j : Json) : Except String String := do
  return node [← opt (← j.getObjVal? "fee"), ← listM (← array j "results") status,
    toString (← j.getObjValAs? Nat "admitted"), toString (← j.getObjValAs? Nat "emitted"),
    toString (← j.getObjValAs? Nat "waiting"), toString (← decimal (← j.getObjVal? "nextExcess"))]

private def frame (j : Json) : Except String String := do
  return node [← entries j, ← summary (← j.getObjVal? "withdrawals"),
    ← summary (← j.getObjVal? "consolidations")]

private def report (paid : Bool) (j : Json) : Except String String := do
  let rest ← j.getObjVal? "remaining"
  let groups ← if paid then listM (← array j "blocks") frame else entries j
  return node [groups, ← listM (← array rest "withdrawals") (if paid then withdrawal else admitted),
    ← listM (← array rest "consolidations") (if paid then consolidation else admitted)]

def isProduction (j : Json) : Bool :=
  match j.getObjValAs? String "mode" with
  | .ok "encode" | .ok "produce" | .ok "queues" => true
  | _ => false

def render (raw : ByteArray) (j observed : Json) (recorded : Option ByteArray) :
    Except String String := do
  let mode ← j.getObjValAs? String "mode"
  let (kind, result, claim, lemma, subject, output) ← match mode with
    | "encode" => do
      size j 2
      pure ("Payload", "List Entry", "Encoded", "encode_sound",
        ← payload (← j.getObjVal? "requests"), ← entries observed)
    | "produce" => do
      pure ("Batch", "Output", "Produced", "produce_sound", ← batch false j, ← report false observed)
    | "queues" => do
      pure ("History", "Report", "Certified", "queues_sound", ← history j, ← report true observed)
    | _ => throw "unsupported production mode"
  let comment := recorded.map (fun xs => "-- observed-utf8-hex " ++ inputHex xs ++ "\n")
  return "import Prague.Production\nopen Prague Prague.Electra Prague.Electra.Production\n" ++
    "set_option maxRecDepth 10000\nset_option maxHeartbeats 4000000\n" ++
    "-- json-utf8-hex " ++ inputHex raw ++ "\n" ++ comment.getD "" ++
    s!"def subject : {kind} := {subject}\n" ++
    s!"def observed : {result} := {output}\n" ++
    s!"theorem accepted : {mode} subject = some observed := by decide +kernel\n" ++
    s!"theorem certified : {claim} subject observed := {lemma} accepted\n" ++
    "#print axioms certified\n"

end Prague.Cli.ProductionCertificate
