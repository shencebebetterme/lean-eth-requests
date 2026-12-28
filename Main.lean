import Prague
import Lean.Data.Json

open Lean Prague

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

def handle (j : Json) : Except String Json := do
  if j == .null then
    return Json.mkObj [("valid", .bool false), ("code", toJson (-32602 : Int)),
      ("reason", toJson "NullExecutionRequests")]
  let raw ← fromJson? (α := List String) j
  let xs ← raw.mapM entry
  let fields := [("valid", toJson (check xs)), ("commitmentEntries", toJson
    ((raw.zip xs).filterMap (fun (s, x) => if x.length > 1 then some s else none)))]
  match scan none 0 xs with
  | none => return Json.mkObj fields
  | some (i, e) =>
    return Json.mkObj (fields ++ [("code", toJson (-32602 : Int)),
      ("index", toJson i), ("reason", toJson (reason e))])


def emit (input : String) : IO UInt32 := do
  match Json.parse input >>= handle with
  | .ok output =>
    IO.println output.compress
    return 0
  | .error msg =>
    IO.println (Json.mkObj [("error", toJson msg)]).compress
    return 2

def main (args : List String) : IO UInt32 := do
  match args with
  | [file] => emit (← IO.FS.readFile file)
  | [] =>
    let stdin ← IO.getStdin
    let mut status := 0
    repeat
      let line ← stdin.getLine
      if line.isEmpty then break
      status := max status (← emit line)
    return status
  | _ =>
    IO.eprintln "Usage: requests [file.json] (default: JSON lines on stdin)"
    return 2
