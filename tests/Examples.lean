import Prague
open Prague

example : check [[0,1], [1,1], [255,0]] = true := by decide
example : scan none 0 [[0,0], [0,1]] = some (1, .duplicate) := by decide
example : scan none 0 [[1,2], [0]] = some (1, .empty) := by decide
example : kept [[0,0], [1], [2,0]] = [[0,0], [2,0]] := by decide
example : decode [] = none := by decide
