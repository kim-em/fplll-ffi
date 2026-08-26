module

public import Lake

public section

open System Lake DSL

/-! # `FPLLL` build configuration

  Builds the vendored fplll submodule as a shared library (autotools) and a
  C++ bridge object, then links fplll / GMP / MPFR **dynamically**. Dynamic
  linking keeps the LGPL components as separate shared libraries (no static
  relink obligation) and keeps fplll's GMP distinct from Lean's own — see
  the README. -/

def packageRoot : FilePath := __dir__

def fplllSrc     (d : FilePath) : FilePath := d / "vendor" / "fplll"
def fplllInstall (d : FilePath) : FilePath := d / defaultBuildDir / "fplll-install"
def fplllLibDir  (d : FilePath) : FilePath := fplllInstall d / "lib"
def fplllIncDir  (d : FilePath) : FilePath := fplllInstall d / "include"
def fplllReady   (d : FilePath) : FilePath := fplllInstall d / ".ready"

def isOSX : Bool := System.Platform.isOSX

/-- macOS: the platform `c++`; Linux: the toolchain `clang++` with libc++. -/
def cxxDriver : String := if isOSX then "c++" else "clang++"
def stdlibArgs : Array String := if isOSX then #[] else #["-stdlib=libc++"]

/-- System include dirs for GMP / MPFR headers (Homebrew on macOS). -/
def sysIncludeArgs : Array String :=
  if isOSX then #["-I/opt/homebrew/include", "-I/usr/local/include"]
  else #["-I/usr/include"]

/-- The toolchain's own `lib` directory, named ahead of the `-L/usr/lib*`
    dirs on Linux.

    `libleanrt.a` references C++20 libc++ internals — `__atomic_wait_native`,
    `__atomic_notify_one_native`, `__hash_memory` — mangled with the ABI tag of
    the libc++ the toolchain was built with. Ubuntu's `libc++-dev`, which CI
    installs for `-stdlib=libc++`, does not carry those symbols, and a
    command-line `-L` is searched before the driver's own default dirs — so the
    `-L/usr/lib*` entries below would otherwise capture `-lc++` and the link
    would fail with "undefined symbol" references out of `libleanrt.a`.

    The same directory is added as an rpath: linking against the toolchain's
    libc++ is not enough on its own, because the binary records a bare
    `libc++.so.1` and the dynamic loader would otherwise resolve that to
    Ubuntu's copy at run time, turning the link error into an identical
    `symbol lookup error` on startup.

    Resolved by asking the toolchain at config time, so a plain `lake build` on
    Linux works; `-KleanLibDir=...` overrides the probe when `lean` is not on
    `PATH`. -/
def leanLibDirArgs : Array String :=
  if isOSX then #[] else
    match get_config? leanLibDir with
    | some d => #[s!"-L{d}", s!"-Wl,-rpath,{d}"]
    | none =>
      run_io do
        let out ← IO.Process.output { cmd := "lean", args := #["--print-prefix"] }
        if out.exitCode != 0 then
          return (#[] : Array String)
        let d := s!"{out.stdout.trimAscii.toString}/lib"
        return #[s!"-L{d}", s!"-Wl,-rpath,{d}"]

/-- Dynamic-link args: the locally-built fplll plus system GMP/MPFR and the
    C++ runtime, with rpaths so the executable finds them at run time. -/
def runtimeLinkArgs : Array String :=
  let lib := (fplllLibDir packageRoot).toString
  let base := #[s!"-L{lib}", s!"-Wl,-rpath,{lib}"]
  if isOSX then
    base ++ #["-L/opt/homebrew/lib", "-Wl,-rpath,/opt/homebrew/lib",
              "-L/usr/local/lib", "-Wl,-rpath,/usr/local/lib",
              "-lfplll", "-lmpfr", "-lgmp", "-lc++"]
  else
    base ++ leanLibDirArgs ++
            #["-L/usr/lib/x86_64-linux-gnu", "-L/usr/lib/aarch64-linux-gnu",
              "-L/usr/lib64", "-L/usr/lib",
              "-lfplll", "-lmpfr", "-lgmp", "-lc++", "-lpthread"]

package FPLLL where
  moreLinkArgs := runtimeLinkArgs

/-! ## Vendored fplll build (autotools -> shared lib). -/

private def runCmd (cmd : String) (args : Array String) (cwd : FilePath) : IO Unit := do
  let out ← IO.Process.output { cmd, args, cwd := cwd }
  if out.exitCode != 0 then
    throw <| IO.userError
      s!"`{cmd} {" ".intercalate args.toList}` failed (exit {out.exitCode}):\n\
         {out.stdout}\n{out.stderr}"

private def brewPrefix : IO (Option String) := do
  if !isOSX then return none
  let out ← IO.Process.output { cmd := "brew", args := #["--prefix"] }
  return some (if out.exitCode == 0 then out.stdout.trimAscii.toString else "/opt/homebrew")

private def buildFplll (pkgDir : FilePath) : IO Unit := do
  let src := fplllSrc pkgDir
  if !(← (src / "configure.ac").pathExists) then
    runCmd "git" #["submodule", "update", "--init", "--recursive"] pkgDir
  let install := fplllInstall pkgDir
  IO.FS.createDirAll install
  if !(← (src / "configure").pathExists) then
    runCmd "./autogen.sh" #[] src
  let mut cfg := #["--enable-shared", "--disable-static", s!"--prefix={install}"]
  if let some bp ← brewPrefix then
    cfg := cfg ++ #[s!"--with-gmp={bp}", s!"--with-mpfr={bp}"]
  cfg := cfg ++ #["CXXFLAGS=-fPIC -O2"]
  runCmd "./configure" cfg src
  runCmd "make" #["-j4"] src
  runCmd "make" #["install"] src
  IO.FS.writeFile (fplllReady pkgDir) "ready\n"

def fplllTarget (pkg : Package) : FetchM (Job FilePath) := do
  let key ← inputTextFile (pkg.dir / ".gitmodules")
  buildFileAfterDep (fplllReady pkg.dir) key fun _ => buildFplll pkg.dir

/-! ## C++ bridge. -/

def bridgeOTarget (pkg : Package) (fplllReadyJob : Job FilePath) : FetchM (Job FilePath) := do
  let oFile := pkg.dir / defaultBuildDir / "ffi" / "lean_fplll.o"
  let srcJob ← inputTextFile (pkg.dir / "ffi" / "lean_fplll.cpp")
  let deps := Job.collectArray #[srcJob, fplllReadyJob] "bridge inputs"
  buildFileAfterDep oFile deps fun depFiles => do
    let srcFile := depFiles[0]!
    let leanInc := (← getLeanIncludeDir).toString
    compileO oFile srcFile (#[
      "-O2", "-fPIC", "-std=c++17", "-DLEAN_USE_GMP",
      "-I", leanInc,
      "-I", (fplllIncDir pkg.dir).toString
    ] ++ stdlibArgs ++ sysIncludeArgs) cxxDriver

extern_lib fplllffi (pkg) := do
  let name := nameToStaticLib "fplllffi"
  let fplllReadyJob ← fplllTarget pkg
  let oJob ← bridgeOTarget pkg fplllReadyJob
  buildStaticLib (pkg.staticLibDir / name) #[oJob]

/-! ## Lean library and CI canary executable. -/

@[default_target]
lean_lib FPLLL where
  precompileModules := true
  moreLinkArgs := runtimeLinkArgs

lean_exe «fplll-check» where
  root := `Main
  moreLinkArgs := runtimeLinkArgs
