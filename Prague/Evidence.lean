import Prague.Diagnostics

namespace Prague

/-- Facts about the fourth Engine API argument, starting from decoded bytes.
The digest function is deliberately abstract. -/
def EnvelopeEvidence (xs : List Entry) : Prop :=
  valid xs ∧ (xs.map tag).Nodup ∧ kept xs = xs ∧
  ∀ hash, commitment hash xs = hash (xs.flatMap hash)

theorem envelope_sound {xs : List Entry} (accepted : scan none 0 xs = none) :
    EnvelopeEvidence xs := by
  have checked := (agrees xs).mp accepted
  have spec := (check_iff xs).mp checked
  refine ⟨spec, ?_, filtering_identity xs checked, fun hash => commitment_eq hash xs checked⟩
  rw [List.nodup_iff_pairwise_ne, List.pairwise_map]
  apply spec.2.imp
  intro a b hab he
  change tag a = tag b at he
  rw [he] at hab
  exact (UInt8.lt_irrefl _ hab)

namespace Electra

/-- For the mainnet record profile the bytes determine exactly one payload.
The actual decoder returns it, and encoding it reproduces all original groups. -/
def PayloadEvidence (xs : List Entry) : Prop :=
  EnvelopeEvidence xs ∧
  ∃ p : Payload, p.Fits ∧ decodePayload xs = some p ∧ p.wire = xs ∧
    (∀ q : Payload, q.Fits → q.wire = xs → q = p) ∧
    ∀ hash, commitment hash xs = hash (p.groups.flatMap fun g => hash g.wire)

theorem payload_sound {xs : List Entry} (accepted : diagnose xs = none) :
    PayloadEvidence xs := by
  obtain ⟨p, fits, wire⟩ := (accepted_payload xs).mp accepted
  have rpc := (Bool.and_eq_true_iff.mp ((diagnose_iff xs).mp accepted)).1
  refine ⟨envelope_sound ((agrees xs).mpr rpc), p, fits,
    (decodePayload_iff xs p).mpr ⟨fits, wire⟩, wire, ?_, ?_⟩
  · intro q hq hw
    exact payload_unique _ _ hq fits (hw.trans wire.symm)
  · intro hash
    rw [← wire, payload_commitment hash p fits]

end Electra
end Prague
