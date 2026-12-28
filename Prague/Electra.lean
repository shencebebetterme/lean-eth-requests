import Prague.Batch

namespace Prague.Electra
open Codec

structure Deposit where
  pubkey : Bytes 48
  withdrawalCredentials : Bytes 32
  amount : U64
  signature : Bytes 96
  index : U64
  deriving DecidableEq

structure Withdrawal where
  sourceAddress : Bytes 20
  validatorPubkey : Bytes 48
  amount : U64
  deriving DecidableEq

structure Consolidation where
  sourceAddress : Bytes 20
  sourcePubkey : Bytes 48
  targetPubkey : Bytes 48
  deriving DecidableEq

def deposit : Codec 192 Deposit :=
  ((raw 48).pair ((raw 32).pair (word.pair ((raw 96).pair word)))).via
    (fun d => (d.pubkey, d.withdrawalCredentials, d.amount, d.signature, d.index))
    (fun (pk, creds, a, sig, i) => ⟨pk, creds, a, sig, i⟩)
    (fun _ => rfl) (fun _ => rfl)

def withdrawal : Codec 76 Withdrawal :=
  ((raw 20).pair ((raw 48).pair word)).via
    (fun w => (w.sourceAddress, w.validatorPubkey, w.amount))
    (fun (addr, pk, a) => ⟨addr, pk, a⟩) (fun _ => rfl) (fun _ => rfl)

def consolidation : Codec 116 Consolidation :=
  ((raw 20).pair ((raw 48).pair (raw 48))).via
    (fun x => (x.sourceAddress, x.sourcePubkey, x.targetPubkey))
    (fun (addr, src, dst) => ⟨addr, src, dst⟩) (fun _ => rfl) (fun _ => rfl)

-- Mainnet Electra preset. These capacities do not apply to generic Prague envelopes.
def depositCap := 8192
def withdrawalCap := 16
def consolidationCap := 2

inductive Group where
  | deposits (ds : List Deposit)
  | withdrawals (ws : List Withdrawal)
  | consolidations (cs : List Consolidation)
  deriving DecidableEq

def Group.wire : Group → Entry
  | .deposits ds => 0 :: deposit.pack ds
  | .withdrawals ws => 1 :: withdrawal.pack ws
  | .consolidations cs => 2 :: consolidation.pack cs

def Group.Fits : Group → Prop
  | .deposits ds => 0 < ds.length ∧ ds.length ≤ depositCap
  | .withdrawals ws => 0 < ws.length ∧ ws.length ≤ withdrawalCap
  | .consolidations cs => 0 < cs.length ∧ cs.length ≤ consolidationCap

def parse : Entry → Option Group
  | 0 :: bs => (deposit.unpack depositCap bs).map .deposits
  | 1 :: bs => (withdrawal.unpack withdrawalCap bs).map .withdrawals
  | 2 :: bs => (consolidation.unpack consolidationCap bs).map .consolidations
  | _ => none

theorem parse_iff (bs : Entry) (g : Group) :
    parse bs = some g ↔ g.Fits ∧ g.wire = bs := by
  unfold parse
  split <;> cases g <;>
    simp [Group.Fits, Group.wire, Option.map_eq_some_iff, unpack_iff,
      and_assoc] <;> grind

/-- Shape checking can skip allocating decoded records. -/
def recordShape : Entry → Bool
  | 0 :: bs => shape 192 depositCap bs.length
  | 1 :: bs => shape 76 withdrawalCap bs.length
  | 2 :: bs => shape 116 consolidationCap bs.length
  | _ => false

theorem shape_iff (bs : Entry) :
    recordShape bs = true ↔ ∃ g : Group, g.Fits ∧ g.wire = bs := by
  simp only [← parse_iff, ← Option.isSome_iff_exists]
  unfold parse recordShape
  split <;> simp [unpack_exists]

def Valid (xs : List Entry) : Prop :=
  Prague.valid xs ∧ ∀ e ∈ xs, ∃ g : Group, g.Fits ∧ g.wire = e

def validate (xs : List Entry) := check xs && xs.all recordShape

theorem validate_iff (xs : List Entry) : validate xs = true ↔ Valid xs := by
  simp [validate, Valid, check_iff, shape_iff]

def decodeGroups (xs : List Entry) : Option (List Group) :=
  if check xs then xs.mapM parse else none

theorem map_parse_iff (xs : List Entry) (gs : List Group) :
    xs.mapM parse = some gs ↔ (∀ g ∈ gs, g.Fits) ∧ gs.map Group.wire = xs := by
  induction xs generalizing gs with
  | nil => cases gs <;> simp
  | cons x xs ih =>
    cases gs <;> simp [Option.bind_eq_some_iff, parse_iff, ih] <;> grind

theorem decode_iff (xs : List Entry) (gs : List Group) :
    decodeGroups xs = some gs ↔
      Prague.valid xs ∧ (∀ g ∈ gs, g.Fits) ∧ gs.map Group.wire = xs := by
  simp [decodeGroups, map_parse_iff, check_iff]

theorem decodable (xs : List Entry) : validate xs = true ↔ ∃ gs, decodeGroups xs = some gs := by
  have aux (ys : List Entry) : ys.all recordShape = true ↔ ∃ gs, ys.mapM parse = some gs := by
    induction ys with
    | nil => simp
    | cons x ys ih =>
      simp only [List.all_cons, Bool.and_eq_true, shape_iff, ← parse_iff, ih, List.mapM_cons]
      simp [Option.bind_eq_some_iff]
      grind
  unfold validate decodeGroups
  split <;> simp_all

/-- Mainnet producers use one group per nonempty type, in ascending order. -/
structure Payload where
  deposits : List Deposit
  withdrawals : List Withdrawal
  consolidations : List Consolidation

def Payload.Fits (p : Payload) : Prop :=
  p.deposits.length ≤ depositCap ∧ p.withdrawals.length ≤ withdrawalCap ∧
  p.consolidations.length ≤ consolidationCap

instance (p : Payload) : Decidable p.Fits := by unfold Payload.Fits; infer_instance

def Payload.groups (p : Payload) : List Group :=
  (if p.deposits.isEmpty then [] else [.deposits p.deposits]) ++
  (if p.withdrawals.isEmpty then [] else [.withdrawals p.withdrawals]) ++
  (if p.consolidations.isEmpty then [] else [.consolidations p.consolidations])

def Payload.wire (p : Payload) : List Entry := p.groups.map Group.wire

theorem payload_order (p : Payload) :
    p.wire.Pairwise (fun a b => tag a < tag b) := by
  unfold Payload.wire Payload.groups
  split <;> split <;> split <;> simp [Group.wire, tag] <;> decide

theorem group_limits (p : Payload) : (∀ g ∈ p.groups, g.Fits) ↔ p.Fits := by
  unfold Payload.groups Payload.Fits
  split <;> split <;> split <;> simp_all [Group.Fits] <;> grind

theorem group_length (g : Group) (h : g.Fits) : 2 ≤ g.wire.length := by
  cases g <;> simp [Group.Fits, Group.wire, pack_length] at * <;> omega

theorem payload_iff (p : Payload) : decodeGroups p.wire = some p.groups ↔ p.Fits := by
  rw [decode_iff, group_limits]
  refine ⟨fun h => h.2.1, fun h => ⟨⟨?_, payload_order p⟩, h, rfl⟩⟩
  intro e he
  obtain ⟨g, hg, rfl⟩ := List.mem_map.mp he
  exact group_length g ((group_limits p).mpr h _ hg)

theorem producer_valid (p : Payload) (h : p.Fits) : validate p.wire = true :=
  (decodable p.wire).mpr ⟨_, (payload_iff p).mpr h⟩

/-- Used after decoding, when each type occurs at most once. -/
def assemble : List Group → Payload
  | [] => ⟨[], [], []⟩
  | .deposits ds :: gs => { assemble gs with deposits := ds }
  | .withdrawals ws :: gs => { assemble gs with withdrawals := ws }
  | .consolidations cs :: gs => { assemble gs with consolidations := cs }

theorem assemble_groups (p : Payload) : assemble p.groups = p := by
  obtain ⟨ds, ws, cs⟩ := p
  cases ds <;> cases ws <;> cases cs <;> rfl

theorem lower_empty (gs : List Group) (t : UInt8)
    (h : ∀ g ∈ gs, t < tag g.wire) :
    (assemble gs).deposits = [] ∧
    (1 ≤ t → (assemble gs).withdrawals = []) ∧
    (2 ≤ t → (assemble gs).consolidations = []) := by
  induction gs with
  | nil => simp [assemble]
  | cons g gs ih =>
    rw [List.forall_mem_cons] at h
    specialize ih h.2
    cases g <;> simp only [assemble, Group.wire, tag, List.headD_cons] at * <;>
      grind [UInt8.lt_iff_toNat_lt, UInt8.le_iff_toNat_le]

theorem groups_assemble (gs : List Group) (hf : ∀ g ∈ gs, g.Fits)
    (ho : gs.Pairwise (fun g h => tag g.wire < tag h.wire)) :
    (assemble gs).groups = gs := by
  induction gs with
  | nil => rfl
  | cons g gs ih =>
    rw [List.forall_mem_cons] at hf
    rw [List.pairwise_cons] at ho
    have low := lower_empty gs _ ho.1
    have recEq := ih hf.2 ho.2
    suffices (assemble (g :: gs)).groups = g :: (assemble gs).groups by rw [this, recEq]
    cases g <;> simp [Group.Fits, Group.wire, tag] at low hf <;>
      simp [assemble, Payload.groups, low] <;> grind

def decodePayload (xs : List Entry) := (decodeGroups xs).map assemble

theorem decodePayload_iff (xs : List Entry) (p : Payload) :
    decodePayload xs = some p ↔ p.Fits ∧ p.wire = xs := by
  constructor
  · intro h
    obtain ⟨gs, hg, rfl⟩ := Option.map_eq_some_iff.mp h
    obtain ⟨hv, hf, rfl⟩ := (decode_iff ..).mp hg
    have he := groups_assemble gs hf (by simpa only [List.pairwise_map] using hv.2)
    rw [← group_limits, Payload.wire, he]
    exact ⟨hf, rfl⟩
  · rintro ⟨hf, rfl⟩
    simp [decodePayload, (payload_iff p).mpr hf, assemble_groups]

theorem valid_payload (xs : List Entry) :
    validate xs = true ↔ ∃ p : Payload, p.Fits ∧ p.wire = xs := by
  simp only [← decodePayload_iff, ← Option.isSome_iff_exists, decodePayload,
    Option.isSome_map, decodable]

theorem payload_unique (p q : Payload) (hp : p.Fits) (hq : q.Fits) (he : p.wire = q.wire) :
    p = q :=
  Option.some.inj (((decodePayload_iff ..).mpr ⟨hp, he⟩).symm.trans
    ((decodePayload_iff ..).mpr ⟨hq, rfl⟩))

/-- Encoding an in-bounds payload commits to exactly its ordered nonempty groups. -/
theorem payload_commitment (hash : Entry → Entry) (p : Payload) (hp : p.Fits) :
    commitment hash p.wire = hash (p.groups.flatMap (fun g => hash g.wire)) := by
  have hv := producer_valid p hp
  rw [commitment_eq hash _ (Bool.and_eq_true _ _ |>.mp hv).1]
  unfold Payload.wire
  congr 1
  induction p.groups <;> simp_all only [List.map_cons, List.flatMap_cons, List.map_nil, List.flatMap_nil]

end Prague.Electra
