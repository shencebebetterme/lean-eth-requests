import Std

namespace Prague

/- Ethereum Engine API, Prague, engine_newPayloadV4, executionRequests.
   Input is already decoded as a list of byte strings. This excludes null.
   https://github.com/ethereum/execution-apis/blob/main/src/engine/prague.md -/
abbrev Entry := List UInt8
def tag (e : Entry) : UInt8 := e.headD 0

/-- Global condition. The tag is followed by data and all earlier tags
    are strictly smaller than all later ones. -/
def valid (xs : List Entry) : Prop :=
  (∀ e ∈ xs, 2 ≤ e.length) ∧ xs.Pairwise (fun a b => tag a < tag b)

/-- Check the length of each entry and compare only adjacent tags. -/
def check : List Entry → Bool
  | [] => true
  | [a] => decide (2 ≤ a.length)
  | a :: b :: xs => decide (2 ≤ a.length) && decide (tag a < tag b) && check (b :: xs)

theorem check_iff (xs : List Entry) : check xs = true ↔ valid xs := by
  induction xs with
  | nil => simp [check, valid]
  | cons a xs ih =>
    cases xs with
    | nil => simp [check, valid]
    | cons b tail =>
      simp only [check, Bool.and_eq_true, decide_eq_true_eq] at ih ⊢
      unfold valid at ih ⊢
      simp only [List.forall_mem_cons, List.pairwise_cons] at ih ⊢
      grind [UInt8.lt_trans]

/-- EIP-7685 skips entries with empty data when constructing the commitment.
    On API-valid lists this filtering step is the identity.
    https://eips.ethereum.org/EIPS/eip-7685 -/
theorem filtering_identity (xs : List Entry) (h : check xs = true) :
    xs.filter (fun e => decide (1 < e.length)) = xs := by
  apply List.filter_eq_self.mpr
  intro e he
  exact decide_eq_true ((check_iff xs).mp h |>.1 e he)

example : check [] = true ∧ check [[0]] = false := by decide

end Prague
