#include "stroke.h"

// Catmull-Rom at t = s/S, multiplied through by 2*S^3 so every weight is an
// exact integer (no rounding at all). The four weights always sum to 2*S^3,
// so dividing by it is a right shift by 1 + 3*log2(S).
#define S     CURVE_STEPS
#define SHIFT (1 + 3 * CURVE_STEPS_LOG2)

static void cr_weights(int s, int32_t w[4]) {
    int32_t s2 = s * s, s3 = s2 * s;
    int32_t S2 = S * S, S3 = S2 * S;
    w[0] =    -s3 + 2 * s2 * S -     s * S2;
    w[1] = 3 * s3 - 5 * s2 * S + 2 * S3;
    w[2] = -3 * s3 + 4 * s2 * S +    s * S2;
    w[3] =     s3 -     s2 * S;
}

void stroke_build(const VertexBuffer *vb, Outline *out) {
    int n = vb->count;
    out->count = 0;

    if (n < 3) {
        for (int i = 0; i < n; i++) out->p[out->count++] = vb->p[i];
        return;
    }

    for (int i = 0; i < n; i++) {
        // Neighbouring points, wrapping round (a wrapping counter in HW)
        const Point *p0 = &vb->p[(i + n - 1) % n];
        const Point *p1 = &vb->p[i];
        const Point *p2 = &vb->p[(i + 1) % n];
        const Point *p3 = &vb->p[(i + 2) % n];
        for (int s = 0; s < S; s++) {
            int32_t w[4];
            cr_weights(s, w);
            int32_t x = w[0] * p0->x + w[1] * p1->x + w[2] * p2->x + w[3] * p3->x;
            int32_t y = w[0] * p0->y + w[1] * p1->y + w[2] * p2->y + w[3] * p3->y;
            out->p[out->count].x = (int16_t)(x >> SHIFT);   // floor
            out->p[out->count].y = (int16_t)(y >> SHIFT);
            out->count++;
        }
    }
}
