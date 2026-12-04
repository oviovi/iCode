#!/usr/bin/env bash
# Patch a PyApp source tree into the launcher iCode ships.
#
# Usage:
#   scripts/cnb/patch_pyapp.sh <pyapp-source-dir>
#
# Two changes, migrated verbatim from .github/workflows/cd.yml:
#
#   1. src/process.rs: tolerate non-UTF-8 subprocess output, which otherwise
#      panics on non-English Windows.
#   2. src/app.rs + src/distribution.rs: launch Chrys through a sibling
#      `chrys-runtime.exe` alias, so process-name cleanup tools
#      (`taskkill /IM python.exe`) cannot match the live interpreter. The alias
#      is created next to the unpacked interpreter, together with its `._pth`,
#      the first time the distribution is materialized.
#
# Every replacement is asserted afterwards: a silent miss would compile a
# launcher whose runtime paths Chrys' own process handling does not know about,
# and the build must fail here rather than on a user's machine.

set -euo pipefail

PYAPP_DIR="${1:-}"
if [ -z "$PYAPP_DIR" ] || [ ! -f "$PYAPP_DIR/Cargo.toml" ]; then
    echo "usage: $0 <pyapp-source-dir>" >&2
    exit 1
fi

fail() {
    echo "error: $*" >&2
    exit 1
}

cd "$PYAPP_DIR"

# ── 1. Non-UTF-8 subprocess output ─────────────────────────────────────
perl -i -pe '
  s/let mut output = String::new\(\);/let mut raw = Vec::new();/;
  s/reader\.read_to_string\(\&mut output\)\?;/reader.read_to_end(\&mut raw)?;/;
  s/Ok\(\(result\?, output\)\)/let output = String::from_utf8_lossy(\&raw).into_owned();\n    Ok((result?, output))/;
' src/process.rs

grep -qF 'let mut raw = Vec::new();' src/process.rs \
    || fail "process.rs: subprocess output buffer was not rewritten"
grep -qF 'reader.read_to_end(&mut raw)?;' src/process.rs \
    || fail "process.rs: read_to_string was not replaced"
grep -qF 'String::from_utf8_lossy(&raw)' src/process.rs \
    || fail "process.rs: output is still decoded as strict UTF-8"

# ── 2. Runtime aliases ─────────────────────────────────────────────────
perl -0pi -e '
  s/pub fn pythonw_path\(\) -> PathBuf \{\n    install_dir\(\)\.join\(installation_pythonw_path\(\)\)\n\}/pub fn pythonw_path() -> PathBuf {\n    install_dir().join(installation_pythonw_path())\n}\n\n#[cfg(windows)]\npub const CHRYS_RUNTIME_EXE: \&str = "chrys-runtime.exe";\n\n#[cfg(any(target_os = "macos", target_os = "linux"))]\npub const CHRYS_RUNTIME_EXE: \&str = "chrys-runtime";\n\n#[cfg(windows)]\npub const CHRYS_RUNTIMEW_EXE: \&str = "chrys-runtimew.exe";\n\n#[cfg(any(windows, target_os = "macos", target_os = "linux"))]\nfn renamed_python_path(original: PathBuf, alias: \&str) -> PathBuf {\n    if let Some(path) = original.parent().map(|parent| parent.join(alias)) {\n        if path.is_file() {\n            return path;\n        }\n        if cfg!(debug_assertions) {\n            eprintln!(\n                "Chrys runtime alias {} is missing; falling back to {}",\n                path.display(),\n                original.display()\n            );\n        }\n    }\n    original\n}\n\n#[cfg(any(windows, target_os = "macos", target_os = "linux"))]\npub fn runtime_python_path() -> PathBuf {\n    renamed_python_path(python_path(), CHRYS_RUNTIME_EXE)\n}\n\n#[cfg(not(any(windows, target_os = "macos", target_os = "linux")))]\npub fn runtime_python_path() -> PathBuf {\n    python_path()\n}\n\n#[cfg(windows)]\npub fn runtime_pythonw_path() -> PathBuf {\n    renamed_python_path(pythonw_path(), CHRYS_RUNTIMEW_EXE)\n}/;
' src/app.rs

perl -0pi -e '
  s/\npub fn run_project\(\) -> Result<\(\)> \{\n    let mut command = python_command\(\&app::python_path\(\)\);\n\n    #\[cfg\(windows\)\]\n    \{\n        if app::is_gui\(\) \{\n            command = python_command\(\&app::pythonw_path\(\)\);\n        \}\n    \}/\n#[cfg(any(windows, target_os = "macos", target_os = "linux"))]\nfn link_or_copy_file(source: \&Path, target: \&Path) -> Result<()> {\n    if target.is_file() {\n        return Ok(());\n    }\n    fs::hard_link(source, target)\n        .or_else(|_| fs::copy(source, target).map(|_| ()))\n        .with_context(|| {\n            format!(\n                "unable to create Chrys runtime alias {} from {}",\n                \&target.display(),\n                \&source.display()\n            )\n        })\n}\n\n#[cfg(windows)]\nfn source_pth_path(source: \&Path) -> Option<std::path::PathBuf> {\n    let executable_pth = source.with_extension("_pth");\n    if executable_pth.is_file() {\n        return Some(executable_pth);\n    }\n\n    let python_pth = source.parent()?.join("python._pth");\n    python_pth.is_file().then_some(python_pth)\n}\n\n#[cfg(any(windows, target_os = "macos", target_os = "linux"))]\nfn ensure_runtime_alias(source: \&Path, alias_name: \&str) -> Result<()> {\n    if source.file_name() == Some(OsStr::new(alias_name)) {\n        return Ok(());\n    }\n    let alias = source\n        .parent()\n        .with_context(|| format!("Chrys runtime alias source has no parent: {}", source.display()))?\n        .join(alias_name);\n    link_or_copy_file(source, \&alias)?;\n\n    #[cfg(windows)]\n    {\n        if let Some(source_pth) = source_pth_path(source) {\n            link_or_copy_file(\&source_pth, \&alias.with_extension("_pth"))?;\n        }\n    }\n\n    Ok(())\n}\n\n#[cfg(any(windows, target_os = "macos", target_os = "linux"))]\nfn ensure_runtime_aliases() -> Result<()> {\n    ensure_runtime_alias(\&app::python_path(), app::CHRYS_RUNTIME_EXE)?;\n    #[cfg(windows)]\n    {\n        let pythonw_path = app::pythonw_path();\n        if pythonw_path.is_file() {\n            ensure_runtime_alias(\&pythonw_path, app::CHRYS_RUNTIMEW_EXE)?;\n        }\n    }\n    Ok(())\n}\n\npub fn run_project() -> Result<()> {\n    let mut command = python_command(\&app::runtime_python_path());\n\n    #[cfg(windows)]\n    {\n        if app::is_gui() {\n            command = python_command(\&app::runtime_pythonw_path());\n        }\n    }/;
  s/\n    FileExt::unlock\(\&lock_file\)/\n    #[cfg(any(windows, target_os = "macos", target_os = "linux"))]\n    ensure_runtime_aliases()?;\n\n    FileExt::unlock(\&lock_file)/;
' src/distribution.rs

# The same assertions .github/workflows/cd.yml runs: a missing declaration or
# an unpatched call site means the alias never gets created at first run.
grep -Eq 'CHRYS_RUNTIME_EXE|CHRYS_RUNTIMEW_EXE' src/app.rs \
    || fail "app.rs: runtime alias constants missing"
grep -qE 'target_os = "macos"' src/app.rs \
    || fail "app.rs: macOS alias branch missing"
grep -qE 'target_os = "linux"' src/app.rs \
    || fail "app.rs: Linux alias branch missing"
grep -qE 'ensure_runtime_aliases' src/distribution.rs \
    || fail "distribution.rs: alias creation not called"
grep -qE 'runtime_python_path' src/distribution.rs \
    || fail "distribution.rs: run_project does not use the runtime alias"
grep -qE 'source_pth_path' src/distribution.rs \
    || fail "distribution.rs: _pth handling missing"
grep -qE 'fs::hard_link' src/distribution.rs \
    || fail "distribution.rs: alias is not linked next to the interpreter"
perl -0ne 'exit(/install_project\(\)\?;.*ensure_runtime_aliases\(\)\?;/s ? 0 : 1)' src/distribution.rs \
    || fail "distribution.rs: aliases are not created after installing the project"
perl -0ne 'exit(/ensure_runtime_aliases\(\)\?;.*FileExt::unlock\(\&lock_file\)/s ? 0 : 1)' src/distribution.rs \
    || fail "distribution.rs: aliases are not created before the install lock is released"

echo "    PyApp patched: UTF-8 tolerant subprocess output, chrys-runtime aliases"
