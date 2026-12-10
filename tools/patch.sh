#!/bin/sh
# Apply the Puyo Puyo 2 4-player link patch. Needs both of your ROMs: the patch's source is
# base.bin = the Mega Drive ROM + epr-17241.ic32 + epr-17240.ic31 from the arcade zip, joined.
# POSIX sh, awk and common tools (od dd head tail gzip mktemp) and unzip.
# Usage:
#   ./patch.sh "Puyo Puyo 2 (Japan) (v1.1).md" puyopuy2.zip puyo2mdlink-vX.Y.bps [out.md]
#   ./patch.sh "Puyo Puyo 2 (Japan) (v1.1).md" puyopuy2.zip --base-only [base.bin]
#     (writes base.bin only, for applying the .bps with a BPS patcher such as RomPatcher.js)
set -eu

BASE_ONLY=0
MD=""
ZIP=""
PATCH=""
OUT=""
for arg in "$@"; do
    case "$arg" in
        --base-only) BASE_ONLY=1 ;;
        *)
            if [ -z "$MD" ]; then MD="$arg"
            elif [ -z "$ZIP" ]; then ZIP="$arg"
            elif [ "$BASE_ONLY" -eq 0 ] && [ -z "$PATCH" ]; then PATCH="$arg"
            elif [ -z "$OUT" ]; then OUT="$arg"
            else echo "Unexpected argument: $arg" >&2; exit 2
            fi ;;
    esac
done
# --base-only after the patch position: the third name was the output
if [ "$BASE_ONLY" -eq 1 ] && [ -n "$PATCH" ]; then
    if [ -n "$OUT" ]; then echo "Unexpected argument: $OUT" >&2; exit 2; fi
    OUT="$PATCH"; PATCH=""
fi
case "$BASE_ONLY:$OUT" in
    1:*.[Bb][Pp][Ss]) echo "Refusing to write base.bin over $OUT (--base-only takes no patch)" >&2; exit 2 ;;
esac

if [ -z "$MD" ] || [ -z "$ZIP" ] || { [ "$BASE_ONLY" -eq 0 ] && [ -z "$PATCH" ]; }; then
    echo "Usage: $0 <md rom> <puyopuy2.zip> <puyo2mdlink-vX.Y.bps> [out.md]" >&2
    echo "       $0 <md rom> <puyopuy2.zip> --base-only [base.bin]" >&2
    exit 2
fi
for f in "$MD" "$ZIP" ${PATCH:+"$PATCH"}; do
    if [ ! -f "$f" ]; then echo "Not found: $f" >&2; exit 1; fi
done
for t in unzip gzip; do
    command -v "$t" >/dev/null 2>&1 || { echo "$t is required" >&2; exit 1; }
done

abs_path() {
    dir=$(dirname -- "$1")
    base=$(basename -- "$1")
    d=$(cd -- "$dir" && pwd -P) || exit 1
    printf '%s/%s\n' "$d" "$base"
}

# CRC32 (zlib, as BPS uses) of stdin, in decimal: the gzip trailer holds it
crc32_of() {
    gzip -1c | tail -c 8 | od -An -tu1 | awk '{printf "%.0f\n", $1 + $2*256 + $3*65536 + $4*16777216; exit}'
}

# Stop unless $1 is the exact ROM the patch was made from (CRC32 in hex, as MAME lists it).
check_base() {
    if [ "$(crc32_of < "$1")" != "$(printf %d "0x$2")" ]; then
        echo "$3 is not the expected ROM (need CRC32 $2)" >&2
        exit 1
    fi
}

MD_ABS=$(abs_path "$MD")
ZIP_ABS=$(abs_path "$ZIP")
ROM_DIR=$(dirname -- "$MD_ABS")
if [ -z "$OUT" ]; then
    if [ "$BASE_ONLY" -eq 1 ]; then OUT="$ROM_DIR/base.bin"
    else OUT="$ROM_DIR/Puyo Puyo 2 (Japan) (v1.1) [4P Link].md"
    fi
fi
OUT_ABS=$(abs_path "$OUT")
if [ "$OUT_ABS" = "$MD_ABS" ] || [ "$OUT_ABS" = "$ZIP_ABS" ]; then
    echo "Refusing to overwrite an input: $OUT_ABS" >&2
    exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
unzip -oqjL "$ZIP_ABS" -d "$TMP/rom"
for f in epr-17241.ic32 epr-17240.ic31; do
    if [ ! -f "$TMP/rom/$f" ]; then echo "Missing $f inside $ZIP" >&2; exit 1; fi
done
check_base "$MD_ABS" 25b7b2aa "$MD (Puyo Puyo 2 (Japan) (v1.1))"
check_base "$TMP/rom/epr-17241.ic32" 1cad1149 "epr-17241.ic32 in $ZIP"
check_base "$TMP/rom/epr-17240.ic31" beecf96d "epr-17240.ic31 in $ZIP"
cat "$MD_ABS" "$TMP/rom/epr-17241.ic32" "$TMP/rom/epr-17240.ic31" > "$TMP/base.bin"

if [ "$BASE_ONLY" -eq 1 ]; then
    mv -f "$TMP/base.bin" "$OUT_ABS"
    echo "base.bin written to $OUT_ABS (apply the .bps to it with a BPS patcher such as RomPatcher.js)"
    exit 0
fi

# Parse the BPS (SourceRead, TargetRead, SourceCopy; what build.py writes), read only the base bytes
# SourceCopy needs, and print the CRC32s then one line per changed run: target offset and the
# run's bytes as printf octal escapes. SourceRead keeps the base byte at the same offset.
PATCH_ABS=$(abs_path "$PATCH")
od -An -tu1 -v "$PATCH_ABS" > "$TMP/patch.od"
od -An -tu1 -v "$TMP/base.bin" > "$TMP/base.od"
awk '
    function varint(   d, s, x) {
        d = 0; s = 1
        while (1) {
            if (p >= n) fail("Truncated BPS varint")
            x = b[p++]; d += (x % 128) * s
            if (x >= 128) return d
            s *= 128; d += s
        }
    }
    function fail(msg) { print msg > "/dev/stderr"; bad = 1; exit 1 }
    function parse(   m, pos, rel, c, k, len, d, j) {
        if (n < 19 || b[0]!=66 || b[1]!=80 || b[2]!=83 || b[3]!=49) fail("Invalid BPS header")
        p = 4
        nsrc = varint(); ndst = varint(); m = varint(); p += m
        pos = 0; rel = 0
        while (p < n - 12) {
            c = varint(); k = c % 4; len = int(c / 4) + 1
            if (pos + len > ndst) fail("BPS action writes past the target size")
            if (k == 0 && pos + len > nsrc) fail("BPS SourceRead past the source size")
            if (k == 1) { if (p + len > n - 12) fail("Truncated BPS TargetRead"); at[na] = p; p += len }
            else if (k == 2) {
                d = varint(); rel += (d % 2) ? -int(d / 2) : int(d / 2)
                if (rel < 0 || rel + len > nsrc) fail("BPS SourceCopy outside the source")
                at[na] = rel
                for (j = 0; j < len; j++) need[rel + j] = 1
                rel += len
            } else if (k == 3) fail("Unsupported BPS action (TargetCopy): not a puyo2mdlink patch")
            kind[na] = k; tpos[na] = pos; tlen[na++] = len
            pos += len
        }
        if (pos != ndst) fail("BPS actions do not cover the target")
        parsed = 1
    }
    FNR == NR { for (i = 1; i <= NF; i++) b[n++] = $i + 0; next }
    !parsed { parse() }
    { for (i = 1; i <= NF; i++) { if ((s + 0) in need) src[s + 0] = $i + 0; s++ } }
    END {
        if (bad) exit 1
        if (!parsed) parse()
        printf "C"
        for (k = 0; k < 3; k++) {   # CRC32s of source, target, patch (little-endian)
            q = n - 12 + 4 * k
            printf " %.0f", b[q] + b[q+1]*256 + b[q+2]*65536 + b[q+3]*16777216   # %.0f: mawk caps %d at 2^31-1
        }
        printf " %d\n", ndst
        line = ""
        for (a = 0; a < na; a++) {
            if (kind[a] == 0) { if (line != "") print line; line = ""; continue }
            if (line == "") line = tpos[a] " "
            for (j = 0; j < tlen[a]; j++)
                line = line sprintf("\\%03o", kind[a] == 1 ? b[at[a] + j] : src[at[a] + j])
        }
        if (line != "") print line
    }
' "$TMP/patch.od" "$TMP/base.od" > "$TMP/runs"

set -- $(head -n 1 "$TMP/runs")
crc_src=$2; crc_dst=$3; crc_bps=$4; ndst=$5
if [ "$(head -c $(($(wc -c < "$PATCH_ABS") - 4)) "$PATCH_ABS" | crc32_of)" != "$crc_bps" ]; then
    echo "$PATCH is corrupt (patch CRC32 mismatch)" >&2; exit 1
elif [ "$(crc32_of < "$TMP/base.bin")" != "$crc_src" ]; then
    echo "$PATCH was not made for these ROMs (base.bin CRC32 $(printf %08x "$crc_src") needed)" >&2; exit 1
fi

head -c "$ndst" "$TMP/base.bin" > "$TMP/out.md"
tail -n +2 "$TMP/runs" | while read -r off esc; do
    printf "$esc" | dd of="$TMP/out.md" bs=1 seek="$off" conv=notrunc 2>/dev/null
done
if [ "$(crc32_of < "$TMP/out.md")" != "$crc_dst" ]; then
    echo "Patched ROM does not match the BPS target CRC32" >&2; exit 1
fi
mv -f "$TMP/out.md" "$OUT_ABS"
echo "Patched ROM written to $OUT_ABS"
