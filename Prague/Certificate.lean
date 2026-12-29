import Prague.Evidence
import Prague.Json

namespace Prague.Cli
open Lean

private def literalList (render : α → String) (xs : List α) : String :=
  "[" ++ String.intercalate ", " (xs.map render) ++ "]"

private def inputHex (raw : ByteArray) : String := Id.run do
  let mut out := ""
  for byte in raw do
    out := (out.push (byte.toNat / 16).digitChar).push (byte.toNat % 16).digitChar
  return out

/-- Generated code contains only fixed syntax and numeric data. Raw UTF-8
is included as a hexadecimal comment for the independent byte verifier. -/
def certificate (raw : ByteArray) (j : Json) : Except String String := do
  let (typedProfile, groups) ← match j with
    | .arr _ => pure (false, j)
    | .obj obj => do
      let mode ← j.getObjValAs? String "mode"
      unless (mode == "electra" || mode == "check") && obj.size == 2 do
        throw "certificate expects an array or exactly mode check/electra and executionRequests"
      pure (true, ← j.getObjVal? "executionRequests")
    | _ => throw "certificate expects execution requests"
  let xs ← (← fromJson? (α := List String) groups).mapM entry
  let (test, facts, proof) := if typedProfile then
      ("Electra.diagnose", "Electra.PayloadEvidence", "Electra.payload_sound")
    else ("scan none 0", "EnvelopeEvidence", "envelope_sound")
  return "import Prague.Evidence\nopen Prague\n" ++
    "set_option maxRecDepth 10000\nset_option maxHeartbeats 4000000\n" ++
    "-- json-utf8-hex " ++ inputHex raw ++ "\n" ++
    "def groups : List Entry := " ++ literalList (literalList (toString ·.toNat)) xs ++ "\n" ++
    s!"theorem accepted : {test} groups = none := by decide +kernel\n" ++
    s!"theorem certified : {facts} groups := {proof} accepted\n" ++
    "#print axioms certified\n"

end Prague.Cli
