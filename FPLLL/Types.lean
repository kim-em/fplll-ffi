/-
  Types for the fplll LLL binding.
-/

namespace FPLLL

/-- A dense integer matrix, one inner array per row. -/
abbrev IntMatrix := Array (Array Int)

/-- Which fplll LLL variant to run. `wrapper` chooses precision automatically
    and is the default; `proved` is the exact/provable variant; `heuristic`
    and `fast` are the floating-point speed variants. -/
inductive Method where
  | wrapper
  | proved
  | heuristic
  | fast
deriving Repr, DecidableEq, Inhabited

/-- Wire encoding matching `to_method` in `ffi/lean_fplll.cpp`. -/
def Method.toUInt8 : Method → UInt8
  | .wrapper => 0
  | .proved => 1
  | .heuristic => 2
  | .fast => 3

/-- LLL parameters. Defaults match fplll's (`delta = 0.99`, `eta = 0.51`).
    Set `withInverse` to also return `U⁻¹`. -/
structure ReductionParams where
  delta : Float := 0.99
  eta : Float := 0.51
  method : Method := .wrapper
  withInverse : Bool := false
deriving Inhabited

/-- Result of an LLL reduction.

    `reduced = U * input` and, when requested, `input = uInv * reduced`
    (both left-multiplication; the relation was pinned empirically against
    fplll's transpose-naming convention). `status` is fplll's reduction
    status code (`0` on success). -/
structure Result where
  reduced : IntMatrix
  u : IntMatrix
  uInv : Option IntMatrix
  status : UInt8
deriving Repr, Inhabited

end FPLLL
