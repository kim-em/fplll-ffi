/*
 * Lean <-> fplll bridge for LLL reduction with transformation matrix.
 *
 * Input crosses as decimal strings (the Lean wrapper stringifies; the C side
 * cannot safely read a big Lean Int's limbs, because the two GMP instances in
 * this process — Lean's static GMP and fplll's — must not realloc each other's
 * memory). Output crosses back binary: each reduced/transform entry becomes a
 * Lean `Int` via `lean_alloc_mpz` (read-only copy of fplll's limbs) or, for
 * word-sized values, the scalar fast path. See README for the marshalling
 * rationale.
 *
 * The result is a flat, self-describing `Array Int`:
 *   [status, rows, cols, hasInverse,
 *    reduced(rows*cols, row-major), u(rows*rows), uInv(rows*rows if hasInverse)]
 */
#include <cstring>
#include <stdexcept>
#include <string>

#include <lean/lean.h>
#include <gmp.h>
#ifdef LEAN_USE_GMP
#include <lean/lean_gmp.h>
#endif
#include <fplll/fplll.h>

using namespace fplll;

/*
 * glibc-compatibility shim: Lean's bundled clang on Linux still references
 * `__libc_csu_init` / `__libc_csu_fini`, removed in glibc 2.34+. fplll has
 * global constructors, so provide weak fallbacks that walk the standard
 * init/fini arrays. No-op on non-glibc platforms.
 */
#if defined(__linux__) && defined(__GLIBC__)
extern "C" {
typedef void (*csu_init_fn)(int, char **, char **);
typedef void (*csu_fini_fn)(void);
extern csu_init_fn __init_array_start[] __attribute__((weak, visibility("hidden")));
extern csu_init_fn __init_array_end[]   __attribute__((weak, visibility("hidden")));
extern csu_fini_fn __fini_array_start[] __attribute__((weak, visibility("hidden")));
extern csu_fini_fn __fini_array_end[]   __attribute__((weak, visibility("hidden")));
__attribute__((weak)) void __libc_csu_init(int argc, char **argv, char **envp) {
  for (size_t i = 0; &__init_array_start[i] != __init_array_end; ++i)
    __init_array_start[i](argc, argv, envp);
}
__attribute__((weak)) void __libc_csu_fini(void) {
  size_t i = (size_t)(__fini_array_end - __fini_array_start);
  while (i-- > 0) __fini_array_start[i]();
}
}
#endif

static lean_object *mk_except_ok(lean_object *x) {
  lean_object *r = lean_alloc_ctor(1, 1, 0);
  lean_ctor_set(r, 0, x);
  return r;
}

static lean_object *mk_except_error(const std::string &msg) {
  lean_object *r = lean_alloc_ctor(0, 1, 0);
  lean_ctor_set(r, 0, lean_mk_string(msg.c_str()));
  return r;
}

/* fplll `mpz_t` entry -> Lean `Int`: scalar fast path, else binary copy. */
static lean_object *entry_to_int(mpz_t &z) {
  if (mpz_fits_slong_p(z))
    return lean_int64_to_int(mpz_get_si(z));
#ifdef LEAN_USE_GMP
  return lean_alloc_mpz(z);          // read-only copy of fplll's limbs
#else
  /* Fallback for a non-GMP Lean build: route through a decimal string. */
  char *s = mpz_get_str(nullptr, 10, z);
  lean_object *o = lean_cstr_to_int(s);
  void (*freefunc)(void *, size_t);
  mp_get_memory_functions(nullptr, nullptr, &freefunc);
  freefunc(s, std::strlen(s) + 1);
  return o;
#endif
}

/* Map the Lean-side Method enum (0..3) to fplll's LLLMethod. */
static LLLMethod to_method(uint8_t m) {
  switch (m) {
    case 1: return LM_PROVED;
    case 2: return LM_HEURISTIC;
    case 3: return LM_FAST;
    default: return LM_WRAPPER;
  }
}

extern "C" LEAN_EXPORT lean_obj_res lean_fplll_lll_reduce(
    size_t rows, size_t cols, b_lean_obj_arg entries,
    double delta, double eta, uint8_t method, uint8_t with_inverse) noexcept {
  try {
    if (lean_array_size(entries) != rows * cols)
      return mk_except_error("entry count does not match rows*cols");

    ZZ_mat<mpz_t> b(static_cast<int>(rows), static_cast<int>(cols));
    ZZ_mat<mpz_t> u(static_cast<int>(rows), static_cast<int>(rows));
    ZZ_mat<mpz_t> uinv;
    bool wantInv = with_inverse != 0;

    for (size_t i = 0; i < rows; ++i)
      for (size_t j = 0; j < cols; ++j) {
        const char *s = lean_string_cstr(lean_array_get_core(entries, i * cols + j));
        if (mpz_set_str(b[static_cast<int>(i)][static_cast<int>(j)].get_data(), s, 10) != 0)
          return mk_except_error(std::string("invalid integer: ") + s);
      }
    u.gen_identity(static_cast<int>(rows));

    int status;
    if (wantInv) {
      uinv.resize(static_cast<int>(rows), static_cast<int>(rows));
      uinv.gen_identity(static_cast<int>(rows));
      status = lll_reduction(b, u, uinv, delta, eta, to_method(method),
                             FT_DEFAULT, 0, LLL_DEFAULT);
    } else {
      status = lll_reduction(b, u, delta, eta, to_method(method),
                             FT_DEFAULT, 0, LLL_DEFAULT);
    }

    size_t outN = 4 + rows * cols + rows * rows + (wantInv ? rows * rows : 0);
    lean_object *arr = lean_alloc_array(outN, outN);
    lean_array_set_size(arr, outN);
    size_t k = 0;
    auto put = [&](lean_object *v) { lean_array_cptr(arr)[k++] = v; };
    put(lean_int64_to_int(status));
    put(lean_int64_to_int(static_cast<int64_t>(rows)));
    put(lean_int64_to_int(static_cast<int64_t>(cols)));
    put(lean_int64_to_int(wantInv ? 1 : 0));
    auto dump = [&](ZZ_mat<mpz_t> &m, int R, int C) {
      for (int i = 0; i < R; ++i)
        for (int j = 0; j < C; ++j)
          put(entry_to_int(m[i][j].get_data()));
    };
    dump(b, static_cast<int>(rows), static_cast<int>(cols));
    dump(u, static_cast<int>(rows), static_cast<int>(rows));
    if (wantInv) dump(uinv, static_cast<int>(rows), static_cast<int>(rows));
    return mk_except_ok(arr);
  } catch (const std::exception &e) {
    return mk_except_error(e.what());
  } catch (...) {
    return mk_except_error("unknown C++ exception");
  }
}

/* C++ exception throw/catch ABI canary: returns 0 on success. */
extern "C" LEAN_EXPORT uint32_t lean_fplll_exception_check(lean_object * /*unit*/) {
  try {
    throw std::runtime_error("canary");
  } catch (const std::exception &e) {
    return std::string(e.what()) == "canary" ? 0u : 1u;
  }
  return 2u;
}
