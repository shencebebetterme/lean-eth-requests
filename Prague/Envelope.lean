import Prague.Validation

namespace Prague

structure Request where
  kind : UInt8
  data : Entry
  deriving DecidableEq

def encode (r : Request) : Entry := r.kind :: r.data

def decode : Entry → Option Request
  | [] => none
  | k :: data => some ⟨k, data⟩

theorem decode_encode (r : Request) : decode (encode r) = some r := rfl

theorem canonical {e : Entry} {r : Request} (h : decode e = some r) :
    encode r = e := by
  cases e <;> simp [decode] at h
  subst r
  rfl

def kept (xs : List Entry) := xs.filter (fun e => decide (1 < e.length))

/-- Parameterized to separate byte processing from SHA-256. -/
def commitment (hash : Entry → Entry) (xs : List Entry) : Entry :=
  hash ((kept xs).flatMap hash)

theorem commitment_eq (hash : Entry → Entry) (xs : List Entry) (h : check xs = true) :
    commitment hash xs = hash (xs.flatMap hash) := by
  simp only [commitment, kept, filtering_identity xs h]

theorem ordered_producer (xs : List Request)
    (h : xs.Pairwise (fun a b => a.kind < b.kind)) :
    check (kept (xs.map encode)) = true := by
  apply (check_iff _).mpr
  constructor
  · intro e he
    exact of_decide_eq_true (List.mem_filter.mp he).2
  · apply List.Pairwise.filter
    simpa [List.pairwise_map, Function.comp_def, tag, encode] using h

inductive Fault where
  | empty | reversed | duplicate
  deriving DecidableEq, Repr

/-- Reth tests length before ordering, even when both fail on the same entry. -/
def scan (prev : Option UInt8) (i : Nat) : List Entry → Option (Nat × Fault)
  | [] => none
  | x :: xs =>
    if x.length ≤ 1 then some (i, .empty)
    else if prev.any (tag x < ·) then some (i, .reversed)
    else if prev == some (tag x) then some (i, .duplicate)
    else scan (some (tag x)) (i+1) xs

theorem scan_iff (xs : List Entry) (p : Option UInt8) (i : Nat) :
    scan p i xs = none ↔ valid xs ∧ ∀ y ∈ xs, ∀ a ∈ p, a < tag y := by
  induction xs generalizing p i with
  | nil => simp [scan, valid]
  | cons x xs ih =>
    simp only [scan, apply_ite (fun v => v = none), ih, valid,
      List.forall_mem_cons, List.pairwise_cons]
    cases p <;> simp [Option.any] <;> grind [UInt8.lt_trans, UInt8.lt_iff_toNat_lt]

theorem agrees (xs : List Entry) : scan none 0 xs = none ↔ check xs = true := by
  simp [scan_iff, check_iff]

end Prague
