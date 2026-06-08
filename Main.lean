import FPLLL
open FPLLL

/-- A small asymmetric basis (negative, multi-digit entries) — exercises the
    marshalling and makes the transform orientation observable. -/
def basis : IntMatrix := #[#[12, -7, 3], #[-5, 40, 11], #[100, 2, -89]]

/-- Naive integer matrix multiply for rectangular matrices. -/
def matmul (X Y : IntMatrix) : IntMatrix := Id.run do
  let n := X.size
  let m := Y[0]!.size
  let k := Y.size
  let mut out := #[]
  for i in [0:n] do
    let mut row := #[]
    for j in [0:m] do
      let mut s : Int := 0
      for t in [0:k] do
        s := s + X[i]![t]! * Y[t]![j]!
      row := row.push s
    out := out.push row
  return out

def main : IO UInt32 := do
  let ec := exceptionCheck ()
  IO.println s!"fplll exception canary = {ec} (expect 0)"
  if ec != 0 then IO.eprintln "FAIL: cross-stdlib exception ABI"; return (5 : UInt32)
  match lllReduce basis { withInverse := true } with
  | .error e => IO.eprintln s!"FAIL: reduce error: {e}"; return (1 : UInt32)
  | .ok res =>
    IO.println s!"status  = {res.status}"
    IO.println s!"basis   = {basis}"
    IO.println s!"reduced = {res.reduced}"
    IO.println s!"u       = {res.u}"
    IO.println s!"uInv    = {res.uInv}"
    -- Pure-Lean self-check of BOTH transform identities.
    let okU := matmul res.u basis == res.reduced
    let okUinv := match res.uInv with
      | some ui => matmul ui res.reduced == basis
      | none => false
    IO.println s!"u * basis  == reduced : {okU}"
    IO.println s!"uInv * reduced == basis : {okUinv}"
    if res.status != 0 then IO.eprintln "FAIL: nonzero status"; return (2 : UInt32)
    unless okU do IO.eprintln "FAIL: u * basis != reduced"; return (3 : UInt32)
    unless okUinv do IO.eprintln "FAIL: uInv * reduced != basis"; return (4 : UInt32)
    IO.println "OK"
    return (0 : UInt32)
