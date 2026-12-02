package io.github.ccch1mneyyy.dsh_app.pet

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.zip.Inflater
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor

/**
 * The alpha of a bundled sheet — 8-bit RGBA (dsh-pet) or a palette with a tRNS table (older packs) —
 * decoded by hand: unit tests compile against android.jar, without javax.imageio.
 */
private class PaletteAlpha(val width: Int, val height: Int, private val alpha: ByteArray) {
    fun alpha(x: Int, y: Int): Int = alpha[y * width + x].toInt() and 0xff

    companion object {
        fun read(file: File): PaletteAlpha {
            val d = file.readBytes()
            fun int(at: Int) = ((d[at].toInt() and 0xff) shl 24) or ((d[at + 1].toInt() and 0xff) shl 16) or
                ((d[at + 2].toInt() and 0xff) shl 8) or (d[at + 3].toInt() and 0xff)
            var w = 0
            var h = 0
            var depth = 0
            var colorType = 0
            var trns = ByteArray(0)
            val idat = ByteArrayOutputStream()
            var i = 8
            while (i < d.size) {
                val n = int(i)
                when (String(d, i + 4, 4, Charsets.US_ASCII)) {
                    "IHDR" -> {
                        w = int(i + 8)
                        h = int(i + 12)
                        depth = d[i + 16].toInt()
                        colorType = d[i + 17].toInt()
                        check((colorType == 3 || (colorType == 6 && depth == 8)) && d[i + 20].toInt() == 0) {
                            "${file.name}: not a plain palette or 8-bit RGBA PNG"
                        }
                    }
                    "tRNS" -> trns = d.copyOfRange(i + 8, i + 8 + n)
                    "IDAT" -> idat.write(d, i + 8, n)
                }
                i += 12 + n
            }
            val bpp = if (colorType == 6) 4 else 1
            val stride = if (colorType == 6) w * 4 else (w * depth + 7) / 8
            val raw = ByteArray(h * (stride + 1))
            Inflater().run {
                setInput(idat.toByteArray())
                var got = 0
                while (got < raw.size && !finished()) got += inflate(raw, got, raw.size - got)
                end()
            }
            val out = ByteArray(w * h)
            var prev = ByteArray(stride)
            for (y in 0 until h) {
                val row = raw.copyOfRange(y * (stride + 1) + 1, (y + 1) * (stride + 1))
                val filter = raw[y * (stride + 1)].toInt()
                for (x in 0 until stride) {
                    val a = if (x >= bpp) row[x - bpp].toInt() and 0xff else 0
                    val b = prev[x].toInt() and 0xff
                    val c = if (x >= bpp) prev[x - bpp].toInt() and 0xff else 0
                    val add = when (filter) {
                        1 -> a
                        2 -> b
                        3 -> (a + b) / 2
                        4 -> {
                            val p = a + b - c
                            val pa = abs(p - a)
                            val pb = abs(p - b)
                            val pc = abs(p - c)
                            if (pa <= pb && pa <= pc) a else if (pb <= pc) b else c
                        }
                        else -> 0
                    }
                    row[x] = ((row[x].toInt() and 0xff) + add).toByte()
                }
                for (x in 0 until w) {
                    out[y * w + x] = if (colorType == 6) {
                        row[x * 4 + 3]
                    } else {
                        val index = if (depth == 8) {
                            row[x].toInt() and 0xff
                        } else {
                            val perByte = 8 / depth
                            val shift = 8 - depth * (x % perByte + 1)
                            ((row[x / perByte].toInt() and 0xff) shr shift) and ((1 shl depth) - 1)
                        }
                        if (index < trns.size) trns[index] else 0xff.toByte()
                    }
                }
                prev = row
            }
            return PaletteAlpha(w, h, out)
        }
    }
}


/**
 * The out-of-app window's frames (rest, held around the lifted pose, grown around every animation
 * that reaches past rest), where they are touched, and their placement.
 */
class PetFramesTest {
    private fun packDir(id: String): File? =
        generateSequence(File("").absoluteFile) { it.parentFile }
            .flatMap { sequenceOf(File(it, "app/assets/pets/$id"), File(it, "assets/pets/$id")) }
            .firstOrNull { File(it, "pack.json").isFile }

    private fun shipped(id: String): PetPack {
        val dir = packDir(id)
        assertNotNull("bundled pack $id", dir)
        return PetPack.parse(File(dir, "pack.json").readText())
    }

    /** Every bundled pack: each directory under assets/pets with a pack.json. */
    private val packs: List<String> by lazy {
        val root = packDir("dsh-pet")?.parentFile
        assertNotNull("bundled packs", root)
        root!!.listFiles().orEmpty().filter { File(it, "pack.json").isFile }.map { it.name }.sorted().also {
            assertTrue("bundled dsh-pet: $it", it.contains("dsh-pet"))
        }
    }

    private fun frames(p: PetPack, size: String = "medium", density: Float = 2.75f) =
        PetFrames.of(p, p.windowBox(), p.screenScale(PetSize.fromName(size), density))

    /** What the out-of-app pet may show, but the drag pose (held): every state's, tier's, bonus, idle action and reaction; not roam's. */
    private fun shownAnims(p: PetPack) =
        p.usedAnimations(skipStates = setOf("roam")).map { p.animations.getValue(it) }.filter { it.name != p.reaction("drag")?.name }

    /** Per pack and animation: the visible pixels of all its frames, in cell (sheet) px, [l, t, r, b). */
    private val opaqueCache = HashMap<String, IntArray>()

    private fun opaque(id: String, a: PetAnimation): IntArray = opaqueCache.getOrPut("$id/${a.name}") {
        val sheet = PaletteAlpha.read(File(packDir(id), a.sheet))
        val b = intArrayOf(Int.MAX_VALUE, Int.MAX_VALUE, Int.MIN_VALUE, Int.MIN_VALUE)
        for (cell in a.frames.map { it.cell }.toSet()) {
            val ox = (cell % a.cols) * a.frameW
            val oy = (cell / a.cols) * a.frameH
            assertTrue("$id ${a.name} cell $cell inside ${a.sheet}", ox + a.frameW <= sheet.width && oy + a.frameH <= sheet.height)
            for (y in 0 until a.frameH) for (x in 0 until a.frameW) {
                if (sheet.alpha(ox + x, oy + y) == 0) continue
                b[0] = minOf(b[0], x)
                b[1] = minOf(b[1], y)
                b[2] = maxOf(b[2], x + 1)
                b[3] = maxOf(b[3], y + 1)
            }
        }
        assertTrue("$id ${a.name} draws something", b[2] > b[0])
        b
    }

    /**
     * Against the art itself: the visible pixels of every frame of [a], in physical px around the
     * rest origin, as PetView's drawBitmap(src, dst) scales the cell into [PetFrames.cell].
     */
    private fun drawn(id: String, a: PetAnimation, f: PetFrames): FramePx {
        val dst = f.cell(a)
        val o = opaque(id, a)
        val sx = dst.width.toDouble() / a.frameW
        val sy = dst.height.toDouble() / a.frameH
        // Outwards to whole pixels (a pixel partly covered is drawn), past float noise on exact edges.
        fun out(v: Double, up: Boolean) = (if (up) ceil(v - 1e-6) else floor(v + 1e-6)).toInt()
        return FramePx(
            out(dst.left + o[0] * sx, false), out(dst.top + o[1] * sy, false),
            out(dst.left + o[2] * sx, true), out(dst.top + o[3] * sy, true),
        )
    }

    // A 1080×2400 phone: 96 px status bar, 63 px gesture bar (as EdgeSnapTest).
    private val portrait = SafeArea(1080, 2400, left = 0, top = 96, right = 0, bottom = 63)

    /** A pack whose drag cell is already the whole canvas: picked up, nothing has to grow. */
    @Test fun heldKeepsTheWholeCanvasWhilePickedUp() {
        val p = shipped("dsh-pet")
        val drag = p.reaction("drag")!!
        assertEquals("drag", drag.name)
        // The wide hit box (8, 0, 48 × 60) with the idle cell (0, 0, 64 × 64) union to the canvas.
        assertEquals(PetBox(0f, 0f, 64f, 64f), p.windowBox())
        // Medium on a 2.75 phone: 2 whole px per art px.
        val f = frames(p)
        assertEquals(FramePx(0, 0, 128, 128), f.rest)
        assertEquals(FramePx(0, 0, 128, 128), f.cell(drag))
        assertTrue(f.rest.contains(f.cell(drag)))
        assertEquals(FramePx(0, 0, 128, 128), f.held)
        assertEquals(f.rest, f.held)
    }

    /**
     * The bug (群友, 11-01): out of the app, thinking's cloud and juggling's notes and props were cut
     * off. dsh-pet draws every animation inside its own cell, so both are whole at rest.
     */
    @Test fun thinkingAndJugglingAreWholeAtRest() {
        val p = shipped("dsh-pet")
        val f = frames(p)
        assertEquals(FramePx(0, 0, 128, 128), f.rest)
        // thinking and juggling never reach past the canvas: 14, 0 to 50 × 58 art px of the cell.
        assertEquals(FramePx(28, 0, 100, 116), drawn("dsh-pet", p.primary("thinking", 0), f))
        assertEquals(FramePx(28, 0, 100, 116), drawn("dsh-pet", p.primary("juggling", 1), f))
        for (a in listOf(p.primary("thinking", 0), p.primary("juggling", 1), p.primary("juggling", 2))) {
            val art = drawn("dsh-pet", a, f)
            assertTrue("dsh-pet ${a.name} whole", f.rest.contains(art))
            assertEquals("dsh-pet ${a.name} at rest", f.rest, f.frameFor(a, holding = false))
        }
    }

    /** Every size on several screens: idle whole at rest, the drag pose whole while held, every other animation in its frame. */
    @Test fun everyFrameHoldsItsCell() {
        for (id in packs) {
            val p = shipped(id)
            for (size in listOf("small", "medium", "large")) {
                for (density in listOf(1.5f, 2f, 2.625f, 2.75f, 3f, 3.5f)) {
                    val f = frames(p, size, density)
                    val where = "$id $size @$density"
                    assertTrue("$where idle", f.rest.contains(f.cell(p.primary(PetPack.IDLE, 0))))
                    assertTrue("$where drag", f.held.contains(f.cell(p.reaction("drag")!!)))
                    assertTrue("$where rest ⊂ held", f.held.contains(f.rest))
                    for (a in shownAnims(p)) {
                        val g = f.frameFor(a, holding = false)
                        assertEquals("$where ${a.name}", f.rest.union(f.cell(a)), g)
                        assertTrue("$where ${a.name} ⊂ reach", f.reach.contains(g))
                    }
                    assertEquals(where, 0, f.rest.left)
                    assertEquals(where, 0, f.rest.top)
                }
            }
        }
    }

    /**
     * Against the art: every visible pixel of every drag frame lands inside the held frame; a pack
     * whose pose reaches past its rest frame grows for it, one whose pose fits does not.
     */
    @Test fun everyDragPixelIsInsideTheHeldFrame() {
        for (id in packs) {
            val p = shipped(id)
            val f = frames(p)
            val d = drawn(id, p.reaction("drag")!!, f)
            assertTrue("$id: $d in ${f.held}", f.held.contains(d))
            assertEquals("$id: $d grows iff cut", !f.rest.contains(d), f.held != f.rest)
        }
    }

    /**
     * Against the art, for every bundled pack, every animation the pet may show out of the app,
     * every size, several screens: every visible pixel of every frame lands inside the cell PetView
     * draws it in, the window frame it shows in, the docked reach and the picture the bubble keeps
     * clear of. And the frame reaches past rest on a side only as far as the art does (within one
     * art px of rounding), so the dead spot over other apps grows no more than it must.
     */
    @Test fun everyAnimationIsWholeAndGrowsOnlyWhereNeeded() {
        for (id in packs) {
            val p = shipped(id)
            for (size in listOf("small", "medium", "large")) for (density in listOf(2f, 2.75f, 3.5f)) {
                val f = frames(p, size, density)
                val k = ceil(f.k.toDouble()).toInt()
                for (a in shownAnims(p) + p.reaction("drag")!!) {
                    val held = a.name == p.reaction("drag")?.name
                    val g = f.frameFor(a, holding = false)
                    val d = drawn(id, a, f)
                    val where = "$id $size @$density ${a.name}: drawn $d, frame $g, rest ${f.rest}"
                    assertTrue("$where (cell)", f.cell(a).contains(d))
                    assertTrue("$where (window)", g.contains(d))
                    assertTrue("$where (bubble's picture)", f.art(a).contains(d))
                    if (held) {
                        assertEquals(where, f.held, g)
                        continue
                    }
                    assertTrue("$where (reach)", f.reach.contains(g))
                    // Grown exactly when the art would be cut at rest.
                    assertEquals("$where (grown iff cut)", !f.rest.contains(d), a.name in f.grown)
                    // Per side: as at rest unless the art reaches past it there, and then no further than the art.
                    if (g.left < 0) assertTrue("$where left", d.left < 0 && d.left - g.left <= k) else assertEquals(where, 0, g.left)
                    if (g.top < 0) assertTrue("$where top", d.top < 0 && d.top - g.top <= k) else assertEquals(where, 0, g.top)
                    if (g.right > f.rest.right) assertTrue("$where right", d.right > f.rest.right && g.right - d.right <= k) else assertEquals(where, f.rest.right, g.right)
                    if (g.bottom > f.rest.bottom) assertTrue("$where bottom", d.bottom > f.rest.bottom && g.bottom - d.bottom <= k) else assertEquals(where, f.rest.bottom, g.bottom)
                }
            }
        }
    }

    /**
     * Touch stays on the body: a grown window draws the cloud, the Zzz and the air over a jump but
     * doesn't take them as the pet's. The rest frame always counts, as it always did.
     */
    @Test fun touchesCountOnTheBodyOnly() {
        for (id in packs) {
            val p = shipped(id)
            for (size in listOf("small", "medium", "large")) {
                val f = frames(p, size)
                for (a in shownAnims(p) + p.reaction("drag")!!) {
                    val hit = f.hit(a)
                    val where = "$id $size ${a.name}: hit $hit"
                    assertTrue("$where ⊇ rest", hit.contains(f.rest))
                    assertTrue("$where ⊂ window", f.frameFor(a, holding = false).contains(hit))
                    assertEquals(where, f.rest.union(f.place(p.hitBoxFor(a))), hit)
                }
                assertEquals(f.rest, f.hit(null))
            }
        }
        val p = shipped("dsh-pet")
        val f = frames(p)
        // Every animation's hit box is the body (12, 0, 42 × 60), inside the 64 × 64 rest frame.
        val thinking = p.primary("thinking", 0)
        assertEquals(f.rest, f.hit(thinking))
        assertEquals(f.rest, f.hit(p.primary("attention", 0)))
        assertEquals(f.rest, f.hit(p.primary("working", 1)))
        assertEquals(f.rest, f.hit(p.reaction("drag")))
    }

    @Test fun eachFrameLastsWhileItsPictureIsUp() {
        val p = shipped("dsh-pet")
        val f = frames(p)
        val idle = p.primary(PetPack.IDLE, 0)
        val drag = p.reaction("drag")!!
        val working = p.animations.getValue("working")
        assertEquals(f.held, f.frameFor(idle, holding = true))
        assertEquals(f.held, f.frameFor(working, holding = true))
        assertEquals(f.held, f.frameFor(null, holding = true))
        // Let go while the state's sheet is still decoding: the lifted picture is still up.
        assertEquals(f.held, f.frameFor(drag, holding = false))
        // Every other picture stays in the rest frame: dsh-pet has no per-animation frames.
        assertEquals(f.rest, f.frameFor(working, holding = false))
        assertEquals(f.rest, f.frameFor(p.primary("attention", 0), holding = false))
        assertEquals(f.rest, f.frameFor(idle, holding = false))
        assertEquals(f.rest, f.frameFor(null, holding = false))
        assertEquals(f.rest, f.frameFor(p.reaction("tapLeft"), holding = false))
        assertEquals(f.rest, f.frameFor(p.primary("thinking", 0), holding = false))
        assertEquals(f.rest, f.frameFor(p.animations.getValue("idle-look"), holding = false))
    }

    @Test fun aPackWithoutADragReactionOrGrownStatesNeverGrows() {
        val p = shipped("dsh-pet")
        val f = PetFrames(p.windowBox(), 3.75f, heldAnim = null)
        assertEquals(f.rest, f.held)
        assertEquals(f.rest, f.reach)
        assertEquals(f.rest, f.frameFor(p.reaction("drag"), holding = true))
        assertEquals(f.rest, f.frameFor(p.animations.getValue("working"), holding = false))
    }

    /** Growing and shrinking moves nothing: a cell lands on the same screen pixels in every frame. */
    @Test fun theAnchorStaysPutAcrossFrames() {
        val p = shipped("dsh-pet")
        val f = frames(p)
        val rest = WindowPos(907, 1405)
        val all = listOf(f.rest, f.held) + f.grown.values
        for (anim in listOf(p.primary(PetPack.IDLE, 0), p.reaction("drag")!!) + shownAnims(p)) {
            val cell = f.cell(anim)
            val screens = all.map { frame ->
                val window = PetFrames.windowAt(rest, frame)
                // PetView draws the cell at (cell − frame origin) inside the window.
                WindowPos(window.x + cell.left - frame.left, window.y + cell.top - frame.top)
            }.toSet()
            assertEquals(anim.name, setOf(WindowPos(rest.x + cell.left, rest.y + cell.top)), screens)
        }
        for (frame in all) assertEquals(rest, PetFrames.restOf(PetFrames.windowAt(rest, frame), frame))
        // The whole canvas is the window, so picking up never shifts it.
        assertEquals(rest, PetFrames.windowAt(rest, f.held))
    }

    /**
     * Docked anywhere, every frame the window may take there (typing's laptop, happy's jump,
     * thinking's cloud, conducting's props) is inside the margins: no frame has to move the pet, none
     * reaches under a bar or off the screen, so nothing drawn is cut by the screen's edge either.
     */
    @Test fun theDockLeavesRoomForEveryGrownFrame() {
        val landscape = SafeArea(2400, 1080, left = 96, top = 0, right = 0, bottom = 63)
        for (id in packs) {
            val p = shipped(id)
            for (size in listOf("small", "medium", "large")) {
                val f = frames(p, size, 2.75f)
                for (area in listOf(portrait, landscape)) {
                    val m = 22
                    for (side in Side.values()) for (y in listOf(0f, 0.37f, 1f)) {
                        val dock = Dock(side, y)
                        val rest = EdgeSnap.position(dock, f.reach, area, m)
                        for (frame in listOf(f.rest) + f.grown.values) {
                            val w = PetFrames.windowAt(rest, frame)
                            val where = "$id $size $dock $area: $frame at $w"
                            assertTrue(where, w.x >= area.left + m && w.x + frame.width <= area.screenW - area.right - m)
                            assertTrue(where, w.y >= area.top + m && w.y + frame.height <= area.screenH - area.bottom - m)
                        }
                        // Released where it docked: the same dock back.
                        val again = EdgeSnap.dockFor(rest, f.rest.width, f.reach, area, m)
                        assertEquals(dock.side, again.side)
                        assertEquals(y, again.yFraction, 0.01f)
                    }
                }
            }
        }
    }

    /** With nothing past the rest frame, the dock is exactly what it was. */
    @Test fun aRestOnlyReachDocksAsBefore() {
        val w = 165
        val h = 120
        val reach = FramePx(0, 0, w, h)
        for (side in Side.values()) for (y in listOf(0f, 0.5f, 1f)) {
            val dock = Dock(side, y)
            assertEquals(EdgeSnap.position(dock, w, h, portrait, 22), EdgeSnap.position(dock, reach, portrait, 22))
        }
        for ((x, y) in listOf(10 to 300, 900 to 1200, 500 to 5000)) {
            assertEquals(EdgeSnap.dockFor(x, y, w, h, portrait, 22, 300f), EdgeSnap.dockFor(WindowPos(x, y), w, reach, portrait, 22, 300f))
        }
    }

    /** Away from the edges, held follows the finger exactly: the dock on release is as before. */
    @Test fun heldFollowsTheFingerAndReleasesWhereTheRestFrameIs() {
        val f = frames(shipped("dsh-pet"))
        val start = WindowPos(400, 1200)
        val window = EdgeSnap.carry(start, -120, 300, f.held, portrait)
        assertEquals(WindowPos(400 - 120, 1200 + 300), window)
        val rest = PetFrames.restOf(window, f.held)
        assertEquals(WindowPos(280, 1500), rest)
        val old = EdgeSnap.clampDrag(start.x - 120, start.y + 300, f.rest.width, f.rest.height, portrait)
        assertEquals(old, rest)
    }

    /** At every edge the whole held window stays on screen and clear of the bars. */
    @Test fun heldStaysWholeOnScreenAtTheEdges() {
        val f = frames(shipped("dsh-pet"))
        val m = 22
        val top = EdgeSnap.position(Dock(Side.RIGHT, 0f), f.reach, portrait, m)
        for ((dx, dy) in listOf(0 to 0, 0 to -3000, 3000 to 0, -3000 to 0, 0 to 3000, -3000 to -3000, 3000 to 3000)) {
            val w = EdgeSnap.carry(top, dx, dy, f.held, portrait)
            val where = "($dx, $dy) → $w"
            assertTrue(where, w.x >= 0 && w.x + f.held.width <= portrait.screenW)
            assertTrue(where, w.y >= portrait.top && w.y + f.held.height <= portrait.screenH - portrait.bottom)
        }
        // Pinned to the top, the rest frame is the window.
        val pinned = EdgeSnap.carry(top, 0, -3000, f.held, portrait)
        assertEquals(portrait.top, pinned.y)
        assertEquals(portrait.top, PetFrames.restOf(pinned, f.held).y)
        // The release reads where the finger put the rest frame, so the top dock is still reachable.
        val drop = EdgeSnap.clampDrag(top.x, top.y - 3000, f.rest.width, f.rest.height, portrait)
        val dock = EdgeSnap.dockFor(drop, f.rest.width, f.reach, portrait, m)
        assertEquals(Side.RIGHT, dock.side)
        assertEquals(0f, dock.yFraction)
    }
}
