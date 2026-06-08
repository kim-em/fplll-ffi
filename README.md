# fplll-ffi

Lean 4 FFI bindings for the [fplll](https://github.com/fplll/fplll)
lattice-reduction library. Exposes LLL reduction together with the unimodular
transformation matrix, so a caller can **verify the result** rather than trust
it:

```lean
import FPLLL
open FPLLL

def basis : IntMatrix := #[#[12, -7, 3], #[-5, 40, 11], #[100, 2, -89]]

#eval do
  match lllReduce basis { withInverse := true } with
  | .error e  => IO.eprintln e
  | .ok res =>
    IO.println s!"reduced = {res.reduced}"   -- reduced = U * basis
    IO.println s!"u       = {res.u}"         -- |det U| = 1
    IO.println s!"uInv    = {res.uInv}"      -- basis = uInv * reduced
```

`lllReduce` returns the reduced basis, the transform `U` with `reduced = U *
basis`, and optionally `U⁻¹` with `basis = U⁻¹ * reduced` (both
left-multiplication). This binding performs **no** verification of its own —
checking `U * basis = reduced`, `det U = ±1`, and reducedness is the caller's
job, which is the point: the fast reducer is untrusted and its output is
certified downstream.

fplll itself (release 5.5.0) is a pinned git submodule under `vendor/fplll`,
built from source by the lakefile.

## Building

```
git clone --recurse-submodules https://github.com/kim-em/fplll-ffi
cd fplll-ffi
lake build FPLLL fplll-check
./.lake/build/bin/fplll-check        # reduces a basis and self-checks both transforms
```

System dependencies (matching what CI installs):

| Platform | What you need |
|----------|---------------|
| Linux    | `autoconf automake libtool pkg-config clang libgmp-dev libmpfr-dev libc++-dev libc++abi-dev zstd` |
| macOS    | `autoconf automake libtool pkg-config gmp mpfr zstd` (Homebrew) + Xcode Command Line Tools |

Windows is not yet supported (fplll's autotools build on MSYS2 is a separate
piece of work).

## Linking and licensing

fplll, GMP, and MPFR are all LGPL and are linked **dynamically** as separate
shared libraries; this package's own code is Apache-2.0 (see `LICENSE`). There
is no static-relink obligation to satisfy. The locally-built fplll is installed
under `.lake/build/fplll-install`, and the executables carry an rpath to it
plus the system GMP/MPFR.

### Using `fplll-ffi` as a Lake dependency

Lake does not propagate a dependency's native link arguments to a downstream
package's link step. Consumers that build their own `lean_exe`/`lean_lib`
against `FPLLL` must replicate the runtime link/rpath args (the `-L`/`-rpath`
for the built fplll and system GMP/MPFR, and `-lfplll -lmpfr -lgmp -lc++`); see
`runtimeLinkArgs` in [`lakefile.lean`](lakefile.lean).

## How integers cross the boundary

The process contains **two GMP instances** — Lean's runtime links its own
(static) GMP, and fplll links the system one. A given `mpz_t` may only be
reallocated by the GMP that allocated it, so the two directions are handled
differently:

- **Output (fplll → Lean):** each reduced/transform entry becomes a Lean `Int`
  directly from fplll's GMP limbs via `lean_alloc_mpz` (a read-only copy), with
  a machine-word fast path for small entries. No decimal conversion.
- **Input (Lean → fplll):** entries cross as decimal strings. The Lean side can
  stringify safely; the reverse (reading a big Lean `Int`'s limbs in C) would
  require `lean_extract_mpz_value` into a Lean-GMP-owned target, which the C
  side cannot allocate without risking a cross-allocator realloc.

This requires a Lean built with GMP (the official toolchains are); a decimal
fallback covers non-GMP builds.

## Licence

Apache-2.0 (see [`LICENSE`](LICENSE)). fplll (`vendor/fplll`) is LGPL-2.1+;
GMP and MPFR are LGPL.
