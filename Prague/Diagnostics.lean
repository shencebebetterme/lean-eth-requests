import Prague.Electra

namespace Prague

/-- Describe a local error without running the scanner. A length error
    takes priority over either tag comparison at the same position. -/
def Fault.applies (p : Option UInt8) (x : Entry) : Fault → Prop
  | .empty => x.length ≤ 1
  | .reversed => 2 ≤ x.length ∧ ∃ a, p = some a ∧ tag x < a
  | .duplicate => 2 ≤ x.length ∧ p = some (tag x)

theorem scan_bounds {p : Option UInt8} {i j : Nat} {xs : List Entry} {f : Fault}
    (h : scan p i xs = some (j,f)) : i ≤ j ∧ j < i+xs.length := by
  induction xs generalizing p i with
  | nil => contradiction
  | cons x xs ih =>
    rw [scan] at h
    simp only [List.length_cons]
    split at h
    · cases h; omega
    split at h
    · cases h; omega
    split at h
    · cases h; omega
    · have := ih h; omega

theorem scan_head (p : Option UInt8) (i : Nat) (x : Entry) (xs : List Entry) (f : Fault) :
    scan p i (x :: xs) = some (i,f) ↔ Fault.applies p x f := by
  have later : scan (some (tag x)) (i+1) xs ≠ some (i,f) := by
    intro h
    have := scan_bounds h
    omega
  rw [scan]
  cases p <;> cases f <;>
    simp [Option.any, Fault.applies] <;> grind [UInt8.lt_iff_toNat_lt]

theorem scan_append (p : Option UInt8) (i : Nat) (xs ys : List Entry) :
    scan p i (xs ++ ys) = (scan p i xs).or
      (scan ((xs.getLast?.map tag).or p) (i+xs.length) ys) := by
  induction xs generalizing p i with
  | nil => simp [scan]
  | cons x xs ih =>
    rw [List.cons_append, scan, scan]
    split
    · rfl
    split
    · rfl
    split
    · rfl
    · rw [ih]
      simp only [List.getLast?_cons, List.length_cons]
      rw [show i+1+xs.length = i+xs.length.succ by omega]
      cases xs.getLast? <;> rfl

/-- The returned index points to an offending entry and every earlier
    prefix is well-formed. Conversely such a witness forces that result. -/
theorem first_fault (xs : List Entry) (i : Nat) (f : Fault) :
    scan none 0 xs = some (i,f) ↔
    ∃ (before : List Entry) (x : Entry) (after : List Entry),
      xs = before ++ x::after ∧ before.length = i ∧ valid before ∧
      Fault.applies (before.getLast?.map tag) x f := by
  constructor
  · intro h
    have hi : i < xs.length := by have := scan_bounds h; omega
    let before := xs.take i
    have hlen : before.length = i := List.length_take_of_le (Nat.le_of_lt hi)
    have he : xs = before ++ xs[i]::xs.drop (i+1) := by
      rw [← List.drop_eq_getElem_cons hi]; exact (List.take_append_drop ..).symm
    refine ⟨before, xs[i], xs.drop (i+1), he, hlen, ?_⟩
    have hh := (congrArg (scan none 0) he.symm).trans h
    rw [scan_append] at hh
    cases hk : scan none 0 before with
    | none =>
      simp [hk,hlen] at hh
      rw [List.drop_eq_getElem_cons hi, scan_head] at hh
      exact ⟨(check_iff _).mp ((agrees _).mp hk), hh⟩
    | some error =>
      obtain ⟨j,g⟩ := error
      have := scan_bounds hk
      simp [hk] at hh
      omega
  · rintro ⟨before,x,after,rfl,rfl,hv,hf⟩
    have hnone := (agrees _).mpr ((check_iff _).mpr hv)
    simpa [scan_append, hnone, scan_head] using hf

namespace Electra

inductive Problem where
  | rpc (index : Nat) (cause : Fault)
  | group (index : Nat)
  deriving DecidableEq, Repr

/-- RPC errors take precedence over all fork-specific decoding errors,
    even when the first undecodable group occurs at a lower index. -/
def diagnose (xs : List Entry) : Option Problem :=
  match scan none 0 xs with
  | some (i,f) => some (.rpc i f)
  | none => (xs.findIdx? (fun x => !recordShape x)).map .group

theorem diagnose_iff (xs : List Entry) : diagnose xs = none ↔ validate xs = true := by
  unfold diagnose
  cases h : scan none 0 xs with
  | none =>
    simp [validate, (agrees xs).mp h, List.findIdx?_eq_none_iff]
  | some p =>
    have hn : check xs ≠ true := fun hc => by rw [(agrees xs).mpr hc] at h; contradiction
    simp [validate, hn]

theorem rpc_iff (xs : List Entry) (i : Nat) (f : Fault) :
    diagnose xs = some (.rpc i f) ↔ scan none 0 xs = some (i,f) := by
  unfold diagnose
  cases scan none 0 xs with
  | none => simp [Option.map_eq_some_iff]
  | some r => cases r; simp

theorem group_iff (xs : List Entry) (i : Nat) :
    diagnose xs = some (.group i) ↔
      valid xs ∧ ∃ hi : i < xs.length,
        (¬ ∃ g : Group, g.Fits ∧ g.wire = xs[i]) ∧
        ∀ j, ∀ hj : j < i, ∃ g : Group, g.Fits ∧ g.wire = xs[j] := by
  have hv : valid xs ↔ scan none 0 xs = none := (check_iff xs).symm.trans (agrees xs).symm
  rw [hv]
  unfold diagnose
  cases scan none 0 xs with
  | some r => cases r; simp
  | none =>
    simp [Option.map_eq_some_iff, List.findIdx?_eq_some_iff_getElem, ← shape_iff]

theorem accepted_payload (xs : List Entry) :
    diagnose xs = none ↔ ∃ p : Payload, p.Fits ∧ p.wire = xs :=
  (diagnose_iff xs).trans (valid_payload xs)

end Electra
end Prague
