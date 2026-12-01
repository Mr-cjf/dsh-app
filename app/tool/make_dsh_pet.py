#!/usr/bin/env python3
"""Builds the built-in `dsh-pet` pack (app/assets/pets/dsh-pet/) from code.

The pet is an original pixel-art terminal: a shell-panel head with a pair of
cursor eyes above a `>_` prompt, a status-lighted body, stubby legs and an
antenna lamp. Everything is drawn here block by block on a 64x64 logical
grid; there is no source image, no borrowed palette and no font.

Each animation is one row of square cells. The manifest follows `pack.json`
schema 1 and the app's import gate (`lib/pets/pet_pack.dart`,
`lib/pets/pet_pack_validator.dart`): integer canvas/scale/cells/frames and
`frameW == trunc(Float32(box.w) * scale)`. `contentBox` is the union of every
frame's drawn area, asserted during the build, so the stage's extents,
headroom and hit box cover the whole pack.

Run from `app/` (or anywhere: the output path is resolved from this file):

    python3 tool/make_dsh_pet.py

Writes pack.json and one PNG per animation into app/assets/pets/dsh-pet/.
Reproducible: no randomness, no timestamps, stable ordering, so re-running
rewrites byte-identical files.
"""

import json
import pathlib
import struct

from PIL import Image, ImageDraw

HERE = pathlib.Path(__file__).resolve().parent
OUT = HERE.parent / 'assets' / 'pets' / 'dsh-pet'

PACK_ID = 'dsh-pet'
NAME = '终端浮宠'

# One logical pixel is 2 sheet pixels: the art stays crisp when scaled up.
SCALE = 2
GRID = 64
FRAME = GRID * SCALE

OUTLINE = (206, 214, 226, 255)   # 1px halo: reads on light and dark desktops
SHELL = (54, 64, 78, 255)
SCREEN = (24, 30, 41, 255)
GLOW = (124, 232, 198, 255)      # cursor teal
GLOW_DIM = (78, 148, 128, 255)
WARN = (255, 198, 106, 255)
STAR = (255, 232, 150, 255)

EYE_OPEN = ('###', '###', '###', '###', '###')
EYE_BLINK = ('###',)
EYE_HALF = ('###', '###')
EYE_X = ('#.#', '.#.', '#.#')
EYE_HAPPY = ('.#.', '#.#')
EYE_O = ('###', '#.#', '#.#', '#.#', '###')
PROMPT = ('#..', '.#.', '..#', '.#.', '#..')
Z_SHAPE = ('###', '..#', '.#.', '#..', '###')
EXCLAIM = ('##', '##', '##', '..', '##')
STAR_SHAPE = ('.#.', '###', '.#.')


def shell(d, x, y, w, h, r=2, fill=SHELL, edge=OUTLINE):
    """A filled block with a 1px light halo, so it separates from any wallpaper."""
    if edge is not None:
        d.rounded_rectangle([x - 1, y - 1, x + w, y + h], radius=r + 1, fill=edge)
    d.rounded_rectangle([x, y, x + w - 1, y + h - 1], radius=r, fill=fill)


def glyph(d, x, y, rows, color):
    for j, row in enumerate(rows):
        for i, ch in enumerate(row):
            if ch != '.':
                d.point((x + i, y + j), fill=color)


def draw_pet(d, dy=0, dx=0, eye=EYE_OPEN, ex=0, lamp=GLOW, cursor=GLOW,
             legs=(0, 0), arm=0, extra=None):
    ox, oy = dx, dy
    # Antenna: a lamp over a thin stem.
    d.rectangle([ox + 30, oy + 1, ox + 32, oy + 3], fill=lamp)
    d.rectangle([ox + 31, oy + 3, ox + 32, oy + 9], fill=OUTLINE)
    # Head: a shell panel with a recessed screen.
    shell(d, ox + 15, oy + 9, 34, 26, r=3)
    d.rounded_rectangle([ox + 19, oy + 13, ox + 44, oy + 31], radius=2, fill=SCREEN)
    # Eyes, the prompt arrow and the blinking block cursor.
    glyph(d, ox + 26 + ex, oy + 16, eye, GLOW)
    glyph(d, ox + 35 + ex, oy + 16, eye, GLOW)
    glyph(d, ox + 21, oy + 25, PROMPT, GLOW_DIM)
    if cursor is not None:
        d.rectangle([ox + 27, oy + 27, ox + 28, oy + 28], fill=cursor)
    # Body with three status lights.
    shell(d, ox + 21, oy + 35, 22, 14, r=2)
    for i in range(3):
        d.rectangle([ox + 26 + i * 4, oy + 41, ox + 27 + i * 4, oy + 42],
                    fill=GLOW if i == 0 else GLOW_DIM)
    # Arms and legs.
    shell(d, ox + 17, oy + 36 + arm, 3, 8, r=1)
    shell(d, ox + 45, oy + 36 + arm, 3, 8, r=1)
    for x, off in ((24, legs[0]), (36, legs[1])):
        shell(d, ox + x, oy + 48 + off, 4, 7, r=1)
        shell(d, ox + x - 1, oy + 54 + off, 6, 3, r=1)
    if extra is not None:
        extra(d, ox, oy)


# --- extras, drawn relative to the pet's own offset -------------------------

def dots(n):
    def draw(d, ox, oy):
        for i in range(n):
            d.rectangle([ox + 38 + i * 3, oy + 4 - i, ox + 39 + i * 3, oy + 5 - i], fill=GLOW)
    return draw


def ball(x, y):
    def draw(d, ox, oy):
        shell(d, ox + x, oy + y, 5, 5, r=1, fill=WARN)
    return draw


def star(x, y):
    def draw(d, ox, oy):
        glyph(d, ox + x, oy + y, STAR_SHAPE, STAR)
    return draw


def exclaim(on):
    def draw(d, ox, oy):
        if on:
            glyph(d, ox + 44, oy + 2, EXCLAIM, WARN)
    return draw


def z(i):
    def draw(d, ox, oy):
        glyph(d, ox + 47, oy + 8 - i * 3, Z_SHAPE, GLOW)
    return draw


def broom(sx):
    def draw(d, ox, oy):
        x = ox + 47 + sx
        d.rectangle([x, oy + 34, x + 1, oy + 44], fill=OUTLINE)
        d.rectangle([x - 3, oy + 45, x + 4, oy + 48], fill=WARN)
    return draw


def carry(lift):
    def draw(d, ox, oy):
        shell(d, ox + 39, oy + 1 - lift, 7, 6, r=1, fill=WARN)
    return draw


def keyboard(on):
    def draw(d, ox, oy):
        if on:
            d.rectangle([ox + 26, oy + 44, ox + 33, oy + 45], fill=GLOW)
    return draw


# --- animation plans: [(draw_pet kwargs, frame ms), ...] --------------------

def plan_idle():
    return [
        (dict(dy=0, lamp=GLOW), 200),
        (dict(dy=0, lamp=GLOW_DIM), 200),
        (dict(dy=-1, lamp=GLOW), 200),
        (dict(dy=-1, lamp=GLOW_DIM), 200),
        (dict(dy=0, lamp=GLOW), 200),
        (dict(dy=0, lamp=GLOW_DIM, eye=EYE_BLINK), 200),
        (dict(dy=-1, lamp=GLOW), 200),
        (dict(dy=0, lamp=GLOW), 200),
    ]


def plan_idle_look():
    return [
        (dict(ex=-2), 350),
        (dict(ex=-2, dy=-1), 350),
        (dict(ex=0, lamp=GLOW_DIM), 350),
        (dict(ex=2), 350),
        (dict(ex=2, dy=-1), 350),
        (dict(ex=0), 350),
    ]


def plan_idle_blip():
    return [
        (dict(cursor=None), 220),
        (dict(lamp=GLOW_DIM), 220),
        (dict(dy=-1), 220),
        (dict(cursor=None, lamp=GLOW), 220),
        (dict(lamp=GLOW_DIM), 220),
        (dict(), 220),
    ]


def plan_thinking():
    return [
        (dict(ex=-1, cursor=None, extra=dots(1)), 220),
        (dict(ex=-1, extra=dots(1)), 220),
        (dict(ex=0, extra=dots(2)), 220),
        (dict(ex=0, dy=-1, extra=dots(2)), 220),
        (dict(ex=1, extra=dots(3)), 220),
        (dict(ex=1, dy=-1, extra=dots(3)), 220),
    ]


def plan_working():
    return [
        (dict(arm=-1, extra=keyboard(True)), 150),
        (dict(dy=-1, arm=-1, extra=keyboard(False)), 150),
        (dict(extra=keyboard(True)), 150),
        (dict(arm=-1, extra=keyboard(False)), 150),
        (dict(dy=-1, extra=keyboard(True)), 150),
        (dict(arm=-1, extra=keyboard(False)), 150),
    ]


def plan_juggling():
    return [
        (dict(extra=ball(16, 3)), 300),
        (dict(dy=-1, extra=ball(16, 1)), 300),
        (dict(extra=ball(42, 1)), 300),
        (dict(extra=ball(42, 3)), 300),
        (dict(dy=-1, extra=ball(16, 1)), 300),
        (dict(extra=ball(16, 3)), 300),
    ]


def plan_error():
    return [
        (dict(dy=-1, dx=-1, eye=EYE_X, lamp=WARN, cursor=None), 240),
        (dict(dy=1, dx=1, eye=EYE_X, lamp=WARN, cursor=WARN), 240),
        (dict(eye=EYE_X, lamp=WARN, cursor=None), 240),
        (dict(dy=-1, dx=-1, eye=EYE_X, lamp=WARN, cursor=WARN), 240),
        (dict(dy=1, dx=1, eye=EYE_X, lamp=WARN), 240),
        (dict(eye=EYE_X, lamp=WARN, cursor=None), 240),
    ]


def plan_happy():
    return [
        (dict(eye=EYE_HAPPY), 200),
        (dict(dy=-1, eye=EYE_HAPPY, extra=star(44, 3)), 200),
        (dict(dy=-1, eye=EYE_HAPPY, extra=star(46, 6)), 200),
        (dict(eye=EYE_HAPPY), 200),
        (dict(dy=-1, eye=EYE_HAPPY, extra=star(46, 6)), 200),
        (dict(eye=EYE_HAPPY, extra=star(44, 3)), 200),
    ]


def plan_notification():
    return [
        (dict(lamp=WARN, extra=exclaim(True)), 150),
        (dict(lamp=GLOW_DIM, extra=exclaim(False)), 150),
        (dict(dy=-1, lamp=WARN, extra=exclaim(True)), 150),
        (dict(lamp=WARN, extra=exclaim(True)), 150),
        (dict(lamp=GLOW_DIM, extra=exclaim(False)), 150),
        (dict(lamp=WARN, extra=exclaim(True)), 150),
    ]


def plan_sweeping():
    return [
        (dict(extra=broom(-2)), 200),
        (dict(dy=-1, extra=broom(-1)), 200),
        (dict(extra=broom(0)), 200),
        (dict(extra=broom(1)), 200),
        (dict(dy=-1, extra=broom(2)), 200),
        (dict(extra=broom(1)), 200),
    ]


def plan_carrying():
    return [
        (dict(legs=(0, -1), arm=-1, extra=carry(0)), 200),
        (dict(dy=-1, legs=(-1, 0), arm=-1, extra=carry(1)), 200),
        (dict(legs=(0, -1), arm=-1, extra=carry(0)), 200),
        (dict(legs=(-1, 0), arm=-1, extra=carry(0)), 200),
        (dict(dy=-1, legs=(0, -1), arm=-1, extra=carry(1)), 200),
        (dict(legs=(-1, 0), arm=-1, extra=carry(0)), 200),
    ]


def plan_sleeping():
    return [
        (dict(dy=1, eye=EYE_BLINK, cursor=None, lamp=GLOW_DIM, extra=z(0)), 500),
        (dict(dy=1, eye=EYE_BLINK, cursor=None, lamp=GLOW_DIM, extra=z(1)), 500),
        (dict(dy=1, eye=EYE_BLINK, cursor=None, lamp=GLOW_DIM, extra=z(2)), 500),
        (dict(dy=1, eye=EYE_BLINK, cursor=None, lamp=GLOW_DIM, extra=z(1)), 500),
    ]


def plan_waking():
    return [
        (dict(dy=1, eye=EYE_BLINK, cursor=None, lamp=GLOW_DIM), 160),
        (dict(dy=1, eye=EYE_BLINK, lamp=GLOW_DIM), 160),
        (dict(dy=1, eye=EYE_HALF, lamp=GLOW), 160),
        (dict(eye=EYE_OPEN, lamp=GLOW), 160),
        (dict(lamp=GLOW_DIM), 160),
    ]


def plan_roam():
    return [
        (dict(legs=(0, -1)), 140),
        (dict(dy=-1, legs=(-1, 0)), 140),
        (dict(legs=(0, -1)), 140),
        (dict(legs=(-1, 0)), 140),
        (dict(dy=-1, legs=(0, -1)), 140),
        (dict(legs=(-1, 0)), 140),
    ]


def plan_poke():
    return [
        (dict(eye=EYE_O), 110),
        (dict(dy=-2, eye=EYE_O), 110),
        (dict(dy=-1, dx=-1, eye=EYE_O), 110),
        (dict(eye=EYE_BLINK), 110),
        (dict(), 110),
    ]


def plan_tickle():
    return [
        (dict(eye=EYE_HAPPY), 100),
        (dict(dy=-1, eye=EYE_HAPPY), 100),
        (dict(eye=EYE_HAPPY), 100),
        (dict(dy=-1, eye=EYE_HAPPY), 100),
        (dict(eye=EYE_HAPPY), 100),
        (dict(dy=-1, eye=EYE_HAPPY), 100),
    ]


def plan_annoyed():
    """Tapped through a whole tickle: the screen lights a warning, the head shakes."""
    return [
        (dict(dx=-2, eye=EYE_HALF, lamp=WARN, cursor=WARN), 150),
        (dict(dx=2, eye=EYE_HALF, lamp=WARN, cursor=None), 150),
        (dict(dx=-2, eye=EYE_HALF, lamp=WARN, cursor=WARN), 150),
        (dict(dx=2, eye=EYE_HALF, lamp=WARN, cursor=None), 150),
        (dict(lamp=GLOW_DIM), 300),
    ]


def plan_drag():
    return [
        (dict(dy=-1, eye=EYE_O, legs=(2, 2)), 200),
        (dict(dy=-1, dx=1, eye=EYE_O, legs=(2, 2)), 200),
        (dict(dy=-1, eye=EYE_O, legs=(2, 2)), 200),
        (dict(dy=-1, dx=-1, eye=EYE_O, legs=(2, 2)), 200),
    ]


PLANS = [
    ('idle', plan_idle, True),
    ('idle-look', plan_idle_look, True),
    ('idle-blip', plan_idle_blip, True),
    ('thinking', plan_thinking, True),
    ('working', plan_working, True),
    ('juggling', plan_juggling, True),
    ('error', plan_error, True),
    ('happy', plan_happy, True),
    ('notification', plan_notification, True),
    ('sweeping', plan_sweeping, True),
    ('carrying', plan_carrying, True),
    ('sleeping', plan_sleeping, True),
    ('waking', plan_waking, False),
    ('roam', plan_roam, True),
    ('poke', plan_poke, False),
    ('tickle', plan_tickle, False),
    ('annoyed', plan_annoyed, False),
    ('drag', plan_drag, True),
]


def frame_image(kw):
    im = Image.new('RGBA', (GRID, GRID), (0, 0, 0, 0))
    draw_pet(ImageDraw.Draw(im), **kw)
    return im


def sheet_image(frames):
    grid = Image.new('RGBA', (GRID * len(frames), GRID), (0, 0, 0, 0))
    for i, im in enumerate(frames):
        grid.paste(im, (i * GRID, 0))
    return grid.resize((grid.width * SCALE, grid.height * SCALE), Image.NEAREST)


def kotlin_cell(value, scale):
    """trunc(Float32(Float32(value) * scale)) — the app's import geometry gate."""
    f = struct.unpack('<f', struct.pack('<f', float(value)))[0]
    f = struct.unpack('<f', struct.pack('<f', f * scale))[0]
    return int(f)


BOX = {'x': 0, 'y': 0, 'w': GRID, 'h': GRID}
# Union of every frame's art (x 12..54 including the annoyed shake and the
# broom), so the stage's extents and headroom cover the whole pack.
CONTENT = {'x': 12, 'y': 0, 'w': 42, 'h': 60}


def build():
    assert kotlin_cell(GRID, SCALE) == FRAME, 'frame size must equal trunc(Float32(box) * scale)'
    OUT.mkdir(parents=True, exist_ok=True)
    animations = {}
    art = None  # union of every frame's non-transparent box, logical px
    for name, plan, loop in PLANS:
        step = plan()
        frames = [frame_image(kw) for kw, _ in step]
        for im in frames:
            if (box := im.getbbox()) is not None:
                art = box if art is None else (
                    min(art[0], box[0]), min(art[1], box[1]),
                    max(art[2], box[2]), max(art[3], box[3]),
                )
        sheet = sheet_image(frames)
        assert sheet.width <= 4096 and sheet.height <= 4096, name
        sheet.save(OUT / f'{name}.png', optimize=True)
        animations[name] = {
            'sheet': f'{name}.png',
            'frameW': FRAME,
            'frameH': FRAME,
            'cols': len(frames),
            'box': dict(BOX),
            'loop': loop,
            'ms': sum(ms for _, ms in step),
            'frames': [{'i': i, 'ms': ms} for i, (_, ms) in enumerate(step)],
        }

    assert art is not None and (
        CONTENT['x'] <= art[0] and CONTENT['y'] <= art[1]
        and CONTENT['x'] + CONTENT['w'] >= art[2] and CONTENT['y'] + CONTENT['h'] >= art[3]
    ), f'contentBox {CONTENT} must cover every frame\'s art {art}'

    manifest = {
        'schema': 1,
        'id': PACK_ID,
        'name': NAME,
        'author': 'dsh-Go',
        'license': 'dsh-Go 内置原创像素形象，由 tool/make_dsh_pet.py 生成',
        'source': 'tool/make_dsh_pet.py',
        'pixelArt': True,
        'scale': SCALE,
        'canvas': {'w': GRID, 'h': GRID},
        'anchor': {'x': 32, 'baseline': 56},
        'contentBox': dict(CONTENT),
        'hitBoxes': {
            'default': dict(CONTENT),
            'wide': {'x': 8, 'y': 0, 'w': 48, 'h': 60},
            'sleeping': dict(CONTENT),
            'byAnim': {},
            'wideAnims': [],
            'sleepingAnims': ['sleeping'],
        },
        'animations': animations,
        'idlePool': {
            'everyMs': {'mean': 120000, 'min': 45000, 'max': 300000},
            'anims': [
                {'anim': 'idle-look', 'ms': 2100, 'weight': 1},
                {'anim': 'idle-blip', 'ms': 1320, 'weight': 1},
            ],
        },
        'states': {
            'idle': ['idle'],
            'thinking': ['thinking'],
            'working': ['working'],
            'juggling': ['juggling'],
            'error': ['error'],
            'attention': ['happy'],
            'notification': ['notification'],
            'sweeping': ['sweeping'],
            'carrying': ['carrying'],
            'sleeping': ['sleeping'],
            'waking': ['waking'],
            'roam': ['roam'],
        },
        'bonus': {},
        'timings': {
            'minDisplay': {
                'attention': 2400,
                'error': 1440,
                'sweeping': 1200,
                'notification': 1800,
                'carrying': 1200,
                'working': 1000,
                'thinking': 1000,
            },
            'autoReturn': {
                'attention': 2400,
                'error': 1440,
                'sweeping': 300000,
                'carrying': 1200,
            },
            'wakeMs': 800,
        },
        'reactions': {
            'tapLeft': 'poke',
            'tapRight': 'poke',
            'tickle': 'tickle',
            'annoyed': 'annoyed',
            'drag': 'drag',
        },
        'roam': {'anim': 'roam', 'faces': 'front'},
        'sleep': {'afterMs': 60000},
    }
    (OUT / 'pack.json').write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + '\n', encoding='utf-8'
    )
    return manifest


if __name__ == '__main__':
    manifest = build()
    print(f'wrote {OUT} ({len(manifest["animations"])} animations)')