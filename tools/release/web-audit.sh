#!/usr/bin/env bash
# Lists native-only code, crates and GPU features in a Bevy project that need a decision before a
# wasm32 (browser) build. It only finds candidates: every hit still has to be classified
# (runtime / test-only / dev-only) by reading the code around it.
#
# Usage: bash web-audit.sh [project-dir]   (default: current directory)
set -u
root="${1:-.}"
cd "$root" || { echo "no such dir: $root" >&2; exit 1; }
[ -f Cargo.toml ] || { echo "no Cargo.toml in $(pwd)" >&2; exit 1; }

if command -v rg >/dev/null 2>&1; then
  search() { rg -n --no-heading -g '*.rs' -e "$1" src 2>/dev/null; }
  search_glob() { rg -n --no-heading -g "$2" -e "$1" . 2>/dev/null; }
else
  search() { grep -rnE --include='*.rs' "$1" src 2>/dev/null; }
  search_glob() { grep -rnE --include="$2" "$1" . 2>/dev/null; }
fi

section() { printf '\n== %s\n' "$1"; }

# Tags each "file:line:text" hit: [test?] when the line sits after the file's first #[cfg(test)]
# (the usual bottom-of-file test module), [dev?] when the path or a cfg names a dev feature.
# Heuristic only: confirm by reading the code.
test_starts="$(mktemp)"
trap 'rm -f "$test_starts"' EXIT
grep -rnE --include='*.rs' '#\[cfg\(test\)\]' src 2>/dev/null \
  | awk -F: '!($1 in m) || $2 < m[$1] { m[$1] = $2 } END { for (f in m) print f ":" m[f] }' > "$test_starts"

annotate() {
  awk -v starts="$test_starts" '
    BEGIN { FS = ":"; while ((getline l < starts) > 0) { split(l, a, ":"); t[a[1]] = a[2] + 0 } }
    {
      text = $0; sub(/^[^:]*:[^:]*:/, "", text)
      if (text ~ /^[ \t]*\/\//) next   # comments and doc comments
      tag = "[runtime?]"
      if (($1 in t) && ($2 + 0) > t[$1]) tag = "[test?]"
      else if ($1 ~ /(^|\/)(dev|tools|bin|examples|benches)(\/|$)/) tag = "[dev?]"
      printf "%-11s %s\n", tag, $0
    }'
}

check() { # label, regex
  local out
  out="$(search "$2" | annotate)"
  if [ -n "$out" ]; then
    printf -- '-- %s\n%s\n' "$1" "$out"
  fi
}

section "Bevy version and features (Cargo.toml)"
grep -nE '^\s*bevy\s*=|default-features|features\s*=|^\[features\]|^\[target' Cargo.toml

section "Crates with web caveats in the wasm32 dependency graph"
# The real wasm graph when the target is installed; otherwise Cargo.lock (includes native-only crates).
deps="$(cargo tree --offline --target wasm32-unknown-unknown --no-default-features -e normal --prefix none 2>/dev/null \
  | sed -E 's/ v[0-9].*//' | sort -u)"
if [ -n "$deps" ]; then
  echo "(source: cargo tree --target wasm32-unknown-unknown --no-default-features)"
  has_dep() { printf '%s\n' "$deps" | grep -qx "$1"; }
else
  echo "(source: Cargo.lock, all targets; run 'rustup target add wasm32-unknown-unknown' for the wasm-only graph)"
  has_dep() { grep -qE "^name = \"$1\"$" Cargo.lock 2>/dev/null || grep -qE "^\s*\"?$1\"?\s*=" Cargo.toml; }
fi
for c in bevy_hanabi bevy_rapier2d bevy_rapier3d avian2d avian3d getrandom rand reqwest ureq tokio \
         async-std rfd dirs directories home arboard copypasta bevy_kira_audio bevy_seedling kira \
         steamworks bevy_remote bevy_brp_extras bevy_egui bevy_framepace notify sysinfo \
         rayon crossbeam libc windows windows-sys winapi objc2 web-time instant; do
  if has_dep "$c"; then
    printf '%s ' "$c"
  fi
done
echo

section "Dev-only features that cannot ship to the web"
grep -nE 'dynamic_linking|file_watcher|embedded_watcher|bevy_remote|bevy_dev_tools|asset_processor|multi_threaded' Cargo.toml

section "Clock (std::time::Instant / SystemTime::now panic on wasm32-unknown-unknown)"
check "Instant / SystemTime" 'std::time::(Instant|SystemTime)|\bInstant::now\(\)|SystemTime::now\(\)|UNIX_EPOCH'

section "Threads and blocking (no OS threads on the web; blocking freezes the page)"
check "threads" 'std::thread|thread::(spawn|scope|sleep)|available_parallelism|rayon::|par_iter\(|crossbeam'
check "blocking waits" 'block_on\(|\.join\(\)|Condvar|recv\(\)|busy|spin_loop|yield_now'

section "Filesystem, environment, processes"
check "fs" 'std::fs|File::(open|create)|read_to_string\(|create_dir|remove_file|rename\('
check "env" 'std::env::(var|var_os|args|temp_dir|current_dir|home_dir)|env!\(|option_env!\('
check "process" 'std::process|Command::new|process::exit|AppExit'
check "net" 'std::net|TcpStream|UdpSocket|reqwest|ureq'

section "OS-specific code (needs a browser branch)"
check "cfg(windows/unix/macos)" 'cfg\((not\()?(windows|unix|target_os)'
check "FFI" 'extern "(C|system)"|#\[link\('

section "Window and input assumptions"
check "window setup" 'WindowResolution|resolution|scale_factor_override|resizable|present_mode|WindowMode|CursorGrabMode|cursor_options|set_cursor|fullscreen|canvas|fit_canvas_to_parent|prevent_default_event_handling'
check "mouse wheel units" 'MouseWheel|MouseScrollUnit|AccumulatedMouseScroll'
check "right/middle click, gamepad" 'MouseButton::(Right|Middle)|Gamepad'

section "Assets"
check "asset loading" 'asset_server\.load|AssetPlugin|AssetMetaCheck|load_folder|embedded_asset!|include_bytes!|include_str!'
if [ -d assets ]; then
  printf -- '-- assets/: %s files, %s\n' "$(find assets -type f | wc -l | tr -d ' ')" "$(du -sh assets | cut -f1)"
  printf -- '-- asset file types: '; find assets -type f | sed 's/.*\.//' | sort | uniq -c | sort -rn | tr '\n' ' '; echo
fi

section "GPU features that need WebGPU or extra limits (verify each on the pinned Bevy version)"
check "compute / storage in Rust" 'ComputePipeline|compute_pipeline|StorageBuffer|storage_buffer|ShaderStorageBuffer|GpuArrayBuffer|ScreenSpaceAmbientOcclusion|AutoExposure|Atmosphere|Meshlet|OcclusionCulling|OrderIndependentTransparency|ScreenSpaceReflections|VolumetricFog|Solari|ParticleEffect|EffectAsset'
search_glob '@compute|var<storage|texture_storage_' '*.wgsl' | sed 's/^/-- wgsl: /'

section "Audio"
check "audio" 'AudioPlayer|AudioSink|PlaybackSettings|AudioSource|Pitch|GlobalVolume|bevy_kira_audio|bevy_seedling'

echo
echo "Classify every hit: runtime / test-only (#[cfg(test)]) / dev-only (feature \"dev\" or src/dev/)."
