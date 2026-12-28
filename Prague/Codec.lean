import Prague.Envelope

namespace Prague

abbrev Bytes (n : Nat) := {xs : Entry // xs.length = n}
abbrev U64 := Fin (256^8)

def fixed? (n : Nat) (xs : Entry) : Option (Bytes n) :=
  if h : xs.length = n then some ⟨xs,h⟩ else none

theorem fixed_iff {n : Nat} {xs : Entry} {v : Bytes n} : fixed? n xs = some v ↔ xs = v.val := by
  cases v
  simp [fixed?]
  grind

/-- Little-endian base-256 digits. -/
def le : Nat → Nat → Entry
  | 0, _ => []
  | n+1, v => UInt8.ofNat v :: le n (v/256)

def readLE : Entry → Nat
  | [] => 0
  | b::bs => b.toNat + 256 * readLE bs

theorem le_length (n x : Nat) : (le n x).length = n := by
  induction n generalizing x <;> simp_all [le]

theorem read_lt (bs : Entry) : readLE bs < 256^bs.length := by
  induction bs with
  | nil => simp [readLE]
  | cons b bs ih =>
    have hb : b.toNat < 256 := b.toNat_lt
    simp only [readLE, List.length_cons, Nat.pow_succ]
    omega

theorem read_le (n x : Nat) (h : x < 256^n) : readLE (le n x) = x := by
  induction n generalizing x with
  | zero => simp [le, readLE]; simp at h; omega
  | succ n ih =>
    rw [Nat.pow_succ] at h
    have hx := (Nat.div_lt_iff_lt_mul (by decide : 0 < 256)).mpr h
    rw [le, readLE, ih _ hx]
    exact Nat.mod_add_div x 256

theorem le_read (bs : Entry) : le bs.length (readLE bs) = bs := by
  induction bs with
  | nil => rfl
  | cons b bs ih =>
    have hb : b.toNat < 256 := b.toNat_lt
    simp only [List.length_cons, readLE, le, Nat.add_mul_div_left _ _ (by decide : 0 < 256),
      Nat.div_eq_of_lt hb, Nat.zero_add, ih, List.cons.injEq, and_true]
    rw [UInt8.ofNat_eq_iff_mod_eq_toNat]
    change (b.toNat + 256 * readLE bs) % 256 = b.toNat
    omega

/-- A bijection between a record type and all byte strings of the specified width. -/
structure Codec (n : Nat) (α : Type) where
  put : α → Bytes n
  get : Bytes n → α
  get_put : ∀ x, get (put x) = x
  put_get : ∀ x, put (get x) = x

namespace Codec

variable {n m : Nat} {α β : Type}

def raw (n : Nat) : Codec n (Bytes n) := ⟨id, id, fun _ => rfl, fun _ => rfl⟩

def word : Codec 8 U64 where
  put x := ⟨le 8 x.val, le_length ..⟩
  get b := ⟨readLE b.val, by simpa [b.property] using read_lt b.val⟩
  get_put x := Fin.ext (read_le 8 x.val x.isLt)
  put_get x := Subtype.ext (by simpa [x.property] using le_read x.val)

def reversed (c : Codec n α) : Codec n α where
  put x := ⟨(c.put x).val.reverse, by simp [(c.put x).property]⟩
  get x := c.get ⟨x.val.reverse, by simp [x.property]⟩
  get_put x := by simp [c.get_put]
  put_get b := by simp [c.put_get]

def join (x : Bytes n) (y : Bytes m) : Bytes (n+m) :=
  ⟨x.val ++ y.val, by simp [x.property, y.property]⟩

def separate (n m : Nat) (b : Bytes (n+m)) : Bytes n × Bytes m :=
  (⟨b.val.take n, by simp [b.property]⟩, ⟨b.val.drop n, by simp [b.property]⟩)

theorem separate_join (x : Bytes n) (y : Bytes m) : separate n m (join x y) = (x,y) := by
  apply Prod.ext <;> apply Subtype.ext
  · exact (show (x.val ++ y.val).take n = x.val by
      simpa only [x.property] using List.take_left (l₁ := x.val) (l₂ := y.val))
  · exact (show (x.val ++ y.val).drop n = y.val by
      simpa only [x.property] using List.drop_left (l₁ := x.val) (l₂ := y.val))

theorem join_separate (b : Bytes (n+m)) :
    join (separate n m b).1 (separate n m b).2 = b :=
  Subtype.ext (List.take_append_drop n b.val)

def pair (c : Codec n α) (d : Codec m β) : Codec (n+m) (α × β) where
  put p := join (c.put p.1) (d.put p.2)
  get b := (c.get (separate n m b).1, d.get (separate n m b).2)
  get_put p := by simp [separate_join, c.get_put, d.get_put]
  put_get b := by simp only [c.put_get, d.put_get, join_separate]

def via (c : Codec n α) (f : β → α) (g : α → β)
    (gf : ∀ b, g (f b) = b) (fg : ∀ a, f (g a) = a) : Codec n β where
  put b := c.put (f b)
  get x := g (c.get x)
  get_put b := by simp [c.get_put, gf]
  put_get x := by simp [fg, c.put_get]

def encode (c : Codec n α) (x : α) : Entry := (c.put x).val

def decode (c : Codec n α) (xs : Entry) : Option α := (fixed? n xs).map c.get

theorem decode_iff (c : Codec n α) (xs : Entry) (x : α) :
    c.decode xs = some x ↔ xs = c.encode x := by
  simp only [decode, Option.map_eq_some_iff, fixed_iff, encode]
  constructor
  · rintro ⟨b, rfl, rfl⟩
    rw [c.put_get]
  · rintro rfl
    exact ⟨_, rfl, c.get_put x⟩

end Codec
end Prague
