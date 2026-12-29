import Prague.Evidence
import Prague.Queue

/-!
Evidence starts at typed records, receipt bytes, or a sequence of paid
calls. The observed result is a separate argument in all three profiles.
No consumer supplies a proof of group order, fee correctness or FIFO.
-/
namespace Prague.Electra.Production

def encode (p : Payload) : Option (List Entry) :=
  if p.Fits then some p.wire else none

def Encoded (p : Payload) (observed : List Entry) : Prop :=
  decodePayload observed = some p ∧ p.wire = observed ∧ PayloadEvidence observed

theorem encode_sound {p : Payload} {observed : List Entry}
    (ok : encode p = some observed) : Encoded p observed := by
  unfold encode at ok
  split at ok
  · case isTrue fits =>
      obtain rfl := Option.some.inj ok
      exact ⟨(decodePayload_iff ..).mpr ⟨fits,rfl⟩, rfl,
        payload_sound ((accepted_payload _).mpr ⟨p,fits,rfl⟩)⟩
  · contradiction

structure Admitted where
  sender : Bytes 20
  data : Entry
  deriving DecidableEq

structure Batch where
  logs : List DepositEvent.Log
  withdrawals : List Admitted
  consolidations : List Admitted

structure Output where
  entries : List Entry
  withdrawals : List Admitted
  consolidations : List Admitted
  deriving DecidableEq

def depositsMatch (ls : List DepositEvent.Log) (ds : List Deposit) : Prop :=
  (ls.filter DepositEvent.relevant).map (fun l => DepositEvent.extract l.data) = ds.map some

def withdraw (r : Admitted) := fromWithdrawal r.sender r.data
def consolidate (r : Admitted) := fromConsolidation r.sender r.data

def produce (i : Batch) : Option Output := do
  let ds ← DepositEvent.collect i.logs
  let ws ← i.withdrawals.mapM withdraw
  let cs ← i.consolidations.mapM consolidate
  let entries ← encode (blockPayload ds ws cs)
  return ⟨entries, i.withdrawals.drop withdrawalCap, i.consolidations.drop consolidationCap⟩

def Produced (i : Batch) (o : Output) : Prop :=
  ∃ p, Encoded p o.entries ∧ depositsMatch i.logs p.deposits ∧
    p.withdrawals.length = min withdrawalCap i.withdrawals.length ∧
    p.consolidations.length = min consolidationCap i.consolidations.length ∧
    i.withdrawals.map withdraw = p.withdrawals.map some ++ o.withdrawals.map withdraw ∧
    i.consolidations.map consolidate = p.consolidations.map some ++ o.consolidations.map consolidate ∧
    o.withdrawals = i.withdrawals.drop withdrawalCap ∧
    o.consolidations = i.consolidations.drop consolidationCap ∧
    (∀ c ∈ o.withdrawals, (withdraw c).isSome) ∧
    (∀ c ∈ o.consolidations, (consolidate c).isSome)

private theorem mapped {α β : Type} {f : α → Option β} {xs : List α} {ys : List β}
    (ok : xs.mapM f = some ys) (cap : Nat) :
    (ys.take cap).length = min cap xs.length ∧
    xs.map f = (ys.take cap).map some ++ (xs.drop cap).map f ∧
    ∀ x ∈ xs.drop cap, (f x).isSome := by
  have eq : xs.map f = ys.map some := by
    clear cap
    induction xs generalizing ys with
    | nil => simp at ok; subst ys; rfl
    | cons x xs ih =>
      rw [List.mapM_cons] at ok
      obtain ⟨b,hb,hs⟩ := Option.bind_eq_some_iff.mp ok
      obtain ⟨bs,hbs,h⟩ := Option.bind_eq_some_iff.mp hs
      change some (b :: bs) = some ys at h
      obtain rfl := Option.some.inj h
      simp only [List.map_cons, hb, ih hbs]
  have len := congrArg List.length eq
  simp only [List.length_map] at len
  refine ⟨by simp [len], ?_, ?_⟩
  · rw [List.map_drop, eq, ← List.map_drop, ← List.map_append, List.take_append_drop]
  · intro x h
    have mem : f x ∈ ys.map some := eq ▸ List.mem_map.mpr ⟨_,List.mem_of_mem_drop h,rfl⟩
    obtain ⟨_,_,hx⟩ := List.mem_map.mp mem
    rw [← hx]
    rfl

theorem produce_sound {i : Batch} {o : Output} (ok : produce i = some o) :
    Produced i o := by
  unfold produce at ok
  simp only [Option.bind_eq_bind, Option.bind_eq_some_iff, Option.pure_def, Option.some.injEq] at ok
  obtain ⟨ds,hd,ws,hw,cs,hc,entries,he,rfl⟩ := ok
  have w := mapped hw withdrawalCap
  have c := mapped hc consolidationCap
  exact ⟨_, encode_sound he, (DepositEvent.collect_iff ..).mp hd,
    w.1, c.1, w.2.1, c.2.1, rfl, rfl, w.2.2, c.2.2⟩

inductive Status where
  | revert | fee | added
  deriving DecidableEq

def status {α : Type} : Queue.Reply α → Status
  | .revert => .revert
  | .quote _ => .fee
  | .added _ => .added

structure Summary where
  fee : Option Nat
  results : List Status
  admitted : Nat
  emitted : Nat
  waiting : Nat
  nextExcess : Nat
  deriving DecidableEq

def summary {α : Type} (b : Queue.Block α) : Summary :=
  ⟨b.price, b.replies.map status, b.admitted.length, b.emitted.length,
    b.next.waiting.length, b.next.excess.getD 0⟩

structure InputBlock where
  logs : List DepositEvent.Log
  withdrawals : List Queue.Call
  consolidations : List Queue.Call

structure History where
  withdrawalExcess : Option Nat
  consolidationExcess : Option Nat
  blocks : List InputBlock

structure Frame where
  entries : List Entry
  withdrawals : Summary
  consolidations : Summary
  deriving DecidableEq

structure Report where
  blocks : List Frame
  withdrawals : List Withdrawal
  consolidations : List Consolidation
  deriving DecidableEq

def inRange {α : Type} (s : Queue.State α) := s.excess.getD 0 ≤ Fee.maxExcess

instance {α : Type} (s : Queue.State α) : Decidable (inRange s) := by
  unfold inRange
  infer_instance

/-- Block-ending system calls are implicit. They cannot be replayed as user traffic. -/
def UserCalls (calls : List Queue.Call) : Prop :=
  ∀ c ∈ calls, c.sender ≠ DepositEvent.be 20 (2^160 - 2) ∧ c.value < 2^256

instance (calls : List Queue.Call) : Decidable (UserCalls calls) := by
  unfold UserCalls
  infer_instance

def replay (s : Queue.State Withdrawal) (t : Queue.State Consolidation) :
    List InputBlock → Option Report
  | [] => if inRange s ∧ inRange t then some ⟨[],s.waiting,t.waiting⟩ else none
  | i::rest => do
    if ¬ (inRange s ∧ inRange t ∧ UserCalls i.withdrawals ∧ UserCalls i.consolidations) then
      none
    else
      let ds ← DepositEvent.collect i.logs
      let w := Queue.close Queue.withdrawals s i.withdrawals
      let c := Queue.close Queue.consolidations t i.consolidations
      let entries ← encode ⟨ds,w.emitted,c.emitted⟩
      let tail ← replay w.next c.next rest
      return {tail with blocks := ⟨entries,summary w,summary c⟩ :: tail.blocks}

def queues (i : History) := replay ⟨i.withdrawalExcess,[]⟩ ⟨i.consolidationExcess,[]⟩ i.blocks

variable {α : Type}

def Decision (p : Queue.Policy α) (price : Option Nat) (call : Queue.Call) (code : Status) : Prop :=
  (code = .added ↔ (∃ fee, price = some fee ∧ fee ≤ call.value) ∧ call.data ≠ [] ∧
    ∃ r, p.decode call.sender call.data = some r) ∧
  (code = .fee ↔ price.isSome ∧ call.data = [] ∧ call.value = 0) ∧
  (code = .revert ↔ Queue.reply p price call = .revert)

theorem decision_sound (p : Queue.Policy α) (price : Option Nat) (call : Queue.Call) :
    Decision p price call (status (Queue.reply p price call)) := by
  have ha : ∀ r : Queue.Reply α, status r = .added ↔ ∃ x, r = .added x := by
    intro r; cases r <;> simp [status]
  have hq : ∀ r : Queue.Reply α, status r = .fee ↔ ∃ x, r = .quote x := by
    intro r; cases r <;> simp [status]
  refine ⟨?_,?_,?_⟩
  · simp only [ha, Queue.added_iff, exists_and_left]
  · simp [hq, Queue.quote_iff, Option.isSome_iff_exists]
  · cases Queue.reply p price call <;> simp [status]

def Decisions (p : Queue.Policy α) (price : Option Nat) :
    List Queue.Call → List Status → Prop
  | [], [] => True
  | call::cs, code::rs => Decision p price call code ∧ Decisions p price cs rs
  | _, _ => False

def Priced (p : Queue.Policy α) (s : Queue.State α) (calls : List Queue.Call)
    (r : Summary) : Prop :=
  let b := Queue.close p s calls
  inRange s ∧ UserCalls calls ∧
  (∀ fee, r.fee = some fee ↔ ∃ e, s.excess = some e ∧ Fee.Finished e fee) ∧
  Decisions p r.fee calls r.results ∧
  r.admitted = b.admitted.length ∧ r.emitted = min p.cap (s.waiting.length + r.admitted) ∧
  r.waiting + r.emitted = s.waiting.length + r.admitted ∧
  r.nextExcess = s.excess.getD 0 + r.admitted - p.target ∧
  b.next.excess = some r.nextExcess ∧ b.emitted ++ b.next.waiting = s.waiting ++ b.admitted

theorem priced (p : Queue.Policy α) (s : Queue.State α) (calls : List Queue.Call)
    (h : inRange s) (u : UserCalls calls) : Priced p s calls (summary (Queue.close p s calls)) := by
  have fifo := Queue.close_fifo p s calls
  have sizes := congrArg List.length fifo.1
  simp only [List.length_append] at sizes
  refine ⟨h,u,?_,?_,rfl,fifo.2,?_,rfl,rfl,fifo.1⟩
  · intro fee
    cases he : s.excess with
    | none => simp [summary, Queue.close, he]
    | some e =>
      have limit : e ≤ Fee.maxExcess := by simpa [inRange,he] using h
      change (Queue.close p s calls).price = some fee ↔ _
      rw [Queue.price_iff p s calls he limit fee]
      simp
  · change Decisions p (s.excess.map Fee.value) calls
      ((calls.map (Queue.reply p (s.excess.map Fee.value))).map status)
    clear fifo sizes u
    induction calls with
    | nil => exact True.intro
    | cons x xs ih => exact ⟨decision_sound .., ih⟩
  · rw [Nat.add_comm]
    exact sizes

def Served (s : Queue.State Withdrawal) (t : Queue.State Consolidation)
    (i : InputBlock) (f : Frame) : Prop :=
  let w := Queue.close Queue.withdrawals s i.withdrawals
  let c := Queue.close Queue.consolidations t i.consolidations
  Priced Queue.withdrawals s i.withdrawals f.withdrawals ∧
  Priced Queue.consolidations t i.consolidations f.consolidations ∧
  ∃ ds, depositsMatch i.logs ds ∧ Encoded ⟨ds,w.emitted,c.emitted⟩ f.entries

def AllServed (s : Queue.State Withdrawal) (t : Queue.State Consolidation) :
    List InputBlock → List Frame → Prop
  | [], [] => inRange s ∧ inRange t
  | i::more, f::fs =>
    Served s t i f ∧
    AllServed (Queue.close Queue.withdrawals s i.withdrawals).next
      (Queue.close Queue.consolidations t i.consolidations).next more fs
  | _, _ => False

def Frame.outW (f : Frame) := ((decodePayload f.entries).map Payload.withdrawals).getD []
def Frame.outC (f : Frame) := ((decodePayload f.entries).map Payload.consolidations).getD []

def Accounted (s : Queue.State Withdrawal) (t : Queue.State Consolidation)
    (rows : List InputBlock) (r : Report) : Prop :=
  AllServed s t rows r.blocks ∧
  r.blocks.flatMap Frame.outW ++ r.withdrawals =
    s.waiting ++ (Queue.replay Queue.withdrawals s (rows.map InputBlock.withdrawals)).admitted ∧
  r.blocks.flatMap Frame.outC ++ r.consolidations =
    t.waiting ++ (Queue.replay Queue.consolidations t (rows.map InputBlock.consolidations)).admitted

theorem replay_sound {s : Queue.State Withdrawal} {t : Queue.State Consolidation}
    {rows : List InputBlock} {r : Report} (ok : replay s t rows = some r) :
    Accounted s t rows r := by
  induction rows generalizing s t r with
  | nil =>
    rw [replay] at ok
    split at ok
    · rename_i h
      obtain rfl := Option.some.inj ok
      exact ⟨h, by simp [Queue.replay], by simp [Queue.replay]⟩
    · contradiction
  | cons i rows ih =>
    rw [replay] at ok
    split at ok
    · contradiction
    rename_i h
    obtain ⟨hs,ht,uw,uc⟩ := Classical.byContradiction (fun hn => h hn)
    simp only [Option.bind_eq_bind, Option.bind_eq_some_iff, Option.pure_def, Option.some.injEq] at ok
    obtain ⟨ds,hd,entries,he,tail,htail,rfl⟩ := ok
    obtain ⟨all,hw,hc⟩ := ih htail
    have enc := encode_sound he
    refine ⟨⟨⟨priced _ _ _ hs uw, priced _ _ _ ht uc, ds,
      (DepositEvent.collect_iff ..).mp hd, enc⟩, all⟩,?_,?_⟩
    · simp only [List.flatMap_cons, Frame.outW, enc.1, Option.map_some, Option.getD_some,
        List.map_cons, Queue.replay, List.append_assoc] at hw ⊢
      rw [hw, ← List.append_assoc, (Queue.close_fifo ..).1, List.append_assoc]
    · simp only [List.flatMap_cons, Frame.outC, enc.1, Option.map_some, Option.getD_some,
        List.map_cons, Queue.replay, List.append_assoc] at hc ⊢
      rw [hc, ← List.append_assoc, (Queue.close_fifo ..).1, List.append_assoc]

def Certified (i : History) (r : Report) :=
  Accounted ⟨i.withdrawalExcess,[]⟩ ⟨i.consolidationExcess,[]⟩ i.blocks r

theorem queues_sound {i : History} {r : Report} (ok : queues i = some r) :
    Certified i r := replay_sound ok

end Prague.Electra.Production
