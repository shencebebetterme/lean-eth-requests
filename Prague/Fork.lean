import Prague.Producer

/-!
A fork of one Prague request queue. We start after successful admissions,
at complete log bodies and the bytes returned by each block-ending call.
A queue slot can be reused after draining or reverting. A particular
admission is identified by its block and ordinal within that block's logs.
-/
namespace Prague.Electra.Fork

inductive Kind where
  | withdrawal | consolidation
  deriving DecidableEq

def Kind.cap : Kind → Nat
  | .withdrawal => withdrawalCap
  | .consolidation => consolidationCap

/-- Unsigned big-endian chunks of fixed width. Reverse just the final eight
    bytes of a withdrawal system return to recover the event's amount. -/
def Kind.eventWord (k : Kind) (body : Nat) : Nat :=
  match k with
  | .consolidation => body
  | .withdrawal =>
    readLE (le 8 (body % 256^8)).reverse + 256^8 * (body / 256^8)

theorem withdrawal_word (front : Nat) (amount : U64) :
    Kind.eventWord .withdrawal (readLE (le 8 amount.val).reverse + 256^8 * front) =
      amount.val + 256^8 * front := by
  have len : (le 8 amount.val).reverse.length = 8 := by simp [le_length]
  have bound := read_lt (le 8 amount.val).reverse
  rw [len] at bound
  have eq := le_read (le 8 amount.val).reverse
  rw [len] at eq
  simp only [Kind.eventWord, Nat.add_mul_mod_self_left, Nat.mod_eq_of_lt bound,
    Nat.add_mul_div_left _ _ (by decide : 0 < 256^8), Nat.div_eq_of_lt bound, Nat.zero_add,
    eq, List.reverse_reverse, read_le _ _ amount.isLt]

/-- Decoding and re-encoding preserves every word, including the high bits. -/
theorem Kind.involutive (k : Kind) (body : Nat) :
    k.eventWord (k.eventWord body) = body := by
  cases k with
  | consolidation => rfl
  | withdrawal =>
    exact (withdrawal_word (body / 256^8)
      ⟨body % 256^8, Nat.mod_lt _ (by decide)⟩).trans (Nat.mod_add_div body (256^8))

structure Request where
  block : Nat
  ordinal : Nat
  body : Nat
  deriving DecidableEq

def Request.key (r : Request) := (r.block, r.ordinal)

structure Row where
  request : Request
  slot : Nat
  deriving DecidableEq

def Row.body (r : Row) := r.request.body

structure Snapshot where
  tip : Nat
  head : Nat
  tail : Nat
  live : List Row
  deriving DecidableEq

def start : Snapshot := ⟨0, 0, 0, []⟩

structure Frame where
  parent : Nat
  events : List Nat
  sent : List Row
  after : Snapshot
  deriving DecidableEq

def Frame.block (f : Frame) := f.after.tip

/-- Derived from the trusted block label and its ordered admission logs alone. -/
def Frame.issued (f : Frame) : List Request :=
  f.events.zipIdx.map fun (body, i) => ⟨f.block, i, body⟩

def Frame.output (f : Frame) (k : Kind) : List Row :=
  f.sent.map fun r => {r with request := {r.request with body := k.eventWord r.body}}

/-- Include all live storage entries and their off-chain source assignments. -/
structure Trace where
  kind : Kind
  common : List Frame
  abandoned : List Frame
  restored : Snapshot
  replacement : List Frame
  deriving DecidableEq

def Trace.original (t : Trace) := t.common ++ t.abandoned
def Trace.canonical (t : Trace) := t.common ++ t.replacement
def Trace.labels (t : Trace) := 0 :: (t.canonical ++ t.abandoned).map Frame.block

def pending (s : Snapshot) (f : Frame) : List Row :=
  s.live ++ (f.issued.zipIdx s.tail).map fun (r, i) => ⟨r, i⟩

/-- Each Prague queue resets its head and tail when it drains. -/
def step (k : Kind) (s : Snapshot) (f : Frame) : List Row × Snapshot :=
  let (sent, live) := dequeue k.cap (pending s f)
  let bounds := if live = [] then (0, 0) else (s.head + k.cap, s.tail + f.events.length)
  (sent, ⟨f.block, bounds.1, bounds.2, live⟩)

def observed (s : Snapshot) (bs : List Frame) := bs.foldl (fun _ b => b.after) s
def rebuild (k : Kind) (s : Snapshot) (bs : List Frame) :=
  bs.foldl (fun acc b => (step k acc b).2) s

/-- Read the off-chain index in discharge order, followed by its pending tail. -/
def visible (k : Kind) (bs : List Frame) : List Request :=
  ((bs.flatMap (·.output k) ++ (observed start bs).live).map Row.request)

inductive Stage where
  | fork | common | abandoned | rollback | replacement
  deriving DecidableEq

inductive Reason where
  | emptyBranch | duplicateBlock | parent | returnBytes | returnSource
  | pointers | liveBytes | liveSource | checkpoint
  deriving DecidableEq

structure Fault where
  stage : Stage
  index : Nat
  reason : Reason
  deriving DecidableEq

/-- A returned byte mismatch takes precedence over a source assignment mismatch. -/
def inspect (k : Kind) (s : Snapshot) (f : Frame) : Option Reason :=
  let (out, next) := step k s f
  if f.parent ≠ s.tip then some .parent
  else if (f.output k).map Row.body ≠ out.map Row.body then some .returnBytes
  else if f.output k ≠ out then some .returnSource
  else if f.after.head ≠ next.head ∨ f.after.tail ≠ next.tail then some .pointers
  else if f.after.live.map Row.body ≠ next.live.map Row.body then some .liveBytes
  else if f.after ≠ next then some .liveSource
  else none

def segment (k : Kind) (stage : Stage) (index : Nat) (s : Snapshot) :
    List Frame → Option Fault
  | [] => none
  | f::bs => ((inspect k s f).map fun r => ⟨stage, index, r⟩).or
      (segment k stage (index+1) f.after bs)

def scan (t : Trace) : Option Fault :=
  let base := observed start t.common
  if t.abandoned = [] ∨ t.replacement = [] then some ⟨.fork, 0, .emptyBranch⟩
  else if ¬t.labels.Nodup then some ⟨.fork, 0, .duplicateBlock⟩
  else (segment t.kind .common 0 start t.common).or
    ((segment t.kind .abandoned 0 base t.abandoned).or
      (if t.restored ≠ base then some ⟨.rollback, 0, .checkpoint⟩
       else segment t.kind .replacement 0 t.restored t.replacement))

/- The result below is global. The checker compares only one frame at a time. -/

def Snapshot.Aligned (s : Snapshot) : Prop :=
  s.tail = s.head + s.live.length ∧ (s.live = [] → s.head = 0) ∧
  s.live.map Row.slot = List.range' s.head s.live.length

structure History (k : Kind) (bs : List Frame) : Prop where
  rebuilt : ∀ n, observed start (bs.take n) = rebuild k start (bs.take n)
  fifo : ∀ n, visible k (bs.take n) = (bs.take n).flatMap Frame.issued
  once : ∀ n, ((visible k (bs.take n)).map Request.key).Nodup
  aligned : ∀ n, (observed start (bs.take n)).Aligned
  service : ∀ pre f rest, bs = pre ++ f :: rest →
    let q := observed start pre
    f.parent = q.tip ∧
    f.sent.length = min k.cap (q.live.length + f.events.length) ∧
    f.sent.map Row.slot = List.range' q.head f.sent.length

structure Recovered (t : Trace) : Prop where
  branches : t.abandoned ≠ [] ∧ t.replacement ≠ [] ∧ t.labels.Nodup
  rollback : t.restored = rebuild t.kind start t.common
  original : History t.kind t.original
  canonical : History t.kind t.canonical
  noOrphan : ∀ n r, r ∈ visible t.kind (t.canonical.take n) →
    r.block ∉ t.abandoned.map Frame.block

private def Local (k : Kind) (s : Snapshot) : List Frame → Prop
  | [] => True
  | f :: bs => f.parent = s.tip ∧ f.output k = (step k s f).1 ∧
    f.after = (step k s f).2 ∧ Local k f.after bs

variable {s : Snapshot} {k : Kind} {bs : List Frame}

private theorem inspect_ok {f : Frame} (ok : inspect k s f = none) :
    f.parent = s.tip ∧ f.output k = (step k s f).1 ∧ f.after = (step k s f).2 := by
  simp [inspect] at ok
  grind

private theorem local_of_segment {stage : Stage} {i : Nat}
    (ok : segment k stage i s bs = none) : Local k s bs := by
  induction bs generalizing i s with
  | nil => trivial
  | cons f bs ih =>
    simp only [segment, Option.or_eq_none_iff, Option.map_eq_none_iff] at ok
    obtain ⟨hp, ho, ha⟩ := inspect_ok ok.1
    exact ⟨hp, ho, ha, ih ok.2⟩

private theorem Local.append {cs : List Frame} (left : Local k s bs)
    (right : Local k (observed s bs) cs) : Local k s (bs ++ cs) := by
  induction bs generalizing s with
  | nil => exact right
  | cons f bs ih =>
    exact ⟨left.1, left.2.1, left.2.2.1, ih left.2.2.2 right⟩

private theorem Local.take (h : Local k s bs) (n : Nat) : Local k s (bs.take n) := by
  induction bs generalizing s n with
  | nil => simp [Local]
  | cons f bs ih =>
    cases n with
    | zero => trivial
    | succ n => exact ⟨h.1, h.2.1, h.2.2.1, ih h.2.2.2 n⟩

private theorem Local.rebuilt (h : Local k s bs) : observed s bs = rebuild k s bs := by
  induction bs generalizing s with
  | nil => rfl
  | cons f bs ih =>
    change observed f.after bs = rebuild k (step k s f).2 bs
    rw [← h.2.2.1]
    exact ih h.2.2.2

private theorem pending_requests (s : Snapshot) (f : Frame) :
    (pending s f).map Row.request = s.live.map Row.request ++ f.issued := by
  simp only [pending, List.map_append, List.map_map]
  exact congrArg (s.live.map Row.request ++ ·) (List.zipIdx_map_fst s.tail f.issued)

private theorem pending_length (s : Snapshot) (f : Frame) :
    (pending s f).length = s.live.length + f.events.length := by
  simp [pending, Frame.issued]

private theorem step_fifo (k : Kind) (s : Snapshot) (f : Frame) :
    (step k s f).1 ++ (step k s f).2.live = pending s f :=
  (dequeue_fifo k.cap (pending s f)).1

private theorem Local.fifo (h : Local k s bs) :
    (bs.flatMap (·.output k) ++ (observed s bs).live).map Row.request =
      s.live.map Row.request ++ bs.flatMap Frame.issued := by
  induction bs generalizing s with
  | nil => simp [observed]
  | cons f bs ih =>
    change (_ ++ (observed f.after bs).live).map Row.request = _
    rw [List.flatMap_cons, List.append_assoc, List.map_append, ih h.2.2.2,
      ← List.append_assoc, ← List.map_append, h.2.1, h.2.2.1, step_fifo,
      pending_requests, List.append_assoc, List.flatMap_cons]

private theorem pending_slots (h : s.Aligned) (f : Frame) :
    (pending s f).map Row.slot = List.range' s.head (pending s f).length := by
  simp only [pending, List.map_append, List.map_map, h.2.2, List.length_append,
    List.length_map, List.length_zipIdx]
  change _ ++ (f.issued.zipIdx s.tail).map Prod.snd = _
  rw [List.zipIdx_map_snd, h.1, List.range'_append_1]

private theorem step_aligned (h : s.Aligned) (k : Kind) (f : Frame) :
    (step k s f).2.Aligned := by
  by_cases ne : (pending s f).drop k.cap = []
  · simp only [step, dequeue, ne, ite_true]
    exact ⟨rfl, fun _ => rfl, rfl⟩
  · simp only [step, dequeue, ne, ite_false]
    refine ⟨?_, fun e => False.elim (ne e), ?_⟩
    · simp only [List.length_drop, pending_length, h.1]
      rw [List.drop_eq_nil_iff, pending_length] at ne
      omega
    · simp only [List.map_drop, pending_slots h, List.drop_range', Nat.mul_one, List.length_drop]

private theorem Local.aligned (h : Local k s bs) (ha : s.Aligned) :
    (observed s bs).Aligned := by
  induction bs generalizing s with
  | nil => exact ha
  | cons f bs ih =>
    apply ih h.2.2.2
    rw [h.2.2.1]
    exact step_aligned ha k f

private theorem take_slots (head n cap : Nat) :
    (List.range' head n).take cap = List.range' head (min cap n) := by
  by_cases h : cap ≤ n
  · have eq := List.range'_append_1 (s := head) (m := cap) (n := n-cap)
    rw [Nat.add_sub_of_le h] at eq
    rw [← eq, Nat.min_eq_left h, List.take_append_of_le_length (by simp)]
    exact List.take_of_length_le (by simp)
  · have he : n ≤ cap := by omega
    rw [List.take_of_length_le (by simpa using he), Nat.min_eq_right he]

private theorem Local.service {pre : List Frame} {f : Frame} {rest : List Frame}
    (h : Local k s (pre ++ f :: rest)) (ha : s.Aligned) :
    let q := observed s pre
    f.parent = q.tip ∧ f.sent.length = min k.cap (q.live.length + f.events.length) ∧
    f.sent.map Row.slot = List.range' q.head f.sent.length := by
  induction pre generalizing s with
  | cons b pre ih =>
    apply ih h.2.2.2
    rw [h.2.2.1]
    exact step_aligned ha k b
  | nil =>
    have eq : f.output k = (pending s f).take k.cap := h.2.1
    have len := congrArg List.length eq
    simp only [Frame.output, List.length_map, List.length_take] at len
    refine ⟨h.1, ?_, ?_⟩
    · simpa [pending_length, observed] using len
    · have slots := congrArg (List.map Row.slot) eq
      rw [List.map_take, pending_slots ha, take_slots, ← len] at slots
      simp only [Frame.output, List.map_map] at slots
      exact slots

private theorem issued_block {r : Request} {f : Frame} (h : r ∈ f.issued) :
    r.block = f.block := by
  obtain ⟨⟨_,_⟩,_,rfl⟩ := List.mem_map.mp h
  rfl

private theorem source_of {r : Request} (h : r ∈ bs.flatMap Frame.issued) :
    r.block ∈ bs.map Frame.block := by
  obtain ⟨f, hf, hr⟩ := List.mem_flatMap.mp h
  exact List.mem_map.mpr ⟨f,hf,(issued_block hr).symm⟩

private theorem unique (labels : (bs.map Frame.block).Nodup) :
    ((bs.flatMap Frame.issued).map Request.key).Nodup := by
  induction bs with
  | nil => simp
  | cons f bs ih =>
    rw [List.map_cons, List.nodup_cons] at labels
    rw [List.flatMap_cons, List.map_append, List.nodup_append]
    refine ⟨?_, ih labels.2, ?_⟩
    · apply List.Pairwise.of_map (S := (· ≠ ·)) Prod.snd (fun _ _ ne eq => ne (congrArg Prod.snd eq))
      simp only [Frame.issued, List.map_map]
      change (f.events.zipIdx.map Prod.snd).Nodup
      rw [List.zipIdx_map_snd]
      exact List.nodup_range'
    · intro a ha b hb eq
      obtain ⟨x, hx, rfl⟩ := List.mem_map.mp ha
      obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hb
      have e : x.block = y.block := congrArg Prod.fst eq
      exact labels.1 (by rw [← issued_block hx, e]; exact source_of hy)

private theorem history (h : Local k start bs) (labels : (bs.map Frame.block).Nodup) :
    History k bs := by
  have init : start.Aligned := ⟨rfl, fun _ => rfl, rfl⟩
  have ledger (n : Nat) : visible k (bs.take n) = (bs.take n).flatMap Frame.issued :=
    (h.take n).fifo
  refine ⟨fun n => (h.take n).rebuilt, ledger, ?_, fun n => (h.take n).aligned init, ?_⟩
  · intro n
    rw [ledger]
    exact unique (labels.sublist ((List.take_sublist n bs).map _))
  · intro pre f rest eq
    subst bs
    exact h.service init

/-- Every prefix of either history is a FIFO bijection from admissions to
    discharged rows followed by live storage. Restoring the checkpoint and
    applying the replacement agrees with a fresh canonical rebuild, even if
    a new request reuses an orphan's payload, queue slot and block height. -/
theorem sound {t : Trace} (ok : scan t = none) : Recovered t := by
  simp only [scan] at ok
  split at ok
  · contradiction
  rename_i branches
  split at ok
  · contradiction
  rename_i valid
  have labels : t.labels.Nodup := Classical.byContradiction valid
  simp only [Option.or_eq_none_iff] at ok
  obtain ⟨common, abandoned, replacement⟩ := ok
  split at replacement
  · contradiction
  rename_i same
  have eq : t.restored = observed start t.common := Classical.byContradiction same
  rw [eq] at replacement
  have base := local_of_segment common
  have distinct := (List.nodup_cons.mp labels).2
  have old : (t.original.map Frame.block).Nodup :=
    distinct.sublist (((List.sublist_append_left t.common t.replacement).append_right
      t.abandoned).map _)
  rw [List.map_append, List.nodup_append] at distinct
  have canonical : History t.kind t.canonical := history (base.append (local_of_segment replacement)) distinct.1
  refine ⟨⟨fun e => branches (.inl e), fun e => branches (.inr e), labels⟩,
    eq.trans base.rebuilt, history (base.append (local_of_segment abandoned)) old, canonical, ?_⟩
  intro n r hr bad
  rw [canonical.fifo] at hr
  obtain ⟨f,hf,source⟩ := List.mem_map.mp (source_of hr)
  exact distinct.2.2 _ (List.mem_map.mpr ⟨f,List.mem_of_mem_take hf,source⟩) _ bad rfl

/-- Replaying only the replacement from the observed restore point agrees
    with the new observations and a full rebuild, including at cut zero. -/
theorem Recovered.resume {t : Trace} (h : Recovered t) (n : Nat) :
    let suffix := t.replacement.take n
    let fresh := rebuild t.kind start (t.common ++ suffix)
    observed t.restored suffix = fresh ∧ rebuild t.kind t.restored suffix = fresh := by
  have base := h.canonical.rebuilt t.common.length
  simp only [Trace.canonical, List.take_append, List.take_length, Nat.sub_self, List.take_zero,
    List.append_nil] at base
  have both := h.canonical.rebuilt (t.common.length + n)
  rw [Trace.canonical, List.take_append, List.take_of_length_le (by omega : t.common.length ≤ _),
    Nat.add_sub_cancel_left] at both
  refine ⟨?_, ?_⟩
  · rw [h.rollback, ← base]
    simp only [observed, List.foldl_append] at both
    exact both
  · rw [h.rollback]
    simp only [rebuild, List.foldl_append]

/-- An equivalent byte-level view of the accounting theorem. Concatenate the
    actual raw system returns with the live entries in wire order. This gives
    the wire encoding of the complete admission log, for every prefix. -/
theorem History.wire (h : History k bs) (n : Nat) :
    let pre := bs.take n
    (pre.flatMap Frame.sent).map Row.body ++
      (observed start pre).live.map (k.eventWord ∘ Row.body) =
      (pre.flatMap Frame.issued).map (k.eventWord ∘ Request.body) := by
  have eq := congrArg (List.map (k.eventWord ∘ Request.body)) (h.fifo n)
  simp only [visible, List.map_append, List.map_flatMap, List.map_map, Frame.output,
    Function.comp_def, Row.body, Kind.involutive] at eq ⊢
  exact eq

/-- A concrete orphan is a counterexample to recovery, independent of the
    scanner's reason for rejection. This covers the observed stale-cache run. -/
def Trace.hasOrphan (t : Trace) : Prop :=
  ∃ r ∈ visible t.kind t.canonical, r.block ∈ t.abandoned.map Frame.block

instance (t : Trace) : Decidable t.hasOrphan := by
  unfold Trace.hasOrphan
  infer_instance

theorem orphan_refutes {t : Trace} (bad : t.hasOrphan) : ¬Recovered t := by
  obtain ⟨r, hr, old⟩ := bad
  intro h
  exact h.noOrphan t.canonical.length r (by simpa using hr) old

def Row.source (r : Row) := (r.request.block, r.request.ordinal, r.slot)

/-- Read a source discrepancy directly from the submitted record and its
    local FIFO transition. The witness includes both physical slot numbers. -/
def sourcePair (t : Trace) (bad : Fault) (index : Nat) :
    Option ((Nat × Nat × Nat) × (Nat × Nat × Nat)) := do
  let (base, frames) ← match bad.stage with
    | .common => some (start, t.common)
    | .abandoned => some (observed start t.common, t.abandoned)
    | .replacement => some (t.restored, t.replacement)
    | _ => none
  let f ← frames[bad.index]?
  let (sent, next) := step t.kind (observed base (frames.take bad.index)) f
  let (actual, expected) ← match bad.reason with
    | .returnSource => some (f.sent, sent)
    | .liveSource => some (f.after.live, next.live)
    | _ => none
  let a ← actual[index]?
  let b ← expected[index]?
  return (a.source, b.source)

/- Converse. Adjacent prefix equations fix the returned requests by left
   and right cancellation. Service identifies their physical slots. Together
   these recover the exact local transition without assuming any scan result. -/

private theorem rows_eq {xs ys : List Row}
    (requests : xs.map Row.request = ys.map Row.request)
    (slots : xs.map Row.slot = ys.map Row.slot) : xs = ys := by
  induction xs generalizing ys with
  | nil => simpa using requests
  | cons x xs ih =>
    cases ys with
    | nil => simp at requests
    | cons y ys =>
      rw [List.map_cons, List.map_cons, List.cons.injEq] at requests slots
      have eq : x = y := by
        cases x
        cases y
        simp_all
      rw [eq, ih requests.2 slots.2]

private theorem History.cut {pre rest : List Frame} (h : History k (pre ++ rest)) :
    observed start pre = rebuild k start pre ∧ visible k pre = pre.flatMap Frame.issued ∧
    (observed start pre).Aligned := by
  simpa only [List.take_left] using
    And.intro (h.rebuilt pre.length) (And.intro (h.fifo pre.length) (h.aligned pre.length))

private theorem History.transition {pre rest : List Frame} {f : Frame}
    (h : History k (pre ++ f :: rest)) : inspect k (observed start pre) f = none := by
  have h' : History k ((pre ++ [f]) ++ rest) := by simpa using h
  obtain ⟨before, ledger, aligned⟩ := h.cut
  obtain ⟨after, more, _⟩ := h'.cut
  obtain ⟨parent, count, slots⟩ := h.service pre f rest rfl
  let q := observed start pre
  have next : f.after = (step k q f).2 := by
    unfold q
    rw [before]
    simpa only [observed, rebuild, List.foldl_append, List.foldl_cons, List.foldl_nil] using after
  have requests : (f.output k).map Row.request = (step k q f).1.map Row.request := by
    have tail : (f.output k).map Row.request ++ f.after.live.map Row.request =
        (pending q f).map Row.request := by
      rw [List.flatMap_append, ← ledger] at more
      simp only [visible, observed, List.foldl_append, List.foldl_cons, List.foldl_nil,
        List.flatMap_append, List.flatMap_cons, List.flatMap_nil, List.append_nil,
        List.map_append, List.append_assoc] at more
      rw [pending_requests]
      exact List.append_cancel_left more
    rw [next, ← step_fifo k q f, List.map_append] at tail
    exact List.append_cancel_right tail
  have indices : (f.output k).map Row.slot = (step k q f).1.map Row.slot := by
    change (f.output k).map Row.slot = ((pending q f).take k.cap).map Row.slot
    rw [List.map_take, pending_slots aligned, take_slots, pending_length, ← count]
    simp only [Frame.output, List.map_map]
    exact slots
  have out := rows_eq requests indices
  change inspect k q f = none
  change f.parent = q.tip at parent
  simp [inspect, parent, out, next]

private theorem History.part {pre part rest : List Frame} (h : History k (pre ++ (part ++ rest)))
    (stage : Stage) (index : Nat) : segment k stage index (observed start pre) part = none := by
  induction part generalizing pre index with
  | nil => rfl
  | cons f part ih =>
    change History k (pre ++ f :: (part ++ rest)) at h
    rw [segment, Option.or_eq_none_iff, Option.map_eq_none_iff]
    refine ⟨h.transition, ?_⟩
    have next := ih (pre := pre ++ [f]) (by simpa using h) (index + 1)
    simpa [observed] using next

/-- The independent prefix laws suffice for acceptance. In particular the
    checker cannot reject a fork satisfying all the recovery obligations. -/
theorem complete {t : Trace} (h : Recovered t) : scan t = none := by
  have canonical : History t.kind (t.common ++ t.replacement) := h.canonical
  have old : History t.kind (t.common ++ t.abandoned) := h.original
  have common : segment t.kind .common 0 start t.common = none :=
    History.part (pre := []) canonical .common 0
  have restored := h.rollback.trans canonical.cut.1.symm
  have abandoned := History.part (pre := t.common) (part := t.abandoned) (rest := [])
    (by simpa using old : History t.kind _) .abandoned 0
  have replacement := History.part (pre := t.common) (part := t.replacement) (rest := [])
    (by simpa using canonical : History t.kind _) .replacement 0
  simp [scan, h.branches.1, h.branches.2.1, h.branches.2.2, restored, common, abandoned,
    replacement]

theorem reject_refutes {t : Trace} {fault : Fault} (bad : scan t = some fault) : ¬Recovered t := by
  intro recovered
  rw [complete recovered] at bad
  contradiction

end Prague.Electra.Fork
