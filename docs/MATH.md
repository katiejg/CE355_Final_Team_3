# The Maths: Building and Drawing the 3D Shape

These are the equations the design uses, taken from the C model
(`software/hw_model/*.c`). The VHDL computes the same integers, so
`sim/compare.py` can check it bit for bit.

Two conventions are used throughout:

- **Fixed point:** fractional values are Q16.16 (integer × 2¹⁶).
  `fmul(a, b) = (a · b) >> 16`.
- **No floating point in hardware.** Every division is either a shift or a
  call to the one shared `div_pipe`. Every square root goes to the one shared
  `sqrt_pipe`.

---

## Part 1: Building the shape (once, when done is flipped)

### 1. Smooth outline: Catmull-Rom spline (`stroke.vhd`, `stroke.c`)

The placed points P₀ … Pₙ₋₁ form a closed loop. Between each pair Pᵢ → Pᵢ₊₁
the curve takes 8 samples (t = s/8, s = 0..7). Each sample also uses the
neighbours Pᵢ₋₁ and Pᵢ₊₂, wrapping around the loop:

```
P(t) = ½ [ (−t³ + 2t² − t)·P₀ + (3t³ − 5t² + 2)·P₁ + (−3t³ + 4t² + t)·P₂ + (t³ − t²)·P₃ ]
```

The curve passes through every placed point, and the tangent at each point is
set by its neighbours, so there are no sharp corners.

**Hardware trick:** multiply all four weights by 2·S³ = 1024 (S = 8 samples)
so they become exact integers:

```
w₀ = −s³ + 2s²·8 − s·64          w₁ = 3s³ − 5s²·8 + 2·512
w₂ = −3s³ + 4s²·8 + s·64         w₃ = s³ − s²·8

x  = (w₀x₀ + w₁x₁ + w₂x₂ + w₃x₃) >> 10        (the weights always sum to 1024)
```

No division and no rounding error. With 32 points × 8 samples the outline has
up to 256 points.

### 2. Grid and inside test (`inflate_mask.vhd`, `inflate.c`)

- **Bounding box** of the outline. Its centre (cx, cy) is the pivot the shape
  spins around.
- **32 × 32 grid** with a power-of-2 cell size: the smallest `shift` with
  31 · 2^shift ≥ the longer side of the box. Grid positions are then just
  `x₀ + (i << shift)`.
- **Inside test** for each grid point: even-odd ray crossing. Cast a ray to the
  right and count the outline edges it crosses; an odd count means inside.
  The usual test divides:

  ```
  x < xᵢ + (xⱼ − xᵢ)(y − yᵢ) / (yⱼ − yᵢ)
  ```

  Multiplying both sides by (yⱼ − yᵢ), and flipping the comparison when it is
  negative, removes the divide:

  ```
  (x − xᵢ)(yⱼ − yᵢ)  <  (xⱼ − xᵢ)(y − yᵢ)
  ```

### 3. Distance to the edge: chamfer distance (`inflate_mask.vhd`, `inflate.c`)

For each inside cell, find the distance to the nearest outside cell in two
passes over the grid (top-left to bottom-right, then back):

```
d(i, j) = min( d(neighbour) + 2   for straight neighbours,
               d(neighbour) + 3   for diagonal neighbours )
```

The 3/2 ratio approximates √2, so a diagonal step costs about √2 times a
straight one. It needs only additions and comparisons, and it works for any
shape, including concave ones.

### 4. Height: the "inflate" equation (`inflate_height.vhd`, `inflate.c`)

```
e  = max(d − 3, 0)              cells touching the outside get height 0
px = (e / 2) · 2^shift          distance in pixels
h  = K · √px                    K = 6 by default
```

The square root makes the shape look puffy: the height rises steeply near the
edge and levels off in the middle, like a balloon or a pillow. A height that
grew in a straight line would give a sharp ridge instead. The hardware computes
`√(px · 2³²)`, so the result comes out directly in Q16.16.

There are two surfaces: the front at z = −h and the back at z = +h. Both are 0
on the edge, so they meet there and the silhouette is closed.

*On the `extra_stuff` branch, switches SW5 and SW4 pick K = 6 / 3 / 8 / 2
(normal / flat / puffy / extra flat).*

### 5. Surface normals (`normals_gen.vhd`, `normals.c`)

Each grid cell is split into 2 triangles (two "halves"). For corners a, b, c:

```
u = b − a,   w = c − a

n = u × w = ( u_y·w_z − u_z·w_y,
              u_z·w_x − u_x·w_z,
              u_x·w_y − u_y·w_x )

n̂ = n · 1024 / ‖n‖       where ‖n‖ = √(n_x² + n_y² + n_z²)   (one sqrt, 3 divides)
```

The normals are stored as unit vectors in Q2.10 (1.0 = 1024). This is done
once per shape, so the per-frame shading never needs a square root or a
divide. The back surface uses the same normals with z mirrored.

---

## Part 2: Every frame (during vertical blanking)

### 6. Rotation (`transform.vhd`, `transform.c`)

Angles come from a 256-entry sine table: sin(2πk / 256) in Q16.16, with
cos(k) = sin(k + 64).

- **ry** is the spin. It advances 8 steps every 4 frames, so one full turn takes
  128 frames (about 2.1 s).
- **rx** is a fixed tilt of 16 steps (22.5°), so the top of the shape is
  visible.

Each grid point has object coordinates relative to the pivot: x right, y up,
z = ∓h. It is rotated about Y, then about X:

```
x₁ =  x·cos(ry) + z·sin(ry)
z₁ = −x·sin(ry) + z·cos(ry)

y₁ =  y·cos(rx) − z₁·sin(rx)
z₂ =  y·sin(rx) + z₁·cos(rx)
```

Then it is translated back to where it was drawn, 512 px in front of the
camera:

```
x₁ += cx − 320
y₁ += 240 − cy
z₂ += 512
```

Points nearer than z₂ = 64 are dropped (the near plane).

*On `extra_stuff`, switch SW6 adds a "breathe" offset (−48 … +46) to z₂, so the
shape grows and shrinks.*

### 7. Perspective projection (`transform.vhd`, `transform.c`)

```
sx = 320 + (512 · x₁) / z₂
sy = 240 − (512 · y₁) / z₂
```

The focal length (512) equals the camera distance. So a point at z₂ = 512
(unrotated, flat) projects exactly where it was drawn. Nearer points spread out
and farther points squeeze in, which gives the 3D look. This is 2 divides per
vertex, on the shared divider. Each vertex keeps its depth z₂ for the depth
test.

*On `extra_stuff`, switch SW6 also adds a "bob" offset (−10 … +9 px) to sy.*

### 8. Triangle setup (`tri_setup.vhd`, `tri_setup.c`)

For every cell half on each surface, with screen corners a, b, d:

**Signed area (winding):**

```
A = (b_x − a_x)(d_y − a_y) − (d_x − a_x)(b_y − a_y)
```

- A = 0: a zero-width sliver, skipped.
- A < 0: b and d are swapped so every triangle is counter-clockwise. A `flip`
  bit in the triangle ID records the swap.

There is no back-face culling. Both surfaces are drawn and the depth test
sorts them out.

**Screen clipping:** triangles whose bounding box is completely off screen are
skipped.

**Depth plane** (Cramer's rule, with A as the determinant):

```
dz/dx = (Δz₁·Δy₂ − Δz₂·Δy₁) / A
dz/dy = (Δx₁·Δz₂ − Δx₂·Δz₁) / A
```

That is 2 divides per triangle and none per pixel. The depth at any pixel is
then `z_a + dz/dx · (x − a_x) + dz/dy · (y − a_y)`.

**Flat shading (Lambert):** rotate the stored normal by the same ry and rx,
then:

```
L      = (0.3, 0.5, −0.8) normalised  →  (77, 128, −205) in Q8
shade  = 64 + 191 · |n̂ · L| / 2¹⁸       clamped to 255   (64 ambient, 191 diffuse)
colour = OBJ_COLOR · shade / 256         for each of R, G, B
```

It uses |n̂ · L| (absolute value) so the back surface is lit as well. In
hardware this is split over four clocks (`S_SHADE1` – `S_SHADE4`) to meet
100 MHz timing.

*On `extra_stuff`, switches SW3 and SW2 pick OBJ_COLOR from green, blue, red
and purple.*

**Groups:** each row of cells on each surface forms a group (31 rows × 2
surfaces = 62). Each group keeps the smallest and largest screen y of its
triangles, so the line renderer can skip a whole group with one comparison.

---

## Part 3: Every line (racing the beam)

### 9. Rasterising (`line_renderer.vhd`, `raster.c`)

For each screen line y: check each group that covers y, then each of its
triangles that covers y. For each pixel x in the triangle's column range,
compute the edge functions:

```
E_ab(x, y) = (b_x − a_x)(y − a_y) − (b_y − a_y)(x − a_x)
```

A pixel is inside the triangle when all three (E_ab, E_bd, E_da) are ≥ 0. For
a counter-clockwise triangle that means it is on the left of every edge.

**Hardware trick:** moving one pixel right changes E by a constant,
−(b_y − a_y). The hardware adds that constant each step instead of
multiplying. Depth works the same way, adding dz/dx each pixel. That gives
1 clock per pixel and no multiplies in the inner loop.

**Depth test** against the line buffer (a z-buffer for one line):

```
if z < stored_z[x]:
    stored_z[x] = z
    colour[x]   = triangle colour
```

Smaller z means nearer, so the nearest surface wins.

Once the scan leaves a triangle it stops early, because the covered pixels of
one triangle on one line are always one unbroken run.

### 10. Compositing (`compositor.vhd`)

For each pixel, in priority order:

```
cursor crosshair  >  placed point (red dot)  >  3D object (if covered)  >  camera
```

---

## Where the work goes

| Stage | How often | Heavy operations |
|---|---|---|
| Spline, inside mask, chamfer | once per build | multiply-adds, comparisons |
| Heights, normals | once per build | ~1,000 square roots, ~6,000 divides |
| Rotate + project | every frame | 8 multiplies + 2 divides per vertex (2,048 vertices) |
| Triangle setup | every frame | 2 divides + shading per triangle (up to 3,844) |
| Rasterise | every line | additions only, 1 clock per pixel |

The general idea: do the expensive maths (square roots, divides) as rarely as
possible, so the per-pixel work is just additions and fits in the 3,200 clocks
available for each screen line.
