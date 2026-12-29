import Prague.ProductionCertificate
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

/-- Locate the first differing field in a parsed, depth-bounded recording. -/
private partial def difference (path : String) (expected seen : Json) : String := Id.run do
  match expected, seen with
  | .obj fields, .obj actual =>
    for (name, value) in fields do
      let key := path ++ "." ++ name
      let some found := actual.get? name | return key
      if value != found then return difference key value found
    return path ++ ".fields"
  | .arr xs, .arr ys =>
    for x in xs, y in ys, i in [:xs.size] do
      if x != y then return difference s!"{path}[{i}]" x y
    return path ++ ".length"
  | _, _ => return path

def emit (raw : ByteArray) (strict : Bool) (dest : Option String := none)
    (recorded : Option ByteArray := none) : IO UInt32 := do
  let some input := String.fromUTF8? raw | return ← malformed "expected UTF-8"
  let parsed := do
    let j ← Prague.Input.parse input
    let output ← handle j
    let valid ← output.getObjValAs? Bool "valid"
    let (mismatch, observed) ← match recorded with
      | none => pure (none,output)
      | some bytes => do
        unless ProductionCertificate.isProduction j do
          throw "observations require encode, produce or queues"
        let some text := String.fromUTF8? bytes | throw "expected UTF-8 observation"
        let record ← Prague.Input.parse text
        unless (← record.getObj?).size == 2 do throw "expected input and observed"
        let original ← record.getObjVal? "input"
        let result ← record.getObjVal? "observed"
        let atField := if original != j then some (difference "input" j original)
          else if result != output then some (difference "observed" output result)
          else none
        pure (atField, result)
    let source ← if mismatch.isNone && valid && dest.isSome then
        if ProductionCertificate.isProduction j then
          some <$> ProductionCertificate.render raw j observed recorded
        else some <$> certificate raw j
      else pure none
    return (output, valid, source, mismatch)
  match parsed with
  | .ok (output, valid, source, mismatch) =>
    if let some field := mismatch then
      IO.println (rejected "ObservationMismatch" [("at", toJson field)]).compress
      IO.eprintln "observation_mismatch"
      return 1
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
    | ["--certificate", path, file, "--observed", capture] =>
      if ← System.FilePath.pathExists path then return ← malformed "certificate path already exists"
      emit (← IO.FS.readBinFile file) true (some path) (some (← IO.FS.readBinFile capture))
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
    | _ => malformed "usage: requests [--strict] [FILE.json|-] or requests --certificate NEW.lean FILE.json [--observed CAPTURE.json]"
  catch e => malformed e.toString
