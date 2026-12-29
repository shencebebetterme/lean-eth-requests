import Prague
import Main
import Lean

#print axioms Prague.envelope_sound
#print axioms Prague.Electra.payload_sound
#print axioms Prague.Electra.Production.encode_sound
#print axioms Prague.Electra.Production.produce_sound
#print axioms Prague.Electra.Production.decision_sound
#print axioms Prague.Electra.Production.priced
#print axioms Prague.Electra.Production.replay_sound
#print axioms Prague.Electra.Production.queues_sound
#print axioms Prague.check_iff
#print axioms Prague.filtering_identity
#print axioms Prague.canonical
#print axioms Prague.decode_encode
#print axioms Prague.commitment_eq
#print axioms Prague.ordered_producer
#print axioms Prague.scan_iff
#print axioms Prague.agrees
#print axioms Prague.fixed_iff
#print axioms Prague.le_length
#print axioms Prague.read_lt
#print axioms Prague.read_le
#print axioms Prague.le_read
#print axioms Prague.Codec.separate_join
#print axioms Prague.Codec.join_separate
#print axioms Prague.Codec.decode_iff
#print axioms Prague.Codec.encode_length
#print axioms Prague.Codec.pack_length
#print axioms Prague.Codec.loop_pack
#print axioms Prague.Codec.loop_inv
#print axioms Prague.Codec.loop_total
#print axioms Prague.Codec.unpack_iff
#print axioms Prague.Codec.unpack_exists
#print axioms Prague.Electra.parse_iff
#print axioms Prague.Electra.shape_iff
#print axioms Prague.Electra.validate_iff
#print axioms Prague.Electra.map_parse_iff
#print axioms Prague.Electra.decode_iff
#print axioms Prague.Electra.decodable
#print axioms Prague.Electra.payload_order
#print axioms Prague.Electra.group_limits
#print axioms Prague.Electra.group_length
#print axioms Prague.Electra.payload_iff
#print axioms Prague.Electra.producer_valid
#print axioms Prague.Electra.assemble_groups
#print axioms Prague.Electra.lower_empty
#print axioms Prague.Electra.groups_assemble
#print axioms Prague.Electra.decodePayload_iff
#print axioms Prague.Electra.valid_payload
#print axioms Prague.Electra.withdrawal_endian
#print axioms Prague.Electra.consolidation_order
#print axioms Prague.Electra.dequeue_fifo
#print axioms Prague.Electra.block_decodes
#print axioms Prague.Electra.DepositEvent.extract_iff
#print axioms Prague.Electra.DepositEvent.extract_layout
#print axioms Prague.Electra.DepositEvent.ignore_unrelated
#print axioms Prague.Electra.DepositEvent.reject_bad
#print axioms Prague.Electra.DepositEvent.collect_order
#print axioms Prague.Electra.payload_unique
#print axioms Prague.Electra.dequeue_twice
#print axioms Prague.Electra.DepositEvent.collect_iff
#print axioms Prague.Fee.monotone
#print axioms Prague.Fee.sum_mono
#print axioms Prague.Fee.stable
#print axioms Prague.Fee.endpoint
#print axioms Prague.Fee.terminates
#print axioms Prague.Fee.value_iff
#print axioms Prague.Fee.value_mono
#print axioms Prague.Fee.minimum
#print axioms Prague.Fee.words_fit
#print axioms Prague.Electra.Queue.added_iff
#print axioms Prague.Electra.Queue.quote_iff
#print axioms Prague.Electra.Queue.close_fifo
#print axioms Prague.Electra.Queue.next_excess
#print axioms Prague.Electra.Queue.activate
#print axioms Prague.Electra.Queue.fee_monotone
#print axioms Prague.Electra.Queue.history_fifo
#print axioms Prague.Electra.Queue.payload_decodes
#print axioms Prague.Electra.payload_commitment
#print axioms Prague.Electra.Queue.price_iff
#print axioms Prague.Electra.Queue.service_lower_bound
#print axioms Prague.Electra.Queue.no_starvation

#print axioms Prague.scan_bounds
#print axioms Prague.scan_head
#print axioms Prague.scan_append
#print axioms Prague.first_fault
#print axioms Prague.Electra.diagnose_iff
#print axioms Prague.Electra.rpc_iff
#print axioms Prague.Electra.group_iff
#print axioms Prague.Electra.accepted_payload

-- Select declarations by their defining modules. This also checks private
-- helpers and generated lemmas absent from the human-readable list above.
open Lean in
run_cmd do
  let header := (← getEnv).header
  let mut count : Nat := 0
  for mod in header.moduleNames, data in header.moduleData do
    if mod.getRoot == `Prague || mod == `Main then
      for info in data.constants do
        if info.isAxiom then throwError "unproved declaration {info.name}"
        if info.isTheorem then
          count := count + 1
          for dep in ← collectAxioms info.name do
            unless [``propext, ``Classical.choice, ``Quot.sound].contains dep do
              throwError "unexpected axiom {dep} in {info.name}"
  if count == 0 then throwError "no theorems imported"
  logInfo m!"Checked dependencies of {count} theorems including generated declarations"

#print axioms Prague.Electra.Fork.withdrawal_word
#print axioms Prague.Electra.Fork.sound
#print axioms Prague.Electra.Fork.History.wire
#print axioms Prague.Electra.Fork.orphan_refutes
#print axioms Prague.Electra.Fork.Recovered.resume
#print axioms Prague.Electra.Fork.complete
#print axioms Prague.Electra.Fork.reject_refutes
