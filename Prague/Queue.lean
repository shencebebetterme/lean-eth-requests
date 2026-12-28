import Prague.Fee
import Prague.Producer

namespace Prague.Electra.Queue

/-- User calls only. A block-ending system call is represented by close. -/
structure Call where
  sender : Bytes 20
  data : Entry
  value : Nat

structure Policy (α : Type) where
  target : Nat
  cap : Nat
  decode : Bytes 20 → Entry → Option α

def withdrawals : Policy Withdrawal := ⟨2,withdrawalCap,fromWithdrawal⟩
def consolidations : Policy Consolidation := ⟨1,consolidationCap,fromConsolidation⟩

inductive Reply (α : Type) where
  | revert
  | quote (price : Nat)
  | added (request : α)

variable {α : Type}

def Reply.request : Reply α → Option α
  | .added x => some x
  | _ => none

/-- None denotes the initial EXCESS_INHIBITOR word. Fee queries accept no value. -/
def reply (p : Policy α) (price : Option Nat) (x : Call) : Reply α :=
  match price with
  | none => .revert
  | some fee =>
    if x.data = [] then if x.value = 0 then .quote fee else .revert
    else if x.value < fee then .revert
    else match p.decode x.sender x.data with
      | none => .revert
      | some r => .added r

theorem added_iff (p : Policy α) (price : Option Nat) (x : Call) (r : α) :
    reply p price x = .added r ↔
      (∃ fee, price = some fee ∧ fee ≤ x.value) ∧
        x.data ≠ [] ∧ p.decode x.sender x.data = some r := by
  unfold reply
  cases price <;> simp <;> grind

theorem quote_iff (p : Policy α) (price : Option Nat) (x : Call) (fee : Nat) :
    reply p price x = .quote fee ↔ price = some fee ∧ x.data = [] ∧ x.value = 0 := by
  unfold reply
  cases price <;> simp <;> grind

structure State (α : Type) where
  excess : Option Nat
  waiting : List α := []

structure Block (α : Type) where
  price : Option Nat
  replies : List (Reply α)
  admitted : List α
  emitted : List α
  next : State α

def update (target previous count : Nat) := previous + count - target

/-- Fee uses the pre-block excess. New admissions drive the next excess,
    independently of how many requests the system call can dequeue. -/
def close (p : Policy α) (s : State α) (calls : List Call) : Block α :=
  let price := s.excess.map Fee.value
  let replies := calls.map (reply p price)
  let admitted := replies.filterMap Reply.request
  let q := dequeue p.cap (s.waiting ++ admitted)
  let next := update p.target (s.excess.getD 0) admitted.length
  ⟨price,replies,admitted,q.1,⟨some next,q.2⟩⟩

/-- While active, a query succeeds exactly at the result of the variable-length
    integer loop. Its value does not depend on the other calls in the block. -/
theorem price_iff (p : Policy α) (s : State α) (calls : List Call)
    {e : Nat} (ha : s.excess = some e) (he : e ≤ Fee.maxExcess) (price : Nat) :
    (close p s calls).price = some price ↔ Fee.Finished e price := by
  simp only [close, ha, Option.map_some, Option.some.injEq, Fee.value_iff he]

theorem close_fifo (p : Policy α) (s : State α) (calls : List Call) :
    let b := close p s calls
    b.emitted ++ b.next.waiting = s.waiting ++ b.admitted ∧
    b.emitted.length = min p.cap (s.waiting.length + b.admitted.length) := by
  simp [close, dequeue]

theorem next_excess (p : Policy α) (s : State α) (calls : List Call) :
    let b := close p s calls
    b.next.excess = some (if p.target < s.excess.getD 0 + b.admitted.length then
      s.excess.getD 0 + b.admitted.length - p.target else 0) := by
  simp only [close, update, Option.some.injEq]
  grind

theorem activate (p : Policy α) (calls : List Call) :
    let b := close p ⟨none,[]⟩ calls
    b.price = none ∧ b.admitted = [] ∧ b.emitted = [] ∧ b.next.excess = some 0 := by
  have h : (calls.map (reply p none)).filterMap Reply.request = [] := by
    induction calls <;> simp_all [reply, Reply.request]
  simp only [close, Option.map_none, h]
  simp [dequeue, update]

theorem fee_monotone {target a b c d : Nat} (h : a ≤ b) (k : c ≤ d) :
    Fee.value (update target a c) ≤ Fee.value (update target b d) :=
  Fee.value_mono (by unfold update; omega)

structure History (α : Type) where
  admitted : List α
  emitted : List α
  last : State α

def replay (p : Policy α) (s : State α) : List (List Call) → History α
  | [] => ⟨[],[],s⟩
  | calls::more =>
    let b := close p s calls
    let t := replay p b.next more
    ⟨b.admitted ++ t.admitted, b.emitted ++ t.emitted,t.last⟩

/-- Every admitted request occurs in FIFO order, exactly once in the emitted
    sequence followed by the untouched tail. Duplicated inputs retain multiplicity. -/
theorem history_fifo (p : Policy α) (s : State α) (blocks : List (List Call)) :
    let t := replay p s blocks
    t.emitted ++ t.last.waiting = s.waiting ++ t.admitted := by
  induction blocks generalizing s with
  | nil => simp [replay]
  | cons calls more ih =>
    simp only [replay, List.append_assoc, ih]
    rw [← List.append_assoc, (close_fifo ..).1, List.append_assoc]

theorem service_lower_bound (p : Policy α) (s : State α) (blocks : List (List Call)) :
    min s.waiting.length (p.cap * blocks.length) ≤ (replay p s blocks).emitted.length := by
  induction blocks generalizing s with
  | nil => simp [replay]
  | cons calls more ih =>
    have h := ih (close p s calls).next
    have hq := congrArg List.length (close_fifo p s calls).1
    simp only [List.length_append] at hq
    have hn := (close_fifo p s calls).2
    simp only [replay, List.length_append, List.length_cons, Nat.mul_succ]
    omega

/-- Once enough block-ending calls have run, the whole initial queue is
    served in order, even if later blocks keep adding new requests. -/
theorem no_starvation (p : Policy α) (s : State α) (blocks : List (List Call))
    (h : s.waiting.length ≤ p.cap * blocks.length) :
    (replay p s blocks).emitted.take s.waiting.length = s.waiting := by
  have hlen := service_lower_bound p s blocks
  rw [Nat.min_eq_left h] at hlen
  have heq := congrArg (List.take s.waiting.length) (history_fifo p s blocks)
  rw [List.take_append_of_le_length hlen, List.take_append_of_le_length (Nat.le_refl _),
    List.take_length] at heq
  exact heq

/-- The two queues and receipt parser feed one canonical Engine API payload. -/
def payload (ds : List Deposit) (s : State Withdrawal) (t : State Consolidation)
    (ws cs : List Call) : Payload :=
  ⟨ds, (close withdrawals s ws).emitted, (close consolidations t cs).emitted⟩

theorem payload_decodes (ds : List Deposit) (s : State Withdrawal) (t : State Consolidation)
    (ws cs : List Call) (hd : ds.length ≤ depositCap) :
    let p := payload ds s t ws cs
    decodePayload p.wire = some p := by
  apply (decodePayload_iff ..).mpr
  refine ⟨⟨hd,?_,?_⟩,rfl⟩
  · rw [payload, (close_fifo ..).2]
    exact Nat.min_le_left ..
  · rw [payload, (close_fifo ..).2]
    exact Nat.min_le_left ..

end Prague.Electra.Queue
