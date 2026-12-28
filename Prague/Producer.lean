import Prague.Electra

namespace Prague.Electra
open Codec

/-- EIP-7002 carries the amount in big-endian order in the caller input.
    The queue emits the same value in little-endian SSZ order. -/
def withdrawalInput : Codec 56 (Bytes 48 × U64) := (raw 48).pair word.reversed

def consolidationInput : Codec 96 (Bytes 48 × Bytes 48) := (raw 48).pair (raw 48)

def fromWithdrawal (source : Bytes 20) (data : Entry) : Option Withdrawal := do
  let (pk,n) ← withdrawalInput.decode data
  return ⟨source,pk,n⟩

def fromConsolidation (source : Bytes 20) (data : Entry) : Option Consolidation := do
  let (pk,target) ← consolidationInput.decode data
  return ⟨source,pk,target⟩

theorem withdrawal_endian (source : Bytes 20) (pk : Bytes 48) (n : U64) :
    fromWithdrawal source (pk.val ++ (le 8 n.val).reverse) = some ⟨source,pk,n⟩ ∧
    withdrawal.encode ⟨source,pk,n⟩ = source.val ++ (pk.val ++ le 8 n.val) := by
  have h := (withdrawalInput.decode_iff _ (pk,n)).mpr rfl
  change withdrawalInput.decode (pk.val ++ (le 8 n.val).reverse) = _ at h
  exact ⟨by simp [fromWithdrawal, h], rfl⟩

theorem consolidation_order (source : Bytes 20) (pk target : Bytes 48) :
    fromConsolidation source (pk.val ++ target.val) = some ⟨source,pk,target⟩ ∧
    consolidation.encode ⟨source,pk,target⟩ = source.val ++ (pk.val ++ target.val) := by
  have h := (consolidationInput.decode_iff _ (pk,target)).mpr rfl
  change consolidationInput.decode (pk.val ++ target.val) = _ at h
  exact ⟨by simp [fromConsolidation, h], rfl⟩

/-- Prefix for one block, remaining FIFO tail for the next system call. -/
def dequeue (cap : Nat) {α : Type} (xs : List α) := (xs.take cap, xs.drop cap)

theorem dequeue_fifo (cap : Nat) {α : Type} (xs : List α) :
    (dequeue cap xs).1 ++ (dequeue cap xs).2 = xs ∧
    (dequeue cap xs).1.length = min cap xs.length :=
  ⟨List.take_append_drop .., List.length_take⟩

/-- Repeated block calls consume exactly a single larger prefix when no calls arrive. -/
theorem dequeue_twice (a b : Nat) {α : Type} (xs : List α) :
    let first := dequeue a xs
    let second := dequeue b first.2
    (first.1 ++ second.1, second.2) = dequeue (a+b) xs := by
  simp [dequeue, List.take_add]

def blockPayload (ds : List Deposit) (ws : List Withdrawal) (cs : List Consolidation) : Payload :=
  ⟨ds, (dequeue withdrawalCap ws).1, (dequeue consolidationCap cs).1⟩

theorem block_decodes (ds : List Deposit) (ws : List Withdrawal) (cs : List Consolidation)
    (h : ds.length ≤ depositCap) :
    let p := blockPayload ds ws cs
    decodeGroups p.wire = some p.groups := by
  apply (payload_iff _).mpr
  simp [Payload.Fits, blockPayload, dequeue, h, Nat.min_le_left]

namespace DepositEvent

/-- EIP-6110 fixes five ABI offsets and their length words. Padding is ignored. -/
def be (n x : Nat) : Bytes n := ⟨(le n x).reverse, by simp [le_length]⟩

def address := be 20 0x00000000219ab540356cbb839cbe05303d7705fa
def topic := be 32 0x649bbc62d0e31342afea4e5cd82d4049e7e1ee912fc0889aa790803be39038c5

def offsets : Bytes 160 := join (be 32 160)
  (join (be 32 256) (join (be 32 320) (join (be 32 384) (be 32 512))))

abbrev Slot (α : Type) (pad : Nat) := Bytes 32 × α × Bytes pad

def slot {n : Nat} {α : Type} (c : Codec n α) (pad : Nat) : Codec (32+(n+pad)) (Slot α pad) :=
  (raw 32).pair (c.pair (raw pad))

abbrev Layout := Bytes 160 × Slot (Bytes 48) 16 × Slot (Bytes 32) 0 ×
  Slot U64 24 × Slot (Bytes 96) 0 × Slot U64 24

def abi : Codec 576 Layout :=
  (raw 160).pair ((slot (raw 48) 16).pair ((slot (raw 32) 0).pair
    ((slot word 24).pair ((slot (raw 96) 0).pair (slot word 24)))))

def supported (l : Layout) : Bool :=
  let (header, pk, wc, a, sig, i) := l
  header == offsets && pk.1 == be 32 48 && wc.1 == be 32 32 &&
    a.1 == be 32 8 && sig.1 == be 32 96 && i.1 == be 32 8

def record (l : Layout) : Deposit :=
  let (_, pk, wc, a, sig, i) := l
  ⟨pk.2.1, wc.2.1, a.2.1, sig.2.1, i.2.1⟩

def extract (data : Entry) : Option Deposit := do
  let l ← abi.decode data
  if supported l then return record l else none

theorem extract_iff (data : Entry) (d : Deposit) :
    extract data = some d ↔ ∃ l, data = abi.encode l ∧ supported l ∧ record l = d := by
  change (abi.decode data).bind _ = some d ↔ _
  rw [Option.bind_eq_some_iff]
  apply exists_congr
  intro l
  rw [Codec.decode_iff]
  cases supported l <;> simp only [Bool.false_eq_true, ↓reduceIte, Option.pure_def,
    Option.some.injEq, reduceCtorEq, true_and, false_and]

def layout (d : Deposit) (p : Bytes 16) (q r : Bytes 24) : Layout :=
  (offsets, (be 32 48, d.pubkey, p), (be 32 32, d.withdrawalCredentials, be 0 0),
    (be 32 8, d.amount, q), (be 32 96, d.signature, be 0 0), (be 32 8, d.index, r))

theorem extract_layout (d : Deposit) (p : Bytes 16) (q r : Bytes 24) :
    extract (abi.encode (layout d p q r)) = some d := by
  refine (extract_iff ..).mpr ⟨_, rfl, ?_, rfl⟩
  simp [supported, layout]

structure Log where
  emitter : Bytes 20
  topics : List (Bytes 32)
  data : Entry

def relevant (l : Log) := l.emitter == address && l.topics.head? == some topic

/-- Logs are in receipt order and then log order within each receipt. -/
def collect (logs : List Log) := (logs.filter relevant).mapM (fun l => extract l.data)

theorem ignore_unrelated (l : Log) (ls : List Log) (h : relevant l = false) :
    collect (l :: ls) = collect ls := by simp [collect, h]

theorem reject_bad (l : Log) (ls : List Log) (h : relevant l = true) (bad : extract l.data = none) :
    collect (l :: ls) = none := by simp [collect, h, bad]

theorem collect_order (l : Log) (ls : List Log) (h : relevant l = true)
    (d : Deposit) (hd : extract l.data = some d) :
    collect (l :: ls) = (collect ls).map (d :: ·) := by
  simp [collect, h, hd]
  cases (ls.filter relevant).mapM (fun l => extract l.data) <;> rfl

/-- Equality of lists enforces order, multiplicity, and success of every relevant log. -/
theorem collect_iff (logs : List Log) (ds : List Deposit) :
    collect logs = some ds ↔
      (logs.filter relevant).map (fun l => extract l.data) = ds.map some := by
  unfold collect
  generalize logs.filter relevant = ls
  induction ls generalizing ds with
  | nil => cases ds <;> simp
  | cons l ls ih =>
    cases ds <;> cases h : extract l.data <;>
      simp [h, Option.bind_eq_some_iff, ih]
    exact and_comm

end DepositEvent
end Prague.Electra
