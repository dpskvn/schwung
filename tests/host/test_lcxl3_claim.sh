#!/usr/bin/env bash
# What the LCXL3 and the LC3 own on the wire is decided twice: by the shim
# (lcxl3_claim.h) and by shadow_ui (lcxl3_protocol.mjs claims). Disagreeing is
# silent: a knob that also plays Move, or one that never arrives. So both are
# run over every status and data byte, for both devices, and compared. Also
# pinned: the cables, and that the shim and the UI select each device's map
# rather than the E16's.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/t.c" <<'C'
#include <stdio.h>
#include <string.h>
#include "lcxl3_claim.h"
int main(int argc, char **argv) {
    int lc3 = argc > 1 && strcmp(argv[1], "lc3") == 0;
    for (int s = 0x80; s < 0x100; s++) for (int d = 0; d < 128; d++) {
        if (lc3 ? lc3_claims_msg(1, s, d) : lcxl3_claims_msg(1, s, d)) printf("%d %d\n", s, d);
    }
    for (int s = 0x80; s < 0x100; s++) for (int d = 0; d < 128; d++)
        if (lcxl3_claims_msg(0, s, d) || lc3_claims_msg(0, s, d)) { puts("claims while off"); return 1; }
    for (int c = 0; c < 16; c++) {
        if (surface_cable_ok(SURFACE_CLAIM_NONE, c)) return 2;
        if (surface_cable_ok(SURFACE_CLAIM_E16, c) != (c == 2)) return 3;
        if (surface_cable_ok(SURFACE_CLAIM_LCXL3, c) != (c == 2 || c == 3)) return 4;
        if (surface_cable_ok(SURFACE_CLAIM_LC3, c) != (c == 2 || c == 3)) return 4;
    }
    return 0;
}
C
cc -I src/host "$tmp/t.c" -o "$tmp/t"
total=""
for dev in lcxl3 lc3; do
    "$tmp/t" "$dev" > "$tmp/c.txt"
    node --input-type=module -e '
import { protocolFor } from "./src/shared/lcxl3_protocol.mjs";
const claims = protocolFor(process.argv[1]).claims;
for (let s = 0x80; s < 0x100; s++) for (let d = 0; d < 128; d++) if (claims(s, d)) console.log(s + " " + d);
' "$dev" > "$tmp/js.txt"
    [ -s "$tmp/c.txt" ] || { echo "FAIL: the header claims nothing for $dev"; exit 1; }
    diff "$tmp/c.txt" "$tmp/js.txt" || { echo "FAIL: the shim and the UI claim different $dev messages"; exit 1; }
    total="$total $dev=$(wc -l < "$tmp/c.txt" | tr -d ' ')"
done
# The flat XL 3 exports are the XL 3 entry, as they always were.
node --input-type=module -e '
import * as P from "./src/shared/lcxl3_protocol.mjs";
const x = P.protocolFor("lcxl3");
for (let s = 0x80; s < 0x100; s++) for (let d = 0; d < 128; d++) if (P.claims(s, d) !== x.claims(s, d)) { console.log("flat claims drifted"); process.exit(1); }
' || { echo "FAIL: the flat XL 3 claims differ from protocolFor(lcxl3)"; exit 1; }
tr -s ' \n' ' ' < src/schwung_shim.c | grep -q 'external_surface == SURFACE_CLAIM_LCXL3 ? lcxl3_claims_msg(1, st, e_d1) : shadow_control->external_surface == SURFACE_CLAIM_LC3 ? lc3_claims_msg(1, st, e_d1) : e16_claims_msg(1, st, e_d1)' \
  || { echo "FAIL: the shim does not pick each device's claim"; exit 1; }
grep -q 'surface_cable_ok(shadow_control->external_surface, cable)' src/schwung_shim.c || { echo "FAIL: the shim does not gate on the surface cables"; exit 1; }
grep -q 'host_external_surface(externalSurfaceMode === 4 ? 3 : externalSurfaceMode === 3 ? 2' src/shadow/shadow_ui.js || { echo "FAIL: the UI never selects the LCXL3 / LC3 claims"; exit 1; }
grep -q 'val = (val == 2 || val == 3) ? val' src/shadow/shadow_ui.c || { echo "FAIL: shadow_ui.c folds the LC3 claim into the E16 one"; exit 1; }
# shadow_ui sends every cable but 2 to the INTERNAL handler.
[ "$(grep -c 'shadow_ui_midi_publish(e_head, st, e_d1, e_d2)' src/schwung_shim.c)" = 2 ] && grep -q 'e_head = (uint8_t)(0x20 | cin)' src/schwung_shim.c \
  || { echo "FAIL: a surface on cable 3 would be dispatched as Move's own controls"; exit 1; }
echo "PASS: shim and UI claim the same messages:$total"
