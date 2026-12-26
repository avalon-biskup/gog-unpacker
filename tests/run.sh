#!/bin/bash
# Copyright (C) 2026 avalon-biskup
# SPDX-License-Identifier: GPL-3.0-or-later
# Tests "build/GOG UNPACKER.app" with made-up GOG-style packages. Real Windows installers can be added:
#   tests/run.sh GAME.exe DLC.exe
cd "$(dirname "$0")/.."; BUNDLE="$PWD/build/GOG UNPACKER.app"; EXE=Contents/MacOS/gog-unpacker
W="$(mktemp -d)"; trap 'hdiutil detach -force "$W/disk" >/dev/null 2>&1; chmod -R u+rwx "$W"; rm -rf "$W"' EXIT; n=0; bad=0
ok() { n=$((n+1)); if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; bad=$((bad+1)); sed 's/^/     /' "$W/out"; fi; }
run() { "${CMD[@]}" "$@" > "$W/out" 2>&1; rc=$?; }
CMD=(${ARCH:+arch -$ARCH} "$BUNDLE/$EXE" --unpack)
# make NAME APPNAME [extra postinstall line]
make() {
  local b="$W/b"; rm -rf "$b"; mkdir -p "$b/s/payload/Contents/MacOS" "$b/x/package.pkg"
  head -c 3000000 /dev/urandom > "$b/s/payload/Contents/MacOS/game"; chmod +x "$b/s/payload/Contents/MacOS/game"
  echo loose > "$b/s/payload/loose.txt"; ln -s game "$b/s/payload/Contents/MacOS/link"
  # Same steps as the script in real GOG packages (2019). ${TYPE-game}: empty = older script without a type.
  { cat <<P
#!/bin/bash
gog_bundle_name="$2"
${TYPE-gog_installer_type="game"}
gog_bundle_location=\`echo /nonexistent/\`
$3
P
  cat <<'P'
gog_full_path="${gog_bundle_location}${gog_bundle_name}"
if [ "$gog_installer_type" = game ] && [ -d "${gog_full_path}" ]; then
   ret=`true "set question to display dialog \"${gog_full_path} already exists\" default button 2"`
   rm -rf "${gog_full_path}"
fi
mkdir -p "${gog_full_path}"
if [ "$gog_installer_type" = game ]; then mv payload/* "${gog_full_path}"; else cp -rf payload/* "${gog_full_path}"; fi
echo late > "${gog_full_path}/late.txt"
xattr -r -d com.apple.quarantine "${gog_full_path}"
chown -R "$USER":staff "${gog_full_path}"
exit 0
P
  } > "$b/s/postinstall"
  (cd "$b/s"; { echo ./postinstall; find ./payload; } | cpio -o 2>/dev/null | gzip > ../x/package.pkg/Scripts)
  mkdir -p "$(dirname "$W/$1")"; (cd "$b/x"; xar --compression ${COMP:-none} -cf "$W/$1" package.pkg)
}
clean() { ! ls -d "$1"/.pkg2app-* >/dev/null 2>&1; }

make a/one.pkg "Game One.app"; A="$W/a/Game One.app"
run "$W/a/one.pkg";                 ok "unsigned package is refused" '[ $rc = 1 ] && [ ! -e "$A" ]'
run --trust "$W/a/one.pkg";         ok "unpacks next to the package" '[ $rc = 0 ] && cmp -s "$A/Contents/MacOS/game" "$W/b/s/payload/Contents/MacOS/game" && [ -L "$A/Contents/MacOS/link" ] && [ -x "$A/Contents/MacOS/game" ]'
                                    ok "loose files end up in Contents" '[ "$(ls "$A")" = Contents ] && [ -f "$A/Contents/loose.txt" ] && [ -f "$A/Contents/late.txt" ]'
                                    ok "temporary folder is removed" 'clean "$W/a"'
touch "$A/Contents/mine"
run --trust "$W/a/one.pkg";         ok "existing game is left alone" '[ $rc = 1 ] && [ -e "$A/Contents/mine" ]'
run --trust --merge "$W/a/one.pkg"; ok "a full game is never merged (GOG's script would delete it)" '[ $rc = 1 ] && [ -e "$A/Contents/mine" ]'
TYPE= make o/old.pkg "Game One.app"; run --trust --merge --to "$W/a" "$W/o/old.pkg"; ok "merge with an older script" '[ $rc = 0 ] && [ -e "$A/Contents/mine" ]'
TYPE='gog_installer_type="dlc"' make d/dlc.pkg "Game One.app"; echo big > "$W/d/pad"
run --trust --to "$W/a" "$W/d/dlc.pkg"; ok "DLC is added to its game without asking" '[ $rc = 0 ] && [ -e "$A/Contents/mine" ] && grep -q "Added to" "$W/out"'
run --trust "$W/d/dlc.pkg"; ok "Mac DLC without its game is refused" '[ $rc = 1 ] && [ ! -e "$W/d/Game One.app" ] && clean "$W/d"'
mkdir -p "$W/q/1" "$W/q/2" "$W/q/out"; cp "$W/d/dlc.pkg" "$W/q/1"; make q/2/game.pkg "Game One.app"
run --trust --to "$W/q/out" "$W/q/1" "$W/q/2"; ok "Mac DLC waits for its game in a batch" '[ $rc = 0 ] && grep -q "Waiting for its game" "$W/out"'
D="$W/it's \$HOME \"odd\" \`x\` é"; mkdir "$D"
run --trust --to "$D" "$W/a/one.pkg"; ok "folder with odd characters" '[ $rc = 0 ] && [ -f "$D/Game One.app/Contents/MacOS/game" ]'
make f/fail.pkg "Game One.app" 'mkdir -p "${gog_bundle_location}${gog_bundle_name}"; exit 3'; mkdir -p "$W/f/Game One.app/Contents/MacOS"; touch "$W/f/Game One.app/Contents/mine"
run --trust --replace "$W/f/fail.pkg"; ok "failed setup restores the old copy" '[ $rc = 1 ] && [ -e "$W/f/Game One.app/Contents/mine" ] && [ "$(ls "$W/f" | wc -l)" -eq 2 ] && clean "$W/f"'
COMP=gzip make z/z.pkg "Z.app"; cp "$W/b/s/payload/Contents/MacOS/game" "$W/z/want"; run --trust "$W/z/z.pkg"; ok "compressed package" '[ $rc = 0 ] && cmp -s "$W/z/Z.app/Contents/MacOS/game" "$W/z/want"'
mkdir "$W/t"; head -c 2000000 "$W/a/one.pkg" > "$W/t/t.pkg"; run --trust "$W/t/t.pkg"; ok "truncated download is caught" '[ $rc = 1 ] && grep -q incomplete "$W/out" && [ "$(ls -A "$W/t")" = t.pkg ]'
mkdir "$W/c"; cp "$W/a/one.pkg" "$W/c/c.pkg"; printf XXXX | dd of="$W/c/c.pkg" bs=1 seek=1500000 conv=notrunc 2>/dev/null; run --trust "$W/c/c.pkg"; ok "flipped bytes are caught" '[ $rc = 1 ] && grep -q damaged "$W/out" && [ "$(ls -A "$W/c")" = c.pkg ]'
mkdir "$W/n"; echo hi > "$W/n/n.pkg"; run "$W/n/n.pkg"; ok "not a package" '[ $rc = 1 ]'
make m/x/1.pkg "One.app"; make m/y/2.pkg "Two.app"; make m/3.pkg "Three.app"; echo junk > "$W/m/y/bad.pkg"; mkdir "$W/out.d"
run --trust --to "$W/out.d" "$W/m"; ok "batch: folder, one bad file doesn't stop the rest" '[ $rc = 1 ] && [ "$(ls "$W/out.d" | wc -l)" -eq 3 ]'

# --- Found by the audit of 26 Dec 2026. A small disk image gives a full disk and a Trash of its own.
hdiutil create -quiet -size 60m -fs HFS+ -volname pkg2app-test "$W/disk.dmg" 2>/dev/null && mkdir "$W/disk" && hdiutil attach -nobrowse -mountpoint "$W/disk" "$W/disk.dmg" >/dev/null 2>&1
V="$W/disk"
later() { "${CMD[@]}" "$@" > "$W/out" 2>&1 & pid=$!; sleep 2; kill -TERM $pid; s=$SECONDS; wait $pid; rc=$?; took=$((SECONDS-s)); }
make r/r.pkg "R.app"; mkdir -p "$V/R.app/Contents/MacOS"; touch "$V/R.app/Contents/mine"
run --trust --replace --to "$V" "$W/r/r.pkg"; ok "replace gives a fresh copy, old one out of the way" '[ $rc = 0 ] && [ ! -e "$V/R.app/Contents/mine" ] && [ -f "$V/R.app/Contents/MacOS/game" ] && [ "$(ls "$V")" = R.app ]'
make s/s.pkg "S.app" 'trap : TERM; mkdir -p "${gog_bundle_location}${gog_bundle_name}"; for i in $(seq 1 30); do sleep 1; done'; mkdir -p "$W/s/S.app/Contents/MacOS"; touch "$W/s/S.app/Contents/mine"
later --trust --replace "$W/s/s.pkg"; ok "stopping a stubborn script works and restores the old copy" '[ $took -lt 9 ] && [ -e "$W/s/S.app/Contents/mine" ] && [ "$(ls "$W/s" | wc -l)" -eq 2 ] && clean "$W/s"'
make i/i.pkg "I.app"; (cd "$W/b/s"; sed -i '' 's/^gog_bundle_location=.*/  gog_bundle_location="\/nonexistent\/"/' postinstall; { echo ./postinstall; find ./payload; } | cpio -o 2>/dev/null | gzip > ../x/package.pkg/Scripts; cd ../x; xar --compression none -cf "$W/i/i.pkg" package.pkg)
run --trust "$W/i/i.pkg"; ok "indented location line is redirected" '[ $rc = 0 ] && [ -d "$W/i/I.app" ]'
(cd "$W/b/s"; printf 'gog_bundle_name="I.app"\ntouch "%s/ran"\n' "$W" > postinstall; { echo ./postinstall; find ./payload; } | cpio -o 2>/dev/null | gzip > ../x/package.pkg/Scripts; cd ../x; xar --compression none -cf "$W/i/j.pkg" package.pkg)
run --trust --to "$V" "$W/i/j.pkg"; ok "script that can't be redirected isn't run" '[ $rc = 1 ] && [ ! -e "$W/ran" ]'
make l/l.pkg "L.app" "# caf$(printf '\351')"; mkdir "$W/l/日本"; run --trust --to "$W/l/日本" "$W/l/l.pkg"; ok "script that isn't UTF-8" '[ $rc = 0 ] && [ -d "$W/l/日本/L.app" ]'
make ro/ro.pkg "RO.app"; mkdir "$W/b/s/junk"; touch "$W/b/s/junk/f"; chmod 555 "$W/b/s/junk"; (cd "$W/b/s"; { echo ./postinstall; find ./payload ./junk; } | cpio -o 2>/dev/null | gzip > ../x/package.pkg/Scripts; cd ../x; xar --compression none -cf "$W/ro/ro.pkg" package.pkg); chmod 755 "$W/b/s/junk"
run --trust "$W/ro/ro.pkg"; ok "read-only folders don't stay behind" '[ $rc = 0 ] && clean "$W/ro"'
mkdir "$W/ro/.pkg2app-old" "$W/ro/.pkg2app-new"; touch -t 202001010000 "$W/ro/.pkg2app-old"; run --trust --replace --to "$W/ro" "$W/i/j.pkg"; ok "old leftovers are swept, recent ones aren't" '[ ! -e "$W/ro/.pkg2app-old" ] && [ -e "$W/ro/.pkg2app-new" ]'
TYPE='gog_installer_type="dlc"' make full/dlc.pkg "R.app"; mkfile -n 1m "$V/x"; rm "$V/x"
free=$(df -k "$V" | awk 'NR==2{print $4}'); dd if=/dev/zero of="$V/fill" bs=1k count=$((free-5000)) 2>/dev/null
run --trust --to "$V" "$W/full/dlc.pkg"; ok "DLC that doesn't fit is refused" '[ $rc = 1 ] && [ -f "$V/R.app/Contents/MacOS/game" ] && clean "$V"'
rm "$V/fill"; make h/h.pkg "R.app" "dd if=/dev/zero of='$V/fill' bs=1m 2>/dev/null; dd if=/dev/zero of='$V/fill2' bs=512 2>/dev/null; echo noise; exit 1"; touch "$V/R.app/Contents/mine"
export CFFIXED_USER_HOME="$V/home"; mkdir "$V/home"; run --trust --replace --to "$V" "$W/h/h.pkg"; unset CFFIXED_USER_HOME
ok "disk (and log) full: no crash, old copy restored" '[ $rc = 1 ] && [ -e "$V/R.app/Contents/mine" ] && [ ! -e "$V/R (previous).app" ] && clean "$V"'; rm -f "$V"/fill*

# Windows engine, with a stand-in for innoextract: each fake .exe names a title, ids and a folder of files.
cp -R "$BUNDLE" "$W/Stub.app"; clang -arch x86_64 -arch arm64 -mmacosx-version-min=11.0 -w -fobjc-arc tests/stand-in.m -framework Foundation -o "$W/Stub.app/Contents/Resources/innoextract/bin/innoextract"
OLD=("${CMD[@]}"); CMD=(${ARCH:+arch -$ARCH} "$W/Stub.app/$EXE" --unpack)
exe() { mkdir -p "$W/w.in" "$W/src.$1"; printf '%s\n' "$2" "$3" "$4" "$W/src.$1" "$5" > "$W/w.in/setup_$1.exe"; }
exe game "Game" 1 1; mkdir "$W/src.game/saves"; echo v1 > "$W/src.game/game.exe"; echo {} > "$W/src.game/goggame-1.info"; echo precious > "$W/src.game/saves/s1"
exe dlc "Game - DLC" 2 1; mkdir "$W/src.dlc/mods"; echo v2 > "$W/src.dlc/game.exe"; echo d > "$W/src.dlc/mods/dlc"; echo {} > "$W/src.dlc/goggame-2.info"; echo file > "$W/src.dlc/saves"
mkdir "$V/other" "$V/lib" "$V/mods"; run --to "$V/other" "$W/w.in/setup_game.exe"; ok "Windows game (stand-in)" '[ $rc = 0 ] && [ "$(cat "$V/other/Game/game.exe")" = v1 ]'
ln -s "$V/other/Game" "$V/lib/Game"; ln -s "$V/mods" "$V/other/Game/mods"; run --to "$V/lib" "$W/w.in/setup_dlc.exe"
ok "DLC goes through links to game and mods folders" '[ $rc = 0 ] && [ -L "$V/lib/Game" ] && [ -L "$V/other/Game/mods" ] && [ -f "$V/mods/dlc" ] && [ "$(cat "$V/lib/Game/game.exe")" = v2 ] && [ -f "$V/lib/Game/goggame-1.info" ]'
ok "what a DLC replaces is kept in the Trash" '[ "$(ls "$V/lib")" = Game ] && find "$V/.Trashes/$UID" -name s1 | grep -q . && find "$V/.Trashes/$UID" -name game.exe | grep -q .'
exe miss "Miss" 3 3 missing; echo a > "$W/src.miss/a"; run --to "$V/lib" "$W/w.in/setup_miss.exe"; ok "missing files are caught" '[ $rc = 1 ] && [ ! -e "$V/lib/Miss" ]'
exe slow "Slow" 4 4 slow; echo a > "$W/src.slow/a"; later --to "$V/lib" "$W/w.in/setup_slow.exe"; ok "Stop installs nothing" '[ $rc = 1 ] && [ ! -e "$V/lib/Slow" ] && clean "$V/lib"'
exe esc "Esc" 5 5 escape; echo a > "$W/src.esc/a"; xattr -w com.apple.quarantine "0081;00000000;Test;" "$W/w.in/setup_esc.exe"; run --to "$V/lib" "$W/w.in/setup_esc.exe"
ok "unpacker can't write outside its folder" '[ ! -e "$W/w.in/escaped" ] && [ -f "$V/lib/Esc/a" ]'
ok "unpacker can't start other programs" '[ -f "$V/lib/Esc/a" ] && [ ! -e "$V/lib/Esc/spawned" ]'
ok "files from a downloaded .exe stay marked as downloaded" 'xattr "$V/lib/Esc/a" | grep -q quarantine'
CMD=("${OLD[@]}")

echo '__attribute__((constructor)) static void f(void) { __builtin_printf("INJECTED\n"); }' | clang -dynamiclib -arch x86_64 -arch arm64 -mmacosx-version-min=11.0 -x c - -o "$W/inject.dylib"
DYLD_INSERT_LIBRARIES="$W/inject.dylib" "$BUNDLE/$EXE" --unpack /nonexistent > "$W/out" 2>&1; ok "other code can't be loaded into the app" '! grep -q INJECTED "$W/out"'

if [ $# -ge 2 ]; then
  mkdir "$W/w" "$W/w2"; run --to "$W/w" "$2"; ok "DLC without its game is refused" '[ $rc = 1 ] && [ -z "$(ls -A "$W/w")" ]'
fi
if [ $# -ge 1 ]; then
  mkdir -p "$W/g"; run --to "$W/g" "$1"; ok "Windows game" '[ $rc = 0 ] && ls "$W/g"/*/goggame-*.info >/dev/null && [ ! -e "$W"/g/*/app ] && clean "$W/g"'
  head -c 900000 "$1" > "$W/setup_cut.exe"; run --to "$W/g" "$W/setup_cut.exe"; ok "truncated Windows installer is caught" '[ $rc = 1 ] && clean "$W/g"'
fi
echo "$((n-bad)) of $n passed"; [ $bad = 0 ]
