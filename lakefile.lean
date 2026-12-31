/-
Changed by RatSOL-labs: every archive the build downloads is compared with a SHA-256 written here
before it is unpacked, and Lake no longer downloads this package's own release archive.
-/
import Lake

open Lake DSL System

package cvc5 where
  -- Lake would unpack the release archive without checking it.
  preferReleaseBuild := false

def Lake.unzip (file : FilePath) (dir : FilePath) : LogIO PUnit := do
  IO.FS.createDirAll dir
  proc (quiet := true) {
    cmd := "unzip"
    args := #["-d", dir.toString, file.toString]
  }

def uncompress (file : FilePath) (dir : FilePath) : LogIO PUnit := do
  if Platform.isWindows || Platform.isOSX then
    untar file dir
  else
    unzip file dir

/-- The SHA-256 of `file`, in lowercase hexadecimal, by the system's own command. -/
def sha256 (file : FilePath) : LogIO String := do
  let out ← captureProc <|
    if Platform.isOSX then { cmd := "shasum", args := #["-a", "256", file.toString] }
    else { cmd := "sha256sum", args := #[file.toString] }
  return (out.takeWhile (· != ' ')).toString

/-- Downloads `url` to `file`. If its SHA-256 is not `expected`, deletes it and fails. -/
def downloadChecked (url : String) (file : FilePath) (expected : String) : LogIO PUnit := do
  download url file
  let actual ← sha256 file
  if actual != expected then
    IO.FS.removeFile file
    error s!"the file at {url} is not the one this version of lean-cvc5 was made with, so it was \
      deleted and nothing of it was used.\n  expected SHA-256: {expected}\n  \
      downloaded file:  {actual}\nIf the download was not damaged on the way, the file was replaced \
      after it was published."

def cvc5.url := "https://github.com/abdoo8080/cvc5/releases/download"

def cvc5.version := "cvc5-1.3.2"

def cvc5.os :=
  if Platform.isWindows then "Win64"
  else if Platform.isOSX then "macOS"
  else "Linux"

def cvc5.arch :=
  if Platform.target.startsWith "x86_64" then "x86_64"
  else "arm64"

def cvc5.target := s!"{os}-{arch}-static"

/-- The SHA-256 of the archive of cvc5 for each target. -/
def cvc5.hashes : List (String × String) := [
  ("macOS-arm64-static", "172b6ff70662184725aedf64b0189a870cc7562aca1bad9cd0ec92f682edb3af"),
  ("macOS-x86_64-static", "21fbaac625771a9f5b3c128de74805702eb95c6513c09c339a44d63e0c6d6bca"),
  ("Linux-x86_64-static", "c58214b797c1f276920e09d873977ecd6e7ec929b08a0c1efe5db0bd1e68fdb2"),
  ("Linux-arm64-static", "48ba9a122c2f2b2b66c1670b4a0c957f3d92b0014a733d81bac840fd769041a4")]

/-- Upstream's release of this commit. On Linux, `ffi.o` is taken from it. -/
def ffi.url := "https://github.com/abdoo8080/lean-cvc5/releases/download/25ee3a8"

/-- The archive of that release for each target on Linux, and its SHA-256. -/
def ffi.archives : List (String × String × String) := [
  ("Linux-x86_64-static", "cvc5-x86_64-unknown-linux-gnu.tar.gz",
    "832069ae293791e1b2f3584ee24e8a91354bf54bc242dbde716a6062be94b46e"),
  ("Linux-arm64-static", "cvc5-aarch64-unknown-linux-gnu.tar.gz",
    "18ebe0ddba5a2a8bc2067193c046ca0d4f355cfb4069427d180f7216285ce250")]

open IO.Process in
def generateEnums (cppDir : FilePath) (pkg : NPackage __name__) : IO Unit := do
  let { exitCode, stdout, stderr } ← output {
    cmd := "lean"
    args := #[
      "--run", (pkg.srcDir / "PreBuild.lean").toString,
      -- arguments for `PreBuild.lean` binary: C++ source dir and lean target dir
      cppDir.toString, (pkg.srcDir / "cvc5").toString
    ]
  }
  if 0 < exitCode then
    throw <| .userError s!"C++ to Lean `enum` translation failed with exit code `{exitCode}`:\n\n\
```stdout
{stdout}
```

```stderr
{stderr}
```\
    "

/--
- download cvc5 release files;
- generate/update lean-enumerations.
-/
target cvc5Enums pkg : Unit := do
  let traceFile := pkg.buildDir / "cvc5Enums.trace"
  let cvc5Dir := pkg.dir / s!"cvc5-{cvc5.target}"
  let zipPath := cvc5Dir.addExtension "zip"
  let url := s!"{cvc5.url}/{cvc5.version}/cvc5-{cvc5.target}.zip"
  let some hash := cvc5.hashes.lookup cvc5.target
    | error s!"no SHA-256 is known for the archive of cvc5 for {cvc5.target}"
  -- Not `addPureTrace`: here it has no effect on `getTrace`, so an archive downloaded before the URL or
  -- the hash changed would still count as up to date.
  let trace : BuildTrace := mixTraceArray #[
    .ofHash (pureHash url) s!"url: {url}", .ofHash (pureHash hash) s!"sha256: {hash}"]
  -- NOTE: it is intentional that we RUN the job in the "computing build
  -- jobs" phase, since otherwise we run into a potential race condition due
  -- to the expected `input_file`s not actually existing.
  return pure <| ← buildUnlessUpToDate traceFile trace traceFile do
    downloadChecked url zipPath hash
    if ← cvc5Dir.pathExists then
      IO.FS.removeDirAll cvc5Dir
    uncompress zipPath pkg.dir
    IO.FS.removeFile zipPath
    let includeDir := (cvc5Dir / "include" / "cvc5")
    generateEnums includeDir pkg

input_file ffi.cpp where
  path := "ffi" / "ffi.cpp"
  text := true

/-- `ffi.o` for Linux, from upstream's release: compiling it there needs `clang` and `libc++`. It was
compiled from the `ffi/ffi.cpp` of this commit; a change to that file has no effect on Linux. -/
def prebuiltFfi (pkg : NPackage __name__) : FetchM (Job FilePath) := do
  let some (archive, hash) := ffi.archives.lookup cvc5.target
    | error s!"no release archive of lean-cvc5 is known for {cvc5.target}"
  let url := s!"{ffi.url}/{archive}"
  let oFile := pkg.buildDir / "ffi" / "ffi.o"
  Job.async do
    addPureTrace url "url"
    addPureTrace hash "sha256"
    buildFileUnlessUpToDate' oFile do
      let file := pkg.buildDir / archive
      downloadChecked url file hash
      proc (quiet := true) {
        cmd := "tar"
        args := #["-xzf", file.toString, "-C", pkg.buildDir.toString, "./ffi/ffi.o"]
      }
      IO.FS.removeFile file
    return oFile

target ffi.o pkg : FilePath := do
  if !Platform.isWindows && !Platform.isOSX then return ← prebuiltFfi pkg
  Job.nop.bindM $ fun _ => pkg.afterBuildCacheAsync do
    let srcJob ← ffi.cpp.fetch
    let oFile := pkg.buildDir / "ffi" / "ffi.o"
    let flags := #[
      "-std=c++17",
      "-stdlib=libc++",
      "-DCVC5_STATIC_DEFINE",
      "-DLEAN_EXPORTING",
      "-I", (← getLeanIncludeDir).toString,
      "-I", (pkg.dir / s!"cvc5-{cvc5.target}" / "include").toString,
      "-fPIC"
    ]
    let compiler := if Platform.isWindows then "cc" else "clang"
    buildO (compiler := compiler) oFile srcJob flags

input_file libcadical where
  path := s!"cvc5-{cvc5.target}" / "lib" / nameToStaticLib "cadical" true

input_file libcvc5 where
  path := s!"cvc5-{cvc5.target}" / "lib" / nameToStaticLib "cvc5" true

input_file libcvc5parser where
  path := s!"cvc5-{cvc5.target}" / "lib" / nameToStaticLib "cvc5parser" true

input_file libgmp where
  path := s!"cvc5-{cvc5.target}" / "lib" / nameToStaticLib "gmp" true

input_file libgmpxx where
  path := s!"cvc5-{cvc5.target}" / "lib" / nameToStaticLib "gmpxx" true

input_file libpicpoly where
  path := s!"cvc5-{cvc5.target}" / "lib" / nameToStaticLib "picpoly" true

input_file libpicpolyxx where
  path := s!"cvc5-{cvc5.target}" / "lib" / nameToStaticLib "picpolyxx" true

def libs : Array (Target FilePath) :=
  if Platform.isWindows then
    #[ffi.o, libcadical, libcvc5, libcvc5parser, libgmp, libpicpoly, libpicpolyxx]
  else
    #[ffi.o, libcadical, libcvc5, libcvc5parser, libgmp, libgmpxx, libpicpoly, libpicpolyxx]

@[default_target]
lean_lib cvc5 where
  precompileModules := true
  needs := #[cvc5Enums]
  moreLinkObjs := libs

@[test_driver]
lean_lib cvc5Test where
  globs := #[Glob.submodules `cvc5Test]
