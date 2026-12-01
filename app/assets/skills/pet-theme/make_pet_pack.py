#!/usr/bin/env python3
"""The pet-pack library: measures decoded frames and writes pack.json and its sheets.

Not a command-line tool any more: `pet_theme_convert.py` (the user-facing generator,
also shipped in assets/skills/pet-theme/) imports this module as library `T` and uses
`read_apng`, `measure`, `hit_boxes`, `write_anim`, `IDLE_EVERY_MS`, `dumps` and
`render_preview`. Needs Pillow and numpy.

Importable pieces:

* Decoding: read_apng / read_gif / downscale_exact / merge_repeats turn source art into
  (frames, durations) at a given scale.
* load_clawd: reads a Clawd on Desk theme (theme.json plus one APNG per animation in
  assets/) and returns its canvas, scale, animations and state mapping (states /
  workingTiers / jugglingTiers / idleAnimations / reactions / timings from theme.json).
  Scale: if every frame is an exact nearest-neighbour blow-up of a 1x frame
  (downscale, scale back up, compare pixel by pixel) it is 1x, otherwise N.
* Measuring: measure / hit_boxes.
* Writing: write_anim / anim_order / dumps write the sheets and pack.json.
* Preview: render_preview draws a contact sheet of a built pack.

Decisions (measured on every run, the build fails when an assumption breaks):

1. Storage. Per animation: crop to the union of its non-transparent pixels
   (rounded out to whole logical pixels: `box`), store each distinct frame once
   (`frames[].i` may repeat), pack the cells row-major in a grid at most 4096 px
   on a side (GPU texture limit on older phones). Fully transparent pixels are
   written as 0,0,0,0. A sheet with at most 256 RGBA colours is written as an
   indexed PNG with a tRNS table (lossless), otherwise as RGBA.
2. Anchor. `baseline` is the bottom edge of the lowest opaque (alpha >= 128) row,
   the mode over the base idle loop's frames: the feet line that sits on a perch.
   `x` is the opaque centroid averaged over the idle loop, rounded to 0.5.
   `contentBox` is the union of the idle loop's opaque pixels, rounded out to
   whole logical pixels: layout and size.
3. Hit boxes, measured on the logical grid (a cell is body when any of its pixels
   has alpha >= 128). Per frame the body is the largest 8-connected blob, so
   detached props (thought cloud, Zzz, notes, sparkles) never catch taps; per
   animation the body box covers the cells that are body for at least
   OCCUPANCY of its running time, so a flip's apex or a flying nightcap does not
   inflate it. `default` is the base idle's box, `sleeping` the sleeping
   animations'; an animation reaching more than WIDE_MARGIN past `default` is
   listed in `wideAnims` and widens `wide`; one reaching more than OWN_MARGIN
   past it, or covering less than VACATE of it (lifted by a drag), gets its own
   box in `byAnim` instead of inflating `wide` for everyone. An animation whose
   body spends more than 1 - CATCH of its time outside `default` (a flip) is wide
   too; the build fails if any animation's box catches less than CATCH.
4. Timings. A pack keeps the timings its mapping carries; notification has no
   autoReturn (it holds until the approval or question is dealt with,
   docs/design/pets.md section 12 #7). `loop: false` marks one-shots (waking and
   the tap / tickle reactions).

Format reference: docs/design/pets.md section 3.
"""
import json
import math
import os
import struct
from collections import Counter

import numpy as np
from PIL import Image, ImageDraw, ImageFont

MAX_SHEET = 4096          # px per sheet side
OPAQUE = 128              # alpha at or above which a pixel counts as body

# Clawd on Desk state names, in display order.
STATES = ['idle', 'thinking', 'working', 'juggling', 'error', 'attention', 'notification',
          'sweeping', 'carrying', 'sleeping', 'waking', 'roam']
REACTIONS = ['tapLeft', 'tapRight', 'tickle', 'drag']

HOLDING = ['notification']    # held until resolved: never in autoReturn
VARIANT_LOOPS = 2         # an idlePool entry plays this many loops, then back to the base idle
IDLE_EVERY_MS = {'mean': 120000, 'min': 45000, 'max': 300000}
SLEEP_AFTER_MS = 60000

# Hit boxes (decision 3).
OCCUPANCY = 0.25
WIDE_MARGIN = 2
OWN_MARGIN = 8
VACATE = 0.5
CATCH = 0.9               # every animation's hit box holds at least this share of its body


class BuildError(Exception):
    pass


def check(cond, msg):
    if not cond:
        raise BuildError(msg)


# ---------------------------------------------------------------- decoding


def clean(a):
    """RGBA uint8 copy with every fully transparent pixel set to 0,0,0,0."""
    a = np.array(a, dtype=np.uint8, copy=True)
    a[a[..., 3] == 0] = 0
    return a


def read_text(path):
    with open(path, encoding='utf-8') as fh:
        return fh.read()


def read_rgba(path):
    with Image.open(path) as im:
        return np.asarray(im.convert('RGBA'))


def png_chunks(path):
    with open(path, 'rb') as fh:
        data = fh.read()
    check(data[:8] == b'\x89PNG\r\n\x1a\n', f'{path}: not a PNG')
    p = 8
    while p < len(data):
        (n,) = struct.unpack('>I', data[p:p + 4])
        yield data[p + 4:p + 8], data[p + 8:p + 8 + n]
        p += 12 + n


def apng_delays(path):
    """Per-frame delay in ms from the fcTL chunks (delay_num / delay_den, den 0 = 100)."""
    out = []
    for ctype, body in png_chunks(path):
        if ctype == b'fcTL':
            num, den = struct.unpack('>HH', body[20:24])
            ms = 1000 * num / (den or 100)
            check(ms == int(ms) and ms > 0, f'{path}: delay {num}/{den} is not a whole ms')
            out.append(int(ms))
    return out


def read_apng(path):
    delays = apng_delays(path)
    frames = []
    with Image.open(path) as im:
        n = getattr(im, 'n_frames', 1)
        check(n == len(delays), f'{path}: {n} frames but {len(delays)} fcTL chunks')
        for i in range(n):
            im.seek(i)
            frames.append(clean(np.asarray(im.convert('RGBA'))))
    return frames, delays


def read_gif(path):
    frames, durs = [], []
    with Image.open(path) as im:
        for i in range(getattr(im, 'n_frames', 1)):
            im.seek(i)
            durs.append(int(im.info['duration']))
            frames.append(clean(np.asarray(im.convert('RGBA'))))
    return frames, durs


def downscale_exact(a, f):
    """The 1x frame if `a` is an exact f x nearest-neighbour blow-up of one, else None."""
    small = a[::f, ::f]
    return small if np.array_equal(np.repeat(np.repeat(small, f, 0), f, 1), a) else None


def merge_repeats(frames, durs):
    """Collapse consecutive identical frames, summing their durations (what a GIF does)."""
    mf, md = [], []
    for f, d in zip(frames, durs):
        if mf and np.array_equal(mf[-1], f):
            md[-1] += d
        else:
            mf.append(f)
            md.append(d)
    return mf, md


# ---------------------------------------------------------------- sources


def load_clawd(src, meta):
    """Clawd on Desk theme -> (canvas, scale, anims, mapping)."""
    root = os.path.join(src, meta['dir'])
    theme = json.loads(read_text(os.path.join(root, 'theme.json')))
    vb = theme['viewBox']
    cw, ch = int(vb['width']), int(vb['height'])
    stem = lambda f: os.path.splitext(f)[0]

    files = sorted(f for f in os.listdir(os.path.join(root, 'assets')) if f.endswith('.apng'))
    anims, factor = {}, None
    for f in files:
        frames, delays = read_apng(os.path.join(root, 'assets', f))
        h, w = frames[0].shape[:2]
        check(w % cw == 0 and h % ch == 0 and w // cw == h // ch,
              f'{f}: {w}x{h} is not a whole multiple of the {cw}x{ch} viewBox')
        check(factor in (None, w // cw), f'{f}: export scale differs from the other files')
        factor = w // cw
        check(all(fr.shape == frames[0].shape for fr in frames), f'{f}: frame sizes differ')
        anims[stem(f)] = dict(frames=frames, durs=delays, source=f)

    # Decision 1: store at 1x only when that is lossless for every frame of every file.
    lossless = all(downscale_exact(fr, factor) is not None
                   for a in anims.values() for fr in a['frames'])
    scale = 1 if lossless else factor
    if lossless:
        for a in anims.values():
            a['frames'] = [downscale_exact(fr, factor) for fr in a['frames']]

    # Decision 2: the base idle loop replaces idle-follow.svg.
    idle_files = [stem(x['file']) for x in theme.get('idleAnimations', [])]
    base_idle = 'idle' if 'idle' in anims else idle_files[0]
    states = {}
    for s in STATES:
        names = [base_idle if f.endswith('.svg') else stem(f) for f in theme['states'].get(s, [])]
        check(names, f'theme has no animation for state {s}')
        states[s] = names
    idle_pool = []
    for x in theme.get('idleAnimations', []):
        n = stem(x['file'])
        if n != base_idle:
            check(int(x['duration']) == VARIANT_LOOPS * sum(anims[n]['durs']),
                  f'idleAnimations {n}: {x["duration"]} ms is not {VARIANT_LOOPS} loops')
            idle_pool.append({'anim': n, 'ms': int(x['duration']), 'weight': 1})

    tiers = {}
    for key, s in (('workingTiers', 'working'), ('jugglingTiers', 'juggling')):
        if theme.get(key):
            tiers[s] = [{'min': t['minSessions'], 'anim': stem(t['file'])} for t in theme[key]]

    r = theme['reactions']
    reactions = {
        'tapLeft': stem(r['clickLeft']['file']),
        'tapRight': stem(r['clickRight']['file']),
        'tickle': stem(r['double']['files'][0]),
        'drag': stem(r['drag']['file']),
    }

    tm = theme['timings']
    timings = {'minDisplay': dict(tm['minDisplay']),
               'autoReturn': {s: ms for s, ms in tm['autoReturn'].items() if s not in HOLDING},
               'wakeMs': int(tm.get('wakeDuration', sum(anims[states['waking'][0]]['durs'])))}
    # Reaction durations in theme.json are one loop of the file (they are one-shots).
    for key, rk in (('clickLeft', 'tapLeft'), ('clickRight', 'tapRight'), ('double', 'tickle')):
        if 'duration' in r[key]:
            check(int(r[key]['duration']) == sum(anims[reactions[rk]]['durs']),
                  f'reaction {key}: duration is not one loop')
    # roamFlipAssets: the art faces left and is mirrored to walk right.
    check(meta['faces'] in ('left', 'right') if theme.get('roamFlipAssets') else True,
          'roamFlipAssets needs faces left or right')

    mapping = dict(
        states=states, tiers=tiers, reactions=reactions, timings=timings,
        idle_pool=idle_pool, bonus={},
        roam={'anim': states['roam'][0], 'faces': meta['faces']},
        sleep={'afterMs': int(tm.get('mouseSleepTimeout', SLEEP_AFTER_MS))},
        base_idle=base_idle,
        clawd_layout=theme.get('layout', {}),
        clawd_hit=dict(boxes=theme.get('hitBoxes', {}), wide=theme.get('wideHitboxFiles', []),
                       sleeping=theme.get('sleepingHitboxFiles', []),
                       files=theme.get('fileHitBoxes', {})),
    )
    one_shot = {states['waking'][0], reactions['tapLeft'], reactions['tapRight'],
                reactions['tickle']}
    for n, a in anims.items():
        a['loop'] = n not in one_shot
    # theme.json's wake duration and reaction durations are one loop of the file.
    if 'wakeDuration' in tm:
        check(sum(anims[states['waking'][0]]['durs']) == tm['wakeDuration'],
              'wakeDuration is not one loop of the waking animation')
    return (cw, ch), scale, factor, anims, mapping


# ---------------------------------------------------------------- measuring


def ground(fr, scale):
    """Bottom edge (logical px) of the lowest opaque row, or None for an empty frame."""
    ys = np.nonzero((fr[..., 3] >= OPAQUE).any(axis=1))[0]
    return (int(ys[-1]) + 1) / scale if len(ys) else None


def mode(values):
    """Most common value; a tie goes to the smallest (the higher line: rest, not the bob)."""
    c = Counter(v for v in values if v is not None)
    best = max(c.values())
    return min(v for v, k in c.items() if k == best)


def measure(anims, scale, base_idle):
    idle = anims[base_idle]['frames']
    baseline = mode(ground(f, scale) for f in idle)
    xs = []
    union = np.zeros(idle[0].shape[:2], bool)
    for f in idle:
        m = f[..., 3] >= OPAQUE
        union |= m
        xs.append((np.nonzero(m)[1] + 0.5).mean() / scale)
    ax = round(float(np.mean(xs)) * 2) / 2
    ys, xs_ = np.nonzero(union)
    box = dict(x=int(xs_.min() // scale), y=int(ys.min() // scale))
    box['w'] = int(math.ceil((xs_.max() + 1) / scale)) - box['x']
    box['h'] = int(math.ceil((ys.max() + 1) / scale)) - box['y']
    # Per animation: frames standing exactly on the baseline, and the deepest dip below it
    # (tilted body corners, a squash, a bob: authored, not an offset).
    contact = {}
    for n, a in anims.items():
        g = [ground(f, scale) for f in a['frames']]
        contact[n] = (sum(1 for v in g if v == baseline), len(g),
                      max(0.0, max(v for v in g if v is not None) - baseline))
    return dict(anchor={'x': num(ax), 'baseline': num(baseline)}, contentBox=box, contact=contact)


def num(v):
    v = float(v)
    return int(v) if v.is_integer() else round(v, 2)


def body_cells(fr, scale):
    """The largest 8-connected blob of opaque logical cells (a cell is opaque when any of
    its scale x scale pixels has alpha >= OPAQUE), as a bool grid."""
    h, w = fr.shape[0] // scale, fr.shape[1] // scale
    grid = (fr[..., 3] >= OPAQUE).reshape(h, scale, w, scale).any(axis=(1, 3))
    seen = np.zeros_like(grid)
    best = []
    for y0, x0 in zip(*np.nonzero(grid)):
        if seen[y0, x0]:
            continue
        seen[y0, x0] = True
        stack, blob = [(int(y0), int(x0))], []
        while stack:
            y, x = stack.pop()
            blob.append((y, x))
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    ny, nx = y + dy, x + dx
                    if 0 <= ny < h and 0 <= nx < w and grid[ny, nx] and not seen[ny, nx]:
                        seen[ny, nx] = True
                        stack.append((ny, nx))
        if len(blob) > len(best):
            best = blob
    out = np.zeros_like(grid)
    for y, x in best:
        out[y, x] = True
    return out


def body_box(anim, scale):
    """Box of the cells that are body for at least OCCUPANCY of the animation's time,
    and the occupancy grid itself (share of time each cell is body)."""
    cache, occ = {}, None
    for fr, ms in zip(anim['frames'], anim['durs']):
        k = fr.tobytes()
        if k not in cache:
            cache[k] = body_cells(fr, scale)
        b = cache[k] * ms
        occ = b if occ is None else occ + b
    occ = occ / sum(anim['durs'])
    ys, xs = np.nonzero(occ >= OCCUPANCY)
    return {'x': int(xs.min()), 'y': int(ys.min()),
            'w': int(xs.max()) + 1 - int(xs.min()), 'h': int(ys.max()) + 1 - int(ys.min())}, occ


def catches(b, occ):
    """Share of an animation's body (cells x time) inside box b."""
    return occ[b['y']:b['y'] + b['h'], b['x']:b['x'] + b['w']].sum() / occ.sum()


def union_box(boxes):
    x0 = min(b['x'] for b in boxes)
    y0 = min(b['y'] for b in boxes)
    x1 = max(b['x'] + b['w'] for b in boxes)
    y1 = max(b['y'] + b['h'] for b in boxes)
    return {'x': x0, 'y': y0, 'w': x1 - x0, 'h': y1 - y0}


def reach(b, d):
    """How far (logical px) box b reaches past box d on its farthest side."""
    return max(d['x'] - b['x'], b['x'] + b['w'] - d['x'] - d['w'],
               d['y'] - b['y'], b['y'] + b['h'] - d['y'] - d['h'], 0)


def covered(b, d):
    """Share of box d that box b covers."""
    w = min(b['x'] + b['w'], d['x'] + d['w']) - max(b['x'], d['x'])
    h = min(b['y'] + b['h'], d['y'] + d['h']) - max(b['y'], d['y'])
    return max(0, w) * max(0, h) / (d['w'] * d['h'])


def hit_boxes(anims, scale, mapping, order):
    """Clawd's three classes plus per-animation overrides, all measured (decision 5)."""
    measured = {n: body_box(anims[n], scale) for n in order}
    boxes = {n: b for n, (b, _) in measured.items()}
    default = boxes[mapping['base_idle']]
    sleeping_anims = [n for n in order if n in mapping['states']['sleeping']]
    wide_anims, by_anim = [], {}
    for n in order:
        if n == mapping['base_idle'] or n in sleeping_anims:
            continue
        b, occ = measured[n]
        if covered(b, default) < VACATE or reach(b, default) > OWN_MARGIN:
            by_anim[n] = b
        elif reach(b, default) > WIDE_MARGIN or catches(default, occ) < CATCH:
            wide_anims.append(n)
    hits = {
        'default': default,
        'wide': union_box([default] + [boxes[n] for n in wide_anims]),
        'sleeping': union_box([boxes[n] for n in sleeping_anims]) if sleeping_anims else default,
        'byAnim': by_anim,
        'wideAnims': wide_anims,
        'sleepingAnims': sleeping_anims,
    }
    for n in order:
        box = (by_anim.get(n) or (hits['sleeping'] if n in sleeping_anims else None)
               or (hits['wide'] if n in wide_anims else default))
        share = catches(box, measured[n][1])
        check(share >= CATCH, f'{n}: its hit box catches only {share:.0%} of the body')
    return hits, boxes


# ---------------------------------------------------------------- writing


def anim_box(frames, scale):
    """Union of non-transparent pixels, rounded out to whole logical px: (x, y, w, h) logical."""
    union = np.zeros(frames[0].shape[:2], bool)
    for f in frames:
        union |= f[..., 3] > 0
    ys, xs = np.nonzero(union)
    check(len(xs), 'animation is fully transparent')
    x0, y0 = int(xs.min() // scale), int(ys.min() // scale)
    x1, y1 = int(math.ceil((xs.max() + 1) / scale)), int(math.ceil((ys.max() + 1) / scale))
    return x0, y0, x1 - x0, y1 - y0


def save_png(a, path):
    """Lossless PNG: indexed + tRNS when the image has at most 256 RGBA colours."""
    flat = a.reshape(-1, 4)
    colors, inverse = np.unique(flat, axis=0, return_inverse=True)
    if len(colors) <= 256:
        im = Image.fromarray(inverse.reshape(a.shape[:2]).astype(np.uint8), 'P')
        im.putpalette(colors[:, :3].astype(np.uint8).tobytes())
        im.save(path, optimize=True, transparency=colors[:, 3].astype(np.uint8).tobytes())
    else:
        Image.fromarray(a, 'RGBA').save(path, optimize=True)
    back = read_rgba(path)
    check(np.array_equal(back, a), f'{path}: PNG round trip is not lossless')


def write_anim(name, anim, scale, out_dir):
    frames = anim['frames']
    bx, by, bw, bh = anim_box(frames, scale)
    fw, fh = bw * scale, bh * scale
    cells, index, seq = [], {}, []
    for f in frames:
        c = np.ascontiguousarray(f[by * scale:by * scale + fh, bx * scale:bx * scale + fw])
        k = c.tobytes()
        if k not in index:
            index[k] = len(cells)
            cells.append(c)
        seq.append(index[k])
    n = len(cells)
    max_cols = MAX_SHEET // fw
    check(max_cols >= 1, f'{name}: a {fw} px frame does not fit a {MAX_SHEET} px sheet')
    rows = math.ceil(n / max_cols)
    cols = math.ceil(n / rows)
    check(rows * fh <= MAX_SHEET, f'{name}: {rows} rows of {fh} px exceed {MAX_SHEET} px')
    sheet = np.zeros((rows * fh, cols * fw, 4), np.uint8)
    for i, c in enumerate(cells):
        r, k = divmod(i, cols)
        sheet[r * fh:(r + 1) * fh, k * fw:(k + 1) * fw] = c
    file = f'{name}.png'
    save_png(sheet, os.path.join(out_dir, file))
    return {
        'sheet': file, 'frameW': fw, 'frameH': fh, 'cols': cols,
        'box': {'x': bx, 'y': by, 'w': bw, 'h': bh},
        'loop': anim['loop'],
        'ms': sum(anim['durs']),
        'frames': [{'i': i, 'ms': d} for i, d in zip(seq, anim['durs'])],
    }


def anim_order(mapping, names):
    """States first (in STATES order, each followed by its idle pool / tiers / bonus),
    then reactions, then anything left."""
    order = []
    for s in STATES:
        order += mapping['states'][s]
        if s == 'idle':
            order += [x['anim'] for x in mapping['idle_pool']]
        order += [t['anim'] for t in mapping['tiers'].get(s, [])]
        order += mapping['bonus'].get(s, {}).get('anims', [])
    order += [mapping['reactions'][r] for r in REACTIONS]
    order += sorted(names)
    seen = []
    for n in order:
        if n in names and n not in seen:
            seen.append(n)
    return seen


def dumps(obj, indent=0):
    """JSON with one animation (and its frame list) per few lines."""
    pad = '  ' * indent
    compact = json.dumps(obj, ensure_ascii=False, separators=(', ', ': '))
    if not isinstance(obj, (dict, list)) or len(compact) <= 96 or (
            isinstance(obj, list) and obj and all(isinstance(x, dict) and 'i' in x for x in obj)) or (
            isinstance(obj, list) and all(isinstance(x, str) for x in obj)):
        return compact
    if isinstance(obj, list):
        inner = ',\n'.join(pad + '  ' + dumps(x, indent + 1) for x in obj)
        return '[\n' + inner + '\n' + pad + ']'
    inner = ',\n'.join(f'{pad}  {json.dumps(k, ensure_ascii=False)}: {dumps(v, indent + 1)}'
                       for k, v in obj.items())
    return '{\n' + inner + '\n' + pad + '}'


# ---------------------------------------------------------------- preview


def load_font(size):
    for p in ('/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc',
              '/usr/share/fonts/noto/NotoSans-Regular.ttf',
              '/usr/share/fonts/TTF/DejaVuSans.ttf'):
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def pack_frames(pack, pack_dir, name):
    """Full-canvas RGBA frames of one animation, rebuilt from the written sheet."""
    a = pack['animations'][name]
    s = pack['scale']
    sheet = read_rgba(os.path.join(pack_dir, a['sheet']))
    W, H = pack['canvas']['w'] * s, pack['canvas']['h'] * s
    out = []
    for f in a['frames']:
        r, c = divmod(f['i'], a['cols'])
        cell = sheet[r * a['frameH']:(r + 1) * a['frameH'], c * a['frameW']:(c + 1) * a['frameW']]
        full = np.zeros((H, W, 4), np.uint8)
        x, y = a['box']['x'] * s, a['box']['y'] * s
        full[y:y + a['frameH'], x:x + a['frameW']] = cell
        out.append(full)
    return out


def roles(pack, name):
    out = [s for s, names in pack['states'].items() if name in names]
    out += ['idlePool' for x in pack['idlePool']['anims'] if x['anim'] == name]
    for s, ts in pack['tiers'].items():
        out += [f'{s} ≥{t["min"]}' for t in ts if t['anim'] == name]
    out += [f'{s} bonus' for s, b in pack['bonus'].items() if name in b['anims']]
    out += [f'reaction {r}' for r, n in pack['reactions'].items() if n == name]
    return out


def hit_box_of(pack, name):
    """The hit box an animation uses: byAnim, then sleeping, then wide, then default."""
    h = pack['hitBoxes']
    if name in h['byAnim']:
        return h['byAnim'][name], 'byAnim'
    if name in h['sleepingAnims']:
        return h['sleeping'], 'sleeping'
    if name in h['wideAnims']:
        return h['wide'], 'wide'
    return h['default'], 'default'


def render_preview(pack, pack_dir, out_png, zoom, per_row=24):
    s = pack['scale']
    cw, ch = pack['canvas']['w'], pack['canvas']['h']
    fw, fh = cw * zoom, ch * zoom
    resample = Image.NEAREST if zoom % s == 0 else Image.BOX
    gap, cap, head = 6, 20, 34
    f_title, f_head, f_cap = load_font(26), load_font(20), load_font(14)
    names = list(pack['animations'])
    cols = min(per_row, max(len(pack['animations'][n]['frames']) for n in names))
    width = 16 + cols * (fw + gap)
    blocks = []
    for n in names:
        k = len(pack['animations'][n]['frames'])
        rows = math.ceil(k / cols)
        blocks.append((n, rows))
    height = 70 + sum(head + r * (fh + cap + gap) + 10 for _, r in blocks)
    img = Image.new('RGBA', (width, height), (250, 250, 252, 255))
    d = ImageDraw.Draw(img)
    a0 = pack['anchor']
    how = '最近邻放大' if resample == Image.NEAREST else 'BOX 缩小'
    d.text((16, 12), f'{pack["name"]}  ·  {pack["id"]}  ·  scale {s}  ·  canvas {cw}×{ch}  ·  '
                     f'预览 {zoom} px/逻辑像素（{how}）', fill=(20, 22, 40), font=f_title)
    d.text((16, 42), f'anchor x {a0["x"]}  baseline {a0["baseline"]}  ·  contentBox {pack["contentBox"]}'
                     f'  ·  红线 = baseline，红点 = anchor.x，橙框 = 这段动画的命中框',
           fill=(90, 94, 120), font=f_cap)
    # checkerboard tile
    chk = np.zeros((fh, fw, 4), np.uint8)
    yy, xx = np.mgrid[0:fh, 0:fw]
    on = ((yy // 8 + xx // 8) % 2).astype(bool)
    chk[...] = (226, 229, 240, 255)
    chk[on] = (246, 247, 252, 255)
    checker = Image.fromarray(chk, 'RGBA')
    by_ = int(round(a0['baseline'] * zoom))
    ax_ = int(round(a0['x'] * zoom))
    y = 70
    for n, rows in blocks:
        a = pack['animations'][n]
        stored = len(set(f['i'] for f in a['frames']))
        loop = 'loop' if a['loop'] else 'once'
        hb, hk = hit_box_of(pack, n)
        d.text((16, y + 4), f'{n}', fill=(20, 22, 40), font=f_head)
        tx = 16 + d.textlength(n, font=f_head) + 14
        d.text((tx, y + 7), f'{"  ·  ".join(roles(pack, n)) or "—"}   |   {len(a["frames"])} 帧'
                            f'（存 {stored}）  ·  {a["ms"]} ms  ·  {loop}  ·  命中框 {hk}',
               fill=(63, 91, 216), font=f_cap)
        y += head
        for k, fr in enumerate(pack_frames(pack, pack_dir, n)):
            r, c = divmod(k, cols)
            x0, y0 = 16 + c * (fw + gap), y + r * (fh + cap + gap)
            tile = checker.copy()
            tile.alpha_composite(Image.fromarray(fr, 'RGBA').resize((fw, fh), resample))
            td = ImageDraw.Draw(tile)
            td.rectangle([hb['x'] * zoom, hb['y'] * zoom, (hb['x'] + hb['w']) * zoom - 1,
                          (hb['y'] + hb['h']) * zoom - 1], outline=(240, 130, 0, 200))
            td.line([(0, by_), (fw, by_)], fill=(230, 40, 60, 200))
            td.ellipse([ax_ - 2, by_ - 2, ax_ + 2, by_ + 2], fill=(230, 40, 60, 255))
            img.paste(tile, (x0, y0))
            f = a['frames'][k]
            d.text((x0 + 2, y0 + fh + 2), f'{k + 1}  {f["ms"]}ms', fill=(70, 74, 100), font=f_cap)
        y += rows * (fh + cap + gap) + 10
    os.makedirs(os.path.dirname(out_png), exist_ok=True)
    img.convert('RGB').save(out_png, optimize=True)
    return out_png
