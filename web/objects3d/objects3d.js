// IVIS 3D objects view.
//
// Draws the detected objects around one vehicle or one infra (RSU) with three.js.
// Flutter (lib/view/components/objects3d/objects3d_view_web.dart) mounts a view into a
// platform-view <div> and sends one JSON frame per poll (about once a second). This module
// only draws: it interpolates between frames, follows the device with the camera and shows
// the labels, the HUD and the camera buttons. All text comes from Flutter (translated there).
//
// Frame coordinates: x = east, y = north in metres from a session origin chosen by Flutter;
// yaw in radians, east = 0, counter-clockwise (as KIAPI and the simulator send it; Flutter turns
// the compass bearings of ETRI's vehicles into it, objects3d_types.dart). three.js uses
// x = east, y = up, z = south, so a point (x, y) is drawn at (x, 0, -y) and rotation.y = yaw
// turns the model's +X axis (its front) to the heading.
//
// Models: photo models (models/*.bin.gz + *.jpg, built offline from six photos per object, see
// "photo models" below) are drawn as soon as they have loaded; until then, or if a file fails,
// the procedural models built here in code are drawn. The own vehicle is an IONIQ 5. A detected
// object gets a model by its type: a car is one of five sedans (Kia K3, K4, K5, K7, K8) picked
// from the object id and scaled to the measured length, every truck a Hyundai Porter II flatbed
// (kept in proportion, so a long truck is drawn shorter than measured), a bus a Hyundai Elec City, a two-wheeler a
// motorcycle with its rider, a pedestrian a walking man with a backpack. The sensors do not
// report colours; every type keeps the colours of its photos. The RSU is a pole with a camera,
// a small box and a cabinet. Types without a known shape are drawn as a see-through box of the
// measured size.

import * as THREE from './three.module.min.js';

const COLORS = {
  background: 0xe8edf2,
  // plain grey ground wherever no map has anything (user decision 2026-12-11): between the
  // roads of the map tiles and where there are no tiles; nothing is guessed on it
  ground: 0xc4cbd3,
  ring: 0xf6f8fb,
  ego: 0x2f63a8, // marks under the own vehicle (disc, heading strip)
  egoPaint: '#aeb3b9', // the own vehicle: silver grey as in the reference photos
  rsuBase: 0x156082,
  ribbon: '47,128,237',
};

const RING_RADII = [10, 20, 30, 50];
// Every object on screen is marked: the nearest ones that fit get a label, the others a dot in
// the colour of their type. Objects outside the picture get an arrow at its edge.
const MAX_LABELS = 24;
const LABEL_RANGE_M = 150;
const MAX_DOTS = 200;
const MAX_EDGE_ARROWS = 8;
const EDGE_RANGE_M = 60;
// "Show all" camera: objects up to this far from the device are brought into the picture; the
// picture is framed anew only when an object leaves it or it has become much too wide.
const FIT_RANGE_M = 160;
const FIT_LOOSE = 0.62;
const FIT_MIN_M = 28; // nearest and farthest camera of "show all"
const FIT_MAX_M = 240;
const SNAP_DISTANCE_M = 40; // a jump longer than this is drawn at once, not slid
const APPEAR_MS = 260;
const LEAVE_MS = 320;
const STEP_M = 0.7; // length of one walking step
// Data arrives once a second and is slid between packets: 30 frames a second look the same and
// halve the GPU work on a 60 Hz screen (a quarter on 120 Hz). The 2 ms slack keeps every second
// frame of a 60 Hz screen. While the user drags or zooms, every frame is drawn.
const FRAME_GAP_MS = 1000 / 30 - 2;
const INTERACT_FULL_RATE_MS = 400;
// Resolution: at most 1.5 device pixels per CSS pixel (a 2x screen draws 44 % fewer pixels than at
// full density; the difference is hard to see at 30 frames a second). When a slow PC cannot keep
// about 20 frames a second for a few seconds, the view steps down once: 1 pixel per CSS pixel and
// a 1024 shadow map instead of 2048.
const MAX_PIXEL_RATIO = 1.5;
const SLOW_FRAME_MS = 50;
const SLOW_FOR_MS = 3000;
// Live frames are polled: a packet can come twice (the backend caches each answer for 1 s) or
// late. Such a frame does not move anything; a packet time more than this far back is a new
// start of the device's clock and taken as it is.
const LIVE_RESTART_BACK_MS = 5000;
// An object missing from a packet for less than this (packet time) stays where it was: at 10
// packets a second the sensors drop objects for one or two packets now and then (27-42 times in
// 45 s, 2026-12-09), which made them shrink and grow again.
const HOLD_MISSING_MS = 300;
// A drawn model is rebuilt only when its size changes by more than this (the sensors send each
// size with about 0.1 m of noise in every packet: that rebuilt ~50 models a second).
const RESIZE_MIN_M = 0.3;
const RESIZE_MIN_FRACTION = 0.1;
// Heading of vehicles: the sensors confuse front and back now and then (KIAPI buses: 180 deg for
// 0.1-5 s); a vehicle cannot turn by more than FLIP_RAD between packets this close in time.
const FLIP_RAD = (135 * Math.PI) / 180;
const FLIP_WITHIN_MS = 2500;
// A vehicle moving at least this fast (m/s, over at least FACE_MIN_M) faces where it goes.
const FACE_MIN_MPS = 4;
const FACE_MIN_M = 1;
const VEHICLE_FIGS = new Set(['car', 'truck', 'bus', 'trailer', 'twoWheeler', 'bicycle']);
// A person cannot turn around within this time; a reversal that fast is a sensor flip.
const PERSON_FLIP_WITHIN_MS = 300;

const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
const angleDelta = (from, to) => {
  let d = (to - from) % (Math.PI * 2);
  if (d > Math.PI) d -= Math.PI * 2;
  if (d < -Math.PI) d += Math.PI * 2;
  return d;
};
const wrapAngle = (a) => Math.atan2(Math.sin(a), Math.cos(a));
const finite = (v) => typeof v === 'number' && Number.isFinite(v);
// a size in metres from the frame: positive and finite, otherwise `fallback`
const sizeOr = (v, fallback) => (finite(v) && v > 0 ? v : fallback);
const q = (v) => (Math.round(v * 10) / 10).toFixed(1); // 0.1 m buckets for the caches
const qs = (v) => Math.round(v * 20) / 20; // 5 % buckets for model scales
const V = (x = 0, y = 0, z = 0) => new THREE.Vector3(x, y, z);
const at = (x = 0, y = 0, z = 0, rx = 0, ry = 0, rz = 0, sx = 1, sy = 1, sz = 1) => new THREE.Matrix4().compose(
  V(x, y, z), new THREE.Quaternion().setFromEuler(new THREE.Euler(rx, ry, rz)), V(sx, sy, sz));

// ── materials, textures and geometry (one cache for every view) ───────────
const materialCache = new Map();
const textureCache = new Map();
const geometryCache = new Map();
const modelCache = new Map();

function cachedMaterial(key, make) {
  let m = materialCache.get(key);
  if (!m) {
    m = make();
    materialCache.set(key, m);
  }
  return m;
}

const standard = (key, params) => cachedMaterial(key, () => new THREE.MeshStandardMaterial(params));

function cachedGeometry(key, build) {
  let g = geometryCache.get(key);
  if (!g) {
    g = build();
    geometryCache.set(key, g);
  }
  return g;
}

function model(key, build) {
  let m = modelCache.get(key);
  if (!m) {
    m = build();
    modelCache.set(key, m);
  }
  return m;
}

function canvasTexture(key, w, h, draw) {
  let t = textureCache.get(key);
  if (!t) {
    const c = document.createElement('canvas');
    c.width = w;
    c.height = h;
    draw(c.getContext('2d'), w, h);
    t = new THREE.CanvasTexture(c);
    t.colorSpace = THREE.SRGBColorSpace;
    t.anisotropy = 4;
    textureCache.set(key, t);
  }
  return t;
}

// Car paint: clear coat over a base that is more metallic for darker colours; `metallic`
// forces a metallic base (silver).
function paintMaterial(hex, metallic = false) {
  return cachedMaterial(`paint:${hex}:${metallic ? 'm' : 's'}`, () => {
    const c = new THREE.Color(hex);
    const light = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b;
    const metal = metallic || light <= 0.4;
    return new THREE.MeshPhysicalMaterial({
      color: c,
      metalness: metallic ? 0.6 : metal ? 0.5 : 0.1,
      roughness: metallic ? 0.34 : metal ? 0.32 : 0.42,
      clearcoat: 1,
      clearcoatRoughness: 0.07,
    });
  });
}

// The same paint a little darker: the shaded face of a crease.
const shadeOf = (hex) => `#${new THREE.Color(hex).multiplyScalar(0.86).getHexString()}`;

const clothMaterial = (hex) => standard(`cloth:${hex}`, { color: new THREE.Color(hex), roughness: 0.9 });

// Square lamp pixels on a dark lens (IONIQ 5 lamps); white pixels also glow.
function pixelTexture(key, cols, rows, bg, on, dim) {
  return canvasTexture(key, cols * 16, rows * 16, (ctx, w, h) => {
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, w, h);
    for (let i = 0; i < cols; i++) {
      for (let j = 0; j < rows; j++) {
        ctx.fillStyle = (i * 7 + j * 3) % 5 === 4 ? dim : on;
        ctx.fillRect(i * 16 + 2, j * 16 + 2, 12, 12);
      }
    }
  });
}

// IONIQ 5 headlamp: two cells, each a U-shaped light guide in front of a dark pixel matrix.
function lampTexture() {
  return canvasTexture('lamp:u', 256, 64, (ctx, w, h) => {
    ctx.fillStyle = '#0e1115';
    ctx.fillRect(0, 0, w, h);
    for (const x0 of [12, 136]) {
      ctx.fillStyle = '#232a32';
      for (let i = 0; i < 11; i++) {
        for (let j = 0; j < 4; j++) ctx.fillRect(x0 + 12 + i * 8, 10 + j * 9, 6, 6);
      }
      ctx.fillStyle = '#ffffff';
      ctx.fillRect(x0, 8, 8, 50);
      ctx.fillRect(x0, 50, 108, 8);
      ctx.fillRect(x0 + 100, 8, 8, 50);
    }
  });
}

// Model name on the black tailgate band, in widely spaced capitals.
function badgeTexture() {
  return canvasTexture('badge:ioniq5', 512, 64, (ctx, w, h) => {
    ctx.fillStyle = '#0c0f13';
    ctx.fillRect(0, 0, w, h);
    ctx.fillStyle = '#eef0f2';
    ctx.font = '600 40px Arial, Helvetica, sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    const letters = ['I', 'O', 'N', 'I', 'Q', '5'];
    letters.forEach((ch, i) => ctx.fillText(ch, 86 + i * 68, h / 2 + 2));
  });
}

// Ribbed garnish on the lower doors: fine horizontal grooves (texture coordinates in metres).
function garnishTexture() {
  const t = canvasTexture('garnish', 64, 64, (ctx, w, h) => {
    ctx.fillStyle = '#a3a8ae';
    ctx.fillRect(0, 0, w, h);
    ctx.fillStyle = '#7b8188';
    for (let y = 0; y < h; y += 8) ctx.fillRect(0, y, w, 2);
  });
  t.wrapS = THREE.RepeatWrapping;
  t.wrapT = THREE.RepeatWrapping;
  t.repeat.set(4, 6);
  return t;
}

// Wheel faces. Five swept blades: 'turbine' (IONIQ 5 aero wheel), 'blade' (K8, dark), 'sweep'
// (K4, black with machined faces); 'twin5' (K3) five double spokes; 'y5' (K5) five Y spokes;
// 'moto' motorcycle spokes behind the brake disc; 'steel' trucks and buses.
const BLADE_RIMS = {
  turbine: { lip: '#d4d8dd', gap: '#141619', face: '#464b52', edge: '#e6e9ec', hub: '#25282d' },
  blade: { lip: '#8f959c', gap: '#101113', face: '#3a3e44', edge: '#c3c8ce', hub: '#1d1f23' },
  sweep: { lip: '#d6dadf', gap: '#0e0f11', face: '#1b1d20', edge: '#d8dce0', hub: '#202226' },
};

function rimTexture(kind) {
  return canvasTexture(`rim:${kind}`, 256, 256, (ctx) => {
    const c = 128;
    const disc = (x, y, r, fill) => {
      ctx.beginPath();
      ctx.arc(x, y, r, 0, Math.PI * 2);
      ctx.fillStyle = fill;
      ctx.fill();
    };
    const p = (a, rad) => [c + Math.cos(a) * rad, c + Math.sin(a) * rad];
    // a spoke from radius r0 at angle a to radius r1 at angle a + bend, w0 / w1 = half widths (px)
    const spoke = (a, r0, r1, w0, w1, fill, bend = 0) => {
      const at2 = (a2, r, w) => [c + Math.cos(a2) * r - Math.sin(a2) * w, c + Math.sin(a2) * r + Math.cos(a2) * w];
      ctx.beginPath();
      ctx.moveTo(...at2(a, r0, -w0));
      ctx.lineTo(...at2(a + bend, r1, -w1));
      ctx.lineTo(...at2(a + bend, r1, w1));
      ctx.lineTo(...at2(a, r0, w0));
      ctx.closePath();
      ctx.fillStyle = fill;
      ctx.fill();
    };
    const lugs = (n, rad, size, fill) => {
      for (let i = 0; i < n; i++) {
        const a = (i / n) * Math.PI * 2 + 0.31;
        disc(c + Math.cos(a) * rad, c + Math.sin(a) * rad, size, fill);
      }
    };
    ctx.fillStyle = '#16171a';
    ctx.fillRect(0, 0, 256, 256);
    const blade = BLADE_RIMS[kind];
    if (blade) {
      // five swept blades: a face with a bright leading edge, dark gaps
      disc(c, c, 126, blade.lip);
      disc(c, c, 119, blade.gap);
      for (let i = 0; i < 5; i++) {
        const a = (i / 5) * Math.PI * 2;
        ctx.beginPath();
        ctx.moveTo(...p(a, 30));
        ctx.quadraticCurveTo(...p(a + 0.18, 80), ...p(a + 0.62, 119));
        ctx.lineTo(...p(a - 0.18, 119));
        ctx.quadraticCurveTo(...p(a - 0.3, 74), ...p(a - 0.34, 30));
        ctx.closePath();
        ctx.fillStyle = blade.face;
        ctx.fill();
        ctx.beginPath();
        ctx.moveTo(...p(a, 30));
        ctx.quadraticCurveTo(...p(a + 0.18, 80), ...p(a + 0.62, 119));
        ctx.lineTo(...p(a + 0.47, 119));
        ctx.quadraticCurveTo(...p(a + 0.08, 78), ...p(a - 0.06, 31));
        ctx.closePath();
        ctx.fillStyle = blade.edge;
        ctx.fill();
      }
      disc(c, c, 36, blade.hub);
      lugs(5, 24, 4.5, '#a3a9b0');
      disc(c, c, 12, '#8f969e');
      disc(c, c, 8, '#2c2f34');
    } else if (kind === 'twin5' || kind === 'y5') {
      const face = kind === 'twin5' ? '#c9ced4' : '#d2d6db';
      disc(c, c, 126, '#d9dde2');
      disc(c, c, 116, '#1b1d20');
      for (let i = 0; i < 5; i++) {
        const a = (i / 5) * Math.PI * 2;
        if (kind === 'twin5') {
          spoke(a - 0.2, 24, 116, 5, 6, face, 0.11);
          spoke(a + 0.2, 24, 116, 5, 6, face, -0.11);
        } else {
          spoke(a, 24, 66, 9, 7, face);
          spoke(a, 60, 116, 6, 6, face, -0.2);
          spoke(a, 60, 116, 6, 6, face, 0.2);
        }
      }
      disc(c, c, 30, '#b9bfc5');
      lugs(5, 20, 4, '#e4e7ea');
      disc(c, c, 9, '#3a3f45');
    } else if (kind === 'moto') {
      // black spokes, the drilled brake disc in front of them, the hub
      disc(c, c, 126, '#1d1e21');
      disc(c, c, 118, '#0f1012');
      for (let i = 0; i < 5; i++) {
        const a = (i / 5) * Math.PI * 2;
        spoke(a, 20, 118, 7, 5, '#26282b', 0.25);
        spoke(a, 20, 118, 7, 5, '#26282b', -0.25);
      }
      ctx.beginPath();
      ctx.arc(c, c, 78, 0, Math.PI * 2);
      ctx.lineWidth = 30;
      ctx.strokeStyle = '#9aa0a7';
      ctx.stroke();
      for (let i = 0; i < 24; i++) {
        const a = (i / 24) * Math.PI * 2;
        disc(c + Math.cos(a) * 78, c + Math.sin(a) * 78, 3, '#3a3d42');
      }
      ctx.fillStyle = '#7a1418';
      ctx.fillRect(c + 60, c - 50, 26, 44);
      disc(c, c, 26, '#2a2c30');
      disc(c, c, 10, '#8a9097');
    } else {
      // steel
      disc(c, c, 126, '#b9bec4');
      disc(c, c, 104, '#a2a8af');
      for (let i = 0; i < 8; i++) {
        const a = (i / 8) * Math.PI * 2;
        disc(c + Math.cos(a) * 74, c + Math.sin(a) * 74, 13, '#2b2f34');
      }
      disc(c, c, 44, '#8c939a');
      lugs(10, 31, 4.5, '#d6dadf');
      disc(c, c, 15, '#5b6168');
    }
  });
}

// Black plastic grille mesh (texture coordinates per box face).
function meshTexture() {
  const t = canvasTexture('mesh', 64, 32, (ctx, w, h) => {
    ctx.fillStyle = '#0b0c0e';
    ctx.fillRect(0, 0, w, h);
    ctx.strokeStyle = '#30343a';
    ctx.lineWidth = 3;
    ctx.beginPath();
    ctx.moveTo(0, h / 2);
    ctx.lineTo(w / 4, 0);
    ctx.lineTo(w / 2, h / 2);
    ctx.lineTo((w * 3) / 4, 0);
    ctx.lineTo(w, h / 2);
    ctx.lineTo((w * 3) / 4, h);
    ctx.lineTo(w / 2, h / 2);
    ctx.lineTo(w / 4, h);
    ctx.closePath();
    ctx.stroke();
  });
  t.wrapS = THREE.RepeatWrapping;
  t.wrapT = THREE.RepeatWrapping;
  t.repeat.set(10, 2);
  return t;
}

// ── lettering and emblems ───────────────────────────────────────────────────
// Drawn on thin planes in front of the body: cut out of a transparent canvas, or filling the
// whole plane (`opaque`: number plates, the destination sign).
function kiaLogo(ctx, w, h, color) {
  ctx.strokeStyle = color;
  ctx.lineWidth = h * 0.11;
  ctx.lineJoin = 'miter';
  ctx.lineCap = 'butt';
  const y0 = h * 0.22;
  const y1 = h * 0.8;
  const x = (u) => w * (0.14 + u * 0.72);
  ctx.beginPath();
  // K: an upright with a rising arm and a falling leg, I: a slanted stroke, A: an open chevron
  ctx.moveTo(x(0.02), y0);
  ctx.lineTo(x(0.02), y1);
  ctx.moveTo(x(0.02), h * 0.62);
  ctx.lineTo(x(0.3), y0);
  ctx.moveTo(x(0.12), h * 0.5);
  ctx.lineTo(x(0.3), y1);
  ctx.moveTo(x(0.44), y1);
  ctx.lineTo(x(0.56), y0);
  ctx.moveTo(x(0.66), y1);
  ctx.lineTo(x(0.83), y0);
  ctx.lineTo(x(1.0), y1);
  ctx.stroke();
}

function hyundaiLogo(ctx, cx, cy, rx, ry, color) {
  ctx.strokeStyle = color;
  ctx.lineWidth = ry * 0.2;
  ctx.beginPath();
  ctx.ellipse(cx, cy, rx, ry, 0, 0, Math.PI * 2);
  ctx.stroke();
  ctx.lineWidth = ry * 0.24;
  ctx.beginPath();
  ctx.moveTo(cx - rx * 0.5, cy + ry * 0.62);
  ctx.lineTo(cx - rx * 0.18, cy - ry * 0.62);
  ctx.moveTo(cx + rx * 0.18, cy + ry * 0.62);
  ctx.lineTo(cx + rx * 0.5, cy - ry * 0.62);
  ctx.moveTo(cx - rx * 0.36, cy + ry * 0.12);
  ctx.lineTo(cx + rx * 0.36, cy - ry * 0.12);
  ctx.stroke();
}

function lettering(ctx, text, x, y, size, color, { weight = 700, italic = false, spacing = 0, align = 'center' } = {}) {
  ctx.fillStyle = color;
  ctx.font = `${italic ? 'italic ' : ''}${weight} ${size}px Arial, Helvetica, sans-serif`;
  ctx.textAlign = align;
  ctx.textBaseline = 'middle';
  if ('letterSpacing' in ctx) ctx.letterSpacing = `${spacing}px`;
  ctx.fillText(text, x, y);
}

const badgeDecal = (text) => ({
  w: 128, h: 48, metal: 0.7,
  draw: (ctx, w, h) => lettering(ctx, text, w / 2, h / 2 + 2, 34, '#eef1f4', { italic: true, spacing: 2 }),
});

const plateDecal = (text) => ({
  w: 256, h: 56, opaque: true,
  draw: (ctx, w, h) => {
    ctx.fillStyle = '#f3f4f1';
    ctx.fillRect(0, 0, w, h);
    ctx.strokeStyle = '#3a3e44';
    ctx.lineWidth = 4;
    ctx.strokeRect(3, 3, w - 6, h - 6);
    lettering(ctx, text, w / 2, h / 2 + 2, 40, '#15171a');
  },
});

const DECALS = {
  kia: { w: 256, h: 64, metal: 0.7, draw: (ctx, w, h) => kiaLogo(ctx, w, h, '#f1f3f5') },
  kiaDark: { w: 256, h: 64, metal: 0.4, draw: (ctx, w, h) => kiaLogo(ctx, w, h, '#25282d') },
  k3: badgeDecal('K3'),
  k4: badgeDecal('K4'),
  k5: badgeDecal('K5'),
  k8: badgeDecal('K8'),
  plateK8: plateDecal('K8'),
  hyundai: { w: 128, h: 64, metal: 0.7, draw: (ctx, w, h) => hyundaiLogo(ctx, w / 2, h / 2, 56, 26, '#e3e6e9') },
  hyundaiWord: {
    w: 512, h: 96,
    draw: (ctx, w, h) => lettering(ctx, 'HYUNDAI', w / 2, h / 2, 74, '#4a4f56', { spacing: 10 }),
  },
  porter: {
    w: 256, h: 64,
    draw: (ctx, w, h) => {
      lettering(ctx, 'PORTER', 18, h / 2, 40, '#3c4148', { italic: true, align: 'left' });
      lettering(ctx, 'II', 196, h / 2, 44, '#c4161c', { italic: true, weight: 900, align: 'left' });
    },
  },
  busHyundai: {
    w: 512, h: 96,
    draw: (ctx, w, h) => {
      hyundaiLogo(ctx, 70, h / 2, 54, 26, '#ffffff');
      lettering(ctx, 'HYUNDAI', 150, h / 2 + 2, 52, '#ffffff', { spacing: 4, align: 'left' });
    },
  },
  busName: { w: 512, h: 96, draw: (ctx, w, h) => lettering(ctx, 'ELEC CITY', w / 2, h / 2, 64, '#ffffff', { spacing: 4 }) },
  busRear: {
    w: 256, h: 128,
    draw: (ctx, w, h) => {
      hyundaiLogo(ctx, w / 2, 38, 40, 20, '#ffffff');
      lettering(ctx, 'ELEC CITY', w / 2, 96, 30, '#ffffff', { weight: 400, spacing: 6 });
    },
  },
  busSign: {
    w: 512, h: 96, opaque: true, emissive: true,
    draw: (ctx, w, h) => {
      ctx.fillStyle = '#0d0f12';
      ctx.fillRect(0, 0, w, h);
      lettering(ctx, 'ELEC CITY', w / 2, h / 2 + 2, 62, '#f2f2ec', { spacing: 6 });
    },
  },
};

function decalMaterial(name) {
  return cachedMaterial(`decal:${name}`, () => {
    const d = DECALS[name];
    const map = canvasTexture(`decal:${name}`, d.w, d.h, d.draw);
    return new THREE.MeshStandardMaterial({
      map,
      transparent: false,
      alphaTest: d.opaque ? 0 : 0.4,
      metalness: d.metal || 0.1,
      roughness: d.metal ? 0.3 : 0.5,
      ...(d.emissive ? { emissive: 0xffffff, emissiveMap: map, emissiveIntensity: 0.7 } : {}),
    });
  });
}

// Materials that are the same for every model, by slot name.
const SLOT_MATERIALS = {
  glass: () => standard('glass', { color: 0x10161d, metalness: 0.35, roughness: 0.28, envMapIntensity: 0.14 }),
  trim: () => standard('trim', { color: 0x202327, roughness: 0.78 }),
  gloss: () => standard('gloss', { color: 0x0c0f13, metalness: 0.6, roughness: 0.18 }),
  chrome: () => standard('chrome', { color: 0xd2d7dd, metalness: 0.92, roughness: 0.2 }),
  tire: () => standard('tire', { color: 0x17181b, roughness: 0.94 }),
  alu: () => standard('alu', { color: 0xd5dade, metalness: 0.5, roughness: 0.45 }),
  white: () => standard('white', { color: 0xf2f4f6, roughness: 0.55 }),
  plate: () => standard('plate', { color: 0xf3f4ef, roughness: 0.5 }),
  steel: () => standard('steel', { color: 0x9aa3ab, metalness: 0.6, roughness: 0.45 }),
  galv: () => standard('galv', { color: 0xaeb3b9, metalness: 0.55, roughness: 0.48 }),
  housing: () => standard('housing', { color: 0xd8dbde, roughness: 0.45 }),
  concrete: () => standard('concrete', { color: 0xb3aea6, roughness: 0.95 }),
  cabinet: () => standard('cabinet', { color: 0xa6a9ad, metalness: 0.3, roughness: 0.5 }),
  engine: () => standard('engine', { color: 0x3a3d42, metalness: 0.7, roughness: 0.35 }),
  bronze: () => standard('bronze', { color: 0x8c6a42, metalness: 0.75, roughness: 0.35 }),
  yellow: () => standard('yellow', { color: 0xe2b21f, roughness: 0.5 }),
  reflect: () => standard('reflect', { color: 0x9da3aa, metalness: 0.3, roughness: 0.4 }),
  tee: () => standard('tee', { color: 0x8b8f95, roughness: 0.9 }),
  shoe: () => standard('shoe', { color: 0x3b3d42, roughness: 0.8 }),
  sole: () => standard('sole', { color: 0xeceeef, roughness: 0.8 }),
  grilleMesh: () => standard('grilleMesh', { map: meshTexture(), metalness: 0.4, roughness: 0.5 }),
  lightW: () => standard('lightW', { color: 0xf4f8fc, emissive: 0xffffff, emissiveIntensity: 0.45, roughness: 0.2 }),
  lightWarm: () => standard('lightWarm', { color: 0xfff1d8, emissive: 0xffd9a0, emissiveIntensity: 0.8, roughness: 0.2 }),
  lightR: () => standard('lightR', { color: 0x8a0c14, emissive: 0xff2020, emissiveIntensity: 0.6, roughness: 0.3 }),
  lightA: () => standard('lightA', { color: 0x9a5a00, emissive: 0xffa31a, emissiveIntensity: 0.85, roughness: 0.3 }),
  // IONIQ 5 parts
  clad: () => standard('clad', { color: 0x575b61, metalness: 0.15, roughness: 0.62 }),
  sideGlass: () => standard('sideGlass', { color: 0x2a3139, metalness: 0.65, roughness: 0.08 }),
  garnish: () => standard('garnish', { map: garnishTexture(), metalness: 0.4, roughness: 0.5 }),
  pixelU: () => {
    const t = lampTexture();
    return standard('pixelU', { map: t, emissiveMap: t, emissive: 0xffffff, emissiveIntensity: 0.95, roughness: 0.25 });
  },
  pixelR: () => {
    const t = pixelTexture('px:r', 12, 4, '#1a0a0c', '#ff3a3a', '#b0161e');
    return standard('pixelR', { map: t, emissiveMap: t, emissive: 0xff2a2a, emissiveIntensity: 1.0, roughness: 0.3 });
  },
  pixelBadge: () => standard('pixelBadge', { map: badgeTexture(), metalness: 0.5, roughness: 0.2 }),
  rimTurbine: () => standard('rimTurbine', { map: rimTexture('turbine'), metalness: 0.5, roughness: 0.35 }),
  rimBlade: () => standard('rimBlade', { map: rimTexture('blade'), metalness: 0.55, roughness: 0.35 }),
  rimSweep: () => standard('rimSweep', { map: rimTexture('sweep'), metalness: 0.55, roughness: 0.35 }),
  rimTwin5: () => standard('rimTwin5', { map: rimTexture('twin5'), metalness: 0.55, roughness: 0.35 }),
  rimY5: () => standard('rimY5', { map: rimTexture('y5'), metalness: 0.55, roughness: 0.35 }),
  rimMoto: () => standard('rimMoto', { map: rimTexture('moto'), metalness: 0.5, roughness: 0.4 }),
  rimSteel: () => standard('rimSteel', { map: rimTexture('steel'), metalness: 0.45, roughness: 0.45 }),
};

// Material of a model slot for one object: some slots take the object's own colours.
function slotMaterial(slot, look) {
  switch (slot) {
    case 'paint': return paintMaterial(look.paint, look.metallic);
    case 'shade': return paintMaterial(shadeOf(look.paint), look.metallic);
    case 'helmet': return paintMaterial(look.helmet);
    case 'shirt': return clothMaterial(look.shirt);
    case 'pants': return clothMaterial(look.pants);
    case 'skin': return clothMaterial(look.skin);
    case 'hair': return clothMaterial(look.hair);
    default:
      if (slot.startsWith('decal:')) return decalMaterial(slot.slice(6));
      return (SLOT_MATERIALS[slot] || SLOT_MATERIALS.trim)();
  }
}

// Flat marks on the ground (rings, discs, the heading strip): drawn just above the ground
// with a polygon offset so they do not flicker against it from far away.
function flatMaterial(key, color, opacity, extra = {}) {
  return cachedMaterial(`flat:${key}`, () => new THREE.MeshBasicMaterial({
    color: new THREE.Color(color), transparent: true, opacity, depthWrite: false,
    polygonOffset: true, polygonOffsetFactor: -2, polygonOffsetUnits: -4, ...extra,
  }));
}

// ── object colours ──────────────────────────────────────────────────────────
// The sensors do not report colours: every type is drawn in the colours of its reference
// photos. A car is one of four sedans picked from the object id, in that sedan's colour.
const TYPE_PAINTS = { truck: '#eceef0', bus: '#36962c', trailer: '#1f5fa8', twoWheeler: '#a3121b', bicycle: '#1d7a8c' };
const WALKER = { shirt: '#2b4c8c', pants: '#2c2e33', skin: '#c99a78', hair: '#2e241f' };
const RIDER = { shirt: '#1f2124', pants: '#1b1c1f', skin: '#c99a78', hair: '#2e241f', helmet: '#141518' };

function hashKey(s) {
  let h = 2166136261;
  for (let i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

function lookFor(key, fig) {
  let x = Math.imul(hashKey(String(key)) ^ 0x9e3779b1, 0x85ebca6b);
  x ^= x >>> 13;
  const photoCar = CAR_PHOTOS[(x >>> 0) % CAR_PHOTOS.length];
  const car = photoCar === 'kia_k7' ? 'k8' : photoCar.slice(4);
  const person = fig === 'twoWheeler' ? RIDER : WALKER;
  return {
    ...person,
    helmet: RIDER.helmet,
    car,
    photoCar,
    paint: fig === 'car' ? SEDANS[car].paint : TYPE_PAINTS[fig] || TYPE_PAINTS.truck,
    metallic: fig === 'car' && SEDANS[car].metallic,
  };
}

// ── model kit ───────────────────────────────────────────────────────────────
// A model is built once per shape as a few merged geometries, one per material slot, and
// then shared by all objects of that shape: a detailed vehicle costs about ten draw calls.
function mergeGeometries(list) {
  let count = 0;
  for (const g of list) count += g.attributes.position.count;
  const pos = new Float32Array(count * 3);
  const nor = new Float32Array(count * 3);
  const uv = new Float32Array(count * 2);
  let off = 0;
  for (const g of list) {
    const n = g.attributes.position.count;
    pos.set(g.attributes.position.array, off * 3);
    nor.set(g.attributes.normal.array, off * 3);
    if (g.attributes.uv) uv.set(g.attributes.uv.array, off * 2);
    off += n;
    g.dispose();
  }
  const out = new THREE.BufferGeometry();
  out.setAttribute('position', new THREE.BufferAttribute(pos, 3));
  out.setAttribute('normal', new THREE.BufferAttribute(nor, 3));
  out.setAttribute('uv', new THREE.BufferAttribute(uv, 2));
  out.computeBoundingSphere();
  return out;
}

class Kit {
  constructor() {
    this.parts = new Map();
  }

  add(slot, geometry, matrix) {
    const g = geometry.index ? geometry.toNonIndexed() : geometry.clone();
    if (matrix) g.applyMatrix4(matrix);
    if (!g.attributes.normal) g.computeVertexNormals();
    let list = this.parts.get(slot);
    if (!list) this.parts.set(slot, (list = []));
    list.push(g);
  }

  // Bends every part added so far (used to shape car bodies); parts added later stay as they are.
  deform(fn) {
    for (const list of this.parts.values()) {
      for (const g of list) {
        fn(g.attributes.position);
        g.attributes.position.needsUpdate = true;
        g.computeVertexNormals();
      }
    }
  }

  // `crease`: smooth shading except across edges sharper than this many degrees.
  build(opts = {}) {
    const out = [];
    for (const [slot, list] of this.parts) {
      const geometry = mergeGeometries(list);
      if (opts.crease) creasedNormals(geometry, opts.crease);
      out.push({ slot, geometry });
    }
    this.parts.clear();
    return out;
  }
}

// Splits triangles until no edge is longer than maxLen, so that a later bend (Kit.deform)
// curves large flat faces smoothly. An edge is split by its own length only, so both triangles
// along it split it the same way and the surface stays closed.
function subdivide(geo, maxLen) {
  const src = geo.index ? geo.toNonIndexed() : geo;
  const pos = src.attributes.position;
  const uv = src.attributes.uv;
  const vert = (i) => [pos.getX(i), pos.getY(i), pos.getZ(i), uv ? uv.getX(i) : 0, uv ? uv.getY(i) : 0];
  let tris = [];
  for (let i = 0; i < pos.count; i += 3) tris.push([vert(i), vert(i + 1), vert(i + 2)]);
  const long = (a, b) => Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]) > maxLen;
  const mid = (a, b) => a.map((v, k) => (v + b[k]) / 2);
  for (let pass = 0; pass < 12; pass++) {
    let changed = false;
    const out = [];
    for (const [a, b, c] of tris) {
      const sab = long(a, b);
      const sbc = long(b, c);
      const sca = long(c, a);
      const n = sab + sbc + sca;
      if (n === 0) {
        out.push([a, b, c]);
      } else if (n === 3) {
        const ab = mid(a, b);
        const bc = mid(b, c);
        const ca = mid(c, a);
        out.push([a, ab, ca], [ab, b, bc], [ca, bc, c], [ab, bc, ca]);
      } else if (n === 1) {
        if (sab) {
          const m = mid(a, b);
          out.push([a, m, c], [m, b, c]);
        } else if (sbc) {
          const m = mid(b, c);
          out.push([a, b, m], [a, m, c]);
        } else {
          const m = mid(c, a);
          out.push([a, b, m], [m, b, c]);
        }
      } else {
        // two long edges p-q and q-r, the short one r-p
        const [p, q, r] = !sab ? [b, c, a] : !sbc ? [c, a, b] : [a, b, c];
        const m1 = mid(p, q);
        const m2 = mid(q, r);
        out.push([m1, q, m2], [p, m1, m2], [p, m2, r]);
      }
      if (n) changed = true;
    }
    tris = out;
    if (!changed) break;
  }
  const p = new Float32Array(tris.length * 9);
  const t = new Float32Array(tris.length * 6);
  tris.forEach((tri, i) => tri.forEach((v, j) => {
    p.set(v.slice(0, 3), i * 9 + j * 3);
    t.set(v.slice(3, 5), i * 6 + j * 2);
  }));
  const out = new THREE.BufferGeometry();
  out.setAttribute('position', new THREE.BufferAttribute(p, 3));
  out.setAttribute('uv', new THREE.BufferAttribute(t, 2));
  geo.dispose();
  if (src !== geo) src.dispose();
  return out;
}

// Per-vertex normals averaged over the triangles that share the position, except across edges
// sharper than `angle` degrees (those stay crisp).
function creasedNormals(geo, angle) {
  const pos = geo.attributes.position;
  const n = pos.count;
  const limit = Math.cos((angle * Math.PI) / 180);
  const fn = new Float32Array(n); // one normal per triangle, stored at its first vertex
  const a = new THREE.Vector3();
  const b = new THREE.Vector3();
  const c = new THREE.Vector3();
  for (let i = 0; i < n; i += 3) {
    a.fromBufferAttribute(pos, i);
    b.fromBufferAttribute(pos, i + 1);
    c.fromBufferAttribute(pos, i + 2);
    c.sub(b);
    a.sub(b);
    c.cross(a).normalize();
    fn[i] = c.x;
    fn[i + 1] = c.y;
    fn[i + 2] = c.z;
  }
  const buckets = new Map();
  for (let i = 0; i < n; i++) {
    const key = `${Math.round(pos.getX(i) * 1e4)},${Math.round(pos.getY(i) * 1e4)},${Math.round(pos.getZ(i) * 1e4)}`;
    let list = buckets.get(key);
    if (!list) buckets.set(key, (list = []));
    list.push(i);
  }
  const out = new Float32Array(n * 3);
  for (const list of buckets.values()) {
    for (const i of list) {
      const f = i - (i % 3);
      let sx = 0;
      let sy = 0;
      let sz = 0;
      for (const j of list) {
        const g = j - (j % 3);
        if (fn[f] * fn[g] + fn[f + 1] * fn[g + 1] + fn[f + 2] * fn[g + 2] >= limit) {
          sx += fn[g];
          sy += fn[g + 1];
          sz += fn[g + 2];
        }
      }
      const l = Math.hypot(sx, sy, sz) || 1;
      out[i * 3] = sx / l;
      out[i * 3 + 1] = sy / l;
      out[i * 3 + 2] = sz / l;
    }
  }
  geo.setAttribute('normal', new THREE.BufferAttribute(out, 3));
}

function instantiate(parts, look) {
  const g = new THREE.Group();
  for (const p of parts) {
    const m = new THREE.Mesh(p.geometry, slotMaterial(p.slot, look));
    m.castShadow = !p.slot.startsWith('light') && !p.slot.startsWith('pixel') && !p.slot.startsWith('decal');
    g.add(m);
  }
  return g;
}

function shapeFrom(points) {
  const s = new THREE.Shape();
  s.moveTo(points[0][0], points[0][1]);
  for (let i = 1; i < points.length; i++) s.lineTo(points[i][0], points[i][1]);
  s.closePath();
  return s;
}

// Side profile (x = length, y = height) extruded across the width, centred on z; the total
// width is `width`, the bevel rounds every edge.
function extrudeShape(shape, width, bevel, segments = 3) {
  const depth = Math.max(0.01, width - bevel * 2);
  const g = new THREE.ExtrudeGeometry(shape, {
    depth,
    bevelEnabled: bevel > 0,
    bevelThickness: bevel,
    bevelSize: bevel,
    bevelSegments: segments,
    curveSegments: 10,
    steps: 1,
  });
  g.translate(0, 0, -depth / 2);
  return g;
}

// Underside of a side profile from x0 (rear) to x1 (front) at height y, with a wheel arch of
// radius R over every axle (wheel centre at height r).
function underside(shape, x0, x1, y, axles, r, R) {
  const t = Math.asin(clamp((y - r) / R, -0.99, 0.99));
  const c = R * Math.cos(t);
  const cp = shape.currentPoint;
  if (Math.abs(cp.x - x0) > 1e-6 || Math.abs(cp.y - y) > 1e-6) shape.lineTo(x0, y);
  for (const ax of [...axles].sort((a, b) => a - b)) {
    if (ax - c < x0 || ax + c > x1) continue;
    shape.lineTo(ax - c, y);
    shape.absarc(ax, r, R, Math.PI - t, t, true);
  }
  shape.lineTo(x1, y);
}

// A box from a to b (its length along a→b) with the given cross-section.
// maxLen > 0 splits the faces so that a later kit.deform can bend the bar (glass panes).
function barBetween(kit, slot, a, b, thick, depth, maxLen = 0) {
  const d = b.clone().sub(a);
  const len = d.length();
  const rot = new THREE.Quaternion().setFromUnitVectors(V(1, 0, 0), d.normalize());
  const box = new THREE.BoxGeometry(len, thick, depth);
  kit.add(slot, maxLen > 0 ? subdivide(box, maxLen) : box, new THREE.Matrix4().compose(a.clone().add(b).multiplyScalar(0.5), rot, V(1, 1, 1)));
}

// A round part from a to b: a capsule (limbs) or a cylinder (poles, arms).
function roundBetween(kit, slot, a, b, radius, capsule = true) {
  const d = b.clone().sub(a);
  const len = Math.max(0.01, d.length());
  const rot = new THREE.Quaternion().setFromUnitVectors(V(0, 1, 0), d.normalize());
  const geo = capsule ? new THREE.CapsuleGeometry(radius, len, 4, 10) : new THREE.CylinderGeometry(radius, radius, len, 12);
  kit.add(slot, geo, new THREE.Matrix4().compose(a.clone().add(b).multiplyScalar(0.5), rot, V(1, 1, 1)));
}

const along = (a, b, u) => V(a[0] + (b[0] - a[0]) * u, a[1] + (b[1] - a[1]) * u, 0);
// Outward normal of an edge of a side profile drawn front → rear over the top.
const normalOf = (a, b) => {
  const d = V(b[0] - a[0], b[1] - a[1], 0).normalize();
  return V(d.y, -d.x, 0);
};

// x of a profile polyline at height y (the first crossing): puts lamps on a sloped face.
function xAt(points, y) {
  for (let i = 0; i < points.length - 1; i++) {
    const [x0, y0] = points[i];
    const [x1, y1] = points[i + 1];
    if (y0 !== y1 && (y - y0) * (y - y1) <= 0) return x0 + ((y - y0) / (y1 - y0)) * (x1 - x0);
  }
  let best = points[0];
  for (const p of points) if (Math.abs(p[1] - y) < Math.abs(best[1] - y)) best = p;
  return best[0];
}

function tireGeometry(r, tw) {
  return cachedGeometry(`tire:${r.toFixed(3)}:${tw.toFixed(3)}`, () => {
    const e = Math.min(0.045, r * 0.14);
    const pts = [[r * 0.62, -tw / 2], [r - e, -tw / 2], [r, -tw / 2 + e], [r, tw / 2 - e], [r - e, tw / 2], [r * 0.62, tw / 2]]
      .map(([a, b]) => new THREE.Vector2(a, b));
    const g = new THREE.LatheGeometry(pts, 28);
    g.rotateX(Math.PI / 2); // axle along z
    return g;
  });
}

// One wheel: tyre, the wheel face outside (rim texture) and a dark face inside.
function addWheel(kit, x, zc, r, tw, rim, outward) {
  kit.add('tire', tireGeometry(r, tw), at(x, r, zc));
  const disc = new THREE.CircleGeometry(r * 0.64, 28);
  kit.add(rim, disc, at(x, r, zc + outward * (tw / 2 + 0.002), 0, outward > 0 ? 0 : Math.PI, 0));
  kit.add('trim', disc, at(x, r, zc - outward * (tw / 2 + 0.002), 0, outward > 0 ? Math.PI : 0, 0));
}

// ── detected cars: Kia K3, K4, K5 and K8 ────────────────────────────────────
// Four sedans built to their published dimensions and shaped after reference photos (side
// view scaled to length and height; lamps, grilles and trim from the front, rear and top
// views). Front = +x, ground y = 0, metres.
// nose: front face from the bottom of the bumper up to the base of the windscreen; belt:
// window line back to the base of the rear glass; tail: from there down to the bottom of the
// rear bumper; glass: the glasshouse (windscreen, roof, rear glass, back along the window
// line), ws / rg: index ranges of the windscreen and the rear glass in it; dlo: the black
// window area behind the side glass; windows: side glass; sunroof: [front x, rear x, share of
// the width]; mirror: [x, y] of the mirror base; fin: x of the roof antenna.
const SEDANS = {
  k3: {
    paint: '#e9eaec', metallic: false, rim: 'rimTwin5', mirror: [0.8, 1.06], fin: -0.98, handle: 'paint',
    L: 4.64, W: 1.8, H: 1.44, r: 0.317, tw: 0.225, gc: 0.22, axF: 1.43, axR: -1.27, arch: 0.42,
    beltY: 1.0, roofY: 1.44, round: 0.14, sunroof: [-0.12, -0.6, 0.42],
    nose: [[2.18, 0.24], [2.28, 0.3], [2.32, 0.42], [2.32, 0.58], [2.29, 0.7], [2.24, 0.77], [2.12, 0.82],
      [1.85, 0.88], [1.5, 0.95], [1.15, 1.0], [0.98, 1.02]],
    belt: [[0.88, 0.995], [-1.3, 1.035], [-1.85, 1.08]],
    tail: [[-1.85, 1.08], [-2.1, 1.06], [-2.22, 1.045], [-2.27, 0.98], [-2.3, 0.86], [-2.32, 0.62], [-2.31, 0.42],
      [-2.27, 0.3], [-2.2, 0.25]],
    glass: [[1.02, 1.01], [0.3, 1.37], [0.05, 1.425], [-0.3, 1.44], [-0.7, 1.425], [-1.05, 1.375], [-1.35, 1.28],
      [-1.6, 1.18], [-1.88, 1.075], [-1.3, 1.02], [0.88, 0.98]],
    ws: [0, 1], rg: [5, 8],
    dlo: [[0.89, 0.99], [0.4, 1.28], [0.25, 1.345], [-0.75, 1.35], [-1.05, 1.28], [-1.46, 1.12], [-1.46, 1.03]],
    windows: [
      [[0.86, 0.995], [0.4, 1.27], [0.25, 1.335], [-0.12, 1.34], [-0.12, 1.0]],
      [[-0.3, 1.005], [-0.3, 1.34], [-0.75, 1.335], [-1.05, 1.265], [-1.2, 1.15], [-1.2, 1.02]],
      [[-1.26, 1.025], [-1.26, 1.19], [-1.42, 1.11], [-1.42, 1.04]],
    ],
    side(s) {
      s.line('gloss', [[0.93, 0.3], [0.93, 0.98]], 0.004, 0.006);
      s.line('gloss', [[-0.21, 0.29], [-0.21, 1.0]], 0.004, 0.006);
      s.line('gloss', [[-1.22, 1.03], [-1.12, 0.8], [-0.9, 0.55], [-0.8, 0.3]], 0.004, 0.006);
      s.handles([[0.2, 0.87], [-0.84, 0.89]]);
    },
    details(a) {
      // headlamps with an LED strip and three projectors, black tiger-nose grille, dark
      // emblem, black lower grille with fog strips and triangular side vents
      for (const sg of [-1, 1]) {
        a.box(1, 'gloss', 0.28, 0.09, 0.735, sg * 0.62);
        a.stroke(1, 'lightW', [0.7, sg * 0.5], [0.69, sg * 0.76], 0.016);
        for (const z of [0.57, 0.64, 0.71]) a.box(1, 'lightW', 0.035, 0.035, 0.75, sg * z, 0.03, 0.01);
        a.box(1, 'gloss', 0.11, 0.2, 0.42, sg * 0.7);
        a.stroke(1, 'lightW', [0.3, sg * 0.5], [0.34, sg * 0.6], 0.018);
        a.side('gloss', [2.0, 0.795], [2.28, 0.74], 0.05);
        a.side('lightR', [-2.0, 0.895], [-2.26, 0.86], 0.07);
      }
      a.box(1, 'grilleMesh', 0.9, 0.12, 0.655, 0);
      a.decal(1, 'kiaDark', 0.3, 0.075, 0.775, 0);
      a.box(1, 'grilleMesh', 1.0, 0.15, 0.31, 0);
      // tail lamps joined by a red bar, dark emblem, model badge, black diffuser, reflectors
      for (const sg of [-1, 1]) {
        a.box(-1, 'lightR', 0.42, 0.085, 0.845, sg * 0.6);
        a.box(-1, 'gloss', 0.1, 0.17, 0.44, sg * 0.73);
        a.stroke(-1, 'lightR', [0.38, sg * 0.73], [0.5, sg * 0.73], 0.022);
      }
      a.stroke(-1, 'lightR', [0.86, -0.4], [0.86, 0.4], 0.02);
      a.decal(-1, 'kiaDark', 0.3, 0.075, 0.955, 0);
      a.decal(-1, 'k3', 0.12, 0.045, 0.72, -0.45);
      a.box(-1, 'trim', 1.5, 0.14, 0.31, 0);
    },
  },
  k4: {
    paint: '#17408a', metallic: true, rim: 'rimSweep', mirror: [0.8, 1.05], fin: -1.02, handle: 'paint',
    L: 4.71, W: 1.85, H: 1.42, r: 0.325, tw: 0.225, gc: 0.21, axF: 1.46, axR: -1.26, arch: 0.43,
    beltY: 0.99, roofY: 1.42, round: 0.14,
    nose: [[2.2, 0.22], [2.31, 0.29], [2.355, 0.42], [2.35, 0.6], [2.32, 0.72], [2.25, 0.8], [2.1, 0.85],
      [1.8, 0.9], [1.45, 0.955], [1.15, 0.99], [1.0, 1.005]],
    belt: [[0.92, 0.98], [-1.2, 1.04], [-1.95, 1.06]],
    tail: [[-1.95, 1.06], [-2.2, 1.04], [-2.31, 1.025], [-2.33, 0.97], [-2.34, 0.85], [-2.355, 0.6], [-2.34, 0.42],
      [-2.3, 0.3], [-2.2, 0.22]],
    glass: [[1.04, 1.0], [0.2, 1.39], [-0.15, 1.42], [-0.6, 1.415], [-0.95, 1.395], [-1.25, 1.365], [-1.55, 1.25],
      [-1.75, 1.17], [-1.98, 1.06], [-1.2, 1.025], [0.92, 0.965]],
    ws: [0, 1], rg: [5, 8],
    dlo: [[0.93, 0.98], [0.45, 1.25], [0.2, 1.365], [-0.05, 1.38], [-0.9, 1.37], [-1.1, 1.355], [-1.31, 1.055],
      [-1.31, 1.035]],
    windows: [
      [[0.9, 0.985], [0.45, 1.24], [0.2, 1.355], [-0.05, 1.37], [-0.05, 0.995]],
      [[-0.27, 1.0], [-0.27, 1.37], [-0.86, 1.36], [-0.86, 1.015]],
      [[-0.92, 1.018], [-0.92, 1.355], [-1.1, 1.345], [-1.27, 1.06]],
    ],
    side(s) {
      // chrome window line and roof-edge strip, black sills and arch trims
      s.line('chrome', [[0.93, 0.983], [-1.2, 1.043]], 0.002, 0.012);
      s.line('chrome', [[0.45, 1.255], [0.2, 1.375], [-0.2, 1.39], [-0.9, 1.378], [-1.12, 1.362]], -0.004, 0.012);
      const s0 = -1.26 + 0.45;
      const s1 = 1.46 - 0.45;
      s.plates('trim', [[s0, 0.21], [s1, 0.21], [s1, 0.3], [s0, 0.3]], 0.004, 0.01);
      for (const ax of [1.46, -1.26]) s.plates('trim', s.ring(ax, 0.43, 0.47), 0.005, 0.008);
      s.line('gloss', [[0.96, 0.3], [0.96, 0.97]], 0.004, 0.006);
      s.line('gloss', [[-0.16, 0.3], [-0.16, 1.0]], 0.004, 0.006);
      s.line('gloss', [[-0.9, 1.03], [-0.85, 0.62], [-0.82, 0.3]], 0.004, 0.006);
      s.handles([[0.18, 0.85], [-0.74, 0.88]]);
    },
    details(a) {
      // tall light blades at the corners with a light line over the headlamps, slim chrome bar
      // across the nose, black grille and a wide lower intake
      for (const sg of [-1, 1]) {
        a.box(1, 'gloss', 0.24, 0.12, 0.68, sg * 0.64);
        a.stroke(1, 'lightWarm', [0.48, sg * 0.77], [0.78, sg * 0.785], 0.024);
        a.stroke(1, 'lightWarm', [0.78, sg * 0.785], [0.75, sg * 0.55], 0.016);
        a.side('lightWarm', [2.06, 0.825], [2.32, 0.78], 0.02);
        a.side('lightR', [-2.27, 0.96], [-2.32, 0.62], 0.05);
      }
      a.stroke(1, 'chrome', [0.69, -0.55], [0.69, 0.55], 0.02);
      a.box(1, 'grilleMesh', 1.1, 0.1, 0.615, 0);
      a.decal(1, 'kia', 0.3, 0.075, 0.78, 0);
      a.box(1, 'grilleMesh', 1.4, 0.22, 0.32, 0);
      a.box(1, 'trim', 1.7, 0.06, 0.25, 0);
      // full-width light bar turning down at the corners, emblem, badge, black lower bumper
      a.stroke(-1, 'lightR', [0.83, -0.77], [0.83, 0.77], 0.026);
      for (const sg of [-1, 1]) {
        a.stroke(-1, 'lightR', [0.84, sg * 0.77], [0.56, sg * 0.78], 0.05);
        a.box(-1, 'lightR', 0.2, 0.02, 0.33, sg * 0.55);
      }
      a.decal(-1, 'kia', 0.3, 0.075, 0.9, 0);
      a.decal(-1, 'k4', 0.12, 0.045, 0.6, -0.45);
      a.box(-1, 'trim', 1.6, 0.22, 0.25, 0, 0.03, 0.004);
    },
  },
  k5: {
    paint: '#3d4045', metallic: true, rim: 'rimY5', mirror: [0.82, 1.07], fin: -1.0, handle: 'paint',
    L: 4.905, W: 1.86, H: 1.445, r: 0.335, tw: 0.235, gc: 0.21, axF: 1.56, axR: -1.29, arch: 0.45,
    beltY: 1.0, roofY: 1.445, round: 0.14, sunroof: [-0.05, -0.75, 0.5],
    nose: [[2.33, 0.25], [2.42, 0.31], [2.4525, 0.42], [2.445, 0.58], [2.42, 0.7], [2.36, 0.78], [2.2, 0.84],
      [1.9, 0.9], [1.5, 0.96], [1.15, 1.0], [1.0, 1.02]],
    belt: [[0.92, 0.99], [-1.3, 1.03], [-2.05, 1.09]],
    tail: [[-2.05, 1.09], [-2.3, 1.06], [-2.38, 1.03], [-2.4, 0.95], [-2.43, 0.82], [-2.45, 0.6], [-2.44, 0.42],
      [-2.39, 0.31], [-2.3, 0.25]],
    glass: [[1.05, 1.01], [0.25, 1.405], [-0.1, 1.445], [-0.55, 1.44], [-0.95, 1.41], [-1.25, 1.36], [-1.6, 1.25],
      [-1.85, 1.17], [-2.08, 1.085], [-1.3, 1.01], [0.92, 0.975]],
    ws: [0, 1], rg: [4, 8],
    dlo: [[0.93, 0.985], [0.45, 1.25], [0.25, 1.345], [-0.04, 1.36], [-0.6, 1.355], [-1.0, 1.335],
      [-1.34, 1.065], [-1.34, 1.025]],
    windows: [
      [[0.9, 0.995], [0.45, 1.24], [0.25, 1.335], [-0.04, 1.35], [-0.04, 1.0]],
      [[-0.22, 1.005], [-0.22, 1.35], [-0.6, 1.345], [-0.82, 1.33], [-0.82, 1.012]],
      [[-0.88, 1.014], [-0.88, 1.325], [-1.0, 1.32], [-1.3, 1.07], [-1.3, 1.03]],
    ],
    side(s) {
      // chrome line from the mirror over the windows down the C-pillar
      s.line('chrome', [[0.93, 0.995], [0.45, 1.258], [0.25, 1.36], [-0.1, 1.38], [-0.6, 1.375], [-1.0, 1.352],
        [-1.3, 1.25], [-1.62, 1.12]], -0.004, 0.014);
      s.line('chrome', [[0.93, 0.988], [-1.3, 1.028]], 0.002, 0.01);
      const s0 = -1.29 + 0.47;
      const s1 = 1.56 - 0.47;
      s.plates('trim', [[s0, 0.21], [s1, 0.21], [s1, 0.28], [s0, 0.28]], 0.004, 0.01);
      s.line('gloss', [[0.96, 0.3], [0.96, 0.98]], 0.004, 0.006);
      s.line('gloss', [[-0.13, 0.28], [-0.13, 1.0]], 0.004, 0.006);
      s.line('gloss', [[-0.88, 1.02], [-0.88, 0.62], [-0.82, 0.3]], 0.004, 0.006);
      s.handles([[0.22, 0.86], [-0.75, 0.88]]);
    },
    details(a) {
      // amber light lines with forked outer ends, wide black mesh grille under the emblem,
      // lower intake, black side vents with chrome blades
      for (const sg of [-1, 1]) {
        a.box(1, 'gloss', 0.3, 0.12, 0.715, sg * 0.62);
        a.stroke(1, 'lightA', [0.712, sg * 0.47], [0.715, sg * 0.74], 0.018);
        a.stroke(1, 'lightA', [0.715, sg * 0.74], [0.79, sg * 0.78], 0.018);
        a.stroke(1, 'lightA', [0.715, sg * 0.74], [0.65, sg * 0.78], 0.018);
        a.box(1, 'gloss', 0.11, 0.24, 0.37, sg * 0.71);
        a.stroke(1, 'chrome', [0.26, sg * 0.76], [0.48, sg * 0.775], 0.018);
        a.side('lightA', [2.06, 0.8], [2.4, 0.75], 0.02);
        a.side('lightR', [-2.33, 0.97], [-2.42, 0.7], 0.05);
      }
      a.box(1, 'grilleMesh', 1.0, 0.15, 0.625, 0);
      a.decal(1, 'kia', 0.3, 0.075, 0.795, 0);
      a.box(1, 'grilleMesh', 1.1, 0.22, 0.31, 0);
      a.stroke(1, 'chrome', [0.27, -0.65], [0.27, 0.65], 0.016);
      // light bar with hooks down the corners, emblem above it, badge, twin trapezoid tips
      a.stroke(-1, 'lightR', [0.86, -0.74], [0.86, 0.74], 0.026);
      for (const sg of [-1, 1]) {
        a.stroke(-1, 'lightR', [0.86, sg * 0.74], [0.63, sg * 0.775], 0.05);
        a.box(-1, 'alu', 0.3, 0.085, 0.22, sg * 0.6, 0.03, 0.01);
        a.box(-1, 'gloss', 0.25, 0.05, 0.22, sg * 0.6, 0.03, 0.014);
        a.box(-1, 'lightR', 0.18, 0.02, 0.42, sg * 0.62);
      }
      a.decal(-1, 'kia', 0.3, 0.075, 0.94, 0);
      a.decal(-1, 'k5', 0.12, 0.045, 0.74, -0.5);
      a.box(-1, 'trim', 1.6, 0.12, 0.3, 0);
      a.stroke(-1, 'chrome', [0.24, -0.4], [0.24, 0.4], 0.014);
    },
  },
  k8: {
    paint: '#17181b', metallic: false, rim: 'rimBlade', mirror: [0.86, 1.07], fin: -1.12, handle: 'chrome',
    L: 5.015, W: 1.875, H: 1.455, r: 0.34, tw: 0.245, gc: 0.22, axF: 1.56, axR: -1.335, arch: 0.44,
    beltY: 1.0, roofY: 1.455, round: 0.13, sunroof: [0.12, -0.95, 0.6],
    nose: [[2.38, 0.24], [2.47, 0.29], [2.5075, 0.38], [2.5075, 0.62], [2.49, 0.78], [2.44, 0.86], [2.3, 0.9],
      [2.0, 0.95], [1.6, 0.99], [1.25, 1.02], [1.06, 1.03]],
    belt: [[0.95, 0.995], [-1.6, 1.025], [-2.1, 1.09]],
    tail: [[-2.1, 1.09], [-2.35, 1.045], [-2.47, 1.01], [-2.49, 0.95], [-2.505, 0.8], [-2.5075, 0.6], [-2.49, 0.42],
      [-2.45, 0.32], [-2.38, 0.26], [-2.3, 0.24]],
    glass: [[1.12, 1.02], [0.2, 1.42], [-0.2, 1.455], [-0.7, 1.445], [-1.1, 1.4], [-1.5, 1.29], [-1.85, 1.17],
      [-2.12, 1.08], [-1.6, 1.015], [0.95, 0.985]],
    ws: [0, 1], rg: [4, 7],
    dlo: [[0.95, 0.99], [0.56, 1.225], [0.2, 1.39], [0.05, 1.4], [-0.6, 1.395], [-0.95, 1.37], [-1.6, 1.025]],
    windows: [
      [[0.92, 1.0], [0.55, 1.21], [0.2, 1.375], [0.05, 1.385], [0.05, 1.005]],
      [[-0.1, 1.008], [-0.1, 1.385], [-0.6, 1.38], [-0.92, 1.355], [-0.98, 1.012]],
      [[-1.1, 1.015], [-1.1, 1.25], [-1.56, 1.035]],
    ],
    side(s) {
      // chrome window surround from the mirror down to the boot, chrome belt, the long chrome
      // strip low on the doors
      s.line('chrome', [[0.95, 1.0], [0.56, 1.235], [0.2, 1.4], [-0.1, 1.412], [-0.6, 1.405], [-0.95, 1.378],
        [-1.6, 1.035]], -0.004, 0.014);
      s.line('chrome', [[0.95, 0.993], [-1.6, 1.022]], 0.002, 0.012);
      s.line('chrome', [[0.95, 0.31], [-0.7, 0.355], [-0.84, 0.4]], 0.004, 0.016);
      s.line('gloss', [[0.98, 0.33], [0.98, 0.98]], 0.004, 0.006);
      s.line('gloss', [[-0.02, 0.3], [-0.02, 1.0]], 0.004, 0.006);
      s.line('gloss', [[-1.02, 1.0], [-0.93, 0.62], [-0.87, 0.3]], 0.004, 0.006);
      s.handles([[0.2, 0.84], [-0.85, 0.86]]);
    },
    details(a) {
      // vertical light blades at the corners joined by a thin light line, wide black grille,
      // emblem, number plate, silver lip
      for (const sg of [-1, 1]) {
        a.stroke(1, 'lightW', [0.37, sg * 0.75], [0.77, sg * 0.76], 0.038);
        a.side('lightW', [2.12, 0.865], [2.44, 0.84], 0.015);
        a.side('lightR', [-2.12, 0.98], [-2.46, 0.93], 0.03);
        a.side('lightR', [-2.46, 0.93], [-2.44, 0.74], 0.03);
      }
      a.stroke(1, 'lightW', [0.79, -0.72], [0.775, 0], 0.014);
      a.stroke(1, 'lightW', [0.775, 0], [0.79, 0.72], 0.014);
      a.box(1, 'gloss', 1.36, 0.34, 0.57, 0);
      a.decal(1, 'kia', 0.32, 0.08, 0.835, 0);
      a.decal(1, 'plateK8', 0.52, 0.11, 0.43, 0, 0.022);
      a.stroke(1, 'alu', [0.27, -0.8], [0.27, 0.8], 0.02);
      // light bar with ends turning down the corners, emblem, badge, plate, chrome strip
      a.stroke(-1, 'lightR', [0.9, -0.74], [0.9, 0.74], 0.03);
      for (const sg of [-1, 1]) {
        a.stroke(-1, 'lightR', [0.9, sg * 0.74], [0.68, sg * 0.79], 0.045);
        a.box(-1, 'lightR', 0.2, 0.02, 0.32, sg * 0.6);
      }
      a.decal(-1, 'kia', 0.32, 0.08, 0.8, 0);
      a.decal(-1, 'k8', 0.12, 0.045, 0.66, -0.5);
      a.decal(-1, 'plateK8', 0.52, 0.11, 0.45, 0);
      a.stroke(-1, 'alu', [0.28, -0.75], [0.28, 0.75], 0.02);
    },
  },
};
const SEDAN_MODELS = Object.keys(SEDANS);

// Half width at (x, y) as a share of W/2: full up to the shoulder, then the glasshouse leans
// in towards the roof; the ends are rounded in plan view.
function sedanWidth(d, x, y) {
  const b = d.beltY;
  const t = d.roofY;
  const table = [[b - 0.3, 1], [b - 0.12, 0.985], [b - 0.02, 0.955], [b + 0.08, 0.9], [b + 0.2, 0.84],
    [t - 0.12, 0.77], [t - 0.03, 0.72], [t + 0.03, 0.68]];
  let k = 1;
  if (y > table[0][0]) {
    k = table[table.length - 1][1];
    for (let i = 0; i < table.length - 1; i++) {
      if (y <= table[i + 1][0]) {
        k = table[i][1] + ((y - table[i][0]) / (table[i + 1][0] - table[i][0])) * (table[i + 1][1] - table[i][1]);
        break;
      }
    }
  }
  const e = Math.abs(x) / (d.L / 2);
  if (e > 0.6) k *= 1 - d.round * Math.min(1, (e - 0.6) / 0.4) ** 2;
  return k;
}

// Height of the top of a profile polyline at x (between its first and last point).
function topAt(points, x) {
  for (let i = 0; i < points.length - 1; i++) {
    const [x0, y0] = points[i];
    const [x1, y1] = points[i + 1];
    if ((x - x0) * (x - x1) <= 0 && x0 !== x1) return y0 + ((x - x0) / (x1 - x0)) * (y1 - y0);
  }
  return points[0][1];
}

function buildSedan(name) {
  const d = SEDANS[name];
  const kit = new Kit();
  const half = d.W / 2;
  // thin plates with the given outline on both sides, `off` outside the full-width surface
  const sidePlates = (slot, outline, off, thick = 0.004) => {
    const g = new THREE.ExtrudeGeometry(shapeFrom(outline), { depth: thick, bevelEnabled: false, curveSegments: 4 });
    g.translate(0, 0, -thick / 2);
    for (const sg of [-1, 1]) kit.add(slot, g, at(0, 0, sg * (half + off)));
  };
  const sideLine = (slot, pts, off, thick, depth = 0.006) => {
    for (const sg of [-1, 1]) {
      const z = sg * (half + off);
      for (let i = 0; i < pts.length - 1; i++) {
        barBetween(kit, slot, V(pts[i][0], pts[i][1], z), V(pts[i + 1][0], pts[i + 1][1], z), thick, depth);
      }
    }
  };

  // lower body with the wheel arches, glasshouse in body colour
  const lower = [...archPoints(d.axR, d.r, d.arch, d.gc), ...archPoints(d.axF, d.r, d.arch, d.gc),
    ...d.nose, ...d.belt, ...d.tail.slice(1)];
  kit.add('paint', subdivide(extrudeShape(shapeFrom(insetPolygon(lower, 0.04)), d.W, 0.04, 3), 0.12));
  kit.add('paint', subdivide(extrudeShape(shapeFrom(insetPolygon(d.glass, 0.03)), d.W - 0.03, 0.03, 2), 0.12));

  // black window area, side glass, windscreen, rear glass, sunroof, side trim
  sidePlates('gloss', d.dlo, -0.0105);
  for (const w of d.windows) sidePlates('sideGlass', w, -0.006);
  const panes = ([i0, i1], inset) => {
    for (let i = i0; i < i1; i++) {
      const [p0, p1] = [d.glass[i], d.glass[i + 1]];
      const n = normalOf(p0, p1);
      const a = along(p0, p1, i === i0 ? 0.04 : 0).addScaledVector(n, 0.004);
      const b = along(p0, p1, i === i1 - 1 ? 0.95 : 1).addScaledVector(n, 0.004);
      barBetween(kit, 'glass', a, b, 0.006, d.W - inset, 0.1);
    }
  };
  panes(d.ws, 0.2);
  panes(d.rg, 0.36);
  if (d.sunroof) {
    const [x0, x1, share] = d.sunroof;
    const y0 = topAt(d.glass.slice(d.ws[1], d.rg[0] + 1), x0) + 0.004;
    const y1 = topAt(d.glass.slice(d.ws[1], d.rg[0] + 1), x1) + 0.004;
    barBetween(kit, 'glass', V(x0, y0, 0), V(x1, y1, 0), 0.006, d.W * share, 0.1);
  }
  d.side({
    line: sideLine,
    plates: sidePlates,
    ring: (ax, r0, r1) => [...archPoints(ax, d.r, r1, d.gc), ...archPoints(ax, d.r, r0, d.gc).reverse()],
    handles: (list) => {
      for (const [hx, hy] of list) {
        for (const sg of [-1, 1]) kit.add(d.handle, new THREE.BoxGeometry(0.17, 0.026, 0.012), at(hx, hy, sg * (half + 0.005)));
      }
    },
  });

  // tumblehome, rounded ends and a slight crown across the hood, the roof and the boot
  kit.deform((pos) => {
    for (let i = 0; i < pos.count; i++) {
      const y = pos.getY(i);
      const z = pos.getZ(i);
      pos.setZ(i, z * sedanWidth(d, pos.getX(i), y));
      if (y > 0.8) pos.setY(i, y + 0.025 * Math.min(1, (y - 0.8) / 0.2) * Math.max(0, 1 - (z / half) ** 2));
    }
  });

  // wheels and wheel-well liners
  for (const ax of [d.axF, d.axR]) {
    kit.add('trim', new THREE.BoxGeometry(d.arch * 1.8, d.arch * 1.05, d.W - 2 * d.tw - 0.14), at(ax, d.r + d.arch * 0.38, 0));
    for (const sg of [-1, 1]) {
      const zc = sg * (half - d.tw / 2 - 0.03);
      kit.add('tire', tireGeometry(d.r, d.tw), at(ax, d.r, zc));
      const disc = new THREE.CircleGeometry(d.r * 0.7, 32);
      kit.add(d.rim, disc, at(ax, d.r, zc + sg * (d.tw / 2 + 0.002), 0, sg > 0 ? 0 : Math.PI, 0));
      kit.add('trim', disc, at(ax, d.r, zc - sg * (d.tw / 2 + 0.002), 0, sg > 0 ? Math.PI : 0, 0));
    }
  }

  // door mirrors: body-colour caps on black arms; shark-fin antenna
  const fx = (y) => xAt(d.nose, y);
  const rx = (y) => xAt(d.tail, y);
  const hw = (x, y) => half * sedanWidth(d, x, y);
  const ball = new THREE.SphereGeometry(1, 16, 10);
  const [mx, my] = d.mirror;
  for (const sg of [-1, 1]) {
    const zb = sg * hw(mx, my - 0.05);
    barBetween(kit, 'trim', V(mx + 0.05, my - 0.04, zb - sg * 0.03), V(mx, my + 0.01, zb + sg * 0.07), 0.035, 0.05);
    kit.add('paint', ball, at(mx - 0.03, my + 0.03, zb + sg * 0.12, 0, 0, 0, 0.1, 0.065, 0.11));
  }
  const finY = topAt(d.glass.slice(d.ws[1], d.rg[1] + 1), d.fin) + 0.022;
  const fin = extrudeShape(shapeFrom([[0.06, 0], [-0.12, 0], [-0.105, 0.02], [-0.02, 0.06], [0.02, 0.055]]), 0.05, 0);
  kit.add('gloss', fin, at(d.fin, finY, 0));

  // lamps, grilles, emblems and plates: per model, flush on the front (dir 1) and the rear
  // (dir -1) faces; [y, z] pairs
  const faceX = (dir, y) => (dir > 0 ? fx(y) : rx(y));
  d.details({
    // a box sticking out of a face by `out`, w across and h tall
    box: (dir, slot, w, h, y, z, depth = 0.03, out = 0.006) => {
      kit.add(slot, new THREE.BoxGeometry(depth, h, w), at(faceX(dir, y) + dir * (out - depth / 2), y, z));
    },
    // a stroke on a face from a to b (square section)
    stroke: (dir, slot, a, b, size = 0.025) => {
      const p = ([y, z]) => V(faceX(dir, y) + dir * (0.006 - size / 2), y, z);
      barBetween(kit, slot, p(a), p(b), size, size);
    },
    decal: (dir, name, w, h, y, z, out = 0.009) => {
      kit.add(`decal:${name}`, new THREE.PlaneGeometry(w, h), at(faceX(dir, y) + dir * out, y, z, 0, dir > 0 ? Math.PI / 2 : -Math.PI / 2, 0));
    },
    // a stroke along both sides of the body from a = [x, y] to b = [x, y]
    side: (slot, a, b, size = 0.025) => {
      for (const sg of [-1, 1]) {
        const p = ([x, y]) => V(x, y, sg * (hw(x, y) + 0.004 - size / 2));
        barBetween(kit, slot, p(a), p(b), size, size);
      }
    },
  });
  return kit.build({ crease: 38 });
}

// A built model at another uniform scale (measured size against the reference size).
function scaleParts(parts, s) {
  if (Math.abs(s - 1) > 1e-6) {
    for (const p of parts) {
      p.geometry.scale(s, s, s);
      p.geometry.computeBoundingSphere();
    }
  }
  return parts;
}

// ── own vehicle: IONIQ 5 ────────────────────────────────────────────────────
// Published dimensions: 4635 × 1890 × 1605 mm, wheelbase 3000 mm, front overhang 845 mm,
// 255/45 R20 tyres. The outlines are the finished surfaces (front = +x, ground y = 0) measured
// on side, front, rear and top reference photos scaled to those dimensions.
const I5 = {
  L: 4.635, W: 1.89, r: 0.369, tw: 0.255, gc: 0.21, axF: 1.4725, axR: -1.5275, arch: 0.5,
  // front face from the bottom of the bumper over the lamp band and the clamshell hood to the
  // base of the windscreen
  nose: [[2.2, 0.25], [2.29, 0.3], [2.3175, 0.38], [2.3175, 0.68], [2.272, 0.71], [2.262, 0.845],
    [2.2, 0.888], [2.09, 0.94], [1.95, 0.99], [1.75, 1.045], [1.5, 1.085], [1.25, 1.103], [1.15, 1.106]],
  // window line, rising towards the rear
  belt: [[0.84, 1.08], [-1.43, 1.165], [-2.08, 1.178]],
  // tail from the base of the rear glass down to the bottom of the rear bumper
  tail: [[-2.08, 1.178], [-2.19, 1.13], [-2.255, 1.06], [-2.265, 0.95], [-2.28, 0.85], [-2.275, 0.7],
    [-2.3, 0.55], [-2.3175, 0.47], [-2.3, 0.4], [-2.255, 0.35], [-2.2, 0.3], [-2.13, 0.265]],
  // glasshouse: windscreen, arched roof, rear glass and back along the window line
  glass: [[1.2, 1.07], [0.16, 1.562], [-0.1, 1.593], [-0.45, 1.605], [-0.85, 1.598], [-1.2, 1.574],
    [-1.45, 1.545], [-1.62, 1.5], [-1.85, 1.44], [-2.12, 1.16], [-1.43, 1.14], [0.84, 1.055]],
  spoiler: [[-1.38, 1.562], [-1.86, 1.507], [-1.86, 1.452], [-1.7, 1.438], [-1.4, 1.5]],
  // body-colour C-pillar: from the rear door window back to the black quarter glass under the
  // spoiler (the gap in this outline)
  cPillar: [[-1.433, 1.14], [-1.077, 1.505], [-1.06, 1.555], [-1.4, 1.535], [-1.7, 1.455], [-1.79, 1.445],
    [-1.51, 1.39], [-2.113, 1.161]],
  windows: [
    [[0.8, 1.09], [0.2, 1.47], [0.05, 1.51], [-0.19, 1.525], [-0.19, 1.12]],
    [[-0.29, 1.127], [-0.29, 1.525], [-1.06, 1.505], [-1.42, 1.175]],
  ],
  // the diagonal crease across the doors: the faces above it are in shade
  shade: [
    [[0.87, 0.9], [-0.24, 0.975], [-0.24, 0.64]],
    [[-0.26, 0.975], [-1.25, 0.995], [-1.02, 0.53], [-0.26, 0.64]],
  ],
};

// Half width at (x, y) as a share of W/2: full up to the shoulder, then the clamshell shoulder
// and the glasshouse lean in (front and rear photos); the ends are rounded in plan view.
const I5_WIDTH = [[0.8, 1], [0.88, 0.989], [0.94, 0.952], [1.0, 0.91], [1.05, 0.873], [1.1, 0.847],
  [1.25, 0.757], [1.43, 0.667], [1.53, 0.619], [1.58, 0.577], [1.62, 0.5]];
function i5Width(x, y) {
  let k = 1;
  if (y > I5_WIDTH[0][0]) {
    k = I5_WIDTH[I5_WIDTH.length - 1][1];
    for (let i = 0; i < I5_WIDTH.length - 1; i++) {
      const [y0, k0] = I5_WIDTH[i];
      const [y1, k1] = I5_WIDTH[i + 1];
      if (y <= y1) {
        k = k0 + ((y - y0) / (y1 - y0)) * (k1 - k0);
        break;
      }
    }
  }
  const e = Math.abs(x) / (I5.L / 2);
  if (e > 0.62) k *= 1 - 0.1 * Math.min(1, (e - 0.62) / 0.38) ** 2;
  return k;
}

// Moves every vertex of a closed outline inwards by d (mitred corners): an extrusion bevel of
// d grows it back to the drawn outline.
function insetPolygon(pts, d) {
  let area = 0;
  for (let i = 0; i < pts.length; i++) {
    const [x0, y0] = pts[i];
    const [x1, y1] = pts[(i + 1) % pts.length];
    area += x0 * y1 - x1 * y0;
  }
  const s = area > 0 ? 1 : -1;
  const n = pts.length;
  const unit = (dx, dy) => {
    const l = Math.hypot(dx, dy) || 1;
    return [dx / l, dy / l];
  };
  return pts.map((p, i) => {
    const a = pts[(i + n - 1) % n];
    const b = pts[(i + 1) % n];
    const e1 = unit(p[0] - a[0], p[1] - a[1]);
    const e2 = unit(b[0] - p[0], b[1] - p[1]);
    const n1 = [s * e1[1], -s * e1[0]];
    const n2 = [s * e2[1], -s * e2[0]];
    const f = d / Math.max(0.3, 1 + n1[0] * n2[0] + n1[1] * n2[1]);
    return [p[0] - (n1[0] + n2[0]) * f, p[1] - (n1[1] + n2[1]) * f];
  });
}

// Points of a wheel arch from its rear foot over the top to its front foot at height y.
function archPoints(ax, r, R, y, steps = 16) {
  const t = Math.asin(clamp((y - r) / R, -0.99, 0.99));
  const pts = [];
  for (let i = 0; i <= steps; i++) {
    const a = Math.PI - t + ((2 * t - Math.PI) * i) / steps;
    pts.push([ax + R * Math.cos(a), r + R * Math.sin(a)]);
  }
  return pts;
}

function buildIoniq5() {
  const d = I5;
  const kit = new Kit();
  const half = d.W / 2;
  // a thin plate with the given outline on both sides of the body, `off` outside the surface
  const sidePlates = (slot, outline, off, thick = 0.004) => {
    const g = new THREE.ExtrudeGeometry(shapeFrom(outline), { depth: thick, bevelEnabled: false, curveSegments: 4 });
    g.translate(0, 0, -thick / 2);
    for (const sg of [-1, 1]) kit.add(slot, g, at(0, 0, sg * (half + off)));
  };

  // lower body with the wheel arches; glasshouse (black: window frames, pillars, glass roof);
  // spoiler
  const lower = [...archPoints(d.axR, d.r, d.arch, d.gc), ...archPoints(d.axF, d.r, d.arch, d.gc), [2.02, 0.225],
    ...d.nose, ...d.belt, ...d.tail.slice(1)];
  kit.add('paint', subdivide(extrudeShape(shapeFrom(insetPolygon(lower, 0.04)), d.W, 0.04, 3), 0.12));
  kit.add('gloss', subdivide(extrudeShape(shapeFrom(insetPolygon(d.glass, 0.03)), d.W - 0.02, 0.03, 2), 0.12));
  kit.add('paint', extrudeShape(shapeFrom(insetPolygon(d.spoiler, 0.02)), d.W, 0.02, 2));

  // windows, windscreen and rear glass in front of the black glasshouse
  for (const w of d.windows) sidePlates('sideGlass', w, -0.006);
  sidePlates('paint', d.cPillar, -0.006);
  const [ws0, ws1] = [d.glass[0], d.glass[1]];
  const nWs = normalOf(ws0, ws1);
  barBetween(kit, 'glass', along(ws0, ws1, 0.05).addScaledVector(nWs, 0.004), along(ws0, ws1, 0.96).addScaledVector(nWs, 0.004), 0.006, d.W - 0.16, 0.1);
  const [rg0, rg1] = [d.glass[8], d.glass[9]];
  const nRg = normalOf(rg0, rg1);
  barBetween(kit, 'glass', along(rg0, rg1, 0.08).addScaledVector(nRg, 0.004), along(rg0, rg1, 0.9).addScaledVector(nRg, 0.004), 0.006, d.W - 0.36, 0.1);
  // silver strips along both roof edges, the seam between the two roof glass panels
  for (let i = 1; i < 7; i++) {
    const [a, b] = [d.glass[i], d.glass[i + 1]];
    for (const sg of [-1, 1]) barBetween(kit, 'paint', V(a[0], a[1] + 0.004, sg * 0.905), V(b[0], b[1] + 0.004, sg * 0.905), 0.02, 0.09);
  }
  kit.add('trim', new THREE.BoxGeometry(0.012, 0.004, d.W - 0.1), at(-0.47, 1.607, 0));

  // dark cladding over the wheel arches and along the sills, the black line above the sill,
  // the ribbed garnish, the shaded faces of the door crease, shut lines and flush handles
  for (const ax of [d.axF, d.axR]) {
    const ring = [...archPoints(ax, d.r, d.arch + 0.065, d.gc), ...archPoints(ax, d.r, d.arch, d.gc).reverse()];
    sidePlates('clad', ring, 0.005, 0.008);
  }
  const s0 = d.axR + d.arch + 0.035;
  const s1 = d.axF - d.arch - 0.035;
  sidePlates('clad', [[s0, d.gc], [s1, d.gc], [s1, 0.41], [s0, 0.41]], 0.004, 0.012);
  sidePlates('gloss', [[s0, 0.41], [s1, 0.41], [s1, 0.43], [s0, 0.43]], 0.004, 0.012);
  sidePlates('garnish', [[-0.95, 0.43], [0.87, 0.43], [0.6, 0.52], [-0.6, 0.52]], 0.003, 0.006);
  for (const p of d.shade) sidePlates('shade', p, 0.002);
  for (const sg of [-1, 1]) {
    const z = sg * (half + 0.006);
    const line = (a, b) => barBetween(kit, 'gloss', V(a[0], a[1], z), V(b[0], b[1], z), 0.007, 0.006);
    line([0.885, 0.53], [0.905, 1.075]);
    line([-0.245, 0.43], [-0.245, 1.118]);
    line([-1.43, 1.16], [-1.39, 0.9]);
    for (const [hx, hy] of [[-0.09, 0.935], [-1.19, 0.99]]) {
      kit.add('alu', new THREE.BoxGeometry(0.2, 0.028, 0.008), at(hx, hy, sg * (half + 0.006)));
    }
  }

  // the clamshell shoulder, the glasshouse leaning in, the rounded ends and a slight crown
  // across the hood and the roof
  kit.deform((pos) => {
    for (let i = 0; i < pos.count; i++) {
      const y = pos.getY(i);
      const z = pos.getZ(i);
      pos.setZ(i, z * i5Width(pos.getX(i), y));
      if (y > 0.85) pos.setY(i, y + 0.03 * Math.min(1, (y - 0.85) / 0.2) * Math.max(0, 1 - (z / half) ** 2));
    }
  });

  // wheels (track 1.64 m) and the wheel-well liners
  for (const ax of [d.axF, d.axR]) {
    kit.add('trim', new THREE.BoxGeometry(d.arch * 1.8, d.arch * 1.05, d.W - 2 * d.tw - 0.14), at(ax, d.r + d.arch * 0.38, 0));
    for (const sg of [-1, 1]) {
      const zc = sg * (half - d.tw / 2 - 0.005);
      kit.add('tire', tireGeometry(d.r, d.tw), at(ax, d.r, zc));
      const disc = new THREE.CircleGeometry(d.r * 0.69, 32);
      kit.add('rimTurbine', disc, at(ax, d.r, zc + sg * (d.tw / 2 + 0.002), 0, sg > 0 ? 0 : Math.PI, 0));
      kit.add('trim', disc, at(ax, d.r, zc - sg * (d.tw / 2 + 0.002), 0, sg > 0 ? Math.PI : 0, 0));
    }
  }

  // door mirrors: body-colour cap over a black base on a short arm
  const ball = new THREE.SphereGeometry(1, 16, 10);
  for (const sg of [-1, 1]) {
    barBetween(kit, 'trim', V(0.71, 1.1, sg * 0.79), V(0.66, 1.13, sg * 0.86), 0.035, 0.05);
    kit.add('trim', ball, at(0.63, 1.14, sg * 0.895, 0, 0, 0, 0.11, 0.035, 0.088));
    kit.add('paint', ball, at(0.625, 1.177, sg * 0.895, 0, 0, 0, 0.125, 0.062, 0.095));
  }

  // front: full-width lamp band (U-shaped lamps at the ends, black between), emblem on the
  // hood, lower bumper with dark corners, silver bar, black intake and silver lip
  const fx = (y) => xAt(d.nose, y);
  const hy = 0.775;
  const fb = fx(hy) - 0.008;
  kit.add('gloss', new THREE.BoxGeometry(0.03, 0.12, 0.83), at(fb, hy, 0));
  for (const sg of [-1, 1]) {
    kit.add('gloss', new THREE.BoxGeometry(0.03, 0.12, 0.43), at(fb, hy, sg * 0.625));
    kit.add('pixelU', new THREE.PlaneGeometry(0.41, 0.1), at(fb + 0.0165, hy, sg * 0.625, 0, Math.PI / 2, 0));
  }
  kit.add('gloss', new THREE.BoxGeometry(0.006, 0.05, 0.012), at(d.nose[3][0] + 0.002, 0.65, 0));
  const emblem = new THREE.CylinderGeometry(0.085, 0.085, 0.008, 28);
  const badgeOn = (a, b, size) => {
    const n = normalOf(a, b);
    const p = along(a, b, 0.5).addScaledVector(n, 0.005);
    kit.add('chrome', emblem, at(p.x, p.y, 0, 0, 0, -Math.atan2(n.x, n.y), 0.5 * size, 1, size));
  };
  badgeOn(d.nose[5], d.nose[6], 1);
  const fl = d.nose[3][0];
  for (const sg of [-1, 1]) kit.add('clad', new THREE.BoxGeometry(0.012, 0.16, 0.26), at(fl + 0.004, 0.38, sg * 0.7));
  kit.add('alu', new THREE.BoxGeometry(0.014, 0.03, 1.24), at(fl + 0.006, 0.425, 0));
  kit.add('gloss', new THREE.BoxGeometry(0.04, 0.09, 1.16), at(fl - 0.017, 0.355, 0));
  kit.add('steel', new THREE.BoxGeometry(0.044, 0.08, 0.13), at(fl - 0.015, 0.355, 0));
  kit.add('alu', new THREE.BoxGeometry(0.12, 0.035, 1.6), at(2.21, 0.262, 0));

  // rear: black band across the tailgate with four pixel lamps and the model name, chrome line
  // under it, emblem, tailgate seams, dark lower corners, light bar with reflectors, diffuser
  // with a silver skid, brake light on the spoiler, shark-fin antenna
  const rx = (y) => xAt(d.tail, y);
  const ty = 0.955;
  const rb = rx(ty) + 0.008;
  kit.add('gloss', new THREE.BoxGeometry(0.03, 0.11, 1.54), at(rb, ty, 0));
  for (const sg of [-1, 1]) {
    for (const [zc, w] of [[0.655, 0.17], [0.45, 0.18]]) {
      kit.add('pixelR', new THREE.PlaneGeometry(w, 0.068), at(rb - 0.0165, ty, sg * zc, 0, -Math.PI / 2, 0));
    }
  }
  kit.add('pixelBadge', new THREE.PlaneGeometry(0.36, 0.045), at(rb - 0.0165, ty, 0, 0, -Math.PI / 2, 0));
  kit.add('alu', new THREE.BoxGeometry(0.01, 0.008, 1.54), at(rx(0.893) - 0.002, 0.893, 0));
  badgeOn(d.tail[1], d.tail[2], 0.94);
  for (const sg of [-1, 1]) {
    const z = sg * 0.6;
    barBetween(kit, 'gloss', V(rx(0.67) - 0.003, 0.67, z), V(rx(0.88) - 0.003, 0.88, z), 0.007, 0.006);
    const corner = extrudeShape(shapeFrom([[0.55, 0.42], [0.86, 0.42], [0.86, 0.63]]), 0.03, 0);
    kit.add('clad', corner, at(-2.298, 0, 0, 0, sg > 0 ? -Math.PI / 2 : Math.PI / 2, 0));
  }
  kit.add('gloss', new THREE.BoxGeometry(0.006, 0.007, 1.2), at(rx(0.665) - 0.003, 0.665, 0));
  kit.add('alu', new THREE.BoxGeometry(0.03, 0.065, 1.68), at(-2.31, 0.443, 0));
  for (const sg of [-1, 1]) kit.add('lightR', new THREE.BoxGeometry(0.01, 0.022, 0.3), at(-2.327, 0.455, sg * 0.61));
  const [df0, df1] = [d.tail[8], d.tail[10]];
  const nDf = normalOf(df0, df1);
  barBetween(kit, 'clad', along(df0, df1, 0).addScaledVector(nDf, 0.008), along(df0, df1, 1).addScaledVector(nDf, 0.008), 0.012, 1.6);
  barBetween(kit, 'alu', along(df0, df1, 0.2).addScaledVector(nDf, 0.016), along(df0, df1, 0.8).addScaledVector(nDf, 0.016), 0.01, 1.0);
  kit.add('lightR', new THREE.BoxGeometry(0.008, 0.016, 0.44), at(-1.862, 1.48, 0));
  const fin = extrudeShape(shapeFrom([[0, 0], [-0.17, 0], [-0.155, 0.022], [-0.06, 0.06], [-0.02, 0.055]]), 0.05, 0);
  kit.add('gloss', fin, at(-1.13, 1.566, 0));

  return kit.build({ crease: 38 });
}

// ── trucks and buses ────────────────────────────────────────────────────────
// Small cab-over truck with a drop-side deck: Hyundai Porter II (5175 × 1740 × 1970 mm),
// shaped after reference photos. The cab keeps its size; the deck takes the rest of the
// measured length.
function buildPorter(L, W, H) {
  const kit = new Kit();
  const f = L / 2;
  const rr = -L / 2;
  const hs = clamp(H / 1.97, 0.95, 1.1);
  const Y = (y) => y * hs;
  const r = 0.32;
  const rR = 0.3; // twin rear wheels sit under the deck floor
  const axF = f - 1.24;
  const axR = rr + 1.42;
  const cabBack = f - 2.15;
  const half = W / 2;

  // cab: front face, windscreen, roof and back wall, the arch over the front wheel; side
  // glass, window frames, door lines and badges are added before the cab is narrowed at the top
  const cab = [...archPoints(axF, r, 0.45, 0.47), [f - 0.07, 0.47], [f - 0.05, 0.62], [f - 0.05, Y(1.2)],
    [f - 0.1, Y(1.3)], [f - 0.99, Y(1.87)], [f - 1.12, Y(1.95)], [cabBack + 0.08, Y(1.96)], [cabBack, Y(1.92)],
    [cabBack, 0.47]];
  kit.add('paint', subdivide(extrudeShape(shapeFrom(insetPolygon(cab, 0.05)), W, 0.05, 3), 0.25));
  const sidePlates = (slot, outline, off, thick = 0.004) => {
    const g = new THREE.ExtrudeGeometry(shapeFrom(outline), { depth: thick, bevelEnabled: false, curveSegments: 4 });
    g.translate(0, 0, -thick / 2);
    for (const sg of [-1, 1]) kit.add(slot, g, at(0, 0, sg * (half + off)));
  };
  const door = [[f - 0.64, Y(1.22)], [f - 1.07, Y(1.83)], [f - 1.69, Y(1.83)], [f - 1.69, Y(1.41)]];
  const quarter = [[f - 1.79, Y(1.42)], [f - 1.79, Y(1.83)], [f - 1.99, Y(1.83)], [f - 1.99, Y(1.48)]];
  for (const w of [door, quarter]) {
    sidePlates('gloss', insetPolygon(w, -0.025), 0.002);
    sidePlates('sideGlass', w, 0.006);
  }
  for (const sg of [-1, 1]) {
    const z = sg * (half + 0.004);
    barBetween(kit, 'gloss', V(f - 0.58, 0.5, z), V(f - 0.6, Y(1.2), z), 0.008, 0.006);
    barBetween(kit, 'gloss', V(f - 1.72, Y(1.4), z), V(f - 1.72, 0.75, z), 0.008, 0.006);
    barBetween(kit, 'gloss', V(f - 1.72, 0.75, z), V(f - 1.62, 0.5, z), 0.008, 0.006);
    kit.add('lightA', new THREE.BoxGeometry(0.1, 0.035, 0.012), at(f - 0.66, Y(0.98), z));
    kit.add('trim', new THREE.CylinderGeometry(0.05, 0.05, 0.012, 16), at(f - 1.86, Y(1.08), z, Math.PI / 2, 0, 0));
    kit.add('decal:porter', new THREE.PlaneGeometry(0.36, 0.09), at(f - 1.48, Y(1.03), z + sg * 0.004, 0, sg > 0 ? 0 : Math.PI, 0));
  }
  kit.deform((pos) => {
    for (let i = 0; i < pos.count; i++) {
      const y = pos.getY(i);
      if (y > 1.25) pos.setZ(i, pos.getZ(i) * (1 - 0.05 * Math.min(1, (y - 1.25) / 0.65)));
    }
  });

  // windscreen with wipers, bumper, headlamps with amber indicators on top, emblem, badge,
  // fog lamps, plate, large black mirrors
  const ws0 = [f - 0.1, Y(1.3)];
  const ws1 = [f - 0.99, Y(1.87)];
  const n = normalOf(ws0, ws1);
  barBetween(kit, 'glass', along(ws0, ws1, 0.04).addScaledVector(n, 0.004), along(ws0, ws1, 0.95).addScaledVector(n, 0.004), 0.008, W - 0.2);
  for (const z0 of [-0.62, 0.02]) {
    barBetween(kit, 'trim', along(ws0, ws1, 0.1).addScaledVector(n, 0.014).setZ(z0), along(ws0, ws1, 0.3).addScaledVector(n, 0.014).setZ(z0 + 0.58), 0.014, 0.014);
  }
  kit.add('paint', new THREE.BoxGeometry(0.15, 0.29, W + 0.02), at(f - 0.075, 0.475, 0));
  kit.add('trim', new THREE.BoxGeometry(0.11, 0.06, W + 0.02), at(f - 0.06, 0.33, 0));
  kit.add('trim', new THREE.BoxGeometry(0.02, 0.05, 1.1), at(f + 0.002, 0.43, 0));
  kit.add('plate', new THREE.BoxGeometry(0.012, 0.11, 0.34), at(f + 0.004, 0.535, 0));
  for (const sg of [-1, 1]) {
    kit.add('gloss', new THREE.BoxGeometry(0.03, Y(0.24), 0.3), at(f - 0.045, Y(0.92), sg * 0.6));
    kit.add('lightW', new THREE.CircleGeometry(0.075, 20), at(f - 0.028, Y(0.89), sg * 0.6, 0, Math.PI / 2, 0));
    kit.add('lightA', new THREE.BoxGeometry(0.02, 0.05, 0.27), at(f - 0.03, Y(1.0), sg * 0.6));
    kit.add('gloss', new THREE.BoxGeometry(0.02, 0.08, 0.17), at(f + 0.002, 0.5, sg * 0.62));
    kit.add('lightW', new THREE.BoxGeometry(0.01, 0.045, 0.1), at(f + 0.012, 0.5, sg * 0.62));
    barBetween(kit, 'trim', V(f - 0.15, Y(1.32), sg * (half - 0.02)), V(f - 0.03, Y(1.38), sg * (half + 0.14)), 0.03, 0.03);
    kit.add('trim', new THREE.BoxGeometry(0.07, 0.3, 0.15), at(f - 0.03, Y(1.47), sg * (half + 0.17)));
  }
  kit.add('trim', new THREE.BoxGeometry(0.01, 0.012, 1.02), at(f - 0.043, Y(0.79), 0));
  kit.add('decal:hyundai', new THREE.PlaneGeometry(0.2, 0.1), at(f - 0.04, Y(0.88), 0, 0, Math.PI / 2, 0));
  kit.add('decal:porter', new THREE.PlaneGeometry(0.22, 0.055), at(f - 0.04, Y(0.99), -0.36, 0, Math.PI / 2, 0));
  // cab back wall with its large rear window
  kit.add('glass', new THREE.BoxGeometry(0.01, Y(0.38), 1.02), at(cabBack - 0.004, Y(1.64), 0));

  // deck: floor, drop sides with ribs, tailgate with lettering, tubular headboard
  const deckFront = cabBack - 0.12;
  const deckLen = deckFront - rr;
  const mid = (deckFront + rr) / 2;
  kit.add('alu', new THREE.BoxGeometry(deckLen, 0.08, W), at(mid, 0.66, 0));
  for (const sg of [-1, 1]) {
    kit.add('paint', new THREE.BoxGeometry(deckLen, 0.46, 0.035), at(mid, 0.89, sg * (half - 0.0175)));
    for (const y of [0.74, 0.97, 1.09]) kit.add('steel', new THREE.BoxGeometry(deckLen, 0.014, 0.008), at(mid, y, sg * (half + 0.003)));
    for (let x = deckFront - 0.35; x > rr + 0.2; x -= 0.42) kit.add('trim', new THREE.BoxGeometry(0.03, 0.05, 0.012), at(x, 1.05, sg * (half + 0.006)));
  }
  kit.add('paint', new THREE.BoxGeometry(0.035, 0.46, W), at(rr + 0.0175, 0.89, 0));
  kit.add('paint', new THREE.BoxGeometry(0.035, 0.46, W), at(deckFront - 0.0175, 0.89, 0));
  kit.add('decal:hyundaiWord', new THREE.PlaneGeometry(0.62, 0.115), at(rr - 0.002, 0.93, 0, 0, -Math.PI / 2, 0));
  kit.add('decal:porter', new THREE.PlaneGeometry(0.3, 0.075), at(rr - 0.002, 0.8, 0.52, 0, -Math.PI / 2, 0));
  const top = Y(1.96);
  for (const sg of [-1, 1]) roundBetween(kit, 'alu', V(deckFront + 0.03, 1.1, sg * (half - 0.06)), V(deckFront + 0.03, top, sg * (half - 0.06)), 0.03, false);
  roundBetween(kit, 'alu', V(deckFront + 0.03, top, -(half - 0.06)), V(deckFront + 0.03, top, half - 0.06), 0.03, false);
  roundBetween(kit, 'alu', V(deckFront + 0.03, 1.13, -(half - 0.06)), V(deckFront + 0.03, 1.13, half - 0.06), 0.022, false);
  for (const z of [-0.3, 0, 0.3]) roundBetween(kit, 'alu', V(deckFront + 0.03, 1.13, z), V(deckFront + 0.03, top, z), 0.018, false);

  // chassis rails, fuel tank, rear mudguards and flaps, rear lamps under the deck, plate
  for (const sg of [-1, 1]) kit.add('trim', new THREE.BoxGeometry(L - 1.0, 0.14, 0.07), at(-0.3, 0.52, sg * 0.42));
  kit.add('trim', new THREE.BoxGeometry(0.42, 0.22, 0.34), at(cabBack - 0.65, 0.46, -(half - 0.3)));
  const guard = extrudeShape(shapeFrom([...archPoints(axR, rR, 0.318, 0.42, 10), ...archPoints(axR, rR, 0.305, 0.42, 10).reverse()]), 0.3, 0);
  for (const sg of [-1, 1]) {
    kit.add('trim', guard, at(0, 0, sg * (half - 0.2)));
    kit.add('trim', new THREE.BoxGeometry(0.012, 0.34, 0.28), at(axR - 0.46, 0.3, sg * (half - 0.2)));
    kit.add('white', new THREE.BoxGeometry(0.08, 0.15, 0.44), at(rr + 0.06, 0.6, sg * 0.56));
    kit.add('lightA', new THREE.BoxGeometry(0.01, 0.1, 0.12), at(rr + 0.016, 0.6, sg * 0.71));
    kit.add('lightR', new THREE.BoxGeometry(0.01, 0.1, 0.15), at(rr + 0.016, 0.6, sg * 0.57));
    kit.add('lightW', new THREE.CircleGeometry(0.045, 16), at(rr + 0.015, 0.6, sg * 0.43, 0, -Math.PI / 2, 0));
  }
  kit.add('plate', new THREE.BoxGeometry(0.012, 0.11, 0.34), at(rr + 0.2, 0.52, 0));

  // wheels: single at the front, twin at the rear (track 1.485 / 1.32 m), front liner
  kit.add('trim', new THREE.BoxGeometry(0.8, 0.45, W - 0.55), at(axF, r + 0.2, 0));
  for (const sg of [-1, 1]) {
    addWheel(kit, axF, sg * (half - 0.13), r, 0.2, 'rimSteel', sg);
    addWheel(kit, axR, sg * (half - 0.21), rR, 0.3, 'rimSteel', sg);
  }
  return kit.build({ crease: 35 });
}

// City bus: Hyundai Elec City (10995 × 2490 × 3400 mm), shaped after reference photos: green
// body, a black window band that rises in a wave over the front half under a silver line,
// doors on the kerb side (+z = right of the direction of travel), destination sign, battery
// pods on the roof. Window bays and doors follow the measured length.
function buildElecCity(L, W, H) {
  const kit = new Kit();
  const f = L / 2;
  const rr = -L / 2;
  const half = W / 2;
  const hb = H - 0.25; // body height; the roof pods take the rest
  const r = 0.48;
  const gc = 0.3;
  const axF = f - 2.3;
  const axR = rr + clamp(L * 0.293, 2.4, 3.4);
  const R = 0.62;

  const body = [...archPoints(axR, r, R, gc), ...archPoints(axF, r, R, gc), [f - 0.06, gc + 0.04], [f, 0.45],
    [f, 1.0], [f - 0.1, hb - 0.3], [f - 0.34, hb], [rr + 0.35, hb], [rr, hb - 0.4], [rr, 0.42], [rr + 0.08, gc + 0.04]];
  kit.add('paint', extrudeShape(shapeFrom(insetPolygon(body, 0.12)), W, 0.12, 4));

  // window band with the wave, the silver line over it
  const zS = (sg, off) => sg * (half + off);
  const plate = (sg, slot, outline, off, thick = 0.004) => {
    const g = new THREE.ExtrudeGeometry(shapeFrom(outline), { depth: thick, bevelEnabled: false, curveSegments: 4 });
    g.translate(0, 0, -thick / 2);
    kit.add(slot, g, at(0, 0, zS(sg, off)));
  };
  const wave = [[f - 0.14, 2.85], [0.25, 2.85], [-0.45, 2.76], [-1.25, 2.57], [rr + 0.6, 2.57]];
  const band = [[rr + 0.45, 1.28], [f - 0.14, 1.28], ...wave, [rr + 0.38, 2.42], [rr + 0.32, 1.55]];
  const line = [[f - 0.36, 2.91], [0.25, 2.91], [-0.45, 2.82], [-1.25, 2.63], [rr + 0.62, 2.63], [rr + 0.4, 2.5]];
  for (const sg of [-1, 1]) {
    plate(sg, 'gloss', band, 0.004);
    for (let i = 0; i < line.length - 1; i++) {
      barBetween(kit, 'chrome', V(line[i][0], line[i][1], zS(sg, 0.005)), V(line[i + 1][0], line[i + 1][1], zS(sg, 0.005)), 0.035, 0.008);
    }
    kit.add('decal:busHyundai', new THREE.PlaneGeometry(1.25, 0.23), at(f - 2.05, 2.67, zS(sg, 0.01), 0, sg > 0 ? 0 : Math.PI, 0));
    kit.add('decal:busName', new THREE.PlaneGeometry(1.25, 0.23), at(rr + 1.75, 2.86, zS(sg, 0.004), 0, sg > 0 ? 0 : Math.PI, 0));
  }

  // side glass in bays of about 1.3 m between black mullions; doors on the right
  const y0 = 1.36;
  const y1 = 2.45;
  const pane = (sg, xa, xb) => {
    const len = xa - xb;
    if (len < 0.3) return;
    kit.add('sideGlass', new THREE.BoxGeometry(len, y1 - y0, 0.004), at((xa + xb) / 2, (y0 + y1) / 2, zS(sg, 0.008)));
  };
  const bays = (sg, xa, xb) => {
    const n = Math.max(1, Math.round((xa - xb) / 1.3));
    const step = (xa - xb) / n;
    for (let i = 0; i < n; i++) pane(sg, xa - i * step - 0.05, xa - (i + 1) * step + 0.05);
  };
  const frontDoor = [f - 0.55, f - 1.5];
  const midDoor = [axR + 2.77, axR + 1.46];
  pane(-1, f - 0.3, f - 1.2);
  bays(-1, f - 1.3, rr + 0.65);
  bays(1, frontDoor[1] - 0.1, midDoor[0] + 0.1);
  bays(1, midDoor[1] - 0.1, rr + 0.65);
  for (const [xa, xb] of [frontDoor, midDoor]) {
    const len = xa - xb;
    const xc = (xa + xb) / 2;
    const h = 2.45 - 0.4;
    kit.add('gloss', new THREE.BoxGeometry(len + 0.08, h + 0.06, 0.004), at(xc, 0.4 + h / 2, zS(1, 0.008)));
    for (const s of [-1, 1]) kit.add('sideGlass', new THREE.BoxGeometry(len / 2 - 0.07, h - 0.1, 0.004), at(xc + s * len / 4, 0.4 + h / 2, zS(1, 0.012)));
    kit.add('yellow', new THREE.BoxGeometry(len, 0.035, 0.012), at(xc, 0.4, zS(1, 0.012)));
  }
  kit.add('grilleMesh', new THREE.BoxGeometry(0.6, 0.5, 0.006), at(rr + 0.75, 0.85, zS(1, 0.003)));
  for (const sg of [-1, 1]) {
    for (const x of [f - 0.65, axF - 1.05, axR + 1.2, axR - 1.0, rr + 0.4]) {
      kit.add('lightA', new THREE.BoxGeometry(0.08, 0.035, 0.012), at(x, 0.62, zS(sg, 0.004)));
    }
  }

  // front: windscreen in a black frame, destination sign, black band with the emblem, slim
  // headlamps, fog lamps, plate, wipers, mirrors on long arms
  const ws0 = [f, 1.0];
  const ws1 = [f - 0.1, hb - 0.3];
  const n = normalOf(ws0, ws1);
  barBetween(kit, 'gloss', along(ws0, ws1, 0).addScaledVector(n, 0.003), along(ws0, ws1, 1).addScaledVector(n, 0.003), 0.006, W - 0.12);
  barBetween(kit, 'glass', along(ws0, ws1, 0.02).addScaledVector(n, 0.007), along(ws0, ws1, 0.8).addScaledVector(n, 0.007), 0.006, W - 0.22);
  const sign = along(ws0, ws1, 0.9).addScaledVector(n, 0.011);
  kit.add('decal:busSign', new THREE.PlaneGeometry(1.5, 0.25), at(sign.x, sign.y, 0, 0, Math.PI / 2, 0));
  for (const z0 of [-0.05, 0.7]) {
    barBetween(kit, 'trim', along(ws0, ws1, 0.05).addScaledVector(n, 0.014).setZ(z0), along(ws0, ws1, 0.4).addScaledVector(n, 0.014).setZ(z0 - 0.6), 0.018, 0.018);
  }
  kit.add('gloss', new THREE.BoxGeometry(0.02, 0.24, W - 0.3), at(f + 0.004, 0.86, 0));
  kit.add('decal:hyundai', new THREE.PlaneGeometry(0.28, 0.14), at(f + 0.016, 0.86, 0, 0, Math.PI / 2, 0));
  kit.add('plate', new THREE.BoxGeometry(0.012, 0.12, 0.46), at(f + 0.006, 0.5, 0));
  for (const sg of [-1, 1]) {
    kit.add('gloss', new THREE.BoxGeometry(0.02, 0.1, 0.42), at(f + 0.003, 0.64, sg * (half - 0.32)));
    kit.add('lightW', new THREE.BoxGeometry(0.012, 0.045, 0.36), at(f + 0.012, 0.645, sg * (half - 0.32)));
    kit.add('lightW', new THREE.CircleGeometry(0.05, 16), at(f + 0.008, 0.42, sg * (half - 0.26), 0, Math.PI / 2, 0));
    const a0 = V(f - 0.08, hb - 0.42, sg * (half - 0.1));
    const a1 = V(f + 0.3, hb - 0.55, sg * (half + 0.08));
    const a2 = V(f + 0.38, hb - 0.85, sg * (half + 0.12));
    roundBetween(kit, 'trim', a0, a1, 0.025);
    roundBetween(kit, 'trim', a1, a2, 0.025);
    kit.add('trim', new THREE.BoxGeometry(0.09, 0.42, 0.18), at(f + 0.4, hb - 1.06, sg * (half + 0.14)));
  }

  // rear: black upper panel with the rear window, emblem and name, tall red lamps at the
  // corners, plate
  kit.add('gloss', new THREE.BoxGeometry(0.02, hb - 0.45 - 1.32, W - 0.22), at(rr - 0.004, (1.32 + hb - 0.45) / 2, 0));
  kit.add('glass', new THREE.BoxGeometry(0.012, 0.75, W - 0.62), at(rr - 0.012, hb - 0.86, 0));
  kit.add('decal:busRear', new THREE.PlaneGeometry(0.72, 0.36), at(rr - 0.016, 1.7, 0, 0, -Math.PI / 2, 0));
  for (const sg of [-1, 1]) kit.add('lightR', new THREE.BoxGeometry(0.02, 0.72, 0.07), at(rr - 0.006, 1.2, sg * (half - 0.08)));
  kit.add('plate', new THREE.BoxGeometry(0.012, 0.12, 0.46), at(rr - 0.006, 0.62, 0));
  kit.add('trim', new THREE.BoxGeometry(0.1, 0.18, W), at(rr + 0.03, gc + 0.09, 0));

  // roof: battery pod with two grilles over the front half, flat panel behind it
  const podF = f - 1.65;
  const podR = Math.max(axF - 2.2, 0.4);
  kit.add('paint', new THREE.BoxGeometry(podF - podR, 0.24, 1.4), at((podF + podR) / 2, hb + 0.1, 0));
  for (const z of [-0.22, 0.22]) kit.add('grilleMesh', new THREE.BoxGeometry(0.42, 0.01, 0.34), at(podF - 0.8, hb + 0.225, z));
  kit.add('paint', new THREE.BoxGeometry(2.4, 0.08, 1.2), at(Math.min(-1.1, axR + 1.0) - 1.2, hb + 0.04, 0));

  // wheels: single at the front, twin at the rear, liners
  for (const ax of [axF, axR]) kit.add('trim', new THREE.BoxGeometry(R * 1.8, R * 1.05, W - 1.2), at(ax, r + R * 0.4, 0));
  for (const sg of [-1, 1]) {
    addWheel(kit, axF, sg * (half - 0.21), r, 0.3, 'rimSteel', sg);
    addWheel(kit, axR, sg * (half - 0.33), r, 0.55, 'rimSteel', sg);
  }
  return kit.build({ crease: 30 });
}

// ── people and two-wheelers ─────────────────────────────────────────────────
// A walking person after the reference photos: hooded zip jacket over a grey T-shirt, dark
// trousers, dark trainers with white soles, short dark hair and a beard. Legs and arms hang
// from pivots so the loop can swing them.
function pedestrianGeometries(s) {
  return cachedGeometry(`ped:${s.toFixed(2)}`, () => {
    const g = {};
    g.leg = new THREE.CapsuleGeometry(0.068 * s, 0.66 * s, 4, 10).translate(0, -0.39 * s, 0);
    g.shoe = new THREE.BoxGeometry(0.25 * s, 0.07 * s, 0.105 * s).translate(0.05 * s, -0.825 * s, 0);
    g.sole = new THREE.BoxGeometry(0.26 * s, 0.025 * s, 0.11 * s).translate(0.05 * s, -0.87 * s, 0);
    g.arm = new THREE.CapsuleGeometry(0.05 * s, 0.5 * s, 4, 10).translate(0, -0.29 * s, 0);
    g.hand = new THREE.SphereGeometry(0.046 * s, 12, 10).translate(0.01 * s, -0.63 * s, 0);
    g.torso = new THREE.CapsuleGeometry(0.15 * s, 0.36 * s, 6, 14).scale(0.74, 1, 1.25).translate(0, 1.17 * s, 0);
    g.hips = new THREE.BoxGeometry(0.22 * s, 0.17 * s, 0.33 * s).translate(0, 0.9 * s, 0);
    g.hood = new THREE.SphereGeometry(0.1 * s, 14, 10).scale(0.9, 0.75, 1.45).translate(-0.085 * s, 1.47 * s, 0);
    g.collar = new THREE.CylinderGeometry(0.068 * s, 0.085 * s, 0.07 * s, 14).translate(0, 1.46 * s, 0);
    g.tee = new THREE.BoxGeometry(0.02 * s, 0.06 * s, 0.07 * s).translate(0.085 * s, 1.44 * s, 0);
    g.zip = new THREE.BoxGeometry(0.006 * s, 0.4 * s, 0.01 * s).translate(0.112 * s, 1.18 * s, 0);
    g.neck = new THREE.CylinderGeometry(0.045 * s, 0.05 * s, 0.09 * s, 10).translate(0, 1.5 * s, 0);
    g.head = new THREE.SphereGeometry(0.105 * s, 18, 14).translate(0.005 * s, 1.63 * s, 0);
    g.hair = new THREE.SphereGeometry(0.114 * s, 24, 12, 0, Math.PI * 2, 0, Math.PI * 0.56)
      .rotateZ(0.35).translate(-0.012 * s, 1.645 * s, 0);
    g.beard = new THREE.SphereGeometry(0.1065 * s, 16, 6, Math.PI / 2, Math.PI, Math.PI * 0.63, Math.PI * 0.23)
      .translate(0.005 * s, 1.63 * s, 0);
    return g;
  });
}

function buildPedestrian(height, look) {
  const s = clamp(height, 1.0, 2.05) / 1.76;
  const G = pedestrianGeometries(Math.round(s * 20) / 20);
  const jacket = clothMaterial(look.shirt);
  const pants = clothMaterial(look.pants);
  const skin = clothMaterial(look.skin);
  const hair = clothMaterial(look.hair);
  // short beard: hair colour with some skin showing through
  const beard = clothMaterial(`#${new THREE.Color(look.hair).lerp(new THREE.Color(look.skin), 0.4).getHexString()}`);
  const group = new THREE.Group();
  const add = (parent, geo, mat) => {
    const m = new THREE.Mesh(geo, mat);
    m.castShadow = true;
    parent.add(m);
  };
  add(group, G.torso, jacket);
  add(group, G.hood, jacket);
  add(group, G.collar, jacket);
  add(group, G.tee, SLOT_MATERIALS.tee());
  add(group, G.zip, SLOT_MATERIALS.trim());
  add(group, G.hips, pants);
  add(group, G.neck, skin);
  add(group, G.head, skin);
  add(group, G.hair, hair);
  add(group, G.beard, beard);
  const legs = [];
  const arms = [];
  for (const sg of [-1, 1]) {
    const hip = new THREE.Group();
    hip.position.set(0, 0.87 * s, sg * 0.092 * s);
    add(hip, G.leg, pants);
    add(hip, G.shoe, SLOT_MATERIALS.shoe());
    add(hip, G.sole, SLOT_MATERIALS.sole());
    group.add(hip);
    legs.push(hip);
    const shoulder = new THREE.Group();
    shoulder.position.set(0, 1.42 * s, sg * 0.215 * s);
    shoulder.rotation.x = -sg * 0.04; // arms hang close to the body
    add(shoulder, G.arm, jacket);
    add(shoulder, G.hand, skin);
    group.add(shoulder);
    arms.push(shoulder);
  }
  return { group, legs, arms };
}

// Naked motorcycle with its rider after the reference photos (2.1 m long, wheelbase 1.43 m):
// red tank, shrouds and tail, black engine and frame, gold fork tubes and headers, a silver
// silencer on the right; the rider in black with grey reflective panels and a full-face helmet.
function buildMotorcycle(len) {
  const kit = new Kit();
  const fw = [0.743, 0.31];
  const rw = [-0.688, 0.3];
  const prof = (slot, pts, width, bevel = 0.02) => kit.add(slot, extrudeShape(shapeFrom(insetPolygon(pts, bevel)), width, bevel, 2));

  // wheels: tyres with spoked rims and brake discs on both faces
  for (const [[x, r], tw] of [[fw, 0.12], [rw, 0.16]]) {
    kit.add('tire', tireGeometry(r, tw), at(x, r, 0));
    const disc = new THREE.CircleGeometry(r * 0.66, 24);
    kit.add('rimMoto', disc, at(x, r, tw / 2 + 0.002));
    kit.add('rimMoto', disc, at(x, r, -tw / 2 - 0.002, 0, Math.PI, 0));
  }
  // front: fork (black lower legs, gold tubes), clamps, bars, mirrors, headlamp and cowl,
  // fender over the front wheel, indicators
  for (const z of [-0.095, 0.095]) {
    roundBetween(kit, 'trim', V(0.743, 0.31, z), V(0.62, 0.62, z), 0.032);
    roundBetween(kit, 'bronze', V(0.62, 0.62, z), V(0.47, 1.0, z), 0.026);
  }
  kit.add('trim', new THREE.BoxGeometry(0.08, 0.04, 0.26), at(0.47, 1.0, 0, 0, 0, 0.36));
  roundBetween(kit, 'trim', V(0.4, 1.06, -0.34), V(0.4, 1.06, 0.34), 0.012, false);
  for (const sg of [-1, 1]) {
    roundBetween(kit, 'trim', V(0.4, 1.06, sg * 0.29), V(0.4, 1.06, sg * 0.37), 0.02);
    roundBetween(kit, 'trim', V(0.4, 1.07, sg * 0.27), V(0.35, 1.2, sg * 0.31), 0.008, false);
    kit.add('gloss', new THREE.BoxGeometry(0.035, 0.07, 0.12), at(0.35, 1.23, sg * 0.33));
    kit.add('lightA', new THREE.BoxGeometry(0.05, 0.03, 0.03), at(0.56, 0.86, sg * 0.13));
    kit.add('lightA', new THREE.BoxGeometry(0.05, 0.03, 0.03), at(-0.95, 0.72, sg * 0.12));
  }
  kit.add('trim', new THREE.BoxGeometry(0.12, 0.16, 0.2), at(0.63, 0.8, 0));
  kit.add('lightW', new THREE.BoxGeometry(0.012, 0.1, 0.14), at(0.695, 0.8, 0));
  prof('paint', [[0.55, 0.72], [0.69, 0.71], [0.72, 0.87], [0.6, 0.95], [0.52, 0.9]], 0.24);
  const fender = [];
  for (let i = 0; i <= 10; i++) {
    const a = 0.45 + (i / 10) * 1.9;
    fender.push([fw[0] + Math.cos(a) * 0.36, fw[1] + Math.sin(a) * 0.36]);
  }
  for (let i = 10; i >= 0; i--) {
    const a = 0.45 + (i / 10) * 1.9;
    fender.push([fw[0] + Math.cos(a) * 0.335, fw[1] + Math.sin(a) * 0.335]);
  }
  kit.add('paint', extrudeShape(shapeFrom(fender), 0.13, 0));

  // tank and its shrouds, radiator, frame, engine with covers, gold headers, silencer,
  // swingarm, shock, subframe, seat, tail with its lamp, plate hanger, footpegs
  prof('paint', [[0.5, 0.86], [0.42, 0.97], [0.26, 1.01], [0.06, 0.97], [-0.02, 0.88], [0.06, 0.78], [0.3, 0.74],
    [0.46, 0.78]], 0.36, 0.06);
  prof('paint', [[0.52, 0.84], [0.62, 0.78], [0.58, 0.66], [0.36, 0.6], [0.2, 0.66], [0.3, 0.76]], 0.44, 0.015);
  kit.add('trim', new THREE.BoxGeometry(0.06, 0.28, 0.34), at(0.5, 0.56, 0, 0, 0, 0.2));
  for (const z of [-0.12, 0.12]) {
    barBetween(kit, 'trim', V(0.47, 0.96, z * 0.6), V(0.0, 0.62, z), 0.045, 0.035);
    barBetween(kit, 'trim', V(0.45, 0.9, z * 0.6), V(0.12, 0.42, z), 0.04, 0.035);
  }
  kit.add('trim', new THREE.BoxGeometry(0.46, 0.34, 0.3), at(0.2, 0.42, 0));
  kit.add('engine', new THREE.BoxGeometry(0.22, 0.22, 0.28), at(0.32, 0.66, 0, 0, 0, 0.35));
  for (const sg of [-1, 1]) kit.add('engine', new THREE.CylinderGeometry(0.11, 0.11, 0.02, 20), at(0.12, 0.36, sg * 0.16, Math.PI / 2, 0, 0));
  for (const z of [-0.045, 0.045]) {
    const pts = [V(0.42, 0.58, z), V(0.46, 0.36, z), V(0.36, 0.17, z), V(0.0, 0.14, z), V(-0.18, 0.2, z * 3)];
    for (let i = 0; i < pts.length - 1; i++) roundBetween(kit, 'bronze', pts[i], pts[i + 1], 0.022);
  }
  roundBetween(kit, 'alu', V(-0.16, 0.22, 0.18), V(-0.55, 0.42, 0.2), 0.07);
  for (const sg of [-1, 1]) barBetween(kit, 'trim', V(-0.02, 0.4, sg * 0.1), V(-0.688, 0.3, sg * 0.1), 0.07, 0.04);
  roundBetween(kit, 'steel', V(-0.12, 0.45, 0), V(-0.22, 0.78, 0), 0.03);
  for (const sg of [-1, 1]) barBetween(kit, 'trim', V(-0.02, 0.78, sg * 0.1), V(-0.75, 0.86, sg * 0.08), 0.035, 0.03);
  prof('trim', [[0.02, 0.88], [-0.1, 0.86], [-0.4, 0.86], [-0.62, 0.9], [-0.78, 0.94], [-0.8, 0.9], [-0.6, 0.82],
    [-0.3, 0.8], [0.0, 0.8]], 0.28, 0.04);
  prof('paint', [[-0.42, 0.82], [-0.7, 0.86], [-0.93, 0.92], [-0.9, 0.86], [-0.62, 0.76], [-0.45, 0.74]], 0.2, 0.03);
  kit.add('lightR', new THREE.BoxGeometry(0.02, 0.04, 0.1), at(-0.925, 0.885, 0));
  barBetween(kit, 'trim', V(-0.85, 0.82, 0), V(-1.0, 0.6, 0), 0.05, 0.16);
  kit.add('plate', new THREE.BoxGeometry(0.01, 0.12, 0.17), at(-1.0, 0.63, 0, 0, 0, -0.25));
  for (const sg of [-1, 1]) roundBetween(kit, 'steel', V(-0.2, 0.38, sg * 0.12), V(-0.2, 0.38, sg * 0.2), 0.015);

  // rider: torso leaning forward, arms to the grips, legs to the pegs, full-face helmet
  const torso = new THREE.CapsuleGeometry(0.15, 0.3, 6, 14).scale(0.8, 1, 1.25);
  kit.add('shirt', torso, at(-0.185, 1.14, 0, 0, 0, -0.49));
  for (const sg of [-1, 1]) {
    const shoulder = V(-0.1, 1.3, sg * 0.2);
    const elbow = V(0.1, 1.13, sg * 0.27);
    const hand = V(0.37, 1.06, sg * 0.3);
    roundBetween(kit, 'shirt', shoulder, elbow, 0.056);
    roundBetween(kit, 'shirt', elbow, hand, 0.048);
    roundBetween(kit, 'reflect', shoulder.clone().lerp(elbow, 0.15), shoulder.clone().lerp(elbow, 0.45), 0.059, false);
    kit.add('trim', new THREE.SphereGeometry(0.05, 10, 8), at(hand.x, hand.y, hand.z));
    const hip = V(-0.27, 0.93, sg * 0.12);
    const knee = V(0.1, 0.75, sg * 0.18);
    const ankle = V(-0.12, 0.43, sg * 0.17);
    roundBetween(kit, 'pants', hip, knee, 0.075);
    roundBetween(kit, 'pants', knee, ankle, 0.06);
    kit.add('trim', new THREE.BoxGeometry(0.25, 0.11, 0.1), at(-0.08, 0.38, sg * 0.17));
  }
  kit.add('reflect', new THREE.BoxGeometry(0.02, 0.05, 0.3), at(-0.2, 1.33, 0, 0, 0, -0.49));
  roundBetween(kit, 'shirt', V(-0.08, 1.33, 0), V(-0.04, 1.42, 0), 0.06);
  kit.add('helmet', new THREE.SphereGeometry(0.155, 18, 14), at(0.0, 1.5, 0, 0, 0, 0, 1.08, 1, 0.95));
  kit.add('glass', new THREE.SphereGeometry(0.16, 14, 8, Math.PI - 0.85, 1.7, 1.15, 0.7), at(0.0, 1.5, 0, 0, 0, 0, 1.08, 1, 0.95));

  return scaleParts(kit.build({ crease: 40 }), len / 2.1);
}

// Tractor with a box semi-trailer (spec 261217 type 4; KIAPI's are about 12.5 x 3 x 3.9 m): a
// cab-over tractor in the type colour and a white box trailer resting on it, built to the measured
// length, width and height. Front = +x, ground y = 0, metres.
function buildTrailer(L, W, H) {
  const kit = new Kit();
  const f = L / 2;
  const rr = -L / 2;
  const half = W / 2;
  const r = 0.5; // wheel radius
  const cabLen = 2.3;
  const cabBack = f - cabLen;
  const cabTop = Math.min(3.25, H - 0.25);
  const cabBottom = 1.0;
  const cabH = cabTop - cabBottom;

  // cab: body, windscreen, side windows, grille, bumper, steps, lamps, mirrors, roof spoiler
  kit.add('paint', subdivide(new THREE.BoxGeometry(cabLen, cabH, W), 0.4), at(f - cabLen / 2, cabBottom + cabH / 2, 0));
  kit.add('paint', new THREE.BoxGeometry(cabLen - 0.5, 0.45, W - 0.2), at(f - cabLen / 2 - 0.2, cabTop + 0.22, 0, 0, 0, 0.08));
  kit.add('glass', new THREE.BoxGeometry(0.02, cabH * 0.38, W - 0.24), at(f + 0.006, cabBottom + cabH * 0.7, 0));
  kit.add('gloss', new THREE.BoxGeometry(0.02, cabH * 0.3, W * 0.62), at(f + 0.006, cabBottom + cabH * 0.28, 0));
  kit.add('trim', new THREE.BoxGeometry(0.28, 0.42, W + 0.02), at(f - 0.13, 0.78, 0));
  kit.add('trim', new THREE.BoxGeometry(cabLen - 0.4, 0.5, W - 0.06), at(f - cabLen / 2, 0.72, 0));
  kit.add('plate', new THREE.BoxGeometry(0.012, 0.11, 0.34), at(f + 0.01, 0.75, 0));
  for (const sg of [-1, 1]) {
    const z = sg * (half + 0.004);
    kit.add('sideGlass', new THREE.BoxGeometry(0.85, cabH * 0.34, 0.01), at(f - 0.55, cabBottom + cabH * 0.7, z));
    kit.add('trim', new THREE.BoxGeometry(0.5, 0.06, 0.02), at(f - 0.6, 0.55, z));
    kit.add('lightW', new THREE.BoxGeometry(0.02, 0.14, 0.34), at(f + 0.012, 0.82, sg * (half - 0.32)));
    kit.add('lightA', new THREE.BoxGeometry(0.02, 0.08, 0.12), at(f + 0.012, 0.98, sg * (half - 0.12)));
    barBetween(kit, 'trim', V(f - 0.15, cabBottom + cabH * 0.62, sg * (half - 0.02)), V(f - 0.05, cabBottom + cabH * 0.66, sg * (half + 0.2)), 0.03, 0.03);
    kit.add('trim', new THREE.BoxGeometry(0.06, 0.42, 0.14), at(f - 0.05, cabBottom + cabH * 0.62, sg * (half + 0.24)));
  }

  // tractor chassis behind the cab with the fifth-wheel plate under the trailer
  const tractorEnd = cabBack - 3.6;
  for (const sg of [-1, 1]) kit.add('trim', new THREE.BoxGeometry(f - tractorEnd - 0.2, 0.22, 0.08), at((f + tractorEnd) / 2, 0.88, sg * 0.42));
  kit.add('steel', new THREE.BoxGeometry(1.1, 0.12, 1.4), at(cabBack - 1.9, 1.08, 0));
  kit.add('trim', new THREE.BoxGeometry(0.5, 0.45, 0.5), at(cabBack - 0.45, 0.95, -(half - 0.35)));

  // box semi-trailer: body with a colour band, corner posts, rear doors, lamps, under-run bar,
  // chassis rails and landing legs
  const boxFront = cabBack - 0.45;
  const boxBottom = 1.25;
  const boxLen = boxFront - rr;
  const boxMid = (boxFront + rr) / 2;
  kit.add('white', subdivide(new THREE.BoxGeometry(boxLen, H - boxBottom, W), 1.0), at(boxMid, boxBottom + (H - boxBottom) / 2, 0));
  for (const sg of [-1, 1]) {
    kit.add('paint', new THREE.BoxGeometry(boxLen - 0.1, 0.14, 0.01), at(boxMid, boxBottom + 0.22, sg * (half + 0.006)));
    for (const x of [boxFront - 0.04, rr + 0.04]) kit.add('alu', new THREE.BoxGeometry(0.08, H - boxBottom, 0.04), at(x, boxBottom + (H - boxBottom) / 2, sg * (half - 0.01)));
    kit.add('lightR', new THREE.BoxGeometry(0.02, 0.12, 0.22), at(rr - 0.012, 1.0, sg * (half - 0.25)));
    kit.add('lightA', new THREE.BoxGeometry(0.02, 0.1, 0.1), at(rr - 0.012, 1.0, sg * (half - 0.45)));
    kit.add('trim', new THREE.BoxGeometry(boxLen - 0.6, 0.18, 0.08), at(boxMid - 0.3, 1.12, sg * 0.45));
    kit.add('steel', new THREE.BoxGeometry(0.12, 0.65, 0.12), at(boxFront - 2.2, 0.72, sg * (half - 0.4)));
  }
  kit.add('trim', new THREE.BoxGeometry(0.01, H - boxBottom - 0.1, 0.02), at(rr - 0.006, boxBottom + (H - boxBottom) / 2, 0));
  kit.add('trim', new THREE.BoxGeometry(0.1, 0.12, W - 0.2), at(rr + 0.15, 0.5, 0));
  kit.add('plate', new THREE.BoxGeometry(0.012, 0.11, 0.34), at(rr - 0.01, 0.8, 0));

  // wheels: steered front axle, two drive axles under the trailer nose, two or three trailer axles
  const axles = [f - 1.25, cabBack - 1.55, cabBack - 2.85, rr + 1.3, rr + 2.6];
  if (L >= 12) axles.push(rr + 3.9);
  axles.forEach((x, i) => {
    for (const sg of [-1, 1]) addWheel(kit, x, sg * (half - (i === 0 ? 0.2 : 0.3)), r, i === 0 ? 0.32 : 0.55, 'rimSteel', sg);
  });
  return kit.build({ crease: 35 });
}

// Bicycle with its rider (spec 261217 type 6), 1.75 m long, wheelbase 1.05 m: frame in the type
// colour, thin tyres, the rider in everyday clothes with a helmet, leaning forward to the bars.
function buildBicycle(len) {
  const kit = new Kit();
  const r = 0.34;
  const fx = 0.53;
  const rx = -0.52;
  for (const x of [fx, rx]) {
    kit.add('tire', tireGeometry(r, 0.045), at(x, r, 0));
    const spokes = new THREE.CircleGeometry(r * 0.9, 20);
    kit.add('alu', spokes, at(x, r, 0.012));
    kit.add('alu', spokes, at(x, r, -0.012, 0, Math.PI, 0));
  }
  const bb = V(0, 0.3, 0);
  const seat = V(-0.15, 0.85, 0);
  const head = V(0.4, 0.86, 0);
  const headLow = V(0.43, 0.7, 0);
  roundBetween(kit, 'paint', bb, seat, 0.022);
  roundBetween(kit, 'paint', seat, head, 0.02);
  roundBetween(kit, 'paint', bb, headLow, 0.024);
  roundBetween(kit, 'paint', head, headLow, 0.024);
  for (const z of [-0.04, 0.04]) {
    roundBetween(kit, 'paint', V(bb.x, bb.y, z), V(rx, r, z), 0.012);
    roundBetween(kit, 'paint', V(seat.x, seat.y - 0.05, z), V(rx, r, z), 0.012);
    roundBetween(kit, 'trim', V(headLow.x, headLow.y, z), V(fx, r, z), 0.013);
  }
  roundBetween(kit, 'trim', V(0.4, 0.86, 0), V(0.36, 1.0, 0), 0.015);
  roundBetween(kit, 'trim', V(0.36, 1.0, -0.26), V(0.36, 1.0, 0.26), 0.014, false);
  kit.add('trim', new THREE.BoxGeometry(0.26, 0.05, 0.13), at(-0.17, 0.9, 0));
  kit.add('trim', new THREE.CylinderGeometry(0.09, 0.09, 0.02, 18), at(0, 0.3, 0.06, Math.PI / 2, 0, 0));

  // rider: torso leaning forward, arms to the bars, legs to the pedals, helmet
  const torso = new THREE.CapsuleGeometry(0.15, 0.32, 6, 14).scale(0.8, 1, 1.2);
  kit.add('shirt', torso, at(-0.02, 1.22, 0, 0, 0, -0.62));
  for (const sg of [-1, 1]) {
    const shoulder = V(0.12, 1.38, sg * 0.19);
    const hand = V(0.36, 1.01, sg * 0.24);
    roundBetween(kit, 'shirt', shoulder, V(0.25, 1.17, sg * 0.23), 0.05);
    roundBetween(kit, 'skin', V(0.25, 1.17, sg * 0.23), hand, 0.04);
    const hip = V(-0.15, 0.95, sg * 0.11);
    const knee = V(0.12, 0.7, sg * 0.13);
    const foot = V(0.02 + sg * 0.07, 0.24 + sg * 0.08, sg * 0.13);
    roundBetween(kit, 'pants', hip, knee, 0.07);
    roundBetween(kit, 'pants', knee, foot, 0.055);
    kit.add('trim', new THREE.BoxGeometry(0.22, 0.08, 0.09), at(foot.x + 0.04, foot.y - 0.03, foot.z));
  }
  roundBetween(kit, 'skin', V(0.2, 1.45, 0), V(0.24, 1.52, 0), 0.05);
  kit.add('skin', new THREE.SphereGeometry(0.11, 14, 10), at(0.28, 1.6, 0));
  kit.add('helmet', new THREE.SphereGeometry(0.13, 16, 10, 0, Math.PI * 2, 0, Math.PI / 2), at(0.28, 1.62, 0, 0, 0, 0, 1.15, 0.9, 1.0));

  return scaleParts(kit.build({ crease: 40 }), len / 1.75);
}

// A type without a known shape: a see-through box of the measured size, outlined.
// Plain silhouette while a photo model is on its way: shared unit geometries scaled per object
// and one matte material, so it costs nothing to build.
function buildProxy(kind, l, w, h, height) {
  const g = new THREE.Group();
  const mat = standard('proxy', { color: 0xa9b4bf, roughness: 0.75, metalness: 0 });
  const boxGeo = cachedGeometry('proxy:box', () => new THREE.BoxGeometry(1, 1, 1));
  const add = (sx, sy, sz, x, y) => {
    const m = new THREE.Mesh(boxGeo, mat);
    m.scale.set(sx, sy, sz);
    m.position.set(x, y, 0);
    m.castShadow = true;
    g.add(m);
  };
  if (kind === 'person') {
    const body = new THREE.Mesh(cachedGeometry('proxy:body', () => new THREE.CylinderGeometry(0.2, 0.17, 1, 12).translate(0, 0.5, 0)), mat);
    body.scale.set(1, height * 0.8, 1);
    body.castShadow = true;
    const head = new THREE.Mesh(cachedGeometry('proxy:head', () => new THREE.SphereGeometry(0.12, 12, 8)), mat);
    head.position.y = height * 0.89;
    head.castShadow = true;
    g.add(body, head);
  } else if (kind === 'car') {
    add(l, h * 0.5, w, 0, 0.18 + h * 0.25);
    add(l * 0.52, h * 0.38, w * 0.86, -l * 0.04, 0.18 + h * 0.5 + h * 0.19);
  } else if (kind === 'truck') {
    add(l * 0.3, h * 0.85, w, l * 0.35, h * 0.425 + 0.1);
    add(l * 0.66, h * 0.32, w, -l * 0.17, 0.45 + h * 0.16);
  } else if (kind === 'twoWheeler') {
    add(l, h * 0.45, Math.min(w, 0.6), 0, 0.3 + h * 0.22);
  } else {
    add(l, h * 0.9, w, 0, 0.12 + h * 0.45);
  }
  return g;
}

// One unit box scaled per object: a geometry per measured size stayed in the cache (and on the
// GPU) for good, about 10 000 an hour with KIAPI's type 0/6/7 objects (found 2026-12-09).
function buildUnknown(L, W, H, color) {
  const g = new THREE.Group();
  const geo = cachedGeometry('ubox:unit', () => new THREE.BoxGeometry(1, 1, 1).translate(0, 0.5, 0));
  const edges = cachedGeometry('uedge:unit', () => new THREE.EdgesGeometry(geo));
  const fill = cachedMaterial(`ubox:${color}`, () => new THREE.MeshStandardMaterial({
    color: new THREE.Color(color), transparent: true, opacity: 0.3, roughness: 0.6, depthWrite: false,
  }));
  const line = cachedMaterial(`uline:${color}`, () => new THREE.LineBasicMaterial({ color: new THREE.Color(color) }));
  const box = new THREE.Mesh(geo, fill);
  const outline = new THREE.LineSegments(edges, line);
  for (const m of [box, outline]) m.scale.set(sizeOr(L, 1), sizeOr(H, 1), sizeOr(W, 1));
  g.add(box, outline);
  return g;
}

// ── roadside unit ───────────────────────────────────────────────────────────
// Galvanised pole after the reference photos: concrete footing, base plate with gussets, a
// roadside cabinet on the pole (door and louvres), black conduit up the pole, and at the top a
// radar, a bullet camera with a sun shield on a short arm (both facing +x) and a flat panel
// antenna beside the pole. The sensor head sits at a working height of about 5 m.
function buildRsuModel() {
  const kit = new Kit();
  const pr = 0.1; // pole radius
  const top = 5.95;
  kit.add('concrete', new THREE.BoxGeometry(0.62, 0.22, 0.62), at(0, 0.11, 0));
  kit.add('galv', new THREE.BoxGeometry(0.42, 0.03, 0.42), at(0, 0.235, 0));
  kit.add('galv', new THREE.CylinderGeometry(pr + 0.01, pr + 0.05, 0.22, 20), at(0, 0.36, 0));
  const gusset = extrudeShape(shapeFrom([[pr, 0], [0.2, 0], [pr, 0.2]]), 0.016, 0);
  for (let i = 0; i < 4; i++) kit.add('galv', gusset, at(0, 0.25, 0, 0, Math.PI / 4 + (i * Math.PI) / 2, 0));
  kit.add('galv', new THREE.CylinderGeometry(pr, pr, top - 0.25, 20), at(0, (top + 0.25) / 2, 0));
  kit.add('galv', new THREE.SphereGeometry(pr, 16, 8, 0, Math.PI * 2, 0, Math.PI / 2), at(0, top, 0));
  for (const y of [0.62, 1.5, 3.2, 4.45, 5.08, 5.6]) kit.add('galv', new THREE.CylinderGeometry(pr + 0.012, pr + 0.012, 0.035, 20), at(0, y, 0));

  // cabinet in front of the pole: rain lid, door handle, louvres low on the door and the sides
  const cx = pr + 0.17;
  kit.add('cabinet', new THREE.BoxGeometry(0.34, 0.86, 0.46), at(cx, 0.98, 0));
  kit.add('cabinet', new THREE.BoxGeometry(0.38, 0.03, 0.5), at(cx, 1.425, 0));
  kit.add('trim', new THREE.BoxGeometry(0.012, 0.12, 0.02), at(cx + 0.176, 1.0, 0.18));
  for (const sg of [-1, 1]) {
    kit.add('trim', new THREE.BoxGeometry(0.004, 0.84, 0.004), at(cx + 0.171, 0.98, sg * 0.215));
    for (let i = 0; i < 4; i++) {
      kit.add('trim', new THREE.BoxGeometry(0.004, 0.012, 0.11), at(cx + 0.171, 0.62 + i * 0.03, sg * 0.1));
      kit.add('trim', new THREE.BoxGeometry(0.12, 0.012, 0.004), at(cx + 0.03, 0.66 + i * 0.035, sg * 0.231));
    }
  }
  // conduit from the cabinet up to the sensors and down into the footing
  roundBetween(kit, 'trim', V(pr + 0.02, 1.44, 0.06), V(pr + 0.02, 4.86, 0.06), 0.016, false);
  roundBetween(kit, 'trim', V(pr + 0.02, 4.86, 0.06), V(pr + 0.05, 5.2, 0.03), 0.016);
  roundBetween(kit, 'trim', V(cx - 0.05, 0.55, 0.12), V(pr + 0.04, 0.3, 0.1), 0.016);

  // radar: grey box with a dark face on a bracket, tilted a little down
  const radar = new THREE.Matrix4().compose(V(0.36, 4.85, 0), new THREE.Quaternion().setFromEuler(new THREE.Euler(0, 0, -0.18)), V(1, 1, 1));
  barBetween(kit, 'galv', V(pr - 0.02, 4.85, 0), V(0.32, 4.85, 0), 0.06, 0.06);
  kit.add('housing', new THREE.BoxGeometry(0.1, 0.24, 0.28), radar);
  kit.add('gloss', new THREE.BoxGeometry(0.01, 0.2, 0.24), radar.clone().multiply(at(0.051)));
  // camera: arm, mount, housing with a sun shield, lens
  const cy = 5.25;
  barBetween(kit, 'galv', V(pr - 0.02, cy, 0), V(0.36, cy, 0), 0.07, 0.07);
  kit.add('galv', new THREE.BoxGeometry(0.06, 0.1, 0.06), at(0.33, cy + 0.06, 0));
  const cam = new THREE.Matrix4().compose(V(0.42, cy + 0.17, 0), new THREE.Quaternion().setFromEuler(new THREE.Euler(0, 0, -0.12)), V(1, 1, 1));
  kit.add('housing', new THREE.BoxGeometry(0.5, 0.13, 0.15), cam);
  kit.add('housing', new THREE.BoxGeometry(0.58, 0.02, 0.19), cam.clone().multiply(at(0.02, 0.085)));
  kit.add('gloss', new THREE.BoxGeometry(0.01, 0.11, 0.13), cam.clone().multiply(at(0.251)));
  kit.add('glass', new THREE.CircleGeometry(0.04, 16), cam.clone().multiply(at(0.257, 0, 0, 0, Math.PI / 2, 0)));
  // flat panel antenna beside the pole near the top, facing +x
  barBetween(kit, 'galv', V(0, 5.72, 0), V(0.05, 5.72, -0.2), 0.05, 0.05);
  kit.add('housing', new THREE.BoxGeometry(0.1, 0.3, 0.28), at(0.07, 5.72, -0.25));
  return kit.build({ crease: 40 });
}

// ── ground marks ────────────────────────────────────────────────────────────
// Soft contact shadow under a model.
function blobShadow(L, W) {
  const tex = canvasTexture('blob', 128, 128, (ctx) => {
    const gr = ctx.createRadialGradient(64, 64, 4, 64, 64, 64);
    gr.addColorStop(0, 'rgba(0,0,0,0.62)');
    gr.addColorStop(0.55, 'rgba(0,0,0,0.38)');
    gr.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = gr;
    ctx.fillRect(0, 0, 128, 128);
  });
  const mat = cachedMaterial('blob', () => new THREE.MeshBasicMaterial({
    map: tex, transparent: true, depthWrite: false, polygonOffset: true, polygonOffsetFactor: -1, polygonOffsetUnits: -2,
  }));
  const geo = cachedGeometry('blob', () => new THREE.PlaneGeometry(1, 1).rotateX(-Math.PI / 2));
  const m = new THREE.Mesh(geo, mat);
  m.scale.set(L + 0.7, 1, W + 0.7);
  m.position.y = 0.012;
  return m;
}

function roundedRect(path, hx, hz, r) {
  path.moveTo(-hx + r, -hz);
  path.lineTo(hx - r, -hz);
  path.quadraticCurveTo(hx, -hz, hx, -hz + r);
  path.lineTo(hx, hz - r);
  path.quadraticCurveTo(hx, hz, hx - r, hz);
  path.lineTo(-hx + r, hz);
  path.quadraticCurveTo(-hx, hz, -hx, hz - r);
  path.lineTo(-hx, -hz + r);
  path.quadraticCurveTo(-hx, -hz, -hx + r, -hz);
}

// Mark in the type colour on the ground under the object: a see-through pad with a solid edge and
// an arrow head at the front (a disc for a person). The sensors report no colours, so many cars
// are drawn grey or black and were hard to see on the asphalt with a thin outline only.
function footprint(dims, color) {
  // lighter than the type colour: dark blue and brown disappear on dark asphalt
  const bright = `#${new THREE.Color(color).lerp(new THREE.Color(0xffffff), 0.08).getHexString()}`;
  const g = new THREE.Group();
  const flat = (key, build) => cachedGeometry(key, () => build().rotateX(-Math.PI / 2));
  const put = (geo, opacity) => g.add(new THREE.Mesh(geo, flatMaterial(`fp:${bright}:${opacity}`, bright, opacity)));
  if (dims) {
    const id = `${q(dims[0])}:${q(dims[1])}`;
    const hx = dims[0] / 2 + 0.4;
    const hz = dims[1] / 2 + 0.4;
    const rad = Math.min(0.5, hz * 0.6);
    const edge = 0.14;
    put(flat(`fp:pad:${id}`, () => {
      const shape = new THREE.Shape();
      roundedRect(shape, hx, hz, rad);
      return new THREE.ShapeGeometry(shape, 6);
    }), 0.45);
    put(flat(`fp:edge:${id}`, () => {
      const shape = new THREE.Shape();
      roundedRect(shape, hx, hz, rad);
      const hole = new THREE.Path();
      roundedRect(hole, hx - edge, hz - edge, Math.max(0.05, rad - edge));
      shape.holes.push(hole);
      return new THREE.ShapeGeometry(shape, 6);
    }), 0.95);
  } else {
    put(flat('fp:person:pad', () => new THREE.CircleGeometry(0.62, 32)), 0.45);
    put(flat('fp:person:edge', () => new THREE.RingGeometry(0.5, 0.62, 40)), 0.95);
  }
  g.position.y = 0.025;
  return g;
}

// Arrow head in front of a vehicle: where it is facing.
function headingMark(dims, color) {
  const bright = `#${new THREE.Color(color).lerp(new THREE.Color(0xffffff), 0.08).getHexString()}`;
  const half = clamp(dims[1] / 2, 0.35, 0.9);
  const geo = cachedGeometry(`fp:front:${q(half)}`, () => {
    const shape = new THREE.Shape();
    shape.moveTo(0, half);
    shape.lineTo(half * 1.1, 0);
    shape.lineTo(0, -half);
    shape.closePath();
    return new THREE.ShapeGeometry(shape).rotateX(-Math.PI / 2);
  });
  const m = new THREE.Mesh(geo, flatMaterial(`fp:${bright}:0.95`, bright, 0.95));
  m.position.set(dims[0] / 2 + 0.6, 0.025, 0);
  return m;
}

// ── photo models ────────────────────────────────────────────────────────────
// Built offline from six photos per object (front, rear, both sides, two at 45°): the shape is
// carved from the photo silhouettes and the photos are projected back onto it as the texture.
// Files: models/<name>.bin.gz (quantised mesh) + models/<name>.jpg (texture). Until a model
// has loaded, or if it fails to load, the procedural model above is drawn instead.
const PHOTO_MODELS = {
  kia_k3: { L: 4.64 }, kia_k4: { L: 4.71 }, kia_k5: { L: 4.905 }, kia_k7: { L: 4.995 }, kia_k8: { L: 5.05 },
  ioniq5: { L: 4.635 }, porter: { L: 5.175 }, bus: { L: 10.995 }, motorcyclist: { L: 2.13 },
  pedestrian: { H: 1.76 }, infra: { H: 4.8 },
};
const CAR_PHOTOS = ['kia_k3', 'kia_k4', 'kia_k5', 'kia_k7', 'kia_k8'];
const ASSET_V = new URL(import.meta.url).searchParams.get('v') || '0';
const photoCache = new Map();
const photoListeners = new Set();

// Downloads that hang are aborted and asked for again: on a busy PC a request can stall for more
// than a minute (seen 2026-12-03, the server answered at once). Each try has its own time limit
// (8 s, 16 s, 24 s) and a retry carries a marker so that the browser sends a fresh request.
async function fetchRetry(url, tries = 3, limitMs = 8000) {
  let last = null;
  for (let i = 0; i < tries; i++) {
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), limitMs * (i + 1));
    try {
      const u = i === 0 ? url : `${url}${String(url).includes('?') ? '&' : '?'}r=${i}`;
      const res = await fetch(u, { signal: ctl.signal });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const blob = await res.blob(); // inside the time limit too
      return blob;
    } catch (e) {
      last = e;
    } finally {
      clearTimeout(timer);
    }
  }
  throw last || new Error('download failed');
}

async function gunzip(blob) {
  return new Response(blob.stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
}

async function fetchModelBytes(name) {
  return gunzip(await fetchRetry(new URL(`models/${name}.bin.gz?v=${ASSET_V}`, import.meta.url).href));
}

// A JPEG as a texture, decoded off the main thread (ImageBitmap). The photo models were made for
// flipped textures (the three.js default for images): the bitmap is flipped while decoding and
// the texture itself is not flipped again.
async function loadTexture(url) {
  const blob = await fetchRetry(url);
  try {
    const bmp = await createImageBitmap(blob, { imageOrientation: 'flipY', premultiplyAlpha: 'none', colorSpaceConversion: 'none' });
    const tex = new THREE.Texture(bmp);
    tex.flipY = false;
    tex.needsUpdate = true;
    return tex;
  } catch (e) {
    // no ImageBitmap support: decode as an image element
    const src = URL.createObjectURL(blob);
    try {
      const img = await new Promise((resolve, reject) => {
        const im = new Image();
        im.onload = () => resolve(im);
        im.onerror = reject;
        im.src = src;
      });
      const tex = new THREE.Texture(img);
      tex.needsUpdate = true;
      return tex;
    } finally {
      URL.revokeObjectURL(src);
    }
  }
}

async function loadPhotoModel(name) {
  const [buf, tex, gloss] = await Promise.all([
    fetchModelBytes(name),
    loadTexture(new URL(`models/${name}.jpg?v=${ASSET_V}`, import.meta.url).href),
    // optional: red = lacquer, green = roughness
    loadTexture(new URL(`models/${name}_g.jpg?v=${ASSET_V}`, import.meta.url).href).catch(() => null),
  ]);
  const dv = new DataView(buf);
  if (dv.getUint32(0, true) !== 0x314d5649) throw new Error(`model ${name}: bad header`); // 'IVM1'
  const nv = dv.getUint32(4, true);
  const ni = dv.getUint32(8, true);
  const big = dv.getUint8(12);
  const lo = [0, 1, 2].map((i) => dv.getFloat32(16 + 4 * i, true));
  const hi = [0, 1, 2].map((i) => dv.getFloat32(28 + 4 * i, true));
  const a4 = (n) => (n + 3) & ~3;
  let off = 40;
  const q16 = new Int16Array(buf, off, nv * 3);
  off += a4(nv * 6);
  const n8 = new Int8Array(buf, off, nv * 4);
  off += nv * 4;
  const u16 = new Uint16Array(buf, off, nv * 2);
  off += a4(nv * 4);
  const idx = big ? new Uint32Array(buf, off, ni) : new Uint16Array(buf, off, ni);
  const pos = new Float32Array(nv * 3);
  const nrm = new Float32Array(nv * 3);
  const uv = new Float32Array(nv * 2);
  for (let i = 0; i < nv; i++) {
    for (let k = 0; k < 3; k++) {
      pos[i * 3 + k] = lo[k] + ((q16[i * 3 + k] + 32768) / 65535) * (hi[k] - lo[k]);
      nrm[i * 3 + k] = n8[i * 4 + k] / 127;
    }
    uv[i * 2] = u16[i * 2] / 65535;
    uv[i * 2 + 1] = u16[i * 2 + 1] / 65535;
  }
  const geometry = new THREE.BufferGeometry();
  geometry.setAttribute('position', new THREE.BufferAttribute(pos, 3));
  geometry.setAttribute('normal', new THREE.BufferAttribute(nrm, 3));
  geometry.setAttribute('uv', new THREE.BufferAttribute(uv, 2));
  geometry.setIndex(new THREE.BufferAttribute(idx.slice(), 1));
  geometry.computeBoundingSphere();
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.anisotropy = 4;
  // the photos carry their own light; lacquer on paint and glass adds highlights that move with
  // the camera (the gloss map keeps tyres and cloth matte); a little emission keeps the colours
  // of the photos on faces turned away from the sun
  const material = gloss
    ? new THREE.MeshPhysicalMaterial({
      map: tex, roughness: 1, roughnessMap: gloss, metalness: 0, clearcoat: 0.55, clearcoatMap: gloss, clearcoatRoughness: 0.14,
      envMapIntensity: 0.75, emissive: 0xffffff, emissiveMap: tex, emissiveIntensity: 0.12,
    })
    : new THREE.MeshStandardMaterial({
      map: tex, roughness: 0.82, metalness: 0, envMapIntensity: 0.55, emissive: 0xffffff, emissiveMap: tex, emissiveIntensity: 0.22,
    });
  return { geometry, material, size: new THREE.Vector3(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]) };
}

// The model if it has loaded; the first call starts the download.
function photoModel(name) {
  let e = photoCache.get(name);
  if (!e) {
    e = { state: 'loading' };
    photoCache.set(name, e);
    loadPhotoModel(name)
      .then((m) => {
        Object.assign(e, m, { state: 'ready' });
        for (const f of photoListeners) f(name);
      })
      .catch(() => {
        e.state = 'failed';
        for (const f of photoListeners) f(name);
      });
  }
  return e.state === 'ready' ? e : null;
}

// True while the photo model of `name` is still on its way (so nothing heavy is built meanwhile).
function photoPending(name) {
  photoModel(name);
  const e = photoCache.get(name);
  return !!e && e.state === 'loading';
}

function photoMesh(e, s) {
  const m = new THREE.Mesh(e.geometry, e.material);
  m.scale.setScalar(s);
  m.castShadow = true;
  return m;
}

// A photo figure for a type, or null while its model is not there.
function photoFigure(name, s) {
  const e = photoModel(name);
  if (!e) return null;
  return { kind: 'photo', model: e, scale: s, height: e.size.y * s, foot: [e.size.x * s, Math.min(e.size.z, 2.6) * s] };
}

// What to draw for one detected object. While the photo model of its type is still loading a
// plain silhouette of the measured size is drawn (a few shared boxes): building the procedural
// model just to replace it a moment later cost hundreds of milliseconds when the view opened.
const PHOTO_OF_FIG = { truck: 'porter', bus: 'bus', pedestrian: 'pedestrian', twoWheeler: 'motorcyclist' };
function objectFigure(o, look) {
  const figName = o.fig;
  const photoName = figName === 'car' ? look.photoCar : PHOTO_OF_FIG[figName];
  if (photoName && photoPending(photoName)) {
    if (figName === 'pedestrian') {
      const h = clamp(o.h || 1.7, 1.0, 2.05);
      return { kind: 'proxy', proxy: 'person', height: h, foot: [0.7, 0.7], ring: true };
    }
    const l = Math.max(0.8, o.l || 4.5);
    const w = Math.max(0.5, o.w || 1.8);
    const h = Math.max(0.8, o.h || 1.5);
    return { kind: 'proxy', proxy: figName, l, w, h, height: h, foot: [l, w] };
  }
  switch (figName) {
    case 'car': {
      const pm = photoFigure(look.photoCar, qs(clamp(o.l / PHOTO_MODELS[look.photoCar].L, 0.85, 1.15)));
      if (pm) return pm;
      const d = SEDANS[look.car];
      const s = qs(clamp(o.l / d.L, 0.85, 1.15));
      return { kind: 'model', key: `car:${look.car}:${s}`, make: () => scaleParts(buildSedan(look.car), s), height: d.H * s, foot: [d.L * s, d.W * s] };
    }
    case 'truck': {
      // every truck is drawn as the Hyundai Porter II of the photos (user decision), kept in
      // proportion: the scale is limited, so a long truck is drawn shorter than measured
      const pm = photoFigure('porter', qs(clamp(o.l / PHOTO_MODELS.porter.L, 0.9, 1.2)));
      if (pm) return pm;
      const l = Number(q(clamp(o.l, 4.6, 6.2)));
      const w = Number(q(clamp(o.w, 1.7, 1.9)));
      const h = Number(q(clamp(o.h, 1.9, 2.15)));
      return { kind: 'model', key: `truck:${l}:${w}:${h}`, make: () => buildPorter(l, w, h), height: h, foot: [l, w] };
    }
    case 'bus': {
      const pm = photoFigure('bus', qs(clamp(o.l / PHOTO_MODELS.bus.L, 0.75, 1.2)));
      if (pm) return pm;
      const l = Number(q(clamp(o.l, 8, 13)));
      const w = Number(q(clamp(o.w, 2.3, 2.6)));
      const h = Number(q(clamp(o.h, 3.1, 3.6)));
      return { kind: 'model', key: `bus:${l}:${w}:${h}`, make: () => buildElecCity(l, w, h), height: h, foot: [l, w] };
    }
    case 'pedestrian': {
      const pm = photoFigure('pedestrian', qs(clamp(o.h / PHOTO_MODELS.pedestrian.H, 0.6, 1.15)));
      if (pm) return { ...pm, foot: [0.7, 0.7], ring: true };
      return { kind: 'pedestrian', height: clamp(o.h, 1.0, 2.05), foot: [0.7, 0.7] };
    }
    case 'twoWheeler': {
      const pm = photoFigure('motorcyclist', qs(clamp(o.l / PHOTO_MODELS.motorcyclist.L, 0.8, 1.15)));
      if (pm) return pm;
      const len = Number(q(clamp(o.l, 1.7, 2.4)));
      return { kind: 'model', key: `moto:${len}`, make: () => buildMotorcycle(len), height: (1.65 * len) / 2.1, foot: [len, 0.8] };
    }
    case 'trailer': {
      // spec 261217 type 4: tractor with a box semi-trailer, drawn at the measured size
      const l = Number(q(clamp(o.l, 10, 18)));
      const w = Number(q(clamp(o.w, 2.3, 2.6)));
      const h = Number(q(clamp(o.h, 3.4, 4.2)));
      return { kind: 'model', key: `trailer:${l}:${w}:${h}`, make: () => buildTrailer(l, w, h), height: h, foot: [l, w] };
    }
    case 'bicycle': {
      const len = Number(q(clamp(o.l, 1.5, 2.2)));
      return { kind: 'model', key: `bike:${len}`, make: () => buildBicycle(len), height: len, foot: [len, 0.6] }; // rider ~1.75 m at 1.75 m length
    }
    default: {
      // the outline in 0.5 m steps: one cached outline per step, not per measured size
      const half = (v) => Math.max(0.5, Math.round(sizeOr(v, 1) * 2) / 2);
      return { kind: 'box', height: sizeOr(o.h, 1), foot: [half(o.l), half(o.w)] };
    }
  }
}

// Blue strip in front of the vehicle: where it is heading (speed x 3 s), fading out.
function buildRibbon() {
  const tex = canvasTexture('ribbon', 256, 4, (ctx) => {
    const grad = ctx.createLinearGradient(0, 0, 256, 0);
    grad.addColorStop(0, `rgba(${COLORS.ribbon},0.8)`);
    grad.addColorStop(1, `rgba(${COLORS.ribbon},0)`);
    ctx.fillStyle = grad;
    ctx.fillRect(0, 0, 256, 4);
  });
  const geo = new THREE.PlaneGeometry(1, 1);
  geo.rotateX(-Math.PI / 2);
  geo.translate(0.5, 0, 0);
  const m = new THREE.Mesh(geo, flatMaterial('ribbon', 0xffffff, 1, { map: tex }));
  m.position.y = 0.04;
  return m;
}

function buildRings() {
  const g = new THREE.Group();
  // faint: strong rings looked like road markings
  const mat = flatMaterial('distance-ring', COLORS.ring, 0.45);
  for (const r of RING_RADII) {
    const ring = new THREE.Mesh(new THREE.RingGeometry(r - 0.09, r + 0.09, 160), mat);
    ring.rotation.x = -Math.PI / 2;
    g.add(ring);
  }
  return g;
}

// Soft studio light for reflections on paint and glass: a sky dome and two light panels.
function buildEnvironment(renderer) {
  const pmrem = new THREE.PMREMGenerator(renderer);
  const env = new THREE.Scene();
  const geo = new THREE.SphereGeometry(40, 32, 16);
  const top = new THREE.Color(0xffffff);
  const horizon = new THREE.Color(0xd3dbe3);
  const ground = new THREE.Color(0x59616b);
  const c = new THREE.Color();
  const pos = geo.attributes.position;
  const colors = [];
  for (let i = 0; i < pos.count; i++) {
    const y = pos.getY(i) / 40;
    if (y >= 0) c.copy(horizon).lerp(top, Math.pow(y, 0.6));
    else c.copy(horizon).lerp(ground, Math.min(1, -y * 4));
    colors.push(c.r, c.g, c.b);
  }
  geo.setAttribute('color', new THREE.Float32BufferAttribute(colors, 3));
  const skyMat = new THREE.MeshBasicMaterial({ vertexColors: true, side: THREE.BackSide });
  env.add(new THREE.Mesh(geo, skyMat));
  const panelMat = new THREE.MeshBasicMaterial({ color: new THREE.Color(2.6, 2.6, 2.6), side: THREE.DoubleSide });
  const p1 = new THREE.Mesh(new THREE.PlaneGeometry(36, 12), panelMat);
  p1.position.set(0, 30, 0);
  p1.rotation.x = Math.PI / 2;
  const p2 = new THREE.Mesh(new THREE.PlaneGeometry(14, 6), panelMat);
  p2.position.set(26, 12, 14);
  p2.lookAt(0, 0, 0);
  env.add(p1, p2);
  const tex = pmrem.fromScene(env, 0.03).texture;
  pmrem.dispose();
  geo.dispose();
  skyMat.dispose();
  panelMat.dispose();
  p1.geometry.dispose();
  p2.geometry.dispose();
  return tex;
}

// ── HD map: NGII precision road map + MOLIT building register ───────────────
// Tiles of 250 m are prepared offline (tools in Desktop/3tier-dev/_hdmap): the road surface cut
// at the surveyed curbs, sidewalks, lane lines with their real colour and pattern, stop lines,
// crosswalks, arrows and buildings arrive as ready triangle lists; signals, signs and poles as
// small instance lists. Tiles near the camera focus are loaded one per frame and freed when far.
// Signal lamps are drawn unlit: there is no signal-phase data, so no colour is shown.
// Frames carry the session origin (UTM 52N) so that the map lines up with the objects.
const HD_RADIUS = 380; // metres around the focus that are loaded
const HD_DROP = 760; // tiles further than this are freed
const HD_BASE = 'hdmap/';

let hdIndexPromise = null;
let hdIndexFailedAt = 0;
function hdIndex() {
  if (!hdIndexPromise) {
    hdIndexPromise = fetchRetry(new URL(`${HD_BASE}index.json?v=${ASSET_V}`, import.meta.url).href)
      .then((b) => b.text())
      .then((t) => JSON.parse(t))
      .catch(() => {
        // asked again later (HdMap.update), not given up for the session
        hdIndexPromise = null;
        hdIndexFailedAt = performance.now();
        return null;
      });
  }
  return hdIndexPromise;
}

// Decompressed tiles, shared by all views and filled ahead of time by ivis3d.preload. Bounded:
// the oldest entries go first (a tile is 50-400 KB once decompressed).
const HD_CACHE_MAX = 40;
const hdTileCache = new Map(); // file -> Promise<ArrayBuffer>
function fetchHdTile(file) {
  let p = hdTileCache.get(file);
  if (p) {
    hdTileCache.delete(file); // most recently used goes to the end
    hdTileCache.set(file, p);
    return p;
  }
  p = fetchRetry(new URL(`${HD_BASE}${file}?v=${ASSET_V}`, import.meta.url).href).then(gunzip);
  p.catch(() => hdTileCache.delete(file)); // a failed tile is asked for again later
  hdTileCache.set(file, p);
  while (hdTileCache.size > HD_CACHE_MAX) hdTileCache.delete(hdTileCache.keys().next().value);
  return p;
}

// Fetches the index, the tiles within `radius` m of each UTM point and the photo models, so that
// a view opened later shows the map and the models at once. Nothing is drawn here.
async function preloadAssets(points, radius = HD_RADIUS + 20) {
  for (const name of Object.keys(PHOTO_MODELS)) if (name !== 'infra') photoModel(name);
  const ix = await hdIndex();
  if (!ix) return;
  const want = new Set();
  for (const pt of points || []) {
    if (!Number.isFinite(pt.e) || !Number.isFinite(pt.n)) continue;
    const reach = Math.ceil(radius / ix.tile);
    const fi = Math.floor((pt.e - ix.origin[0]) / ix.tile);
    const fj = Math.floor((pt.n - ix.origin[1]) / ix.tile);
    for (let i = fi - reach; i <= fi + reach; i++) {
      for (let j = fj - reach; j <= fj + reach; j++) {
        const meta = ix.tiles[`${i}_${j}`];
        if (meta) want.add(meta.f);
      }
    }
  }
  // a few at a time, nearest-first order is not needed: they all land in the cache
  const files = [...want].slice(0, HD_CACHE_MAX);
  for (let k = 0; k < files.length; k += 3) {
    await Promise.all(files.slice(k, k + 3).map((f) => fetchHdTile(f).catch(() => null)));
  }
}

function hdNoise(key, base, spread, cells = 0) {
  return canvasTexture(key, 256, 256, (ctx) => {
    const img = ctx.createImageData(256, 256);
    let s = 9973 + key.length * 31;
    for (let i = 0; i < 256 * 256; i++) {
      s = (s * 1103515245 + 12345) >>> 0;
      const v = base + ((s >>> 16) % spread);
      img.data[i * 4] = img.data[i * 4 + 1] = img.data[i * 4 + 2] = v;
      img.data[i * 4 + 3] = 255;
    }
    ctx.putImageData(img, 0, 0);
    if (cells) {
      // paving joints
      ctx.strokeStyle = 'rgba(80,78,72,0.35)';
      ctx.lineWidth = 2;
      for (let k = 0; k <= 256; k += 256 / cells) {
        ctx.beginPath(); ctx.moveTo(k, 0); ctx.lineTo(k, 256); ctx.stroke();
        ctx.beginPath(); ctx.moveTo(0, k); ctx.lineTo(256, k); ctx.stroke();
      }
    }
  });
}

function hdWindowTexture() {
  // one cell = 3 m of wall by one storey (3.85 m): plain band, window band, frame
  return canvasTexture('hd-windows', 128, 128, (ctx) => {
    ctx.fillStyle = '#d9d5cc';
    ctx.fillRect(0, 0, 128, 128);
    ctx.fillStyle = '#8f9aa6';
    ctx.fillRect(14, 40, 100, 58);
    ctx.fillStyle = 'rgba(255,255,255,0.18)';
    ctx.fillRect(14, 40, 100, 10);
    ctx.fillStyle = '#c4bfb5';
    ctx.fillRect(62, 40, 4, 58);
  });
}

function hdMaterial(name) {
  return cachedMaterial(`hd:${name}`, () => {
    const paint = (color) => new THREE.MeshStandardMaterial({
      color, roughness: 0.62, metalness: 0, envMapIntensity: 0.35,
      polygonOffset: true, polygonOffsetFactor: -2, polygonOffsetUnits: -2,
    });
    const tiled = (tex, rep) => {
      const t = tex.clone();
      t.wrapS = t.wrapT = THREE.RepeatWrapping;
      t.repeat.set(rep, rep);
      t.anisotropy = 8;
      t.needsUpdate = true;
      return t;
    };
    switch (name) {
      case 'asphalt':
        return new THREE.MeshStandardMaterial({
          color: 0xffffff, map: tiled(hdNoise('hd-asphalt', 70, 26), 1), roughness: 0.95, metalness: 0, envMapIntensity: 0.3,
        });
      case 'sidewalk':
        return new THREE.MeshStandardMaterial({
          color: 0xffffff, map: tiled(hdNoise('hd-pavers', 168, 22, 8), 1), roughness: 0.9, metalness: 0, envMapIntensity: 0.3,
        });
      case 'curb':
        return new THREE.MeshStandardMaterial({ color: 0xcfcac0, roughness: 0.85, metalness: 0, envMapIntensity: 0.3 });
      // ground cover of the OpenStreetMap base layer (flat, under the roads)
      case 'grass':
        return new THREE.MeshStandardMaterial({
          color: 0x9cb983, map: tiled(hdNoise('hd-grass', 196, 46), 1), roughness: 1, metalness: 0, envMapIntensity: 0.25,
        });
      case 'forest':
        return new THREE.MeshStandardMaterial({
          color: 0x7f9f6c, map: tiled(hdNoise('hd-forest', 176, 60), 1), roughness: 1, metalness: 0, envMapIntensity: 0.25,
        });
      case 'farm':
        return new THREE.MeshStandardMaterial({
          color: 0xc9c49a, map: tiled(hdNoise('hd-farm', 200, 40), 1), roughness: 1, metalness: 0, envMapIntensity: 0.25,
        });
      case 'water':
        return new THREE.MeshStandardMaterial({ color: 0x8db8d8, roughness: 0.3, metalness: 0, envMapIntensity: 0.9 });
      case 'paintW':
        return paint(0xf1f1ec);
      case 'paintY':
        return paint(0xf0b21f);
      case 'paintB':
        return paint(0x2f6fd8);
      case 'wall': {
        const t = hdWindowTexture().clone();
        t.wrapS = t.wrapT = THREE.RepeatWrapping;
        t.needsUpdate = true;
        return new THREE.MeshStandardMaterial({ color: 0xffffff, map: t, roughness: 0.82, metalness: 0, envMapIntensity: 0.45 });
      }
      case 'roof':
        return new THREE.MeshStandardMaterial({ color: 0xa9adb1, roughness: 0.9, metalness: 0, envMapIntensity: 0.3 });
      case 'pole':
        return new THREE.MeshStandardMaterial({ color: 0x9ba1a7, roughness: 0.45, metalness: 0.55, envMapIntensity: 0.8 });
      case 'housing':
        return new THREE.MeshStandardMaterial({ color: 0x2b2f34, roughness: 0.6, metalness: 0.2 });
      case 'lens':
        return new THREE.MeshStandardMaterial({ color: 0x14171a, roughness: 0.25, metalness: 0.1, envMapIntensity: 1.2 });
      default:
        return new THREE.MeshStandardMaterial({ color: 0xff00ff });
    }
  });
}

// generic sign faces by class (no pictograms: the survey carries the class, not the symbol); the
// back of a sign is a grey plate of the same outline
function hdSignBackMaterial(cls) {
  return cachedMaterial(`hd:signBack:${cls}`, () => {
    const tex = canvasTexture(`hd-signback-${cls}`, 128, 128, (ctx) => {
      ctx.clearRect(0, 0, 128, 128);
      ctx.fillStyle = '#9aa0a6';
      ctx.beginPath();
      if (cls === 1) { ctx.moveTo(64, 8); ctx.lineTo(122, 112); ctx.lineTo(6, 112); ctx.closePath(); }
      else if (cls === 2 || cls === 3) ctx.arc(64, 64, 58, 0, Math.PI * 2);
      else ctx.rect(6, 34, 116, 60);
      ctx.fill();
    });
    return new THREE.MeshStandardMaterial({ map: tex, alphaTest: 0.5, roughness: 0.5, metalness: 0.4 });
  });
}

function hdSignMaterial(cls) {
  return cachedMaterial(`hd:sign:${cls}`, () => {
    const tex = canvasTexture(`hd-sign-${cls}`, 128, 128, (ctx) => {
      ctx.clearRect(0, 0, 128, 128);
      ctx.lineJoin = 'round';
      if (cls === 1) { // caution: triangle, red rim, yellow face
        ctx.beginPath(); ctx.moveTo(64, 8); ctx.lineTo(122, 112); ctx.lineTo(6, 112); ctx.closePath();
        ctx.fillStyle = '#d0262d'; ctx.fill();
        ctx.beginPath(); ctx.moveTo(64, 30); ctx.lineTo(104, 101); ctx.lineTo(24, 101); ctx.closePath();
        ctx.fillStyle = '#f6c21c'; ctx.fill();
      } else if (cls === 2) { // regulatory: red ring, white face
        ctx.beginPath(); ctx.arc(64, 64, 58, 0, Math.PI * 2); ctx.fillStyle = '#d0262d'; ctx.fill();
        ctx.beginPath(); ctx.arc(64, 64, 44, 0, Math.PI * 2); ctx.fillStyle = '#ffffff'; ctx.fill();
      } else if (cls === 3) { // mandatory: blue disc
        ctx.beginPath(); ctx.arc(64, 64, 58, 0, Math.PI * 2); ctx.fillStyle = '#1f5bbd'; ctx.fill();
        ctx.beginPath(); ctx.arc(64, 64, 52, 0, Math.PI * 2); ctx.strokeStyle = '#ffffff'; ctx.lineWidth = 4; ctx.stroke();
      } else { // supplementary: white plate
        ctx.fillStyle = '#ffffff'; ctx.fillRect(6, 34, 116, 60);
        ctx.strokeStyle = '#222'; ctx.lineWidth = 4; ctx.strokeRect(8, 36, 112, 56);
      }
    });
    return new THREE.MeshStandardMaterial({ map: tex, transparent: false, alphaTest: 0.5, roughness: 0.55, metalness: 0, side: THREE.FrontSide });
  });
}

// ── traffic signs by number ─────────────────────────────────────────────────
// The 2019/2020 survey layers give the number of 도로교통법 시행규칙 별표6 (224 speed limit, 227
// stop, 228 yield, 322 crosswalk, ...): those signs get their real face; 224 shows the limit of the
// road it stands at (the survey's link speed). Other signs keep the generic face of their class.
// Signs are drawn 25 % larger than real so they read on screen.
const SIGN_SCALE = 1.25;
const SIGN_NAMES = {
  132: ['횡단보도 주의', 'Crosswalk ahead'], 202: ['자동차 통행금지', 'No motor vehicles'],
  205: ['이륜차 통행금지', 'No motorcycles'], 207: ['손수레 통행금지', 'No carts'],
  210: ['자전거 통행금지', 'No bicycles'], 213: ['우회전 금지', 'No right turn'],
  218: ['정차·주차 금지', 'No stopping'], 219: ['주차 금지', 'No parking'],
  224: ['최고속도', 'Speed limit'], 226: ['서행', 'Slow'], 227: ['일시정지', 'Stop'], 228: ['양보', 'Yield'],
  304: ['회전교차로', 'Roundabout'], 309: ['직진 및 좌회전', 'Straight or left'], 311: ['유턴', 'U-turn'],
  322: ['횡단보도', 'Crosswalk'], 324: ['어린이 보호', 'Children'], 329: ['비보호 좌회전', 'Unprotected left'],
};
const SIGN_RED = '#d0262d';
const SIGN_BLUE = '#1f5bbd';

function signFaceKey(r) {
  const code = r[5] | 0;
  if (code === 224) return r[6] > 0 ? `224_${r[6] | 0}` : 'k2';
  if (SIGN_NAMES[code]) return String(code);
  const cls = r[4] | 0;
  return `k${cls >= 1 && cls <= 4 ? cls : 4}`;
}

function signShape(key) {
  if (key[0] === 'k') return { k1: 'tri', k2: 'circle', k3: 'circle' }[key] || 'rect';
  const code = parseInt(key, 10);
  if (code === 226 || code === 227 || code === 228) return 'tridown';
  if (code === 132) return 'tri';
  if (code === 322 || code === 324 || code === 329) return 'square';
  return 'circle';
}

function signPath(ctx, shape) {
  ctx.beginPath();
  if (shape === 'tri') { ctx.moveTo(64, 8); ctx.lineTo(122, 112); ctx.lineTo(6, 112); ctx.closePath(); }
  else if (shape === 'tridown') { ctx.moveTo(6, 14); ctx.lineTo(122, 14); ctx.lineTo(64, 118); ctx.closePath(); }
  else if (shape === 'circle') ctx.arc(64, 64, 59, 0, Math.PI * 2);
  else if (shape === 'square') ctx.rect(8, 8, 112, 112);
  else ctx.rect(6, 34, 116, 60);
}

function hdSignBackShape(shape) {
  return cachedMaterial(`hd:signBackShape:${shape}`, () => {
    const tex = canvasTexture(`hd-signback-shape-${shape}`, 128, 128, (ctx) => {
      ctx.clearRect(0, 0, 128, 128);
      ctx.fillStyle = '#9aa0a6';
      signPath(ctx, shape);
      ctx.fill();
    });
    return new THREE.MeshStandardMaterial({ map: tex, alphaTest: 0.5, roughness: 0.5, metalness: 0.4 });
  });
}

function hdSignFaceMaterial(key) {
  if (key[0] === 'k') return hdSignMaterial(Number(key.slice(1)));
  return cachedMaterial(`hd:signFace:${key}`, () => {
    const tex = canvasTexture(`hd-signface-${key}`, 128, 128, (ctx) => drawSignFace(ctx, key));
    return new THREE.MeshStandardMaterial({ map: tex, alphaTest: 0.5, roughness: 0.55, metalness: 0 });
  });
}

function drawSignFace(ctx, key) {
  const code = parseInt(key, 10);
  ctx.clearRect(0, 0, 128, 128);
  ctx.lineCap = 'round';
  ctx.lineJoin = 'round';
  const disc = (r, color) => { ctx.beginPath(); ctx.arc(64, 64, r, 0, Math.PI * 2); ctx.fillStyle = color; ctx.fill(); };
  const poly = (pts, color) => {
    ctx.beginPath();
    pts.forEach(([x, y], i) => (i ? ctx.lineTo(x, y) : ctx.moveTo(x, y)));
    ctx.closePath();
    ctx.fillStyle = color;
    ctx.fill();
  };
  const text = (str, size, color, y) => {
    ctx.fillStyle = color;
    ctx.font = `bold ${size}px 'Malgun Gothic','Apple SD Gothic Neo','Noto Sans KR',sans-serif`;
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(str, 64, y);
  };
  const arrow = (pts, color, w = 9) => {
    ctx.strokeStyle = color;
    ctx.lineWidth = w;
    ctx.beginPath();
    pts.forEach(([x, y], i) => (i ? ctx.lineTo(x, y) : ctx.moveTo(x, y)));
    ctx.stroke();
    const [a, b] = [pts[pts.length - 2], pts[pts.length - 1]];
    const ang = Math.atan2(b[1] - a[1], b[0] - a[0]);
    poly([[b[0] + Math.cos(ang) * 13, b[1] + Math.sin(ang) * 13],
      [b[0] + Math.cos(ang + 2.3) * 13, b[1] + Math.sin(ang + 2.3) * 13],
      [b[0] + Math.cos(ang - 2.3) * 13, b[1] + Math.sin(ang - 2.3) * 13]], color);
  };
  const slash = () => {
    ctx.strokeStyle = SIGN_RED;
    ctx.lineWidth = 10;
    ctx.beginPath(); ctx.moveTo(30, 30); ctx.lineTo(98, 98); ctx.stroke();
  };
  const walker = (cx, cy, k, color) => {
    ctx.fillStyle = color;
    ctx.strokeStyle = color;
    ctx.lineWidth = 6 * k;
    ctx.beginPath(); ctx.arc(cx, cy - 26 * k, 7 * k, 0, Math.PI * 2); ctx.fill();
    ctx.beginPath();
    ctx.moveTo(cx, cy - 18 * k); ctx.lineTo(cx - 2 * k, cy + 4 * k); ctx.lineTo(cx - 12 * k, cy + 24 * k);
    ctx.moveTo(cx - 2 * k, cy + 4 * k); ctx.lineTo(cx + 10 * k, cy + 24 * k);
    ctx.moveTo(cx - 12 * k, cy - 6 * k); ctx.lineTo(cx, cy - 14 * k); ctx.lineTo(cx + 12 * k, cy - 4 * k);
    ctx.stroke();
  };
  const prohibit = (inner) => { disc(60, SIGN_RED); disc(47, '#ffffff'); inner(); slash(); };
  if (key.startsWith('224_')) {
    disc(60, SIGN_RED);
    disc(46, '#ffffff');
    text(key.slice(4), 52, '#111111', 67);
    return;
  }
  switch (code) {
    case 227:
      poly([[6, 14], [122, 14], [64, 118]], SIGN_RED);
      ctx.strokeStyle = '#ffffff'; ctx.lineWidth = 4;
      ctx.beginPath(); ctx.moveTo(18, 21); ctx.lineTo(110, 21); ctx.lineTo(64, 104); ctx.closePath(); ctx.stroke();
      text('정지', 30, '#ffffff', 46);
      text('STOP', 15, '#ffffff', 70);
      break;
    case 228:
    case 226:
      poly([[6, 14], [122, 14], [64, 118]], SIGN_RED);
      poly([[24, 25], [104, 25], [64, 97]], '#ffffff');
      if (code === 228) text('양보', 26, SIGN_RED, 48);
      else { text('천천히', 20, SIGN_RED, 44); text('SLOW', 13, SIGN_RED, 64); }
      break;
    case 132:
      poly([[64, 8], [122, 112], [6, 112]], SIGN_RED);
      poly([[64, 30], [104, 101], [24, 101]], '#f6c21c');
      walker(64, 80, 0.75, '#111111');
      break;
    case 202: prohibit(() => text('자동차', 22, '#111111', 64)); break;
    case 205: prohibit(() => text('이륜차', 22, '#111111', 64)); break;
    case 207: prohibit(() => text('손수레', 22, '#111111', 64)); break;
    case 210: prohibit(() => text('자전거', 22, '#111111', 64)); break;
    case 213: prohibit(() => arrow([[52, 98], [52, 58], [84, 58]], '#111111')); break;
    case 218:
      disc(60, SIGN_RED); disc(47, SIGN_BLUE);
      ctx.strokeStyle = SIGN_RED; ctx.lineWidth = 10;
      ctx.beginPath(); ctx.moveTo(32, 32); ctx.lineTo(96, 96); ctx.moveTo(96, 32); ctx.lineTo(32, 96); ctx.stroke();
      break;
    case 219:
      disc(60, SIGN_RED); disc(47, SIGN_BLUE); slash();
      break;
    case 304: {
      disc(60, SIGN_BLUE);
      for (let k = 0; k < 3; k++) {
        const a0 = (k * 2 * Math.PI) / 3;
        const pts = [];
        for (let i = 0; i <= 8; i++) {
          const a = a0 + (i / 8) * 1.5;
          pts.push([64 + Math.cos(a) * 30, 64 + Math.sin(a) * 30]);
        }
        arrow(pts, '#ffffff', 8);
      }
      break;
    }
    case 309:
      disc(60, SIGN_BLUE);
      arrow([[70, 104], [70, 34]], '#ffffff');
      arrow([[70, 78], [70, 64], [34, 64]], '#ffffff');
      break;
    case 311: {
      disc(60, SIGN_BLUE);
      const pts = [[80, 102], [80, 58]];
      for (let i = 1; i <= 10; i++) {
        const a = (i / 10) * Math.PI;
        pts.push([64 + Math.cos(a) * 16, 58 - Math.sin(a) * 16]);
      }
      pts.push([48, 80]);
      arrow(pts, '#ffffff');
      break;
    }
    case 322:
      ctx.fillStyle = SIGN_BLUE; ctx.fillRect(8, 8, 112, 112);
      ctx.strokeStyle = '#ffffff'; ctx.lineWidth = 4; ctx.strokeRect(14, 14, 100, 100);
      walker(64, 70, 0.95, '#ffffff');
      ctx.fillStyle = '#ffffff';
      for (let x = 24; x < 104; x += 16) ctx.fillRect(x, 100, 9, 8);
      break;
    case 324:
      ctx.fillStyle = SIGN_BLUE; ctx.fillRect(8, 8, 112, 112);
      walker(48, 62, 0.75, '#ffffff');
      walker(80, 66, 0.62, '#ffffff');
      text('어린이', 18, '#ffffff', 104);
      break;
    case 329:
      ctx.fillStyle = SIGN_BLUE; ctx.fillRect(8, 8, 112, 112);
      text('비보호', 26, '#ffffff', 40);
      arrow([[82, 104], [82, 78], [38, 78]], '#ffffff');
      break;
    default:
      disc(60, '#9aa0a6');
  }
}

// Official bus stops (국토교통부 전국 버스정류장 위치정보, placed by the map builder against the
// curb): a shelter (steel frame, glass back and side, a lit route panel, the stop's name over the
// front) or, where no shelter fits, a pole with this blue stop plate.
function hdBusPlateMaterial() {
  return cachedMaterial('hd:busPlate', () => {
    const tex = canvasTexture('hd-busplate', 128, 160, (ctx) => {
      ctx.fillStyle = SIGN_BLUE;
      ctx.fillRect(0, 0, 128, 160);
      ctx.strokeStyle = '#ffffff';
      ctx.lineWidth = 5;
      ctx.strokeRect(6, 6, 116, 148);
      ctx.fillStyle = '#ffffff';
      ctx.fillRect(28, 28, 72, 62);
      ctx.fillStyle = SIGN_BLUE;
      ctx.fillRect(36, 36, 56, 24);
      ctx.fillStyle = '#ffffff';
      ctx.beginPath(); ctx.arc(42, 96, 8, 0, Math.PI * 2); ctx.arc(86, 96, 8, 0, Math.PI * 2); ctx.fill();
      ctx.font = "bold 26px 'Malgun Gothic','Apple SD Gothic Neo','Noto Sans KR',sans-serif";
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText('BUS', 64, 132);
    });
    return new THREE.MeshStandardMaterial({ map: tex, roughness: 0.5, metalness: 0 });
  });
}

// shelter body: one geometry with vertex colours (frame, roof, floor slab, bench, name board)
function hdShelterBodyMaterial() {
  return cachedMaterial('hd:bstBody', () => new THREE.MeshStandardMaterial({ vertexColors: true, roughness: 0.5, metalness: 0.35 }));
}

function hdShelterGlassMaterial() {
  return cachedMaterial('hd:bstGlass', () => new THREE.MeshStandardMaterial({
    color: 0xa9cbe0, transparent: true, opacity: 0.3, roughness: 0.06, metalness: 0.2, depthWrite: false,
    side: THREE.DoubleSide,
  }));
}

// the lit panel at one end: a route map (generic lines, no real route numbers)
function hdShelterPanelMaterial() {
  return cachedMaterial('hd:bstPanel', () => {
    const tex = canvasTexture('hd-bstpanel', 256, 448, (ctx, w, h) => {
      ctx.fillStyle = '#f4f6f8';
      ctx.fillRect(0, 0, w, h);
      ctx.fillStyle = SIGN_BLUE;
      ctx.fillRect(0, 0, w, 64);
      ctx.fillStyle = '#ffffff';
      ctx.font = "bold 30px 'Malgun Gothic','Apple SD Gothic Neo','Noto Sans KR',sans-serif";
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.fillText('노선 안내', w / 2, 33);
      const colours = ['#1f5bbd', '#3aa43a', '#d23a2f', '#e0a100', '#7a3fb0'];
      colours.forEach((c, k) => {
        const y = 104 + k * 68;
        ctx.strokeStyle = c;
        ctx.lineWidth = 9;
        ctx.beginPath(); ctx.moveTo(26, y); ctx.lineTo(w - 26, y); ctx.stroke();
        ctx.fillStyle = '#ffffff';
        for (let x = 26; x <= w - 26; x += 34) {
          ctx.beginPath(); ctx.arc(x, y, 6, 0, Math.PI * 2); ctx.fill();
          ctx.lineWidth = 3; ctx.stroke(); ctx.lineWidth = 9;
        }
      });
    });
    return new THREE.MeshStandardMaterial({
      map: tex, emissive: 0xffffff, emissiveMap: tex, emissiveIntensity: 0.45, roughness: 0.35, metalness: 0,
    });
  });
}

// Name boards of one tile's shelters: one canvas row per stop (name, stop number), owned by the
// tile (freed with it). Rows of 1024 x 80 px for a 4.2 x 0.34 m board.
const BST_ROW_W = 1024;
const BST_ROW_H = 80;
function hdStopNameMaterial(rows) {
  const c = document.createElement('canvas');
  c.width = BST_ROW_W;
  c.height = BST_ROW_H * rows.length;
  const ctx = c.getContext('2d');
  const font = (px) => `bold ${px}px 'Malgun Gothic','Apple SD Gothic Neo','Noto Sans KR',sans-serif`;
  rows.forEach((r, k) => {
    const y0 = k * BST_ROW_H;
    ctx.fillStyle = '#163a6b';
    ctx.fillRect(0, y0, BST_ROW_W, BST_ROW_H);
    ctx.fillStyle = '#ffffff';
    // bus pictogram on the left
    ctx.fillRect(22, y0 + 18, 50, 34);
    ctx.fillStyle = '#163a6b';
    ctx.fillRect(28, y0 + 23, 38, 13);
    ctx.fillStyle = '#ffffff';
    ctx.beginPath(); ctx.arc(32, y0 + 56, 6, 0, Math.PI * 2); ctx.arc(62, y0 + 56, 6, 0, Math.PI * 2); ctx.fill();
    const no = String(r[6] || '');
    let right = BST_ROW_W - 24;
    if (no) {
      ctx.font = font(30);
      ctx.textAlign = 'right';
      ctx.textBaseline = 'middle';
      ctx.fillStyle = '#c9daf0';
      ctx.fillText(no, right, y0 + BST_ROW_H / 2 + 2);
      right -= ctx.measureText(no).width + 28;
    }
    const name = String(r[5] || '');
    const left = 96;
    let px = 48;
    ctx.font = font(px);
    const wName = ctx.measureText(name).width;
    if (wName > right - left) {
      px = Math.max(22, Math.floor((px * (right - left)) / wName));
      ctx.font = font(px);
    }
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillStyle = '#ffffff';
    ctx.fillText(name, (left + right) / 2, y0 + BST_ROW_H / 2 + 2, right - left);
  });
  const tex = new THREE.CanvasTexture(c);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.anisotropy = 4;
  return new THREE.MeshStandardMaterial({
    map: tex, emissive: 0xffffff, emissiveMap: tex, emissiveIntensity: 0.3, roughness: 0.5, metalness: 0,
  });
}

// boxes with one colour each, merged (non-indexed) with a colour attribute
function mergeColoured(parts) {
  const list = parts.map(([geo, hex]) => {
    const g = geo.index ? geo.toNonIndexed() : geo;
    if (g !== geo) geo.dispose();
    const c = new THREE.Color(hex);
    const n = g.attributes.position.count;
    const col = new Float32Array(n * 3);
    for (let i = 0; i < n; i++) { col[i * 3] = c.r; col[i * 3 + 1] = c.g; col[i * 3 + 2] = c.b; }
    return [g, col];
  });
  const out = mergeGeometries(list.map(([g]) => g));
  const col = new Float32Array(out.attributes.position.count * 3);
  let off = 0;
  for (const [, c] of list) { col.set(c, off); off += c.length; }
  out.setAttribute('color', new THREE.BufferAttribute(col, 3));
  return out;
}

// Shelter in its own frame: open front toward +x (the road), 5 m along z, floor at y = 0.
const BST_NAME = { x: 1.047, y: 2.78, w: 4.2, h: 0.34 };
function hdShelterGeometry(part) {
  const box = (w, h, d, x, y, z) => new THREE.BoxGeometry(w, h, d).translate(x, y, z);
  if (part === 'body') {
    const STEEL = 0x56606b;
    const ROOF = 0x37414c;
    const SLAB = 0xb9b4aa;
    const BENCH = 0xc3cad1;
    const BOARD = 0x163a6b;
    const parts = [
      [box(1.8, 0.04, 5.2, 0, 0.02, 0), SLAB],
      [box(1.95, 0.1, 5.3, 0.06, 2.55, 0), ROOF],
      [box(0.08, 0.42, 4.5, 1.0, 2.78, 0), BOARD],
      [box(0.06, 0.06, 4.8, -0.78, 0.2, 0), STEEL],
      [box(0.06, 0.06, 4.8, -0.78, 2.36, 0), STEEL],
      [box(0.42, 0.05, 2.6, -0.5, 0.46, -0.7), BENCH],
      [box(0.36, 0.42, 0.05, -0.52, 0.25, -1.9), STEEL],
      [box(0.36, 0.42, 0.05, -0.52, 0.25, 0.5), STEEL],
      [box(1.12, 1.96, 0.12, -0.2, 1.3, 2.45), STEEL],
    ];
    for (const [x, z] of [[-0.78, -2.4], [-0.78, 0], [-0.78, 2.4], [0.62, -2.4], [0.62, 2.4]]) {
      parts.push([box(0.08, 2.5, 0.08, x, 1.27, z), STEEL]);
    }
    return mergeColoured(parts);
  }
  if (part === 'glass') {
    return mergeGeometries([
      new THREE.BoxGeometry(0.02, 2.1, 4.7).translate(-0.78, 1.28, 0).toNonIndexed(),
      new THREE.BoxGeometry(1.3, 2.1, 0.02).translate(-0.14, 1.28, -2.45).toNonIndexed(),
    ]);
  }
  // the lit route panel, both faces
  return mergeGeometries([
    new THREE.PlaneGeometry(1.0, 1.8).translate(-0.2, 1.3, 2.512).toNonIndexed(),
    new THREE.PlaneGeometry(1.0, 1.8).rotateY(Math.PI).translate(-0.2, 1.3, 2.388).toNonIndexed(),
  ]);
}

// The map's lists for the situation panel, in scene metres (x east, y north from the origin).
function hdSemantics(h, bx, by) {
  return {
    sig: (h.sig || []).map((r) => ({ x: bx + r[0], y: by + r[1], h: r[2], ang: r[3], ped: r[4] === 1 })),
    sign: (h.sign || []).map((r) => ({ x: bx + r[0], y: by + r[1], h: r[2], ang: r[3], code: r[5] | 0, speed: r[6] | 0 })),
    stop: (h.stop || []).map((r) => ({ x: bx + r[0], y: by + r[1], ax: bx + r[2], ay: by + r[3], bx: bx + r[4], by: by + r[5] })),
    xw: (h.xw || []).map((r) => ({
      x: bx + r[0], y: by + r[1],
      pts: [[bx + r[2], by + r[3]], [bx + r[4], by + r[5]], [bx + r[6], by + r[7]], [bx + r[8], by + r[9]]],
    })),
    // official bus stops: facing yaw (toward the road), shelter or sign, name and stop number
    bus: (h.bst || []).map((r) => ({ x: bx + r[0], y: by + r[1], yaw: r[2], shelter: r[3] === 1, name: r[5], no: r[6] })),
  };
}

const HD_GEO = {};
function hdGeometry(name) {
  if (HD_GEO[name]) return HD_GEO[name];
  let g;
  switch (name) {
    case 'pole': g = new THREE.CylinderGeometry(0.09, 0.12, 1, 10).translate(0, 0.5, 0); break;
    case 'arm': g = new THREE.CylinderGeometry(0.07, 0.08, 1, 8).rotateZ(Math.PI / 2).translate(0.5, 0, 0); break;
    case 'vehHousing': g = new THREE.BoxGeometry(0.34, 0.44, 1.3); break;
    case 'vehLens': {
      const parts = [-0.4, 0, 0.4].map((z) => new THREE.CircleGeometry(0.13, 18).toNonIndexed().rotateY(Math.PI / 2).translate(0.172, 0, z));
      g = mergeGeometries(parts);
      break;
    }
    case 'pedHousing': g = new THREE.BoxGeometry(0.26, 0.74, 0.38); break;
    case 'pedLens': {
      const parts = [0.17, -0.17].map((y) => new THREE.PlaneGeometry(0.26, 0.26).toNonIndexed().rotateY(Math.PI / 2).translate(0.132, y, 0));
      g = mergeGeometries(parts);
      break;
    }
    case 'signFace': g = new THREE.PlaneGeometry(0.75, 0.75).rotateY(Math.PI / 2).translate(0.012, 0, 0); break;
    case 'signBack': g = new THREE.PlaneGeometry(0.75, 0.75).rotateY(-Math.PI / 2); break;
    // the stop plate, a face on each side (each reads the right way round)
    case 'busPlate': g = mergeGeometries([
      new THREE.PlaneGeometry(0.6, 0.75).rotateY(Math.PI / 2).translate(0.012, 0, 0).toNonIndexed(),
      new THREE.PlaneGeometry(0.6, 0.75).rotateY(-Math.PI / 2).translate(-0.012, 0, 0).toNonIndexed(),
    ]); break;
    case 'bstBody': g = hdShelterGeometry('body'); break;
    case 'bstGlass': g = hdShelterGeometry('glass'); break;
    case 'bstPanel': g = hdShelterGeometry('panel'); break;
    default: g = new THREE.BoxGeometry(1, 1, 1);
  }
  HD_GEO[name] = g;
  return g;
}

function hdParseTile(buf) {
  const dv = new DataView(buf);
  if (dv.getUint32(0, true) !== 0x31544448) throw new Error('hd tile: bad header'); // 'HDT1'
  const hlen = dv.getUint32(4, true);
  const header = JSON.parse(new TextDecoder().decode(new Uint8Array(buf, 8, hlen)));
  return { header, base: 8 + hlen };
}

// texture repeats per metre of the flat layers that get world-aligned uv
const HD_UV_SCALE = { asphalt: 1 / 4, sidewalk: 1 / 2.4, grass: 1 / 6, forest: 1 / 8, farm: 1 / 10 };

// Building footprints of a tile, from its roof triangles (tile-local x, z; roof height), in a
// 10 m grid: tells whether a point stands inside a building (open garages, pit boxes, carports
// and footprints that are a little off: an object seen there must not vanish inside the block).
const ROOF_CELL = 10;
function roofIndex(pos, idx) {
  const n = idx.length / 3;
  if (!n) return null;
  const tris = new Float32Array(n * 7);
  const cells = new Map();
  for (let k = 0; k < n; k++) {
    const a = idx[k * 3] * 3;
    const b = idx[k * 3 + 1] * 3;
    const c = idx[k * 3 + 2] * 3;
    const o = k * 7;
    tris[o] = pos[a]; tris[o + 1] = pos[a + 2];
    tris[o + 2] = pos[b]; tris[o + 3] = pos[b + 2];
    tris[o + 4] = pos[c]; tris[o + 5] = pos[c + 2];
    tris[o + 6] = pos[a + 1];
    const x0 = Math.floor(Math.min(pos[a], pos[b], pos[c]) / ROOF_CELL);
    const x1 = Math.floor(Math.max(pos[a], pos[b], pos[c]) / ROOF_CELL);
    const z0 = Math.floor(Math.min(pos[a + 2], pos[b + 2], pos[c + 2]) / ROOF_CELL);
    const z1 = Math.floor(Math.max(pos[a + 2], pos[b + 2], pos[c + 2]) / ROOF_CELL);
    for (let i = x0; i <= x1; i++) {
      for (let j = z0; j <= z1; j++) {
        const key = `${i}_${j}`;
        let list = cells.get(key);
        if (!list) cells.set(key, (list = []));
        list.push(k);
      }
    }
  }
  return { tris, cells };
}

// Objects standing inside a building's footprint are drawn through it: see-through copies of
// their materials without depth test, after the map. Copies are kept per original material.
const seeThroughMaterials = new WeakMap();
function seeThroughOf(m) {
  if (!m) return m;
  let g = seeThroughMaterials.get(m);
  if (!g) {
    g = m.clone();
    g.transparent = true;
    g.opacity = (m.transparent ? m.opacity : 1) * 0.55;
    g.depthTest = false;
    g.depthWrite = false;
    seeThroughMaterials.set(m, g);
  }
  return g;
}

// Idempotent: meshes added to the group later (a model that arrived) are switched on the next call.
function setSeeThrough(group, on) {
  group.traverse((o) => {
    if (!o.isMesh && !o.isLine) return;
    if (on) {
      if (o.userData.solidMat !== undefined) return;
      o.userData.solidMat = o.material;
      o.userData.solidOrder = o.renderOrder;
      o.material = Array.isArray(o.material) ? o.material.map(seeThroughOf) : seeThroughOf(o.material);
      o.renderOrder = 8;
    } else if (o.userData.solidMat !== undefined) {
      o.material = o.userData.solidMat;
      o.renderOrder = o.userData.solidOrder;
      delete o.userData.solidMat;
      delete o.userData.solidOrder;
    }
  });
  group.userData.seeThrough = on;
}

// height of the roof above the tile-local point (x, z), 0 outside every building
function roofAt(r, x, z) {
  const list = r.cells.get(`${Math.floor(x / ROOF_CELL)}_${Math.floor(z / ROOF_CELL)}`);
  if (!list) return 0;
  const t = r.tris;
  let top = 0;
  for (const k of list) {
    const o = k * 7;
    const ax = t[o], az = t[o + 1], bx = t[o + 2], bz = t[o + 3], cx = t[o + 4], cz = t[o + 5];
    const d1 = (x - bx) * (az - bz) - (ax - bx) * (z - bz);
    const d2 = (x - cx) * (bz - cz) - (bx - cx) * (z - cz);
    const d3 = (x - ax) * (cz - az) - (cx - ax) * (z - az);
    const neg = d1 < 0 || d2 < 0 || d3 < 0;
    const pos = d1 > 0 || d2 > 0 || d3 > 0;
    if (!(neg && pos) && t[o + 6] > top) top = t[o + 6];
  }
  return top;
}

// Builds the meshes of one tile; returns a Group placed in tile-local coordinates.
function hdBuildTile(buf) {
  const { header, base } = hdParseTile(buf);
  const g = new THREE.Group();
  let hasRoad = false;
  let roofs = null;
  for (const L of header.layers) {
    const pos = new Float32Array(buf, base + L.p[0], L.p[1] / 4);
    const n = L.i[1] / L.i[2];
    const idx = L.i[2] === 2 ? new Uint16Array(buf, base + L.i[0], n) : new Uint32Array(buf, base + L.i[0], n);
    const geo = new THREE.BufferGeometry();
    geo.setAttribute('position', new THREE.BufferAttribute(pos, 3));
    geo.setIndex(new THREE.BufferAttribute(idx, 1));
    const vertical = L.m === 'wall' || L.m === 'curb';
    if (L.uv) {
      geo.setAttribute('uv', new THREE.BufferAttribute(new Float32Array(buf, base + L.uv[0], L.uv[1] / 4), 2));
    } else if (HD_UV_SCALE[L.m]) {
      // world-aligned texture: one repeat per 4 m (asphalt) / 2.4 m (pavers) / more on open ground
      const s = HD_UV_SCALE[L.m];
      const uv = new Float32Array((pos.length / 3) * 2);
      for (let i = 0, k = 0; i < pos.length; i += 3, k += 2) {
        uv[k] = pos[i] * s;
        uv[k + 1] = pos[i + 2] * s;
      }
      geo.setAttribute('uv', new THREE.BufferAttribute(uv, 2));
    }
    if (vertical) {
      geo.computeVertexNormals();
    } else {
      const nrm = new Float32Array(pos.length);
      for (let i = 1; i < nrm.length; i += 3) nrm[i] = 1;
      geo.setAttribute('normal', new THREE.BufferAttribute(nrm, 3));
    }
    geo.computeBoundingSphere();
    const mesh = new THREE.Mesh(geo, hdMaterial(L.m));
    mesh.receiveShadow = L.m !== 'roof';
    mesh.castShadow = L.m === 'wall' || L.m === 'roof';
    if (L.m.startsWith('paint')) mesh.renderOrder = 1;
    if (L.m === 'asphalt') hasRoad = true;
    if (L.m === 'roof') roofs = roofIndex(pos, idx);
    g.add(mesh);
  }

  // instances: rows are [x east, y north, ...] from the tile corner
  const m4 = new THREE.Matrix4();
  const q4 = new THREE.Quaternion();
  const up = new THREE.Vector3(0, 1, 0);
  const v3 = new THREE.Vector3();
  const s3 = new THREE.Vector3();
  const instanced = (geoName, mat, rows, place) => {
    if (!rows.length) return;
    const im = new THREE.InstancedMesh(hdGeometry(geoName), mat, rows.length);
    rows.forEach((r, i) => {
      place(r, v3, q4, s3);
      m4.compose(v3, q4, s3);
      im.setMatrixAt(i, m4);
    });
    im.instanceMatrix.needsUpdate = true;
    im.computeBoundingSphere();
    im.castShadow = true;
    g.add(im);
    return im;
  };
  const poles = header.pole || [];
  const vertPoles = poles.filter((r) => r[5] !== 1);
  const arms = poles.filter((r) => r[5] === 1);
  instanced('pole', hdMaterial('pole'), vertPoles, (r, p, q, s) => {
    p.set(r[0], 0, -r[1]); q.identity(); s.set(1, Math.max(0.5, r[2]), 1);
  });
  instanced('arm', hdMaterial('pole'), arms, (r, p, q, s) => {
    p.set(r[0], r[2], -r[1]); q.setFromAxisAngle(up, r[3]); s.set(r[4], 1, 1);
  });
  const sig = header.sig || [];
  const veh = sig.filter((r) => r[4] === 0);
  const ped = sig.filter((r) => r[4] === 1);
  const headPlace = (r, p, q, s) => { p.set(r[0], r[2], -r[1]); q.setFromAxisAngle(up, r[3]); s.set(1, 1, 1); };
  instanced('vehHousing', hdMaterial('housing'), veh, headPlace);
  instanced('vehLens', hdMaterial('lens'), veh, headPlace);
  instanced('pedHousing', hdMaterial('housing'), ped, headPlace);
  instanced('pedLens', hdMaterial('lens'), ped, headPlace);
  // signs grouped by face: the sign number where the survey gives it, else the class
  const byFace = new Map();
  for (const r of header.sign || []) {
    const key = signFaceKey(r);
    if (!byFace.has(key)) byFace.set(key, []);
    byFace.get(key).push(r);
  }
  const signPlace = (r, p, q, s) => { p.set(r[0], r[2], -r[1]); q.setFromAxisAngle(up, r[3]); s.setScalar(SIGN_SCALE); };
  for (const [key, rows] of byFace) {
    instanced('signFace', hdSignFaceMaterial(key), rows, signPlace);
    instanced('signBack', hdSignBackShape(signShape(key)), rows, signPlace);
  }
  // official bus stops: [x, y, yaw toward the road, 1 shelter / 0 sign, ground height, name, number]
  const bst = header.bst || [];
  const shelters = bst.filter((r) => r[3] === 1);
  const signsOnly = bst.filter((r) => r[3] !== 1);
  const shelterPlace = (r, p, q, s) => { p.set(r[0], r[4] || 0, -r[1]); q.setFromAxisAngle(up, r[2]); s.set(1, 1, 1); };
  instanced('bstBody', hdShelterBodyMaterial(), shelters, shelterPlace);
  const glass = instanced('bstGlass', hdShelterGlassMaterial(), shelters, shelterPlace);
  if (glass) { glass.castShadow = false; glass.renderOrder = 2; }
  instanced('bstPanel', hdShelterPanelMaterial(), shelters, shelterPlace);
  instanced('pole', hdMaterial('pole'), signsOnly, (r, p, q, s) => { p.set(r[0], r[4] || 0, -r[1]); q.identity(); s.set(1, 2.9, 1); });
  // the plate across the curb line, seen by traffic from both ways
  instanced('busPlate', hdBusPlateMaterial(), signsOnly, (r, p, q, s) => {
    p.set(r[0], (r[4] || 0) + 2.45, -r[1]); q.setFromAxisAngle(up, r[2] + Math.PI / 2); s.set(1, 1, 1);
  });
  if (shelters.length) {
    // one mesh for the tile's name boards, its texture a row per stop
    const parts = shelters.map((r, k) => {
      const b = new THREE.PlaneGeometry(BST_NAME.w, BST_NAME.h).rotateY(Math.PI / 2).translate(BST_NAME.x, BST_NAME.y, 0).toNonIndexed();
      const uv = b.attributes.uv;
      const v0 = 1 - (k + 1) / shelters.length;
      const v1 = 1 - k / shelters.length;
      for (let i = 0; i < uv.count; i++) uv.setY(i, v0 + uv.getY(i) * (v1 - v0));
      shelterPlace(r, v3, q4, s3);
      b.applyMatrix4(m4.compose(v3, q4, s3));
      return b;
    });
    const names = new THREE.Mesh(mergeGeometries(parts), hdStopNameMaterial(shelters));
    names.userData.own = true; // texture and material belong to this tile
    names.castShadow = false;
    g.add(names);
  }
  return { group: g, hasRoad, roofs, origin: header.o, header };
}

// One small hidden mesh per map material (plain and instanced), so that their shaders are
// compiled with the rest before the first frame instead of when the first tile appears.
function hdWarmupGroup() {
  const g = new THREE.Group();
  const plane = new THREE.PlaneGeometry(0.1, 0.1);
  for (const name of ['asphalt', 'sidewalk', 'curb', 'paintW', 'paintY', 'paintB', 'wall', 'roof', 'grass', 'forest', 'farm', 'water']) {
    const m = new THREE.Mesh(plane, hdMaterial(name));
    m.receiveShadow = true;
    m.castShadow = name === 'wall' || name === 'roof';
    g.add(m);
  }
  const silhouette = new THREE.Mesh(plane, standard('proxy', { color: 0xa9b4bf, roughness: 0.75, metalness: 0 }));
  silhouette.castShadow = true;
  g.add(silhouette);
  const mats = ['pole', 'housing', 'lens'].map(hdMaterial)
    .concat([1, 2, 3, 4].map(hdSignMaterial), ['tri', 'tridown', 'circle', 'square', 'rect'].map(hdSignBackShape),
      ['224_50', '224_60', '322', '311', '219'].map(hdSignFaceMaterial), [hdBusPlateMaterial()],
      [hdShelterBodyMaterial(), hdShelterGlassMaterial(), hdShelterPanelMaterial()]);
  for (const mat of mats) {
    const im = new THREE.InstancedMesh(plane, mat, 1);
    im.castShadow = true;
    g.add(im);
  }
  // a name board's kind of material (map + emissive map) on a plain mesh, like the tiles' own
  g.add(new THREE.Mesh(plane, cachedMaterial('hd:bstNameWarm', () => hdStopNameMaterial([[0, 0, 0, 1, 0, '', '']]))));
  g.position.y = -1000;
  g.traverse((o) => { o.frustumCulled = false; });
  return g;
}

class HdMap {
  constructor(scene) {
    this.scene = scene;
    this.root = new THREE.Group();
    scene.add(this.root);
    this.tiles = new Map(); // key -> { state, group, hasRoad }
    this.origin = null;
    this.index = null;
    this.ready = []; // decoded buffers waiting to be turned into meshes, one per frame
    this.semVer = 0; // bumped when a tile with semantic lists comes or goes
    this.semCache = null;
    this.inflight = 0;
    this.lastCheck = 0;
    this.covered = false;
    this.disposed = false;
    this.wanted = 0; // tiles in reach that exist (for the loading indicator)
    this.loaded = 0; // of those, ready or given up
    this.srcVer = 0; // bumped when a built tile comes or goes (credit line)
    this.creditCache = null;
    this.askIndex();
  }

  // Credit line for the sources of the built tiles: the NGII HD map (index.attribution, survey
  // years after the first part) and the OpenStreetMap base layer (index.attributions[tile.s]);
  // repeated parts are shown once.
  attribution() {
    if (this.creditCache && this.creditCache.ver === this.srcVer) return this.creditCache.text;
    const ix = this.index;
    const parts = [];
    const add = (text) => {
      for (const p of String(text || '').split(' · ')) if (p && !parts.includes(p)) parts.push(p);
    };
    if (ix) {
      const srcs = new Set();
      for (const t of this.tiles.values()) if (t.group) srcs.add(t.src || '');
      const hdTiles = [...srcs].some((s) => s === '' || s.startsWith('hd'));
      if (hdTiles && ix.attribution) {
        const ngii = String(ix.attribution).split(' · ');
        if (ix.survey && ngii.length) ngii[0] = `${ngii[0]} (${ix.survey})`;
        add(ngii.join(' · '));
      }
      for (const s of [...srcs].sort()) if (s) add((ix.attributions || {})[s]);
    }
    const text = parts.join(' · ');
    this.creditCache = { ver: this.srcVer, text };
    return text;
  }

  askIndex() {
    this.askingIndex = true;
    hdIndex().then((ix) => {
      this.askingIndex = false;
      if (ix && !this.disposed) this.index = ix;
    });
  }

  // origin = { e, n } in UTM 52N, or null; a different origin drops everything
  setOrigin(o) {
    const same = o && this.origin && Math.abs(o.e - this.origin.e) < 1e-3 && Math.abs(o.n - this.origin.n) < 1e-3;
    if (same || (!o && !this.origin)) return;
    this.clear();
    this.origin = o ? { e: o.e, n: o.n } : null;
  }

  clear() {
    for (const t of this.tiles.values()) this.freeTile(t);
    this.tiles.clear();
    this.ready.length = 0;
    this.covered = false;
  }

  freeTile(t) {
    if (t.sem) {
      t.sem = null;
      this.semVer++;
    }
    if (!t.group) return;
    this.srcVer++;
    this.root.remove(t.group);
    t.group.traverse((o) => {
      // shared materials and instance geometries stay cached; tile geometries are freed
      if (o.isMesh && !o.isInstancedMesh && o.geometry) o.geometry.dispose();
      if (o.isInstancedMesh) o.dispose();
      if (o.userData.own && o.material) {
        if (o.material.map) o.material.map.dispose();
        o.material.dispose();
      }
    });
    t.group = null;
  }

  // Signals, signs, stop lines, crosswalks and bus stops of the loaded tiles.
  semantics() {
    if (this.semCache && this.semCache.ver === this.semVer) return this.semCache;
    const out = { ver: this.semVer, sig: [], sign: [], stop: [], xw: [], bus: [] };
    for (const t of this.tiles.values()) {
      if (!t.sem) continue;
      for (const k of ['sig', 'sign', 'stop', 'xw', 'bus']) out[k].push(...t.sem[k]);
    }
    this.semCache = out;
    return out;
  }

  get hasTiles() {
    for (const t of this.tiles.values()) if (t.group) return true;
    return false;
  }

  // Roof height of the building at the scene point (x, z), 0 where there is none (or no map).
  buildingTopAt(x, z) {
    const ix = this.index;
    if (!ix || !this.origin || !finite(x) || !finite(z)) return 0;
    const i = Math.floor((this.origin.e + x - ix.origin[0]) / ix.tile);
    const j = Math.floor((this.origin.n - z - ix.origin[1]) / ix.tile);
    const t = this.tiles.get(`${i}_${j}`);
    if (!t || !t.group || !t.roofs) return 0;
    return roofAt(t.roofs, x - t.offX, z - t.offZ);
  }

  // focus in scene coordinates
  update(focus, now) {
    if (!this.disposed && !this.index && !this.askingIndex && now - hdIndexFailedAt > 5000) this.askIndex();
    if (this.disposed || !this.index || !this.origin) {
      this.covered = false;
      return;
    }
    // build at most one waiting tile per frame
    const job = this.ready.shift();
    if (job) {
      const t = this.tiles.get(job.key);
      if (t && t.state === 'loading' && t.gen === job.gen) {
        try {
          const built = hdBuildTile(job.buf);
          built.group.position.set(built.origin[0] - this.origin.e, 0, -(built.origin[1] - this.origin.n));
          this.root.add(built.group);
          Object.assign(t, {
            state: 'ready', group: built.group, hasRoad: built.hasRoad,
            roofs: built.roofs, offX: built.group.position.x, offZ: built.group.position.z,
          });
          t.sem = hdSemantics(built.header, built.origin[0] - this.origin.e, built.origin[1] - this.origin.n);
          this.semVer++;
          this.srcVer++;
        } catch (e) {
          t.state = 'failed';
          t.failedAt = performance.now();
        }
      }
    }
    if (now - this.lastCheck < 400) return;
    this.lastCheck = now;
    const ix = this.index;
    const e = this.origin.e + focus.x;
    const n = this.origin.n - focus.z;
    const fi = Math.floor((e - ix.origin[0]) / ix.tile);
    const fj = Math.floor((n - ix.origin[1]) / ix.tile);
    const reach = Math.ceil(HD_RADIUS / ix.tile) + 1;
    const want = [];
    for (let i = fi - reach; i <= fi + reach; i++) {
      for (let j = fj - reach; j <= fj + reach; j++) {
        const key = `${i}_${j}`;
        const meta = ix.tiles[key];
        if (!meta) continue;
        const cx = ix.origin[0] + (i + 0.5) * ix.tile;
        const cy = ix.origin[1] + (j + 0.5) * ix.tile;
        const d = Math.hypot(cx - e, cy - n) - ix.tile * 0.7071;
        if (d <= HD_RADIUS) want.push([d, key, meta]);
      }
    }
    want.sort((a, b) => a[0] - b[0]);
    // a tile whose download failed is asked for again after 5 s
    for (const [, key] of want) {
      const old = this.tiles.get(key);
      if (old && old.state === 'failed' && now - (old.failedAt || 0) > 5000) this.tiles.delete(key);
    }
    this.wanted = want.length;
    this.loaded = want.filter(([, key]) => {
      const t = this.tiles.get(key);
      return t && (t.state === 'ready' || t.state === 'failed');
    }).length;
    for (const [, key, meta] of want) {
      if (this.inflight >= 3) break;
      if (this.tiles.has(key)) continue;
      const t = { state: 'loading', group: null, hasRoad: false, gen: (this.gen = (this.gen || 0) + 1), src: meta.s || '' };
      this.tiles.set(key, t);
      this.inflight++;
      const gen = t.gen;
      fetchHdTile(meta.f)
        .then((buf) => { if (!this.disposed) this.ready.push({ key, buf, gen }); })
        .catch(() => { t.state = 'failed'; t.failedAt = performance.now(); })
        .finally(() => { this.inflight--; });
    }
    // free far tiles
    for (const [key, t] of this.tiles) {
      const [i, j] = key.split('_').map(Number);
      const cx = ix.origin[0] + (i + 0.5) * ix.tile;
      const cy = ix.origin[1] + (j + 0.5) * ix.tile;
      if (Math.hypot(cx - e, cy - n) > HD_DROP) {
        this.freeTile(t);
        this.tiles.delete(key);
      }
    }
    const here = this.tiles.get(`${fi}_${fj}`);
    this.covered = !!(here && here.state === 'ready' && here.hasRoad);
  }

  dispose() {
    this.disposed = true;
    this.clear();
    this.scene.remove(this.root);
  }
}

// ── styles (scoped by the ivis3d- prefix) ───────────────────────────────────
const STYLE_ID = 'ivis3d-style';
function injectStyle() {
  if (document.getElementById(STYLE_ID)) return;
  const css = `
.ivis3d-root{position:relative;width:100%;height:100%;overflow:hidden;background:#e8edf2;
  font-family:'Malgun Gothic','Apple SD Gothic Neo','Noto Sans KR',sans-serif;user-select:none;touch-action:none}
.ivis3d-root canvas{display:block;width:100%;height:100%;outline:none}
.ivis3d-hud{position:absolute;left:14px;top:12px;padding:6px 10px 8px;border-radius:10px;background:rgba(255,255,255,.82);color:#1f2933;pointer-events:none}
.ivis3d-title{font-size:13px;font-weight:600;color:#52606d;letter-spacing:.02em}
.ivis3d-big{display:flex;align-items:baseline;gap:6px;margin-top:2px}
.ivis3d-big .num{font-size:46px;font-weight:300;line-height:1;font-variant-numeric:tabular-nums}
.ivis3d-big .unit{font-size:13px;color:#52606d;font-weight:600}
.ivis3d-lines{margin-top:6px;font-size:12px;color:#52606d;line-height:1.6;font-variant-numeric:tabular-nums}
.ivis3d-status{position:absolute;right:18px;top:18px;padding:5px 12px;border-radius:999px;font-size:12px;
  font-weight:600;background:#fff;border:1px solid #d0d7e2;color:#52606d;pointer-events:none;
  box-shadow:0 2px 6px rgba(0,0,0,.06)}
.ivis3d-status.live{color:#1b7f3b;border-color:#bfe3c9;background:#f1fbf4}
.ivis3d-status.live::before{content:'';display:inline-block;width:7px;height:7px;border-radius:50%;
  background:#22a454;margin-right:7px;vertical-align:1px;animation:ivis3d-pulse 1.6s infinite}
@keyframes ivis3d-pulse{0%,100%{opacity:1}50%{opacity:.35}}
.ivis3d-cams{position:absolute;left:18px;bottom:16px;display:flex;gap:6px;padding:4px;border-radius:999px;
  background:rgba(255,255,255,.92);border:1px solid #d0d7e2;box-shadow:0 2px 8px rgba(0,0,0,.08)}
.ivis3d-cams button{border:0;background:transparent;color:#52606d;font:inherit;font-size:12px;padding:6px 13px;
  border-radius:999px;cursor:pointer}
.ivis3d-cams button:hover{background:#eef2f6}
.ivis3d-cams button:focus-visible{outline:2px solid #005cb2;outline-offset:1px}
.ivis3d-cams button.active{background:#005cb2;color:#fff;font-weight:600}
.ivis3d-compass{position:absolute;right:18px;bottom:16px;width:44px;height:44px;border-radius:50%;
  background:rgba(255,255,255,.92);border:1px solid #d0d7e2;pointer-events:none;box-shadow:0 2px 8px rgba(0,0,0,.08)}
.ivis3d-compass svg{width:100%;height:100%}
.ivis3d-label{position:absolute;left:0;top:0;transform:translate(-50%,-100%);white-space:nowrap;pointer-events:none;
  font-size:11px;font-weight:600;color:#1f2933;background:rgba(255,255,255,.94);border-radius:6px;padding:2px 7px 2px 6px;
  border-left:3px solid #757575;box-shadow:0 1px 4px rgba(0,0,0,.12);font-variant-numeric:tabular-nums}
.ivis3d-label.sel{outline:2px solid #005cb2}
.ivis3d-dot{position:absolute;left:0;top:0;width:11px;height:11px;box-sizing:border-box;border-radius:50%;
  border:2px solid #fff;box-shadow:0 1px 3px rgba(0,0,0,.45);pointer-events:none}
.ivis3d-edge{position:absolute;left:0;top:0;display:flex;align-items:center;gap:4px;white-space:nowrap;pointer-events:none;
  font-size:11px;font-weight:600;color:#1f2933;background:rgba(255,255,255,.94);border-radius:999px;padding:3px 8px 3px 5px;
  box-shadow:0 1px 4px rgba(0,0,0,.2);font-variant-numeric:tabular-nums}
.ivis3d-edge svg{width:14px;height:14px;display:block}
.ivis3d-root.compact .ivis3d-dot{width:8px;height:8px;border-width:1.5px}
.ivis3d-ringlabel{position:absolute;left:0;top:0;transform:translate(-50%,-50%);font-size:10px;color:#52606d;
  pointer-events:none;font-variant-numeric:tabular-nums}
.ivis3d-devlabel{position:absolute;left:0;top:0;transform:translate(-50%,-120%);font-size:11px;font-weight:700;color:#fff;
  background:#156082;border-radius:6px;padding:3px 8px;pointer-events:none;white-space:nowrap}
.ivis3d-message{position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);padding:10px 16px;border-radius:10px;
  background:rgba(255,255,255,.95);border:1px solid #d0d7e2;color:#52606d;font-size:13px;pointer-events:none;display:none}
.ivis3d-progress{position:absolute;left:50%;top:18px;transform:translateX(-50%);padding:5px 12px;border-radius:999px;
  font-size:12px;color:#52606d;background:rgba(255,255,255,.92);border:1px solid #d0d7e2;pointer-events:none;
  white-space:nowrap;font-variant-numeric:tabular-nums;box-shadow:0 2px 6px rgba(0,0,0,.06)}
.ivis3d-attrib{position:absolute;right:72px;bottom:18px;max-width:46%;font-size:10px;line-height:1.35;color:#52606d;
  background:rgba(255,255,255,.78);border-radius:4px;padding:2px 6px;pointer-events:none;text-align:right}
.ivis3d-root.compact .ivis3d-hud{left:10px;top:7px}
.ivis3d-root.compact .ivis3d-title{font-size:11px}
.ivis3d-root.compact .ivis3d-big .num{font-size:24px}
.ivis3d-root.compact .ivis3d-big .unit{font-size:11px}
.ivis3d-root.compact .ivis3d-lines,.ivis3d-root.compact .ivis3d-compass,.ivis3d-root.compact .ivis3d-ringlabel,
.ivis3d-root.compact .ivis3d-cams{display:none!important}
.ivis3d-siglabel{position:absolute;left:0;top:0;white-space:nowrap;pointer-events:none;padding:2px 7px;border-radius:6px;
  background:#fff8e1;border:1px solid #ffc400;color:#5d4300;font-size:11px;font-weight:600}
.ivis3d-root.compact .ivis3d-siglabel{display:none!important}
.ivis3d-root.compact .ivis3d-status{right:8px;top:7px;font-size:10px;padding:2px 8px}
.ivis3d-root.compact .ivis3d-label{font-size:9.5px;padding:1px 5px 1px 4px}
.ivis3d-root.compact .ivis3d-devlabel{font-size:10px;padding:2px 6px}
.ivis3d-root.compact .ivis3d-attrib{right:6px;bottom:4px;font-size:8px;max-width:80%;padding:1px 4px}
.ivis3d-root.compact .ivis3d-progress{top:auto;bottom:22px;font-size:10px;padding:3px 9px}
.ivis3d-root.compact .ivis3d-message{font-size:11px;padding:6px 10px}
@media (prefers-reduced-motion: reduce){.ivis3d-status.live::before{animation:none}}
`;
  const el = document.createElement('style');
  el.id = STYLE_ID;
  el.textContent = css;
  document.head.appendChild(el);
}

function div(cls, parent) {
  const d = document.createElement('div');
  d.className = cls;
  parent.appendChild(d);
  return d;
}

// ── one view ────────────────────────────────────────────────────────────────
class View {
  constructor(el, opts) {
    injectStyle();
    this.el = el;
    this.root = div('ivis3d-root', el);
    // compact: the small preview window on the map (smaller HUD, fewer labels, no compass)
    if (opts && opts.compact) this.root.classList.add('compact');
    this.active = true;
    this.opts = opts || {};
    this.session = null;
    this.kind = 'vehicle';
    this.tracks = new Map();
    this.egoTrack = null;
    this.rsuPos = null;
    this.lastFrameAt = 0;
    this.lastTs = null; // packet time of the last frame drawn (see applyFrame)
    this.frame = null;
    this.mode = 'chase';
    this.orbit = { radius: 60, phi: 0.95, theta: 0, pan: new THREE.Vector3() };
    this.camPos = new THREE.Vector3(0, 30, 40);
    this.camLook = new THREE.Vector3();
    this.camUp = new THREE.Vector3(0, 1, 0);
    this.prevNow = performance.now();
    this.lastDrawAt = 0;
    this.interactUntil = 0;
    // False while a Flutter popup (notifications, menu, dialog) lies over the view: the browser
    // still hands the wheel and clicks to this canvas, so they are ignored (see setPointer).
    this.pointerOk = true;
    this.disposed = false;

    try {
      this.renderer = new THREE.WebGLRenderer({ antialias: true, alpha: false });
    } catch (e) {
      const m = div('ivis3d-message', this.root);
      m.style.display = 'block';
      m.textContent = this.opts.noWebgl || 'WebGL is not available in this browser.';
      this.renderer = null;
      return;
    }
    // checking shader errors reads the compile logs at first use, which waits for the driver on
    // the main thread; three.js advises turning it off outside development
    this.renderer.debug.checkShaderErrors = false;
    this.renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, MAX_PIXEL_RATIO));
    this.reduced = false; // quality stepped down for a slow PC (once per view)
    this.frameMs = FRAME_GAP_MS + 2; // smoothed interval between drawn frames
    this.slowSince = 0;
    this.renderer.shadowMap.enabled = true;
    this.renderer.shadowMap.type = THREE.PCFSoftShadowMap;
    this.root.appendChild(this.renderer.domElement);

    this.scene = new THREE.Scene();
    this.scene.background = new THREE.Color(COLORS.background);
    this.scene.fog = new THREE.Fog(COLORS.background, 75, 230);
    this.envMap = buildEnvironment(this.renderer);
    this.scene.environment = this.envMap;
    // nothing past the end of the haze can be seen (it has the background colour there), so the
    // far plane follows the fog and whole map tiles out there are culled instead of drawn
    this.camera = new THREE.PerspectiveCamera(48, 1, 0.5, this.scene.fog.far + 10);

    this.scene.add(new THREE.HemisphereLight(0xffffff, 0x9aa4af, 0.55));
    this.sun = new THREE.DirectionalLight(0xffffff, 1.5);
    this.sun.castShadow = true;
    this.sun.shadow.mapSize.set(2048, 2048);
    const sc = this.sun.shadow.camera;
    sc.left = -60; sc.right = 60; sc.top = 60; sc.bottom = -60; sc.near = 1; sc.far = 160;
    this.sun.shadow.bias = -0.0004;
    this.sun.shadow.normalBias = 0.03;
    this.scene.add(this.sun, this.sun.target);

    const ground = new THREE.Mesh(new THREE.PlaneGeometry(4000, 4000),
      new THREE.MeshStandardMaterial({ color: COLORS.ground, roughness: 1, metalness: 0, envMapIntensity: 0.6 }));
    ground.rotation.x = -Math.PI / 2;
    ground.receiveShadow = true;
    // 6 cm below the map: the asphalt of the tiles lies only 2 cm above 0, and with a coarse
    // depth buffer (seen with SwiftShader) the plane hid the road in the chase and orbit views
    ground.position.y = -0.06;
    this.scene.add(ground);
    this.ground = ground;

    // highlights of the situation: the stop line ahead (red strip) and the signal head that
    // faces the vehicle (yellow frame); placed by updateSituation
    this.stopMark = new THREE.Mesh(new THREE.PlaneGeometry(1, 1).rotateX(-Math.PI / 2),
      new THREE.MeshBasicMaterial({ color: 0xff3b30, transparent: true, opacity: 0.6, depthWrite: false,
        polygonOffset: true, polygonOffsetFactor: -4, polygonOffsetUnits: -8 }));
    this.stopMark.renderOrder = 4;
    this.stopMark.visible = false;
    this.sigMark = new THREE.LineSegments(new THREE.EdgesGeometry(new THREE.BoxGeometry(0.75, 0.8, 1.7)),
      new THREE.LineBasicMaterial({ color: 0xffc400, toneMapped: false }));
    this.sigMark.visible = false;
    this.rings = buildRings();
    this.scene.add(this.rings);
    this.scene.add(this.stopMark, this.sigMark);
    this.hd = new HdMap(this.scene);

    // own vehicle: IONIQ 5
    this.ego = new THREE.Group();
    this.egoBody = new THREE.Group(); // filled by usePhotoModels (photo, or procedural on failure)
    this.ego.add(this.egoBody);
    this.ego.add(blobShadow(4.6, 1.9));
    this.ribbon = buildRibbon();
    this.ego.add(this.ribbon);
    const egoDisc = new THREE.Mesh(new THREE.CircleGeometry(3.6, 48), flatMaterial('ego:disc', COLORS.ego, 0.12));
    egoDisc.rotation.x = -Math.PI / 2;
    egoDisc.position.y = 0.03;
    this.ego.add(egoDisc);
    this.ego.visible = false;
    this.scene.add(this.ego);

    this.rsu = new THREE.Group();
    this.rsuBody = instantiate(model('rsu', buildRsuModel), {});
    this.rsu.add(this.rsuBody);
    this.rsuTop = 6.6;
    const base = new THREE.Mesh(new THREE.CircleGeometry(2.6, 40), flatMaterial('rsu:base', COLORS.rsuBase, 0.16));
    base.rotation.x = -Math.PI / 2;
    base.position.y = 0.03;
    this.rsu.add(base);
    this.rsu.visible = false;
    this.scene.add(this.rsu);
    // a photo model that arrives has its shader compiled and texture uploaded first
    this.onPhoto = (name) => this.warmThen(photoModel(name), () => this.usePhotoModels());
    photoListeners.add(this.onPhoto);
    this.usePhotoModels();

    // DOM overlay
    this.hud = div('ivis3d-hud', this.root);
    this.hudTitle = div('ivis3d-title', this.hud);
    const big = div('ivis3d-big', this.hud);
    this.hudNum = document.createElement('span');
    this.hudNum.className = 'num';
    this.hudUnit = document.createElement('span');
    this.hudUnit.className = 'unit';
    big.append(this.hudNum, this.hudUnit);
    this.hudLines = div('ivis3d-lines', this.hud);
    this.status = div('ivis3d-status', this.root);
    this.sitAt = 0;
    this.sitState = null;
    this.sigLabel = div('ivis3d-siglabel', this.root);
    this.sigLabel.style.display = 'none';
    this.cams = div('ivis3d-cams', this.root);
    this.compass = div('ivis3d-compass', this.root);
    this.compass.innerHTML = '<svg viewBox="0 0 44 44" aria-hidden="true"><g class="needle">'
      + '<polygon points="22,6 27,22 22,19 17,22" fill="#d64545"/>'
      + '<polygon points="22,38 27,22 22,25 17,22" fill="#9aa5b1"/>'
      + '<text x="22" y="5.5" text-anchor="middle" font-size="7" font-weight="700" fill="#d64545">N</text></g></svg>';
    this.needle = this.compass.querySelector('.needle');
    this.ringLabels = RING_RADII.map((r) => {
      const d = div('ivis3d-ringlabel', this.root);
      d.textContent = `${r} m`;
      return d;
    });
    this.devLabel = div('ivis3d-devlabel', this.root);
    this.devLabel.style.display = 'none';
    this.dots = []; // made when needed, see updateOverlay
    this.edges = [];
    this.labels = [];
    for (let i = 0; i < (this.opts.compact ? 4 : MAX_LABELS + 1); i++) {
      const d = div('ivis3d-label', this.root);
      d.style.display = 'none';
      this.labels.push(d);
    }
    this.message = div('ivis3d-message', this.root);
    this.attrib = div('ivis3d-attrib', this.root);
    this.attrib.style.display = 'none';
    // what is still loading (map tiles near the camera, photo models in use); hidden when done
    this.progress = div('ivis3d-progress', this.root);
    this.progress.style.display = 'none';
    this.mountedAt = performance.now();
    this.progressAt = 0;
    // the credit line follows the sources of the map tiles on screen (HdMap.attribution)
    this.attribText = '';

    this.bindPointer();
    this.resizeObserver = new ResizeObserver(() => this.resize());
    this.resizeObserver.observe(this.root);
    this.resize();
    this.tmp = new THREE.Vector3();
    this.loop = this.loop.bind(this);
    // Shaders are compiled in the background (KHR_parallel_shader_compile where the browser has
    // it) before the first frame; until then the view shows its background colour. Compiling
    // them all on the first render froze the page for one to two seconds.
    this.renderer.setClearColor(COLORS.background, 1);
    this.renderer.clear();
    this.warming = true;
    const warm = hdWarmupGroup();
    this.scene.add(warm);
    this.compileInBackground()
      .catch(() => {})
      .finally(() => {
        if (this.scene) this.scene.remove(warm); // the view may be closed by then
        this.warming = false;
      });
    this.raf = requestAnimationFrame(this.loop);
  }

  // "Loading … · map 5/16 · models 3/10" while the map tiles near the camera or the photo models
  // in use are still on their way; shown after half a second, hidden once everything is there.
  updateProgress(now) {
    if (now - this.progressAt < 250) return;
    this.progressAt = now;
    let models = 0;
    let modelsDone = 0;
    for (const e of photoCache.values()) {
      models++;
      if (e.state !== 'loading') modelsDone++;
    }
    const mapPending = this.hd.origin && this.hd.index ? this.hd.wanted - this.hd.loaded : 0;
    // the small map preview only says so while it has nothing to show yet
    const busy = this.opts.compact
      ? this.warming || (this.hd.origin && !this.hd.covered && (!this.hd.index || mapPending > 0))
      : this.warming || modelsDone < models || mapPending > 0 || (this.hd.origin && !this.hd.index);
    let text = '';
    if (busy && now - this.mountedAt > 500) {
      const o = this.opts;
      const parts = [o.loading || '3D 화면을 불러오는 중…'];
      if (this.hd.origin && this.hd.index && this.hd.wanted) parts.push(`${o.map || '지도'} ${this.hd.loaded}/${this.hd.wanted}`);
      if (models) parts.push(`${o.models || '모델'} ${modelsDone}/${models}`);
      text = parts.join(' · ');
    }
    if (this.progress.textContent !== text) this.progress.textContent = text;
    const show = text ? 'block' : 'none';
    if (this.progress.style.display !== show) this.progress.style.display = show;
  }

  // renderer.compileAsync without its trap: three r160 keeps polling the programs with setTimeout
  // and throws "reading 'isReady'" over and over once the view is closed meanwhile (closing the
  // 3D panel while the models warm up, 2026-12-09). Polls the same way and stops with the view.
  compileInBackground() {
    const r = this.renderer;
    let pending;
    try {
      pending = r.compile(this.scene, this.camera);
    } catch (e) {
      return Promise.reject(e);
    }
    return new Promise((resolve) => {
      const check = () => {
        if (this.disposed || !this.renderer) {
          resolve();
          return;
        }
        for (const m of pending) {
          const program = r.properties.get(m).currentProgram;
          if (!program || program.isReady()) pending.delete(m);
        }
        if (pending.size === 0) resolve();
        else setTimeout(check, 10);
      };
      if (r.extensions.has('KHR_parallel_shader_compile')) check();
      else setTimeout(check, 10);
    });
  }

  // Compiles the material of a photo model that just loaded and uploads its textures, then
  // calls done; keeps the main thread free while the driver compiles.
  warmThen(e, done) {
    if (!e || !this.renderer || this.disposed) {
      done();
      return;
    }
    const m = new THREE.Mesh(e.geometry, e.material);
    m.position.y = -1000;
    m.frustumCulled = false;
    this.scene.add(m);
    for (const key of ['map', 'roughnessMap', 'clearcoatMap', 'emissiveMap']) {
      const t = e.material[key];
      // one WebGL context per view: remember uploads per view, not per texture
      if (!this.uploaded) this.uploaded = new WeakSet();
      if (t && !this.uploaded.has(t)) {
        this.renderer.initTexture(t);
        this.uploaded.add(t);
      }
    }
    this.compileInBackground()
      .catch(() => {})
      .finally(() => {
        if (this.scene) this.scene.remove(m); // the view may be closed by then
        if (!this.disposed) done();
      });
  }

  resize() {
    if (!this.renderer) return;
    const w = this.root.clientWidth;
    const h = this.root.clientHeight;
    if (w < 2 || h < 2) return;
    this.renderer.setSize(w, h, false);
    this.camera.aspect = w / h;
    this.camera.updateProjectionMatrix();
  }

  // ── input: dragging or the wheel switches to the free camera ──────────────
  bindPointer() {
    const c = this.renderer.domElement;
    c.tabIndex = 0;
    let drag = null;
    // removed on dispose: the canvas can outlive the view (see dispose)
    this.listenerCtl = new AbortController();
    const opt = { signal: this.listenerCtl.signal };
    c.addEventListener('contextmenu', (e) => e.preventDefault(), opt);
    c.addEventListener('pointerdown', (e) => {
      if (!this.pointerOk && e.pointerType === 'mouse') return; // a press on a popup above the view
      drag = { x: e.clientX, y: e.clientY, pan: e.button === 2 || e.shiftKey };
      try {
        c.setPointerCapture(e.pointerId);
      } catch (err) {
        // capture is optional
      }
    }, opt);
    c.addEventListener('pointermove', (e) => {
      if (!drag) return;
      this.interactUntil = performance.now() + INTERACT_FULL_RATE_MS;
      const dx = e.clientX - drag.x;
      const dy = e.clientY - drag.y;
      drag.x = e.clientX;
      drag.y = e.clientY;
      if (Math.abs(dx) + Math.abs(dy) < 1) return;
      this.enterOrbit();
      if (drag.pan) {
        const scale = this.orbit.radius * 0.0016;
        const right = new THREE.Vector3().setFromMatrixColumn(this.camera.matrix, 0);
        right.y = 0;
        right.normalize();
        const fwd = new THREE.Vector3(-right.z, 0, right.x);
        this.orbit.pan.addScaledVector(right, -dx * scale).addScaledVector(fwd, dy * scale);
      } else {
        this.orbit.theta -= dx * 0.006;
        this.orbit.phi = clamp(this.orbit.phi - dy * 0.005, 0.12, 1.45);
      }
    }, opt);
    const end = (e) => {
      drag = null;
      if (c.hasPointerCapture(e.pointerId)) c.releasePointerCapture(e.pointerId);
    };
    c.addEventListener('pointerup', end, opt);
    c.addEventListener('pointercancel', end, opt);
    c.addEventListener('wheel', (e) => {
      e.preventDefault();
      if (!this.pointerOk) return; // the wheel scrolls a popup above the view
      this.interactUntil = performance.now() + INTERACT_FULL_RATE_MS;
      this.enterOrbit();
      this.orbit.radius = clamp(this.orbit.radius * Math.pow(1.0015, e.deltaY), 6, 260);
    }, { passive: false, signal: this.listenerCtl.signal });
  }

  focusPoint(out) {
    if (this.egoTrack) return out.set(this.egoTrack.cur.x, 0, -this.egoTrack.cur.y);
    const r = this.rsuPos;
    if (r) {
      // without a known site: the junction it watches (or the centre of its objects)
      if (!r.reg) {
        const p = this.junction || r;
        return out.set(p.x, 0, -p.y);
      }
      // a known site (registered or estimated): between the pole and the junction it watches
      // (the centre of its objects until the map is in), a little nearer the pole, so both are
      // in view (a KIAPI sensor stands up to 65 m from its junction); its pole alone when they
      // lie far apart (a registered location that does not match its objects)
      const j = this.watched();
      if (!j) return out.set(r.x, 0, -r.y);
      return out.set(r.x + 0.4 * (j.x - r.x), 0, -(r.y + 0.4 * (j.y - r.y)));
    }
    return out.set(0, 0, 0);
  }

  // The junction an infra watches: the middle of the stop lines within 70 m of the (still) centre
  // of its objects. The camera of an infra looks at it (see focusPoint). An infra
  // with neither a registered nor an estimated site is also drawn there instead of at the centre
  // of its objects, which moves with the traffic and lay about 20 m off the junction (infra
  // 132/133, 2026-12-08). Without such stop lines (no map there) the centre of the objects stays.
  updateJunction() {
    const r = this.rsuPos;
    if (!r) {
      this.junction = null;
      this.junctionKey = null;
      return;
    }
    const sem = this.hd.semantics();
    const key = `${sem.ver}:${Math.round(r.cx)}:${Math.round(r.cy)}:${r.reg ? 1 : 0}`;
    if (key === this.junctionKey) return;
    this.junctionKey = key;
    let sx = 0;
    let sy = 0;
    let n = 0;
    for (const st of sem.stop) {
      if (Math.hypot(st.x - r.cx, st.y - r.cy) > 70) continue;
      sx += st.x;
      sy += st.y;
      n++;
    }
    this.junction = n >= 2 ? { x: sx / n, y: sy / n } : null;
    if (r.reg) return; // the pole stays at its site
    const p = this.junction || r;
    this.rsu.position.set(p.x, 0, -p.y);
  }

  enterOrbit() {
    if (this.mode === 'orbit') return;
    const center = this.focusPoint(new THREE.Vector3());
    this.orbit.pan.set(0, 0, 0);
    if (this.mode === 'all') {
      // go on from the framed picture: it looks at the middle of the objects, not at the device
      this.orbit.pan.set(this.camLook.x - center.x, 0, this.camLook.z - center.z);
      center.add(this.orbit.pan);
    }
    const offset = this.camera.position.clone().sub(center);
    const s = new THREE.Spherical().setFromVector3(offset);
    this.orbit.radius = clamp(s.radius, 6, 260);
    this.orbit.phi = clamp(s.phi, 0.12, 1.45);
    this.orbit.theta = s.theta;
    this.setMode('orbit', false);
  }

  // Start and end of the haze; an infra view looks further, so it starts later. `dist`: distance
  // of the camera in "show all", where the haze must begin behind the objects.
  setHaze(dist) {
    const infra = this.kind === 'infra';
    const near = Math.max(infra ? 120 : 75, dist ? dist + 90 : 0);
    const far = Math.max(infra ? 340 : 230, dist ? dist + 260 : 0);
    if (this.scene.fog.near === near && this.scene.fog.far === far) return;
    this.scene.fog.near = near;
    this.scene.fog.far = far;
    this.camera.far = far + 10;
    this.camera.updateProjectionMatrix();
  }

  setMode(mode, reset = true) {
    this.mode = mode;
    this.fit = null;
    this.setHaze(0);
    if (mode === 'orbit' && reset) {
      this.orbit.pan.set(0, 0, 0);
      // an infra view starts high and further away so that near objects are not oversized
      // the small map preview starts closer so that the objects are not specks
      this.orbit.radius = this.kind === 'infra' ? (this.opts.compact ? 40 : 58) : 26;
      this.orbit.phi = this.kind === 'infra' ? 0.92 : 1.08;
      const yaw = this.egoTrack ? this.egoTrack.cur.yaw : 0;
      // behind the vehicle; for an infra the camera stands south and looks north, for one at an
      // estimated site it stands behind the sensor and looks the way the sensor does
      this.orbit.theta = this.kind === 'infra' ? this.infraTheta() : yaw - Math.PI / 2;
    }
    for (const b of this.cams.querySelectorAll('button')) {
      b.classList.toggle('active', b.dataset.mode === mode);
    }
  }

  // What an infra at a known site watches: its junction, else the centre of its objects; null
  // when that lies more than 150 m from the pole or the site is not known.
  watched() {
    const r = this.rsuPos;
    if (!r || !r.reg) return null;
    const j = this.junction || { x: r.cx, y: r.cy };
    return Math.hypot(j.x - r.x, j.y - r.y) <= 150 ? j : null;
  }

  // Orbit angle for an infra: behind its known site, looking the way the sensor does (theta 0 =
  // the camera south of the focus, looking north); south for any other infra.
  infraTheta() {
    const r = this.rsuPos;
    if (!r || !r.reg) return 0;
    const j = { x: r.cx, y: r.cy }; // known with the first frame (the junction needs the map)
    const dx = r.x - j.x;
    const dy = r.y - j.y;
    return Math.hypot(dx, dy) > 5 && Math.hypot(dx, dy) <= 150 ? Math.atan2(dx, -dy) : 0;
  }

  renderCameraButtons(cameras) {
    const key = JSON.stringify(cameras || []);
    if (key === this.camsKey) return;
    this.camsKey = key;
    this.cams.replaceChildren();
    for (const c of cameras || []) {
      const b = document.createElement('button');
      b.type = 'button';
      b.dataset.mode = c.id;
      b.textContent = c.label;
      b.addEventListener('click', (e) => {
        if (!this.pointerOk && e.pointerType === 'mouse') return; // a click on a popup above the button
        this.setMode(c.id);
      }, this.listenerCtl ? { signal: this.listenerCtl.signal } : undefined);
      this.cams.appendChild(b);
    }
    this.cams.style.display = (cameras || []).length ? 'flex' : 'none';
    this.setMode(this.mode, false);
  }

  // ── frames from Flutter ───────────────────────────────────────────────────
  applyFrame(f) {
    if (!this.renderer || !f || typeof f !== 'object') return;
    const now = performance.now();
    if (f.session !== this.session) {
      this.clearTracks();
      this.session = f.session;
      this.kind = f.kind === 'infra' ? 'infra' : 'vehicle';
      this.lastFrameAt = 0;
      this.lastTs = null;
      this.camsKey = null;
      // an infra starts with all its objects in the picture (the small preview: a near view)
      this.mode = this.kind !== 'infra' ? 'chase' : this.opts.compact ? 'orbit' : 'all';
      this.modeReset = true;
      this.setHaze(0);
      this.hd.setOrigin(null);
      this.setTrail([]);
    }
    // UTM 52N of the local (0, 0); without it the map cannot be lined up and stays off
    const org = f.origin;
    this.hd.setOrigin(org && finite(org.e) && finite(org.n) ? org : null);

    // texts: always the newest
    const hud = f.hud && typeof f.hud === 'object' ? f.hud : {};
    this.hudTitle.textContent = hud.title || '';
    this.hudNum.textContent = hud.big ?? '';
    this.hudUnit.textContent = hud.unit || '';
    this.hudLines.replaceChildren();
    for (const line of Array.isArray(hud.lines) ? hud.lines : []) div('', this.hudLines).textContent = line;
    this.status.textContent = hud.status || '';
    this.status.classList.toggle('live', !!hud.live);
    this.renderCameraButtons(Array.isArray(hud.cameras) ? hud.cameras : []);
    this.message.textContent = f.message || '';
    this.message.style.display = f.message ? 'block' : 'none';

    // Packet time of the frame. A polled (live) frame with a packet that is already drawn, or an
    // older one, changes nothing in the scene: it used to stop the motion for a second or pull
    // it back. The timeline may jump back (a seek) and is taken as it comes.
    const ts = finite(f.ts) ? f.ts : null;
    if (f.stream === 'live' && ts !== null && this.lastTs !== null && ts <= this.lastTs
      && this.lastTs - ts < LIVE_RESTART_BACK_MS) {
      return;
    }
    // motion lasts as long as the gap since the previous new frame
    const dur = this.lastFrameAt ? clamp((now - this.lastFrameAt) * 1.05, 150, 1700) : 0;
    this.lastFrameAt = now;
    if (ts !== null) this.lastTs = ts;
    this.frame = f;

    // own vehicle (a position that is not a number is no position)
    const eg = f.ego;
    const ego = eg && typeof eg === 'object' && finite(eg.x) && finite(eg.y)
      ? { ...eg, yaw: finite(eg.yaw) ? eg.yaw : 0, speedKph: finite(eg.speedKph) ? eg.speedKph : 0 }
      : null;
    if (ego) {
      if (!this.egoTrack) this.egoTrack = this.newTrack(ego, ts);
      else this.retarget(this.egoTrack, ego, dur, ts);
      this.ego.visible = true;
      const len = ego.speedKph > 1 ? clamp((ego.speedKph / 3.6) * 3, 4, 45) : 0;
      this.ribbon.visible = len > 0;
      this.ribbon.position.x = 2.45;
      this.ribbon.scale.set(Math.max(len, 0.01), 1, 1.7);
    } else {
      this.egoTrack = null;
      this.ego.visible = false;
    }
    // timeline: the path the replayed vehicle drove ([[x, y], ...] scene metres)
    if (Array.isArray(f.trail)) this.setTrail(f.trail);

    // infra pole
    const rsu = f.rsu && typeof f.rsu === 'object' && finite(f.rsu.x) && finite(f.rsu.y) ? f.rsu : null;
    if (rsu) {
      // reg: the infra stands at a known place (est: estimated, not registered); otherwise it is
      // the centre of its objects. cx/cy: the centre of its objects, to find its junction.
      this.rsuPos = {
        x: rsu.x,
        y: rsu.y,
        reg: rsu.reg === true,
        est: rsu.est === true,
        cx: finite(rsu.cx) ? rsu.cx : rsu.x,
        cy: finite(rsu.cy) ? rsu.cy : rsu.y,
      };
      const at = (!this.rsuPos.reg && this.junction) || rsu;
      this.rsu.position.set(at.x, 0, -at.y);
      this.rsu.visible = true;
      this.updateJunction(); // a new device: its junction before the camera is placed
      this.devLabel.textContent = rsu.label || '';
      this.devLabel.style.display = rsu.label ? 'block' : 'none';
    } else {
      this.rsuPos = null;
      this.rsu.visible = false;
      this.devLabel.style.display = 'none';
    }

    // new device: default camera for its kind, placed at once (no glide from the old one)
    if (this.modeReset) {
      this.modeReset = false;
      this.setMode(this.mode, true);
      this.cameraSnap = true;
    }

    // detected objects
    const hidden = new Set(Array.isArray(f.hiddenTypes) ? f.hiddenTypes : []);
    const seen = new Set();
    for (const raw of Array.isArray(f.objects) ? f.objects : []) {
      if (!raw || typeof raw !== 'object' || raw.k === undefined || raw.k === null || !finite(raw.x) || !finite(raw.y)) continue;
      const key = String(raw.k);
      if (seen.has(key)) continue; // one object per key: the first (the nearest)
      seen.add(key);
      const o = { ...raw, k: key, yaw: finite(raw.yaw) ? raw.yaw : 0, l: sizeOr(raw.l, 1), w: sizeOr(raw.w, 1), h: sizeOr(raw.h, 1) };
      let t = this.tracks.get(key);
      if (t && t.leaving) {
        // back after a gap: the same model goes on, growing back from the size it had shrunk to
        const s = 1 - clamp((now - t.leaveAt) / LEAVE_MS, 0, 1);
        t.leaving = false;
        t.appearAt = now - s * APPEAR_MS;
      }
      if (!t) {
        t = this.newTrack(o, ts);
        t.appearAt = now;
        this.tracks.set(key, t);
      } else {
        this.retarget(t, { x: o.x, y: o.y, yaw: this.steadyYaw(t, o, ts) }, dur, ts);
      }
      t.seenTs = ts;
      const shapeKey = `${o.fig}:${o.color}`;
      if (t.shapeKey !== shapeKey || this.resized(t.size, o)) this.buildObjectMesh(t, o, shapeKey);
      t.data = o;
      t.group.visible = !hidden.has(o.t);
    }
    for (const [k, t] of this.tracks) {
      if (seen.has(k) || t.leaving) continue;
      // missing for a moment (packet time): it stays where it was
      const held = ts !== null && finite(t.seenTs) && ts >= t.seenTs && ts - t.seenTs < HOLD_MISSING_MS;
      if (!held) {
        t.leaving = true;
        t.leaveAt = now;
      }
    }
  }

  // Heading to draw for an object already on screen. The sensors confuse front and back now and
  // then; such a flip is not drawn as a turn on the spot:
  // - a box looks the same turned half round: the nearer of the two headings;
  // - a vehicle moving at FACE_MIN_MPS or more faces where it goes; otherwise a turn of more
  //   than FLIP_RAD between packets FLIP_WITHIN_MS apart is a flip;
  // - a person turning round within PERSON_FLIP_WITHIN_MS is a flip.
  // A timeline seek (packet time going back) takes the heading as it is.
  steadyYaw(t, o, ts) {
    const yaw = o.yaw;
    const prev = t.to.yaw;
    const turn = Math.abs(angleDelta(prev, yaw));
    if (!VEHICLE_FIGS.has(o.fig) && o.fig !== 'pedestrian') {
      return turn > Math.PI / 2 ? wrapAngle(yaw + Math.PI) : yaw;
    }
    const dtMs = ts !== null && finite(t.toTs) ? ts - t.toTs : null;
    if (o.fig === 'pedestrian') {
      return dtMs !== null && dtMs > 0 && dtMs <= PERSON_FLIP_WITHIN_MS && turn > FLIP_RAD ? wrapAngle(yaw + Math.PI) : yaw;
    }
    if (dtMs !== null && dtMs > 0 && dtMs <= FLIP_WITHIN_MS) {
      const dx = o.x - t.to.x;
      const dy = o.y - t.to.y;
      const dist = Math.hypot(dx, dy);
      if (dist >= FACE_MIN_M && dist / (dtMs / 1000) >= FACE_MIN_MPS) {
        return Math.cos(yaw - Math.atan2(dy, dx)) < 0 ? wrapAngle(yaw + Math.PI) : yaw;
      }
    }
    if ((dtMs === null || (dtMs >= 0 && dtMs <= FLIP_WITHIN_MS)) && turn > FLIP_RAD) return wrapAngle(yaw + Math.PI);
    return yaw;
  }

  // True when the object's size moved away from the size its model was built for by more than
  // the sensors' noise.
  resized(size, o) {
    if (!size) return true;
    const far = (a, b) => Math.abs(a - b) > Math.max(RESIZE_MIN_M, RESIZE_MIN_FRACTION * Math.max(a, b));
    return far(size.l, o.l) || far(size.w, o.w) || far(size.h, o.h);
  }

  // The path of a replayed vehicle as a flat 0.7 m ribbon just above the road marks (a WebGL line
  // would be one pixel wide). Rebuilt only when Flutter sends a changed trail.
  setTrail(points) {
    const pts = Array.isArray(points) ? points.filter((p) => Array.isArray(p) && Number.isFinite(p[0]) && Number.isFinite(p[1])) : [];
    if (!this.trailMesh) {
      if (pts.length < 2) return;
      const mat = new THREE.MeshBasicMaterial({
        color: 0x1e88e5, transparent: true, opacity: 0.72, depthWrite: false,
        polygonOffset: true, polygonOffsetFactor: -3, polygonOffsetUnits: -6, side: THREE.DoubleSide,
      });
      this.trailMesh = new THREE.Mesh(new THREE.BufferGeometry(), mat);
      this.trailMesh.frustumCulled = false;
      this.trailMesh.renderOrder = 3;
      this.scene.add(this.trailMesh);
    }
    const n = pts.length;
    this.trailMesh.visible = n >= 2;
    if (n < 2) return;
    const half = 0.35;
    const y = 0.05;
    const pos = new Float32Array(n * 2 * 3);
    for (let i = 0; i < n; i++) {
      const a = pts[Math.max(0, i - 1)];
      const b = pts[Math.min(n - 1, i + 1)];
      let dx = b[0] - a[0];
      let dy = b[1] - a[1];
      const len = Math.hypot(dx, dy) || 1;
      dx /= len;
      dy /= len;
      // left / right of the direction, scene x = east, scene z = -north
      const px = -dy * half;
      const py = dx * half;
      const k = i * 6;
      pos[k] = pts[i][0] + px; pos[k + 1] = y; pos[k + 2] = -(pts[i][1] + py);
      pos[k + 3] = pts[i][0] - px; pos[k + 4] = y; pos[k + 5] = -(pts[i][1] - py);
    }
    const idx = new Uint32Array((n - 1) * 6);
    for (let i = 0; i < n - 1; i++) {
      const v = i * 2;
      idx.set([v, v + 1, v + 2, v + 1, v + 3, v + 2], i * 6);
    }
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.BufferAttribute(pos, 3));
    g.setIndex(new THREE.BufferAttribute(idx, 1));
    this.trailMesh.geometry.dispose();
    this.trailMesh.geometry = g;
  }

  // Photo models replace the procedural ones as soon as their files have loaded.
  usePhotoModels() {
    const ego = photoModel('ioniq5');
    if (ego && this.egoBody.userData.photo !== true) {
      this.ego.remove(this.egoBody);
      this.egoBody = photoMesh(ego, 1);
      this.egoBody.userData.photo = true;
      this.ego.add(this.egoBody);
    } else if (!ego && !photoPending('ioniq5') && !this.egoBody.userData.procedural) {
      this.ego.remove(this.egoBody);
      this.egoBody = instantiate(model('car:ioniq5', buildIoniq5), { paint: COLORS.egoPaint, metallic: true });
      this.egoBody.userData.procedural = true;
      this.ego.add(this.egoBody);
    }
    // Silhouettes on screen become their model now. Waiting for the next frame left them standing
    // for good where no new packet comes (an offline vehicle, a quiet infra: repeated live
    // packets are skipped), vehicle 60 on 2026-12-09.
    for (const t of this.tracks.values()) {
      if (t.figKind !== 'proxy' || !t.data || !t.group) continue;
      const vis = t.group.visible;
      this.buildObjectMesh(t, t.data, `${t.data.fig}:${t.data.color}`);
      t.group.visible = vis;
    }
    this.fitEgoLamps();
  }

  // Brake and turn lamps on the own vehicle, on the corners of its model's bounding box (the
  // model looks along +x). Lit from the packet: brake pedal, turn signal 2 left / 3 right / 4 hazard.
  fitEgoLamps() {
    if (this.egoLamps) this.ego.remove(this.egoLamps.group);
    this.egoLamps = null;
    const pos = this.ego.position.clone();
    const yaw = this.ego.rotation.y;
    this.ego.position.set(0, 0, 0);
    this.ego.rotation.y = 0;
    this.ego.updateMatrixWorld(true);
    const box = new THREE.Box3().setFromObject(this.egoBody);
    this.ego.position.copy(pos);
    this.ego.rotation.y = yaw;
    this.ego.updateMatrixWorld(true);
    if (box.isEmpty() || box.max.x - box.min.x < 2) return;
    const lit = (color) => cachedMaterial(`lamp:${color}`, () => new THREE.MeshBasicMaterial({ color, toneMapped: false }));
    const g = new THREE.Group();
    const y = box.min.y + (box.max.y - box.min.y) * 0.55;
    const brakes = [];
    for (const z of [box.min.z + 0.3, box.max.z - 0.3]) {
      const m = new THREE.Mesh(new THREE.BoxGeometry(0.05, 0.13, 0.38), lit(0xff1f1f));
      m.position.set(box.min.x - 0.02, y, z);
      g.add(m);
      brakes.push(m);
    }
    // left = -z (the model looks along +x, y up)
    const turns = { left: [], right: [] };
    for (const [side, z] of [['left', box.min.z + 0.1], ['right', box.max.z - 0.1]]) {
      for (const x of [box.min.x - 0.03, box.max.x + 0.03]) {
        const m = new THREE.Mesh(new THREE.BoxGeometry(0.06, 0.11, 0.2), lit(0xffa000));
        m.position.set(x, y - 0.05, z);
        g.add(m);
        turns[side].push(m);
      }
    }
    g.traverse((o) => { o.visible = o === g; });
    this.ego.add(g);
    this.egoLamps = { group: g, brakes, left: turns.left, right: turns.right };
  }

  updateLamps(now) {
    const L = this.egoLamps;
    if (!L) return;
    const eg = this.frame && this.frame.ego;
    const brake = !!eg && Number(eg.brake) > 3;
    for (const m of L.brakes) m.visible = brake;
    const sig = eg ? Number(eg.signal) : 0;
    const on = Math.floor(now / 380) % 2 === 0;
    for (const m of L.left) m.visible = on && (sig === 2 || sig === 4);
    for (const m of L.right) m.visible = on && (sig === 3 || sig === 4);
  }

  // Highlights around the own vehicle from the map (no text panel: the user asked for none over
  // the vehicle view): the stop line ahead as a red strip and the signal head that faces the
  // vehicle in a yellow frame with its distance. Signal colours are not in the data.
  updateSituation() {
    const f = this.frame;
    const ego = f && f.ego;
    if (!ego || this.kind !== 'vehicle' || !this.egoTrack || this.opts.compact) {
      this.stopMark.visible = false;
      this.sigMark.visible = false;
      this.sitState = null;
      return;
    }
    const T = (ko, en) => (this.opts.lang === 'en' ? en : ko);
    const e = this.egoTrack.cur;
    const c = Math.cos(e.yaw);
    const s = Math.sin(e.yaw);
    const rel = (x, y) => { const dx = x - e.x; const dy = y - e.y; return [dx * c + dy * s, -dx * s + dy * c]; };
    const FRONT = 2.3; // own vehicle's front from its centre
    const sem = this.hd.semantics();
    // stop line ahead: its middle within 7 m to the side, across the direction of travel
    let stop = null;
    for (const st of sem.stop) {
      const [fw, lat] = rel(st.x, st.y);
      if (fw < -1 || fw > 70 || Math.abs(lat) > 7) continue;
      if (Math.abs(Math.cos(Math.atan2(st.by - st.ay, st.bx - st.ax) - e.yaw)) > 0.6) continue;
      if (!stop || fw < stop.fw) stop = { fw, st };
    }
    // vehicle signal head ahead that faces the vehicle
    let sig = null;
    for (const h of sem.sig) {
      if (h.ped) continue;
      const [fw, lat] = rel(h.x, h.y);
      if (fw < 3 || fw > 110 || Math.abs(lat) > 22) continue;
      if (Math.cos(h.ang - e.yaw) > -0.7) continue;
      const score = fw + Math.abs(lat) * 2;
      if (!sig || score < sig.score) sig = { fw, h, score };
    }
    const kph = Number(ego.speedKph) || 0;
    const m = (v) => `${Math.max(0, v).toFixed(v < 10 ? 1 : 0)} m`;
    if (stop && stop.fw - FRONT < 45) {
      const st = stop.st;
      this.stopMark.position.set(st.x, 0.07, -st.y);
      this.stopMark.rotation.y = Math.atan2(st.by - st.ay, st.bx - st.ax);
      this.stopMark.scale.set(Math.hypot(st.bx - st.ax, st.by - st.ay) || 3, 1, 0.8);
      this.stopMark.material.color.setHex(kph < 2 ? 0xff3b30 : 0xff9500);
      this.stopMark.visible = true;
    } else {
      this.stopMark.visible = false;
    }
    if (sig) {
      this.sigMark.position.set(sig.h.x, sig.h.h, -sig.h.y);
      this.sigMark.rotation.y = sig.h.ang;
      this.sigMark.visible = true;
    } else {
      this.sigMark.visible = false;
    }
    this.sitState = { sig: sig ? sig.h : null, sigText: sig ? `${T('신호등', 'Signal')} ${m(sig.fw - FRONT)}` : '' };
  }


  // The own vehicle and objects that stand inside a building's footprint (open garages, pit
  // boxes, carports, a footprint a little off) are drawn through the building.
  updateSeeThrough() {
    const check = (group, x, y) => {
      if (!group) return;
      const inside = this.hd.buildingTopAt(x, -y) > 0.5;
      if (inside) setSeeThrough(group, true);
      else if (group.userData.seeThrough) setSeeThrough(group, false);
    };
    if (this.egoTrack) check(this.ego, this.egoTrack.cur.x, this.egoTrack.cur.y);
    for (const t of this.tracks.values()) if (t.group && !t.leaving) check(t.group, t.cur.x, t.cur.y);
  }

  // ts: packet time of the pose (null when the frame has none)
  newTrack(p, ts = null) {
    const pose = { x: p.x, y: p.y, yaw: finite(p.yaw) ? p.yaw : 0 };
    return { from: { ...pose }, to: { ...pose }, cur: { ...pose }, t0: 0, dur: 0, appearAt: 0, leaving: false, toTs: ts };
  }

  retarget(t, p, dur, ts = null) {
    const to = { x: p.x, y: p.y, yaw: finite(p.yaw) ? p.yaw : 0 };
    const jump = Math.hypot(to.x - t.cur.x, to.y - t.cur.y);
    t.from = { ...t.cur };
    t.to = to;
    t.toTs = ts;
    t.t0 = performance.now();
    t.dur = jump > SNAP_DISTANCE_M ? 0 : dur;
  }

  buildObjectMesh(t, o, shapeKey) {
    if (t.group) this.scene.remove(t.group);
    const look = lookFor(o.k, o.fig);
    const fig = objectFigure(o, look);
    const g = new THREE.Group();
    t.limbs = null;
    if (fig.kind === 'pedestrian') {
      const p = buildPedestrian(fig.height, look);
      g.add(p.group);
      t.limbs = p;
      t.walk = { phase: (hashKey(String(o.k)) % 628) / 100, amp: 0, x: null, y: null };
    } else if (fig.kind === 'photo') {
      g.add(photoMesh(fig.model, fig.scale));
    } else if (fig.kind === 'box') {
      g.add(buildUnknown(o.l, o.w, o.h, o.color));
    } else if (fig.kind === 'proxy') {
      // silhouette until the photo model arrives (usePhotoModels rebuilds)
      g.add(buildProxy(fig.proxy, fig.l, fig.w, fig.h, fig.height));
    } else {
      g.add(instantiate(model(fig.key, fig.make), look));
    }
    g.add(blobShadow(fig.foot[0], fig.foot[1]));
    const foot = footprint(fig.kind === 'pedestrian' || fig.ring ? null : fig.foot, o.color);
    g.add(foot);
    // a box (unknown type) has no known front
    if (fig.kind !== 'pedestrian' && !fig.ring && fig.kind !== 'box') g.add(headingMark(fig.foot, o.color));
    t.foot = foot;
    t.modelH = fig.height;
    t.group = g;
    t.figKind = fig.kind;
    t.shapeKey = shapeKey;
    t.size = { l: o.l, w: o.w, h: o.h }; // the size this model was built for (see resized)
    this.scene.add(g);
  }

  clearTracks() {
    for (const t of this.tracks.values()) if (t.group) this.scene.remove(t.group);
    this.tracks.clear();
    this.egoTrack = null;
  }

  // Hidden preview: no frames are drawn and no tiles are loaded until it is shown again.
  setActive(on) {
    if (this.disposed || !this.renderer || on === this.active) return;
    this.active = on;
    if (on) {
      this.prevNow = performance.now();
      this.lastDrawAt = 0; // draw the first frame at once
      this.cameraSnap = true;
      this.raf = requestAnimationFrame(this.loop);
    } else {
      cancelAnimationFrame(this.raf);
    }
  }

  // ── per animation frame ───────────────────────────────────────────────────
  loop() {
    if (this.disposed || !this.active) return;
    this.raf = requestAnimationFrame(this.loop);
    if (!this.renderer || this.root.clientWidth < 2) return;
    const now = performance.now();
    if (now >= this.interactUntil && now - this.lastDrawAt < FRAME_GAP_MS) return;
    this.watchSpeed(now);
    this.lastDrawAt = now;
    const dt = Math.min(0.1, (now - this.prevNow) / 1000);
    this.prevNow = now;

    const step = (t) => {
      const k = t.dur > 0 ? clamp((now - t.t0) / t.dur, 0, 1) : 1;
      t.cur.x = t.from.x + (t.to.x - t.from.x) * k;
      t.cur.y = t.from.y + (t.to.y - t.from.y) * k;
      t.cur.yaw = t.from.yaw + angleDelta(t.from.yaw, t.to.yaw) * k;
    };

    if (this.egoTrack) {
      step(this.egoTrack);
      this.ego.position.set(this.egoTrack.cur.x, 0, -this.egoTrack.cur.y);
      this.ego.rotation.y = this.egoTrack.cur.yaw;
    }

    const selected = this.frame ? this.frame.selected : null;
    for (const [k, t] of this.tracks) {
      step(t);
      if (!t.group) continue;
      t.group.position.set(t.cur.x, 0, -t.cur.y);
      t.group.rotation.y = t.cur.yaw;
      let s = 1;
      if (t.leaving) {
        s = 1 - clamp((now - t.leaveAt) / LEAVE_MS, 0, 1);
        if (s <= 0) {
          this.scene.remove(t.group);
          this.tracks.delete(k);
          continue;
        }
      } else if (t.appearAt) {
        s = clamp((now - t.appearAt) / APPEAR_MS, 0, 1);
      }
      t.group.scale.setScalar(Math.max(0.001, s));
      if (t.foot) {
        const pulse = k === selected ? 1.07 + 0.07 * Math.sin(now / 160) : 1;
        t.foot.scale.set(pulse, 1, pulse);
      }
      if (t.limbs) this.walk(t, dt);
    }

    const focus = this.focusPoint(this.tmp.set(0, 0, 0)).clone();
    // the distance rings go round the device (the distances are measured from it)
    const dev = this.rsu.visible ? this.rsu.position : focus;
    this.rings.position.set(dev.x, 0.03, dev.z);
    // On the map a pole at the centre of the objects would stand in the middle of the junction:
    // without a registered or estimated site only the label and the base disc mark the infra.
    if (this.rsu.visible) {
      const pole = !!this.rsuPos && (this.rsuPos.reg || !this.hd.covered);
      if (this.rsuBody.visible !== pole) this.rsuBody.visible = pole;
    }
    this.updateCamera(focus, dt);
    // map tiles and shadows belong where the camera looks: "show all" and the free camera can
    // look at a place far from the device
    const seen = this.mode === 'all' || this.mode === 'orbit' ? new THREE.Vector3(this.camLook.x, 0, this.camLook.z) : focus;
    this.sun.position.set(seen.x + 28, 46, seen.z + 18);
    this.sun.target.position.copy(seen);
    this.hd.update(seen, now);
    this.updateLamps(now);
    if (now - this.sitAt > 250) {
      this.sitAt = now;
      this.updateSituation();
      this.updateJunction();
      this.updateSeeThrough();
    }
    const hasMap = this.hd.hasTiles;
    const credit = hasMap ? this.hd.attribution() : '';
    if (credit !== this.attribText) {
      this.attribText = credit;
      this.attrib.textContent = credit;
    }
    const attrib = credit ? 'block' : 'none';
    if (this.attrib.style.display !== attrib) this.attrib.style.display = attrib;
    this.updateProgress(now);
    if (this.warming) return;
    this.renderer.render(this.scene, this.camera);
    this.updateOverlay(focus);
  }

  // Steps the quality down once when frames keep coming slower than SLOW_FRAME_MS apart. Gaps
  // longer than 250 ms (a background tab, a hidden view, the first frame) are not counted.
  watchSpeed(now) {
    if (this.reduced || !this.lastDrawAt) return;
    const gap = now - this.lastDrawAt;
    if (gap > 250) return;
    this.frameMs += (gap - this.frameMs) * 0.1;
    if (this.frameMs < SLOW_FRAME_MS) {
      this.slowSince = 0;
      return;
    }
    if (!this.slowSince) this.slowSince = now;
    if (now - this.slowSince < SLOW_FOR_MS) return;
    this.reduced = true;
    this.renderer.setPixelRatio(1);
    this.resize();
    if (this.sun.shadow.map) {
      this.sun.shadow.map.dispose();
      this.sun.shadow.map = null;
    }
    this.sun.shadow.mapSize.set(1024, 1024);
  }

  // Swings the legs and arms of a person while it moves; a person standing still stands still.
  walk(t, dt) {
    const w = t.walk;
    const moved = w.x === null ? 0 : Math.min(2, Math.hypot(t.cur.x - w.x, t.cur.y - w.y));
    w.x = t.cur.x;
    w.y = t.cur.y;
    const speed = dt > 0 ? moved / dt : 0;
    w.amp += (clamp(speed / 1.3, 0, 1) - w.amp) * Math.min(1, dt * 4);
    w.phase += (moved / STEP_M) * Math.PI;
    const swing = Math.sin(w.phase) * 0.5 * w.amp;
    t.limbs.legs[0].rotation.z = swing;
    t.limbs.legs[1].rotation.z = -swing;
    t.limbs.arms[0].rotation.z = -swing * 0.8;
    t.limbs.arms[1].rotation.z = swing * 0.8;
  }

  // Camera of "show all": looks down at the middle of the device and its objects from the
  // distance at which all of them are in the picture. Kept relative to the device (this.fit), so
  // it travels with a vehicle and stands still over a junction while everything stays in view.
  fitCamera(focus, pos, look) {
    if (this.egoTrack && (!this.fit || Math.abs(angleDelta(this.fit.yaw, this.egoTrack.cur.yaw)) > Math.PI / 4)) this.fit = null;
    const shown = [...this.tracks.values()].filter((t) => !t.leaving && t.group && t.group.visible);
    let near = shown.filter((t) => t.data.dist <= FIT_RANGE_M);
    const pts = this.egoTrack || this.rsu.visible ? [new THREE.Vector3(0, 0, 0)] : [];
    if (this.rsu.visible) pts[0].set(this.rsu.position.x - focus.x, 0, this.rsu.position.z - focus.z);
    if (!near.length && shown.length && !this.egoTrack) {
      // a registered location that does not match the objects: the objects, without the pole
      const first = shown.reduce((a, b) => (a.data.dist <= b.data.dist ? a : b));
      near = shown.filter((t) => Math.hypot(t.cur.x - first.cur.x, t.cur.y - first.cur.y) <= FIT_RANGE_M);
      pts.length = 0;
    }
    for (const t of near) {
      // both ends of the object: a long trailer was cut when only its middle was in the picture
      const hx = (Math.cos(t.cur.yaw) * t.data.l) / 2;
      const hy = (Math.sin(t.cur.yaw) * t.data.l) / 2;
      const x = t.cur.x - focus.x;
      const z = -t.cur.y - focus.z;
      pts.push(new THREE.Vector3(x + hx, 0, z - hy), new THREE.Vector3(x - hx, 0, z + hy));
    }
    // behind the vehicle; turned with it only after a real turn, so the picture stays calm
    const yaw = this.egoTrack ? this.egoTrack.cur.yaw : 0;
    const theta = this.kind === 'infra' ? this.infraTheta() : (this.fit ? this.fit.yaw : yaw) - Math.PI / 2;
    const phi = 0.8;
    const back = new THREE.Vector3(Math.sin(phi) * Math.sin(theta), Math.cos(phi), Math.sin(phi) * Math.cos(theta));
    const right = new THREE.Vector3(Math.cos(theta), 0, -Math.sin(theta));
    const up = new THREE.Vector3().crossVectors(back, right);
    const tanV = Math.tan((this.camera.fov * Math.PI) / 360);
    const tanH = tanV * this.camera.aspect;
    // distance needed for every point to stay inside the part `room` of the picture
    const need = (mid, room) => {
      let d = 0;
      for (const p of pts) {
        const v = p.clone().sub(mid);
        const side = Math.max(Math.abs(v.dot(right)) / (tanH * room), Math.abs(v.dot(up)) / (tanV * room));
        d = Math.max(d, side + v.dot(back));
      }
      return d;
    };
    const box = new THREE.Box3().setFromPoints(pts);
    const mid = box.isEmpty() ? new THREE.Vector3() : box.getCenter(new THREE.Vector3());
    const f = this.fit;
    let anew = !f || Math.abs(f.aspect - this.camera.aspect) > 0.05;
    if (!anew && f.dist >= FIT_MAX_M) {
      // as far away as it goes: nothing more fits in, so it only follows a clear shift or a
      // much smaller group (framing it on every picture made the camera tremble)
      anew = mid.distanceTo(f.mid) > 25 || need(mid, 0.8) < f.dist * FIT_LOOSE;
    } else if (!anew) {
      anew = need(f.mid, 0.95) > f.dist || need(f.mid, 0.8) < f.dist * FIT_LOOSE;
    }
    if (anew) {
      this.fit = { mid, dist: clamp(need(mid, 0.8), FIT_MIN_M, FIT_MAX_M), aspect: this.camera.aspect, yaw: f ? f.yaw : yaw };
      this.setHaze(this.fit.dist);
    }
    look.copy(focus).add(this.fit.mid);
    pos.copy(look).addScaledVector(back, this.fit.dist);
  }

  updateCamera(focus, dt) {
    const yaw = this.egoTrack ? this.egoTrack.cur.yaw : 0;
    const fwd = new THREE.Vector3(Math.cos(yaw), 0, -Math.sin(yaw));
    const desiredPos = new THREE.Vector3();
    const desiredLook = new THREE.Vector3();
    const desiredUp = new THREE.Vector3(0, 1, 0);
    if (this.mode === 'chase' && this.egoTrack) {
      desiredPos.copy(focus).addScaledVector(fwd, -11.5).add(new THREE.Vector3(0, 5.2, 0));
      desiredLook.copy(focus).addScaledVector(fwd, 14).add(new THREE.Vector3(0, 0.5, 0));
    } else if (this.mode === 'top') {
      desiredPos.copy(focus).add(new THREE.Vector3(0, 78, 0));
      desiredLook.copy(focus);
      if (this.egoTrack) desiredUp.copy(fwd);
      else desiredUp.set(0, 0, -1);
    } else if (this.mode === 'all') {
      this.fitCamera(focus, desiredPos, desiredLook);
    } else {
      const o = this.orbit;
      // zoomed far out (also right after "show all") the objects must not fade into the haze
      this.setHaze(o.radius > 60 ? Math.round(o.radius / 10) * 10 : 0);
      const center = focus.clone().add(o.pan);
      desiredPos.set(
        center.x + o.radius * Math.sin(o.phi) * Math.sin(o.theta),
        center.y + o.radius * Math.cos(o.phi),
        center.z + o.radius * Math.sin(o.phi) * Math.cos(o.theta),
      );
      desiredLook.copy(center);
    }
    // A value that is not a number stayed in the camera for good (the view went blank until the
    // page was reloaded): such a target is skipped, and a broken camera is placed anew.
    const ok = (v) => finite(v.x) && finite(v.y) && finite(v.z);
    if (!ok(desiredPos) || !ok(desiredLook)) return;
    if (!ok(this.camPos) || !ok(this.camLook) || !ok(this.camUp) || this.camUp.lengthSq() < 1e-6) {
      this.camPos.copy(desiredPos);
      this.camLook.copy(desiredLook);
      this.camUp.copy(desiredUp);
    }
    const k = this.cameraSnap ? 1 : 1 - Math.exp(-dt * (this.mode === 'orbit' ? 14 : 4.5));
    this.cameraSnap = false;
    this.camPos.lerp(desiredPos, k);
    this.camLook.lerp(desiredLook, k);
    this.camUp.lerp(desiredUp, k).normalize();
    this.camera.position.copy(this.camPos);
    this.camera.up.copy(this.camUp);
    this.camera.lookAt(this.camLook);
    this.camera.updateMatrixWorld();
  }

  project(x, y, z) {
    const v = this.tmp.set(x, y, z).project(this.camera);
    if (v.z > 1 || v.z < -1) return null;
    const w = this.root.clientWidth;
    const h = this.root.clientHeight;
    const sx = (v.x * 0.5 + 0.5) * w;
    const sy = (-v.y * 0.5 + 0.5) * h;
    if (sx < -40 || sx > w + 40 || sy < -40 || sy > h + 40) return null;
    return [sx, sy];
  }

  // Dot number i over an object without a label; false when there are too many.
  placeDot(i, p, color) {
    if (i >= MAX_DOTS) return false;
    let el = this.dots[i];
    if (!el) {
      el = div('ivis3d-dot', this.root);
      this.root.insertBefore(el, this.hud); // under the labels and the HUD
      this.dots.push(el);
    }
    el.style.display = 'block';
    el.style.backgroundColor = color;
    el.style.transform = `translate(${p[0]}px,${p[1]}px) translate(-50%,-50%)`;
    return true;
  }

  // Arrow number i at the edge of the picture towards an object outside it, with its distance.
  // False when its place is taken (by the HUD, a button or the arrow of a nearer object).
  placeEdge(i, t, y, viewW, viewH, taken) {
    const v = this.tmp.set(t.cur.x, y, -t.cur.y).applyMatrix4(this.camera.matrixWorldInverse);
    // direction on the screen; an object behind the camera is shown at the lower edge
    const depth = Math.max(0.1, Math.abs(v.z));
    let dx = v.x / depth;
    let dy = -v.y / depth;
    if (v.z > 0) dy = Math.abs(dy) + 0.5;
    const len = Math.hypot(dx, dy);
    if (!(len > 1e-6)) return false;
    dx /= len;
    dy /= len;
    const w = 64;
    const h = 22;
    const halfW = viewW / 2 - w / 2 - 8;
    const halfH = viewH / 2 - h / 2 - 8;
    if (halfW < 40 || halfH < 40) return false;
    const k = Math.min(halfW / Math.max(1e-6, Math.abs(dx)), halfH / Math.max(1e-6, Math.abs(dy)));
    const x = viewW / 2 + dx * k;
    const yy = viewH / 2 + dy * k;
    const rect = [x - w / 2, yy - h / 2, w, h];
    if (taken.some((b) => rect[0] < b[0] + b[2] && rect[0] + w > b[0] && rect[1] < b[1] + b[3] && rect[1] + h > b[1])) return false;
    taken.push(rect);
    let e = this.edges[i];
    if (!e) {
      const el = div('ivis3d-edge', this.root);
      el.innerHTML = '<svg viewBox="0 0 14 14" aria-hidden="true"><path d="M14 7 1 11.5 1 2.5z"/></svg><span></span>';
      e = { el, arrow: el.querySelector('svg'), text: el.querySelector('span') };
      this.edges.push(e);
    }
    e.el.style.display = 'flex';
    e.el.style.transform = `translate(${x}px,${yy}px) translate(-50%,-50%)`;
    e.arrow.style.transform = `rotate(${(Math.atan2(dy, dx) * 180) / Math.PI}deg)`;
    e.arrow.style.fill = t.data.color;
    e.text.textContent = `${Math.round(t.data.dist)} m`;
    return true;
  }

  updateOverlay(focus) {
    // objects: a label on the nearest ones and the selected one, a dot on every other
    const selected = this.frame ? this.frame.selected : null;
    // an object that has a label keeps it a little longer: labels and dots do not flicker when
    // two objects are about equally far
    const rank = (t) => t.data.dist * (t.labelled ? 0.8 : 1);
    const list = [];
    for (const [k, t] of this.tracks) {
      if (!t.data || t.leaving || !t.group || !t.group.visible) continue;
      list.push([k, t]);
    }
    list.sort((a, b) => (a[0] === selected ? -1 : b[0] === selected ? 1 : rank(a[1]) - rank(b[1])));
    // a label is skipped when it would cover the HUD, the buttons or a nearer object's label
    const base = this.root.getBoundingClientRect();
    const taken = [this.hud, this.status, this.cams, this.compass, this.devLabel].map((el) => {
      const r = el.getBoundingClientRect();
      return [r.left - base.left - 4, r.top - base.top - 4, r.width + 8, r.height + 8];
    });
    const overlaps = (a) => taken.some((b) => a[0] < b[0] + b[2] && a[0] + a[2] > b[0] && a[1] < b[1] + b[3] && a[1] + a[3] > b[1]);
    const viewW = this.root.clientWidth;
    const viewH = this.root.clientHeight;
    let used = 0;
    let dots = 0;
    let edges = 0;
    for (const [k, t] of list) {
      t.labelled = false;
      const topY = Math.max(t.data.h || 0, t.modelH || 0) + 0.45;
      const p = this.project(t.cur.x, topY, -t.cur.y);
      if (!p || p[0] < 0 || p[0] > viewW || p[1] < 0 || p[1] > viewH) {
        if (!this.opts.compact && edges < MAX_EDGE_ARROWS && t.data.dist <= EDGE_RANGE_M
          && this.placeEdge(edges, t, topY, viewW, viewH, taken)) {
          edges++;
          continue;
        }
        if (!p) continue;
      }
      const dotAt = [p[0], p[1]];
      if (used >= this.labels.length || (k !== selected && t.data.dist > LABEL_RANGE_M)) {
        if (this.placeDot(dots, dotAt, t.data.color)) dots++;
        continue;
      }
      const text = t.data.label || '';
      let w = 18;
      for (const ch of text) w += /[가-힣]/.test(ch) ? 11.5 : 6.6;
      // an object at the edge of the view keeps its whole label inside the view
      if (viewW > w + 8) p[0] = Math.min(Math.max(p[0], w / 2 + 4), viewW - w / 2 - 4);
      if (viewH > 30) p[1] = Math.min(Math.max(p[1], 26), viewH - 4);
      const rect = [p[0] - w / 2, p[1] - 22, w, 22];
      if (k !== selected && overlaps(rect)) {
        if (this.placeDot(dots, dotAt, t.data.color)) dots++;
        continue;
      }
      taken.push(rect);
      t.labelled = true;
      const el = this.labels[used++];
      el.style.display = 'block';
      el.textContent = text;
      el.style.borderLeftColor = t.data.color;
      el.classList.toggle('sel', k === selected);
      el.style.transform = `translate(${p[0]}px,${p[1]}px) translate(-50%,-100%)`;
    }
    for (let i = used; i < this.labels.length; i++) this.labels[i].style.display = 'none';
    for (let i = dots; i < this.dots.length; i++) this.dots[i].style.display = 'none';
    for (let i = edges; i < this.edges.length; i++) this.edges[i].el.style.display = 'none';

    // label of the signal head that faces the own vehicle
    const st = this.sitState;
    const sp = st && st.sig ? this.project(st.sig.x, st.sig.h + 1.0, -st.sig.y) : null;
    if (sp) {
      this.sigLabel.textContent = st.sigText;
      this.sigLabel.style.display = 'block';
      this.sigLabel.style.transform = `translate(${sp[0]}px,${sp[1]}px) translate(-50%,-100%)`;
    } else if (this.sigLabel.style.display !== 'none') {
      this.sigLabel.style.display = 'none';
    }

    // ring labels on the camera's right-hand side
    const right = new THREE.Vector3().setFromMatrixColumn(this.camera.matrixWorld, 0);
    right.y = 0;
    if (right.lengthSq() < 1e-6) right.set(1, 0, 0);
    right.normalize();
    RING_RADII.forEach((r, i) => {
      const p = this.project(focus.x + right.x * r, 0.05, focus.z + right.z * r);
      const el = this.ringLabels[i];
      if (!p) {
        el.style.display = 'none';
        return;
      }
      el.style.display = 'block';
      el.style.transform = `translate(${p[0]}px,${p[1]}px) translate(-50%,-50%)`;
    });

    if (this.rsu.visible && this.devLabel.style.display !== 'none') {
      const p = this.project(this.rsu.position.x, this.rsuBody.visible ? this.rsuTop : 2.2, this.rsu.position.z);
      // off screen: hidden, not left where it was (it stood in the junction, 2026-12-09)
      if (p) this.devLabel.style.transform = `translate(${p[0]}px,${p[1]}px) translate(-50%,-120%)`;
      const vis = p ? '' : 'hidden';
      if (this.devLabel.style.visibility !== vis) this.devLabel.style.visibility = vis;
    }

    // compass: where north is on the screen
    const up = new THREE.Vector3(0, 1, 0).applyQuaternion(this.camera.quaternion);
    const heading = Math.atan2(up.x, -up.z); // 0 = screen-up points north, clockwise
    this.needle.setAttribute('transform', `rotate(${(-heading * 180) / Math.PI} 22 22)`);
  }

  // Frees the view. Shared cached geometries and materials stay registered with the old
  // renderer, which keeps its context and canvas alive; so the canvas listeners are removed and
  // everything that belongs to this view only is released here (found 2026-12-03: every closed
  // view stayed in memory, about 3 MB each).
  dispose() {
    this.disposed = true;
    photoListeners.delete(this.onPhoto);
    cancelAnimationFrame(this.raf);
    if (this.resizeObserver) this.resizeObserver.disconnect();
    if (this.listenerCtl) this.listenerCtl.abort();
    this.clearTracks();
    if (this.trailMesh) {
      this.trailMesh.geometry.dispose();
      this.trailMesh.material.dispose();
    }
    if (this.hd) this.hd.dispose();
    if (this.envMap) this.envMap.dispose();
    if (this.ground) {
      this.ground.geometry.dispose();
      this.ground.material.dispose();
    }
    if (this.rings) this.rings.traverse((o) => { if (o.isMesh) o.geometry.dispose(); });
    if (this.scene) this.scene.clear();
    if (this.renderer) {
      this.renderer.dispose();
      this.renderer.forceContextLoss();
      // the canvas outlives the view: take it out of the view's DOM so it holds none of it
      this.renderer.domElement.remove();
    }
    this.root.remove();
    this.hd = null;
    this.scene = null;
    this.tracks.clear();
  }
}

// ── API for Flutter ─────────────────────────────────────────────────────────
const views = new Map();
const pending = new Map();

// A frame that cannot be read or drawn is dropped: the error stays in the browser (logged at
// most every 10 s) and never reaches Flutter's polling; the next frame is drawn as usual.
let frameErrorLoggedAt = -Infinity;
function applyJson(v, json) {
  try {
    v.applyFrame(JSON.parse(json));
  } catch (e) {
    const now = performance.now();
    if (now - frameErrorLoggedAt > 10000) {
      frameErrorLoggedAt = now;
      console.error('ivis3d: frame skipped', e);
    }
  }
}

window.ivis3d = {
  version: 2,
  mount(el, id, optsJson) {
    if (views.has(id)) return;
    let opts = {};
    try {
      opts = optsJson ? JSON.parse(optsJson) : {};
    } catch (e) {
      opts = {};
    }
    const v = new View(el, opts);
    views.set(id, v);
    if (pending.has(id)) {
      applyJson(v, pending.get(id));
      pending.delete(id);
    }
  },
  update(id, json) {
    const v = views.get(id);
    if (!v) {
      pending.set(id, json);
      return;
    }
    applyJson(v, json);
  },
  dispose(id) {
    const v = views.get(id);
    if (v) v.dispose();
    views.delete(id);
    pending.delete(id);
  },
  // the map preview is kept and only paused while hidden
  setActive(id, on) {
    const v = views.get(id);
    if (v) v.setActive(!!on);
  },
  // Flutter's own hit test says whether the mouse is over the view or over a popup drawn above
  // it; mouse input on the view counts only in the first case.
  setPointer(id, on) {
    const v = views.get(id);
    if (v) v.pointerOk = !!on;
  },
  // optsJson: {"points":[{"e":..,"n":..}], "radius": 300} (UTM 52N)
  preload(optsJson) {
    let o = {};
    try {
      o = optsJson ? JSON.parse(optsJson) : {};
    } catch (e) {
      o = {};
    }
    preloadAssets(o.points, o.radius).catch(() => {});
  },
};
window.dispatchEvent(new Event('ivis3d-ready'));
