import Prague.Codec

namespace Prague.Codec

variable {n : Nat} {α : Type}

def pack (c : Codec n α) (items : List α) := items.flatMap c.encode

theorem encode_length (c : Codec n α) (x : α) : (c.encode x).length = n :=
  (c.put x).property

theorem pack_length (c : Codec n α) (items : List α) :
    (c.pack items).length = items.length*n := by
  induction items with
  | nil => simp [pack]
  | cons x xs ih =>
    simp only [pack, List.flatMap_cons, List.length_append, encode_length,
      List.length_cons, Nat.add_mul, Nat.one_mul] at *
    omega

/-- Tail recursive so a full deposit batch does not need a deep stack. -/
def loop (c : Codec n α) : Nat → Entry → List α → Option (List α)
  | 0, [], acc => some acc.reverse
  | 0, _::_, _ => none
  | k+1, bs, acc =>
    match c.decode (bs.take n) with
    | none => none
    | some x => c.loop k (bs.drop n) (x::acc)

theorem loop_pack (c : Codec n α) (items acc : List α) :
    c.loop items.length (c.pack items) acc = some (acc.reverse ++ items) := by
  induction items generalizing acc with
  | nil => simp [pack, loop]
  | cons x xs ih =>
    have ht : ((c.encode x) ++ c.pack xs).take n = c.encode x := by
      simpa only [encode_length] using List.take_left (l₁ := c.encode x) (l₂ := c.pack xs)
    have hd : ((c.encode x) ++ c.pack xs).drop n = c.pack xs := by
      simpa only [encode_length] using List.drop_left (l₁ := c.encode x) (l₂ := c.pack xs)
    change c.loop (xs.length+1) (c.encode x ++ c.pack xs) acc = _
    rw [loop, ht, (c.decode_iff _ x).mpr rfl]
    simp [hd, ih]

theorem loop_inv (c : Codec n α) (k : Nat) (bs : Entry) (acc ys : List α)
    (h : c.loop k bs acc = some ys) :
    ∃ xs, xs.length = k ∧ c.pack xs = bs ∧ ys = acc.reverse ++ xs := by
  induction k generalizing bs acc with
  | zero =>
    cases bs <;> simp [loop] at h
    exact ⟨[], rfl, rfl, by simp [h]⟩
  | succ k ih =>
    rw [loop] at h
    split at h
    · contradiction
    next x he =>
      obtain ⟨xs, hk, hb, hy⟩ := ih _ _ h
      refine ⟨x::xs, by simp [hk], ?_, by simp [hy]⟩
      change c.encode x ++ c.pack xs = _
      rw [← (c.decode_iff ..).mp he, hb, List.take_append_drop]

theorem loop_total (c : Codec n α) (k : Nat) (bs : Entry) (acc : List α)
    (h : bs.length = k*n) : ∃ ys, c.loop k bs acc = some ys := by
  induction k generalizing bs acc with
  | zero =>
    simp at h
    subst bs
    exact ⟨_, rfl⟩
  | succ k ih =>
    rw [Nat.add_mul, Nat.one_mul] at h
    have ht : (bs.take n).length = n := by rw [List.length_take]; omega
    let b : Bytes n := ⟨bs.take n,ht⟩
    have he : c.decode (bs.take n) = some (c.get b) := by
      rw [decode_iff, encode, c.put_get]
    rw [loop, he]
    exact ih _ _ (by rw [List.length_drop]; omega)

/-- A present Engine API group must have at least one complete record. -/
def shape (n cap size : Nat) : Bool :=
  0 < size && size % n == 0 && size / n ≤ cap

def unpack (c : Codec n α) (cap : Nat) (bs : Entry) : Option (List α) :=
  if shape n cap bs.length then c.loop (bs.length/n) bs [] else none

theorem unpack_iff (c : Codec n α) (hn : 0 < n) (cap : Nat) (bs : Entry) (xs : List α) :
    c.unpack cap bs = some xs ↔
      0 < xs.length ∧ xs.length ≤ cap ∧ c.pack xs = bs := by
  constructor
  · unfold unpack
    split
    · next hs =>
        intro h
        obtain ⟨zs, hk, hb, hy⟩ := loop_inv _ _ _ _ _ h
        simp at hy
        subst xs
        simp [shape] at hs
        refine ⟨?_, by omega, hb⟩
        cases zs with
        | nil => subst bs; simp [pack] at hs
        | cons => simp
    · simp
  · rintro ⟨hl, hu, rfl⟩
    have size := Nat.mul_pos hl hn
    unfold unpack
    simp [pack_length, Nat.mul_div_cancel _ hn, shape, size, hu, loop_pack]

theorem unpack_exists (c : Codec n α) (cap : Nat) (bs : Entry) :
    (c.unpack cap bs).isSome = shape n cap bs.length := by
  unfold unpack
  split
  next h =>
    rw [h]
    simp [shape, and_assoc] at h
    have sz := Nat.mod_add_div bs.length n
    rw [h.2.1, Nat.zero_add, Nat.mul_comm] at sz
    obtain ⟨ys, hy⟩ := c.loop_total _ _ [] sz.symm
    simp [hy]
  next h => simp [h]

end Prague.Codec
