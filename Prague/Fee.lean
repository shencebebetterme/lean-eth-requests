import Std

/-!
The two Prague queues share the same integer fake_exponential(1, excess, 17).
This module proves a finite evaluation bound for the checked profile. No
early truncation assumption or real-valued exponential is needed.
-/
namespace Prague.Fee

def maxExcess := 2048
def iterations := 328

/-- Current numerator_accum and output after n loop iterations. -/
def expand (e : Nat) : Nat → Nat × Nat
  | 0 => (17,0)
  | n+1 =>
    let p := expand e n
    (p.1*e / (17*(n+1)), p.2+p.1)

def value (e : Nat) := (expand e iterations).2 / 17

def Finished (e price : Nat) : Prop :=
  ∃ i, (expand e i).1 = 0 ∧ (expand e i).2 / 17 = price

theorem monotone {e f : Nat} (h : e ≤ f) (i : Nat) :
    (expand e i).1 ≤ (expand f i).1 ∧ (expand e i).2 ≤ (expand f i).2 := by
  induction i with
  | zero => simp [expand]
  | succ i ih =>
    rw [expand, expand]
    exact ⟨Nat.div_le_div_right (Nat.mul_le_mul ih.1 h), Nat.add_le_add ih.2 ih.1⟩

theorem sum_mono (e : Nat) {i j : Nat} (h : i ≤ j) :
    (expand e i).2 ≤ (expand e j).2 := by
  induction h with
  | refl => exact Nat.le_refl _
  | step h ih => rw [expand]; exact Nat.le_trans ih (Nat.le_add_right ..)

theorem stable (e : Nat) {i j : Nat} (h : i ≤ j) (hz : (expand e i).1 = 0) :
    expand e j = expand e i := by
  induction h with
  | refl => rfl
  | step h ih => rw [expand, ih]; apply Prod.ext <;> simp [hz]

set_option maxRecDepth 4096 in
set_option maxHeartbeats 2000000 in
theorem endpoint :
    (expand maxExcess iterations).1 = 0 ∧
    (expand maxExcess iterations).2 * maxExcess < 2^256 := by
  decide +kernel

theorem terminates {e : Nat} (he : e ≤ maxExcess) : (expand e iterations).1 = 0 :=
  Nat.eq_zero_of_le_zero (by simpa [endpoint.1] using (monotone he iterations).1)

theorem value_iff {e price : Nat} (he : e ≤ maxExcess) : value e = price ↔ Finished e price := by
  constructor
  · exact fun h => ⟨iterations, terminates he, h⟩
  · rintro ⟨i,hz,hv⟩
    unfold value
    rcases Nat.le_total i iterations with h|h
    · rw [stable e h hz, hv]
    · rw [stable e h (terminates he)] at hv
      exact hv

theorem value_mono {e f : Nat} (h : e ≤ f) : value e ≤ value f :=
  Nat.div_le_div_right (monotone h iterations).2

theorem minimum (e : Nat) : 1 ≤ value e := by
  have hz : (expand 0 1).1 = 0 := by decide
  have h0 : value 0 = 1 := (value_iff (by decide : 0 ≤ maxExcess)).mpr ⟨1,hz,by decide⟩
  rw [← h0]
  exact value_mono (Nat.zero_le _)

/-- Bounds for MUL (numerator), ADD (accumulated output), MUL (denominator)
    and the loop counter for every iteration actually needed. -/
theorem words_fit {e i : Nat} (he : e ≤ maxExcess) (hi : i < iterations) :
    (expand e i).1*e < 2^256 ∧ (expand e i).2+(expand e i).1 < 2^256 ∧
    0 < 17*(i+1) ∧ 17*(i+1) < 2^256 := by
  have h := Nat.le_trans (sum_mono e (show i+1 ≤ iterations from hi))
    (monotone he iterations).2
  rw [expand] at h
  have bound := endpoint.2
  have ha : (expand e i).1 ≤ (expand maxExcess iterations).2 := by omega
  have product := Nat.mul_le_mul ha he
  have hn : 0 < maxExcess := by decide
  have hs := Nat.le_mul_of_pos_right (expand maxExcess iterations).2 hn
  unfold iterations at hi
  omega

end Prague.Fee
