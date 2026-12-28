import Prague.Json
open Lean Prague Prague.Cli

def handle (j : Json) : Except String Json := do
  if let .obj _ := j then return ← typed j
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
