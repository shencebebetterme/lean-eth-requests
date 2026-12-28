import Prague
open Prague

example : check [[0,1], [1,1], [255,0]] = true := by decide
example : scan none 0 [[0,0], [0,1]] = some (1, .duplicate) := by decide
example : scan none 0 [[1,2], [0]] = some (1, .empty) := by decide
example : kept [[0,0], [1], [2,0]] = [[0,0], [2,0]] := by decide
example : decode [] = none := by decide

open Prague.Electra
example : validate [] = true := by decide
example : check [[3,0]] = true ∧ validate [[3,0]] = false := by decide
example : validate [[0,1]] = false := by decide
example : le 8 0x0102030405060708 = [8,7,6,5,4,3,2,1] := by decide
example : readLE [255,255,255,255,255,255,255,255] = 2^64 - 1 := by decide
example : dequeue consolidationCap [1,2,3] = ([1,2],[3]) := by decide
example (p : Payload) (h : p.Fits) : decodePayload p.wire = some p :=
  (decodePayload_iff ..).mpr ⟨h, rfl⟩

example : Fee.Finished 0 1 := ⟨1,by decide,by decide⟩
example : Fee.Finished 17 2 := ⟨4,by decide,by decide⟩
example : Queue.update 2 0 16 = 14 := by decide
example : Queue.update 1 0 2 = 1 := by decide

-- An earlier malformed SSZ group cannot mask a later envelope failure.
example : diagnose [[0,1], [0,2]] = some (.rpc 1 .duplicate) := by decide
example : diagnose [[1,1], [0]] = some (.rpc 1 .empty) := by decide
example : diagnose [[0,1], [1,2]] = some (.group 0) := by decide
example : diagnose [] = none := by decide
