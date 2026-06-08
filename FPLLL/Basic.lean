/-
  FFI surface for the fplll LLL binding.

  `lllReduce` validates and flattens the basis on the Lean side, calls the
  native reducer, and reshapes the flat `Array Int` it returns. Input entries
  cross as decimal strings; output entries come back as `Int` built directly
  from fplll's GMP limbs (see `ffi/lean_fplll.cpp` and the README for why the
  directions differ).
-/
import FPLLL.Types

namespace FPLLL

/-- Native LLL reducer. Returns a flat, self-describing `Array Int`:
    `[status, rows, cols, hasInverse, reduced.., u.., uInv..]`. -/
@[extern "lean_fplll_lll_reduce"]
opaque lllReduceRaw (rows cols : USize) (entries : @& Array String)
    (delta eta : Float) (method : UInt8) (withInverse : Bool) :
    Except String (Array Int)

/-- C++ exception throw/catch ABI canary; returns `0` when the cross-stdlib
    exception path is intact. -/
@[extern "lean_fplll_exception_check"]
opaque exceptionCheck : Unit → UInt32

/-- Reshape `r*c` flat entries starting at `off` into an `r × c` matrix. -/
private def reshape (flat : Array Int) (off r c : Nat) : IntMatrix := Id.run do
  let mut out := #[]
  for i in [0:r] do
    let mut row := #[]
    for j in [0:c] do
      row := row.push flat[off + i * c + j]!
    out := out.push row
  return out

/-- Run LLL reduction on integer basis `b` (one row per lattice vector).

    Validates that `b` is rectangular and that `delta`/`eta` lie in fplll's
    admissible ranges, then returns the reduced basis together with the
    unimodular transform `U` (and optionally `U⁻¹`). The caller is expected to
    *verify* the result downstream (e.g. `U * b = reduced`, `det U = ±1`,
    reducedness); this binding performs no such check. -/
def lllReduce (b : IntMatrix) (params : ReductionParams := {}) : Except String Result := do
  let rows := b.size
  if rows == 0 then throw "empty basis"
  let cols := b[0]!.size
  if cols == 0 then throw "empty rows"
  unless b.all (·.size == cols) do throw "non-rectangular basis"
  unless 0.25 < params.delta ∧ params.delta ≤ 1.0 do
    throw s!"delta {params.delta} out of fplll range (1/4, 1]"
  unless 0.5 ≤ params.eta ∧ params.eta * params.eta < params.delta do
    throw s!"eta {params.eta} out of fplll range [1/2, sqrt delta)"
  let entries := b.foldl (fun acc row => row.foldl (fun a x => a.push (toString x)) acc) #[]
  let flat ← lllReduceRaw rows.toUSize cols.toUSize entries
    params.delta params.eta params.method.toUInt8 params.withInverse
  if flat.size < 4 then throw "malformed result"
  let status := flat[0]!.toNat.toUInt8
  let r := flat[1]!.toNat
  let c := flat[2]!.toNat
  let hasInv := flat[3]! != 0
  let reduced := reshape flat 4 r c
  let u := reshape flat (4 + r * c) r r
  let uInv := if hasInv then some (reshape flat (4 + r * c + r * r) r r) else none
  return { reduced, u, uInv, status }

end FPLLL
