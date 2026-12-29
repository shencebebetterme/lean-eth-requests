import Prague.Certificate
import Prague.Input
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


def malformed (why : String) : IO UInt32 := do
  IO.println (Json.mkObj [("error", toJson why)]).compress
  return 2

def emit (raw : ByteArray) (strict : Bool) (dest : Option String := none) : IO UInt32 := do
  let some input := String.fromUTF8? raw | return ← malformed "expected UTF-8"
  let parsed := do
    let j ← Prague.Input.parse input
    let output ← handle j
    let valid ← output.getObjValAs? Bool "valid"
    let source ← if valid && dest.isSome then some <$> certificate raw j else pure none
    return (output, valid, source)
  match parsed with
  | .ok (output, valid, source) =>
    if let (some path, some contents) := (dest, source) then
      IO.FS.withFile path .writeNew fun h => h.putStr contents
    IO.println output.compress
    return if strict && !valid then 1 else 0
  | .error msg => malformed msg

def documentBytes : IO ByteArray := do
  let stdin ← IO.getStdin
  let mut raw := ByteArray.empty
  repeat
    let chunk ← stdin.read 65536
    if chunk.isEmpty then break
    raw := raw ++ chunk
  return raw

def main (args : List String) : IO UInt32 := do
  try
    let (strict, rest) := match args with
      | "--strict" :: tail => (true, tail)
      | _ => (false, args)
    match rest with
    | ["--certificate", path, file] =>
      if ← System.FilePath.pathExists path then return ← malformed "certificate path already exists"
      emit (← IO.FS.readBinFile file) true (some path)
    | ["-"] => emit (← documentBytes) strict
    | [file] => emit (← IO.FS.readBinFile file) strict
    | [] =>
      let stdin ← IO.getStdin
      let mut status := 0
      repeat
        let line ← stdin.getLine
        if line.isEmpty then break
        status := max status (← emit line.toUTF8 strict)
      return status
    | _ => malformed "usage: requests [--strict] [FILE.json|-] or requests --certificate NEW.lean FILE.json"
  catch e => malformed e.toString
