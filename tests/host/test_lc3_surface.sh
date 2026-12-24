#!/usr/bin/env bash
# The Launch Control 3 surface, end to end against an emulated device, as
# test_lcxl3_surface.sh does for the XL 3. The emulator follows what a tester
# measured with the probe page on 2026-12-24 (docs/LCXL3_SURFACE.md): header
# byte 16h, identity family 57h, DAW mode comes up on a CUSTOM mode, two encoder
# rows, no faders, no bottom row, and a Function button (CC 66) whose press
# alone changes nothing.
# No apostrophes in this file (the node program is single-quoted).
set -euo pipefail
cd "$(dirname "$0")/../.."
node --input-type=module -e '
import * as S from "./src/shared/lcxl3_surface.mjs";
import { protocolFor } from "./src/shared/lcxl3_protocol.mjs";
import { PAGE_KNOBS } from "./src/shared/param_pages/page_plan.mjs";
const lc = protocolFor("lc3");
let fails = 0;
const eq = (n, g, w) => { const a = JSON.stringify(g), b = JSON.stringify(w);
  if (a !== b) { console.log("FAIL " + n + "\n  got  " + a + "\n  want " + b); fails++; } else console.log("ok   " + n); };
const ok = (n, c) => eq(n, !!c, true);

/* ---- the emulated LC3 ---- */
function device(opts) {
  const o = opts || {};
  const d = { daw: false, mode: 6, text: {}, config: {}, led: {}, shows: [], rel: {}, out: [], asm: null,
              selects: [], wrongHeader: 0, family: o.family || 0x57 };
  const reply = (...m) => d.out.push(m);
  d.send = (pk, cable) => {
    if (cable !== 2) return true;
    for (let i = 0; i < pk.length; i += 4) {
      const cin = pk[i] & 15, n = cin === 5 ? 1 : cin === 6 ? 2 : 3;
      if (cin >= 8) { msg(pk.slice(i + 1, i + 4)); continue; }
      for (let k = 1; k <= n; k++) {
        const b = pk[i + k];
        if (b === 0xF0) d.asm = [b]; else if (d.asm) d.asm.push(b);
        if (b === 0xF7) { sysex(d.asm); d.asm = null; }
      }
    }
    return true;
  };
  function msg([s, a, v]) {
    if (s === 0x9F && a === 12) { if (v && !d.daw) { reply(0x9F, 12, 127); d.daw = true; reply(0xB6, 30, d.mode); } if (!v) d.daw = false; }
    if (!d.daw) return;
    if (s === 0xB7 && a === 30) reply(0xB6, 30, d.mode);
    if (s === 0xB6 && a === 30) { d.selects.push(v); d.mode = v; reply(0xB6, 30, v); }
    if (s === 0xB6 && [69, 72, 73].includes(a)) d.rel[a] = v;
  }
  function sysex(m) {
    if (m[1] === 0x7E) { d.out.push([0xF0,0x7E,0,6,2,0,0x20,0x29,d.family,1,0,1,1,2,12,27,0xF7]); return; }
    if (m[5] !== 0x16) { d.wrongHeader++; return; }
    const c = m[6];
    if (c === 4) { if (m[8] === 0x7F) d.shows.push(m[7]); else d.config[m[7]] = m[8]; }
    if (c === 6) (d.text[m[7]] = d.text[m[7]] || [])[m[8]] = String.fromCharCode(...m.slice(9, -1));
    if (c === 1) d.led[m[8]] = m.slice(9, 12);
  }
  return d;
}

const page = (name, keys) => ({ kind: PAGE_KNOBS, name, level: name, keys });
const getMeta = (k) => ({ type: "float", min: 0, max: 1, label: k === "cutoff" ? "Cutoff" : k });
function controller() {
  return { pages: [page("Filter", ["cutoff"]), page("Osc", ["wave"]), page("Env", ["attack"]), page("LFO", ["rate"]), page("Amp", ["gain"])],
    pageIndex: 0, metaIndex: { getOrGuess: getMeta }, turns: [],
    state: { values: { cutoff: "0.5", wave: "0.5", attack: "0.1", rate: "0.2", gain: "1" } },
    load() {}, tick() {}, goToPage(i) { this.pageIndex = i; },
    onKnobTurn(slot, dir) {
      const k = this.pages[this.pageIndex].keys[slot];
      this.turns.push(k);
      this.state.values[k] = String(Math.round((Number(this.state.values[k]) + dir * 0.01) * 100) / 100);
    } };
}
function rig(opts) {
  const d = device(opts), ctl = controller(), params = {}, logs = [];
  let t = 1000;
  const r = { d, ctl, params, logs };
  r.s = S.createLcxl3Surface({ device: "lc3", now: () => t, send: d.send, log: (l) => logs.push(l), makeController: () => ctl,
    moduleNameOf: (id) => (id === "obxd" ? "OB-Xd" : id), pulsesPerDetentOf: () => 1,
    chainOf: () => ({ slots: [{ synth: "obxd", fx: ["Freeverb"] }, { synth: "DX7" }, {}, {}] }),
    mixer: {
      getSlot: (s, k) => (params[s + k] !== undefined ? params[s + k] : k === "slot:volume" ? "1" : "0"),
      setSlot: (s, k, v) => { params[s + k] = v; return true; },
      getGlobal: () => "0", setGlobal: () => true } });
  r.run = (ms) => { for (let i = 0; i < ms / 16; i++) { t += 16; r.s.tick(); flush(); } };
  function flush() { const q = d.out; d.out = []; for (const m of q) for (let i = 0; i < m.length; i += 3) r.s.feedMidi(m.slice(i, i + 3)); }
  r.midi = (...m) => r.s.feedMidi(m);
  r.press = (cc) => { r.midi(0xB0, cc, 127); r.midi(0xB0, cc, 0); r.run(1000); };
  r.turn = (enc, n) => r.midi(0xBF, 77 + enc, 64 + n);
  r.s.setEnabled(true); r.run(4000);
  return r;
}

/* ---- connecting, and the panel ---- */
{
  const r = rig();
  ok("connected", r.s.present);
  eq("put on DAW Control although DAW mode came up on a custom one", r.d.mode, lc.MODE_CONTROL);
  eq("two encoder rows relative, and no third row asked for", [r.d.rel[69], r.d.rel[72], r.d.rel[73]], [127, 127, undefined]);
  eq("SysEx found to work (family 57h)", r.s.sysexOk, true);
  eq("every SysEx carries the LC3 header", r.d.wrongHeader, 0);
  eq("row 1 is page 1", r.d.text[13], ["S1 OB-Xd: Filter", "Cutoff", lc.BOX_FULL.repeat(4) + lc.BOX_EMPTY.repeat(4) + " 0.50"]);
  eq("row 2 is page 2", r.d.text[21].slice(0, 2), ["S1 OB-Xd: Osc", "wave"]);
  eq("nothing written past the 16 encoders", Object.keys(r.d.text).map(Number).filter((t) => t > 28 && t < 0x35), []);
  eq("no fader readings", [5, 6, 7, 8, 9, 10, 11, 12].filter((t) => r.d.config[t] !== undefined), []);
  eq("no bottom-row LEDs", [45, 46, 47, 48, 49, 50, 51, 52].filter((c) => r.d.led[c] !== undefined), []);

  r.turn(0, 1); r.run(32);
  eq("a turn edits the parameter", r.ctl.state.values.cutoff, "0.51");
  r.press(lc.CC_PAGE_DOWN);
  eq("Page moves two pages, a bank of two rows", r.s.pageIndex, 2);
  r.run(500);
  eq("...and row 1 is page 3", r.d.text[13][0], "S1 OB-Xd: Env");
}

/* ---- Function: Control <-> Mixer ---- */
{
  const r = rig();
  r.press(66);
  eq("Function switches the device to DAW Mixer", r.d.mode, lc.MODE_MIXER);
  r.run(1000);
  eq("the volume encoder reads the slot level", r.d.text[13], ["Mixer", "Slot 1 Volume", lc.BOX_FULL.repeat(7) + lc.BOX_EMPTY + " 0.0 dB"]);
  eq("the fifth top encoder is slot 1 pan", r.d.text[17], ["Mixer", "Slot 1 Pan", "C"]);
  eq("the bottom row is the sends", [r.d.text[21][1], r.d.text[25][1]], ["Slot 1 Send A", "Slot 1 Send B"]);
  eq("the idle screen names the Mixer", r.d.text[0x35].slice(0, 3), ["Mixer: slots 1-4", "Vol1", "Vol2"]);

  const spin = (enc, n) => { for (let i = 0; i < 12; i++) { r.turn(enc, n); r.run(32); } };
  spin(1, -1);
  ok("volume encoder 2 writes slot 2 volume", r.params["1slot:volume"] !== undefined && Number(r.params["1slot:volume"]) < 1);
  spin(4, 1);
  ok("pan encoder 1 writes slot 1 pan", Number(r.params["0slot:pan"]) > 0);
  spin(11, 1);
  ok("Send A encoder 4 writes slot 4 send 1", Number(r.params["3buses:main_send1"]) > 0);
  spin(12, 1);
  ok("Send B encoder 1 writes slot 1 send 2", Number(r.params["0buses:main_send2"]) > 0);
  eq("...and nothing reached the module", r.ctl.turns.length, 0);

  r.press(37);
  eq("button 1 mutes slot 1", r.params["0slot:muted"], "1");
  r.press(42);
  eq("button 6 solos slot 2", r.params["1slot:soloed"], "1");
  r.run(500);
  eq("...and the readings say so", r.d.text[14][0], "Mixer: S2 solo");

  r.press(66);
  eq("Function again: back to DAW Control", r.d.mode, lc.MODE_CONTROL);
  r.run(1000);
  eq("the encoders are the module again", r.d.text[13][1], "Cutoff");
  r.turn(0, 1); r.run(32);
  eq("...and turn it", r.ctl.state.values.cutoff, "0.51");
}

/* ---- a device that switches by itself is left to it ---- */
{
  const r = rig();
  const n = r.d.selects.length;
  r.midi(0xB0, 66, 127); r.midi(0xB0, 66, 0);
  r.midi(0xB6, 30, 1);              /* the device reports Mixer at once */
  r.run(500);
  eq("no select of our own after the device switched", r.d.selects.slice(n), []);
  r.d.mode = 7; r.midi(0xB6, 30, 7); r.run(300);
  r.midi(0xB0, 66, 127); r.run(500);
  eq("Function in a custom mode does nothing", r.d.selects.slice(n), []);
}

/* ---- the wrong device chosen ---- */
{
  const r = rig({ family: 0x48 });
  r.run(3000);
  ok("an XL 3 answering an LC3 surface is named in the log", r.logs.some((l) => /this is a LCXL3, not an LC3: choose LCXL3/.test(l)));
  eq("...and SysEx is not believed", r.s.sysexOk, false);
}

/* ---- the claim ---- */
{
  eq("the LC3 claims its encoders and buttons",
     [lc.claims(0xBF, 13), lc.claims(0xBF, 28), lc.claims(0xBF, 92), lc.claims(0xB0, 44), lc.claims(0xB0, 66), lc.claims(0xB0, 106)],
     [true, true, true, true, true, true]);
  eq("...and none of the XL 3s extra controls",
     [lc.claims(0xBF, 5), lc.claims(0xBF, 29), lc.claims(0xBF, 93), lc.claims(0xB0, 45), lc.claims(0xB0, 116), lc.claims(0xB0, 65)],
     [false, false, false, false, false, false]);
}

if (fails) { console.log(fails + " FAILED"); process.exit(1); }
console.log("PASS");
'
