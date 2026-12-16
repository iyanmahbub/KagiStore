#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUILD="$(mktemp -d /tmp/kagistore-signing-smoke.XXXXXX)"
trap 'rm -rf "$BUILD"' EXIT
CORE=()
NATIVE=()
ZLIB_CFLAGS=()
for candidate in /usr/local/include/node /usr/include; do
    if [[ -f "$candidate/zlib.h" ]]; then ZLIB_CFLAGS+=("-I$candidate"); break; fi
done
ZLIB_LIBS=(-lz)
if [[ ! -f "$(gcc -print-file-name=libz.so)" && ! -f "$(gcc -print-file-name=libz.dylib)" ]]; then
    ZLIB_LIBS=(-Wl,-l:libz.so.1)
fi

compile_tree() {
    local source_dir="$1" include_dir="$2" prefix="$3" output_array="$4"
    local source object
    for source in "$source_dir"/*.c; do
        object="$BUILD/${prefix}-$(basename "${source%.c}").o"
        printf 'CC %s\n' "${source#"$ROOT"/}"
        gcc -D_GNU_SOURCE -std=c11 -Wall -Wextra -Werror -Wno-unused-parameter -Wno-sign-compare \
            "${ZLIB_CFLAGS[@]}" -I"$include_dir" -I"$source_dir" -c "$source" -o "$object"
        if [[ "$output_array" == CORE ]]; then CORE+=("$object"); else NATIVE+=("$object"); fi
    done
}

compile_tree "$ROOT/Sources/KagiCoreC" "$ROOT/Sources/KagiCoreC/include" core CORE
compile_tree "$ROOT/Sources/Native/SigningCore" "$ROOT/Sources/Native/SigningCore/include" native NATIVE

gcc -r "${CORE[@]}" -o "$BUILD/core-combined.o"
gcc -r "${NATIVE[@]}" -o "$BUILD/native-combined.o"
gcc -r "$BUILD/core-combined.o" "$BUILD/native-combined.o" -o "$BUILD/engines-combined.o"

nm -g --defined-only "$BUILD/core-combined.o" | awk '{print $NF}' | sort -u > "$BUILD/core-symbols.txt"
nm -g --defined-only "$BUILD/native-combined.o" | awk '{print $NF}' | sort -u > "$BUILD/native-symbols.txt"
nm -g --defined-only "$BUILD/engines-combined.o" | awk '{print $NF}' | sort > "$BUILD/all-symbols.txt"
if grep -Ev '^kagi_core_' "$BUILD/core-symbols.txt"; then echo 'Core symbol prefix violation' >&2; exit 1; fi
if grep -Ev '^kagi_native_sign_' "$BUILD/native-symbols.txt"; then echo 'Native symbol prefix violation' >&2; exit 1; fi
if [[ "$(sort -u "$BUILD/all-symbols.txt" | wc -l | tr -d ' ')" != "$(wc -l < "$BUILD/all-symbols.txt" | tr -d ' ')" ]]; then echo 'Duplicate global symbols found' >&2; exit 1; fi
printf 'LINK relocatable engines: OK (Core=%s Native=%s; 0 duplicates)\n' "$(wc -l < "$BUILD/core-symbols.txt" | tr -d ' ')" "$(wc -l < "$BUILD/native-symbols.txt" | tr -d ' ')"

for test_source in smoke.c native_smoke.c combined_smoke_main.c; do
    printf 'CC Tests/KagiCoreCTests/%s\n' "$test_source"
    gcc -D_GNU_SOURCE -std=c11 -Wall -Wextra -Werror "${ZLIB_CFLAGS[@]}" -I"$ROOT/Sources/KagiCoreC/include" \
        -I"$ROOT/Sources/Native/SigningCore/include" -I"$ROOT/Sources/KagiCoreC" \
        -I"$ROOT/Sources/Native/SigningCore" -c "$ROOT/Tests/KagiCoreCTests/$test_source" \
        -o "$BUILD/${test_source%.c}.o"
done
printf '%s\n' 'LINK combined Core + Native C smoke binary'
gcc -std=c11 -Wall -Wextra -Werror "${CORE[@]}" "${NATIVE[@]}" \
    "$BUILD/smoke.o" "$BUILD/native_smoke.o" "$BUILD/combined_smoke_main.o" \
    "${ZLIB_LIBS[@]}" -o "$BUILD/combined-smoke"
printf '%s\n' 'RUN combined Core + Native C smoke binary'
"$BUILD/combined-smoke"
