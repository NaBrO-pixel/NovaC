#!/bin/sh
# tests/install/run.sh BUILD DIR: `make install` checks (D-096).
#
# Installs the compiler built in BUILD under DIR/a/usr and DIR/b/usr, then
# checks that:
#   - the installed ncc finds its library without NOVAC_LIB and compiles
#     and runs programs that use core, alloc and std;
#   - the manual page is installed and names every option of --help;
#   - every library file is installed, with fixed modes, and two installs
#     are identical;
#   - an ncc with no library beside it, or with NOVAC_LIB naming an empty
#     directory, fails with a diagnostic instead of crashing.
set -u
B=$1 D=$2
MAKE=${MAKE:-make}
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $*"; }

rm -rf "$D" && mkdir -p "$D/src" || exit 1
for r in a b; do
    $MAKE --no-print-directory BUILD="$B" PREFIX=/usr DESTDIR="$D/$r" install >"$D/install-$r.log" 2>&1 \
        || { cat "$D/install-$r.log"; echo "FAIL: make install"; exit 1; }
done
NCC=$D/a/usr/bin/ncc

# Layout and modes.
[ -x "$NCC" ] && ok || bad "ncc not installed"
want=$(find lib/core lib/alloc lib/std -type f -name '*.nc' | wc -l)
got=$(find "$D/a/usr/lib/novac" -type f -name '*.nc' | wc -l)
[ "$want" -eq "$got" ] && ok || bad "library files: $got installed, $want in lib/"
[ "$(stat -c %a "$NCC")" = 755 ] && ok || bad "ncc mode $(stat -c %a "$NCC")"
odd=$(find "$D/a/usr/lib/novac" -type f ! -perm 0644 | head -1)
[ -z "$odd" ] && ok || bad "library file mode: $odd"
[ -z "$(find "$D/a" -type f ! -path '*/usr/bin/ncc' ! -path '*/usr/lib/novac/*' ! -path '*/usr/share/man/man1/ncc.1')" ] && ok || bad "files outside bin/ncc, lib/novac and the manual page"

# The manual page: installed, and naming every option of `ncc --help`.
MAN=$D/a/usr/share/man/man1/ncc.1
[ "$(stat -c %a "$MAN" 2>/dev/null)" = 644 ] && ok || bad "ncc.1 missing or not mode 644"
page=$(sed -e 's/\\-/-/g' -e 's/\\f[BIRP]//g' "$MAN" 2>/dev/null)
missing=""
for o in $("$D/a/usr/bin/ncc" --help | grep -E '^ +-' | grep -oE -- '(^|[ ,])-{1,2}[A-Za-z][a-z0-9-]*' | tr -d ' ,' | sort -u); do
    printf '%s\n' "$page" | grep -qE -- "(^|[^A-Za-z0-9-])$o([^a-z0-9-]|$)" || missing="$missing $o"
done
[ -z "$missing" ] && ok || bad "ncc.1 does not describe:$missing"
diff -r "$D/a" "$D/b" >/dev/null && ok || bad "two installs differ"

# The installed compiler, with no NOVAC_LIB, from an unrelated directory.
cat > "$D/src/prog.nc" <<'NC'
module prog;
import std.io;
import alloc.vec.{Vec};
import alloc.string.{String};
import std.heap.{Heap};

int main(void) {
    Vec<i64, Heap> v = Vec::<i64, Heap>.with(Heap.new());
    for (i64 i = 1; i <= 4; i++) { v.push(i * i); }
    i64 sum = 0;
    slice<const i64> s = v.as_slice();
    for (usize i = 0; i < s.len; i++) { sum += s[i]; }
    String<Heap> t = String::<Heap>.from("installed", Heap.new());
    io.println("{} {} {:>5}", t, sum, s.len);
    return 0;
}
NC
cd "$D/src" || exit 1
if env -u NOVAC_LIB "$NCC" prog.nc -o prog >compile.log 2>&1; then
    ok
    out=$(./prog)
    [ "$out" = "installed 30     4" ] && ok || bad "program output '$out'"
else
    bad "installed ncc did not compile prog.nc"; cat compile.log
fi
cd - >/dev/null || exit 1

# Without a library: an ncc copied alone, and NOVAC_LIB naming an empty directory.
mkdir -p "$D/alone/bin" "$D/empty"
cp "$NCC" "$D/alone/bin/ncc"
for how in alone empty; do
    if [ $how = alone ]; then
        env -u NOVAC_LIB "$D/alone/bin/ncc" "$D/src/prog.nc" -o "$D/src/x" >"$D/$how.log" 2>&1
    else
        NOVAC_LIB=$D/empty "$NCC" "$D/src/prog.nc" -o "$D/src/x" >"$D/$how.log" 2>&1
    fi
    st=$?
    if [ $st -ne 0 ] && [ $st -lt 128 ] && grep -q "std.io" "$D/$how.log"; then ok
    else bad "no library ($how): status $st"; cat "$D/$how.log"; fi
done

echo "install tests: $pass passed, $fail failed"
[ $fail -eq 0 ]
