package com.gt5.wallpapereffects;

import android.app.wallpapereffectsgeneration.CameraAttributes;
import android.app.wallpapereffectsgeneration.CinematicEffectResponse;
import android.app.wallpapereffectsgeneration.TexturedMesh;
import android.graphics.Bitmap;
import android.util.Log;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * Generates ray-aligned 3D parallax TexturedMeshes + CameraAttributes matching
 * Google MagicPortraitWallpapers' Filament CinematicEngine coordinate system:
 *  - Right-handed OpenGL world space (+X right, +Y up, -Z into screen)
 *  - FOV = 60 deg, flipUV = false (u=0 left, v=0 top, v=1 bottom)
 *  - CCW triangle winding: (topLeft, bottomLeft, bottomRight), (topLeft, bottomRight, topRight)
 *  - Last TexturedMesh bitmap alpha is composited by CinematicAiAiHelper via DST_IN onto
 *    the full-resolution original photo.
 */
final class CinematicMeshGenerator {
    private static final String TAG = "Gt5CinematicMesh";
    private static final float FOV_DEG = 60.0f;
    private static final float TAN_HALF_FOV = (float) Math.tan(Math.toRadians(FOV_DEG * 0.5)); // 0.57735027
    private static final float FRUSTUM_NEAR = 0.01f;
    private static final float FRUSTUM_FAR = 200.0f;

    // Fine 64x64 grid ensures smooth depth relief and avoids coarse triangle-edge clipping
    private static final int GRID_PORTRAIT = 64;
    private static final int GRID_LANDSCAPE = 64;
    private static final int BG_MAX_DIM = 960;

    static CinematicEffectResponse generate(String taskId, Bitmap rawBitmap, NeuralSubjectSegmenter segmenter) {
        long t0 = System.nanoTime();
        Bitmap src = ensureSoftwareArgb8888(rawBitmap);
        try {
            int imgW = src.getWidth();
            int imgH = src.getHeight();
            float aspect = imgW / (float) Math.max(1, imgH);

            NeuralSubjectSegmenter.MaskResult seg = segmenter.segment(src);
            if (seg != null) {
                int total = seg.width * seg.height;
                int fgCount = 0;
                double sumX = 0.0, sumY = 0.0, sumW = 0.0;
                for (int y = 0; y < seg.height; y++) {
                    int row = y * seg.width;
                    for (int x = 0; x < seg.width; x++) {
                        float a = seg.alpha[row + x];
                        if (a > 0.45f) {
                            fgCount++;
                            sumX += (x + 0.5) * a;
                            sumY += (y + 0.5) * a;
                            sumW += a;
                        }
                    }
                }
                float fgRatio = fgCount / (float) Math.max(1, total);
                Log.i(TAG, String.format("Subject coverage=%.1f%% (%dx%d)", fgRatio * 100f, imgW, imgH));

                if (fgRatio >= 0.035f && fgRatio <= 0.85f && sumW > 1.0) {
                    float cxU = clamp((float) (sumX / sumW / seg.width), 0.35f, 0.65f);
                    float cxV = clamp((float) (sumY / sumW / seg.height), 0.32f, 0.65f);
                    CinematicEffectResponse resp = buildLayeredSubjectEffect(
                            taskId, src, aspect, seg, cxU, cxV);
                    Log.i(TAG, "Generated 2-layer neural 3D effect in "
                            + ((System.nanoTime() - t0) / 1_000_000L) + "ms");
                    return resp;
                }
            }

            // Landscape / desk / full-frame scene: continuous 3D depth-relief mesh
            CinematicEffectResponse resp = buildContinuousReliefEffect(taskId, src, aspect);
            Log.i(TAG, "Generated continuous 3D relief effect in "
                    + ((System.nanoTime() - t0) / 1_000_000L) + "ms");
            return resp;
        } finally {
            if (src != rawBitmap && !src.isRecycled()) {
                src.recycle();
            }
        }
    }

    /**
     * Mode 1: Two-layer 3D parallax (directional+multiscale inpainted background +
     * full-res neural-cutout floating subject).
     *
     * World depth convention:
     *  - Foreground subject sits around z = -2.00..-2.06
     *  - Background sits around z = -2.42..-2.58 (~1.24x depth ratio)
     *  - Small dolly (0.04..0.14) keeps relative fg/bg magnification ~1.4% (zero subject blow-out)
     *    while delivering crisp 12-22px parallax on gyro tilt & unlock!
     */
    private static CinematicEffectResponse buildLayeredSubjectEffect(
            String taskId,
            Bitmap src,
            float aspect,
            NeuralSubjectSegmenter.MaskResult seg,
            float cxU,
            float cxV) {

        int mw = seg.width;
        int mh = seg.height;

        // 1. Gentle 1px anti-alias feather on the neural mask
        float[] smoothMask = boxBlur1(seg.alpha, mw, mh);

        // 2. Slightly dilated mask ONLY for foreground triangle keep-test (guarantees zero
        //    staircase triangle clipping on thin hair/limbs while keeping depthWrite clean!)
        int keepDilateR = Math.max(3, Math.min(mw, mh) / 64);
        float[] keepMask = dilateMask(smoothMask, mw, mh, keepDilateR);

        // 3. Build cleanly inpainted background bitmap (directional edge continuation + multiscale fill)
        int bgW, bgH;
        if (src.getWidth() >= src.getHeight()) {
            bgW = Math.min(BG_MAX_DIM, src.getWidth());
            bgH = Math.max(64, Math.round(bgW / aspect));
        } else {
            bgH = Math.min(BG_MAX_DIM, src.getHeight());
            bgW = Math.max(64, Math.round(bgH * aspect));
        }
        Bitmap bgInpainted = buildInpaintedBackground(src, bgW, bgH, smoothMask, mw, mh);

        // 4. Build crisp foreground alpha mask bitmap (ARGB_8888 immutable; CinematicAiAiHelper
        //    composites full-resolution original bitmap onto this mask's alpha via DST_IN)
        int[] fgMaskPixels = new int[mw * mh];
        for (int i = 0; i < fgMaskPixels.length; i++) {
            float a = smoothstep(0.20f, 0.78f, smoothMask[i]);
            int ai = clampInt(Math.round(a * 255.0f), 0, 255);
            fgMaskPixels[i] = (ai << 24) | 0x00FFFFFF;
        }
        Bitmap fgMaskBitmap = Bitmap.createBitmap(fgMaskPixels, mw, mh, Bitmap.Config.ARGB_8888);

        // 5. Mesh 0: Background 3D surface (z in [-2.58, -2.42])
        TexturedMesh bgMesh = buildGridMesh(bgInpainted, GRID_PORTRAIT, GRID_PORTRAIT, aspect,
                (u, v) -> -2.42f - 0.16f * (1.0f - v), null, 0.0f);

        // 6. Mesh 1: Foreground subject 3D surface (z in [-2.00, -2.06], subtle rounded volume)
        //    Uses keepMask for triangle culling so zero subject pixels are ever clipped by a triangle edge.
        TexturedMesh fgMesh = buildGridMesh(fgMaskBitmap, GRID_PORTRAIT, GRID_PORTRAIT, aspect,
                (u, v) -> {
                    float dx = u - cxU;
                    float dy = v - cxV;
                    float r2 = Math.min(1.0f, (dx * dx + dy * dy) * 2.5f);
                    return -2.00f - 0.06f * r2;
                },
                (u, v) -> sampleBilinear(keepMask, mw, mh, u, v),
                0.02f);

        // 7. Subject-anchored 3D camera keyframes (natural Pixel-grade orbit + gentle dolly)
        float anchorZ = -2.04f;
        float anchorHalfH = Math.abs(anchorZ) * TAN_HALF_FOV;
        float anchorHalfW = anchorHalfH * aspect;
        float[] worldAnchor = new float[]{
                (cxU - 0.5f) * 2.0f * anchorHalfW,
                (0.5f - cxV) * 2.0f * anchorHalfH,
                anchorZ
        };
        float[] uvAnchor = new float[]{cxU, cxV};

        CameraAttributes startCam = new CameraAttributes.Builder(worldAnchor, uvAnchor)
                .setCameraOrbitYawDegrees(-1.8f)
                .setCameraOrbitPitchDegrees(-1.0f)
                .setDollyDistanceInWorldSpace(0.04f)
                .setVerticalFovDegrees(FOV_DEG)
                .setFrustumNearInWorldSpace(FRUSTUM_NEAR)
                .setFrustumFarInWorldSpace(FRUSTUM_FAR)
                .build();

        CameraAttributes endCam = new CameraAttributes.Builder(worldAnchor, uvAnchor)
                .setCameraOrbitYawDegrees(1.8f)
                .setCameraOrbitPitchDegrees(1.0f)
                .setDollyDistanceInWorldSpace(0.14f)
                .setVerticalFovDegrees(FOV_DEG)
                .setFrustumNearInWorldSpace(FRUSTUM_NEAR)
                .setFrustumFarInWorldSpace(FRUSTUM_FAR)
                .build();

        List<TexturedMesh> meshes = new ArrayList<>(2);
        meshes.add(bgMesh);
        meshes.add(fgMesh);

        return new CinematicEffectResponse.Builder(
                CinematicEffectResponse.CINEMATIC_EFFECT_STATUS_OK, taskId)
                .setImageContentType(CinematicEffectResponse.IMAGE_CONTENT_TYPE_PEOPLE_PORTRAIT)
                .setTexturedMeshes(meshes)
                .setStartKeyFrame(startCam)
                .setEndKeyFrame(endCam)
                .build();
    }

    /**
     * Mode 2: Continuous 3D depth-relief mesh for landscapes / desks / full-frame scenes.
     */
    private static CinematicEffectResponse buildContinuousReliefEffect(
            String taskId, Bitmap src, float aspect) {

        final int dw = 64, dh = 64;
        Bitmap small = Bitmap.createScaledBitmap(src, dw, dh, true);
        int[] px = new int[dw * dh];
        small.getPixels(px, 0, dw, 0, 0, dw, dh);
        if (small != src) small.recycle();

        float[] luma = new float[dw * dh];
        for (int i = 0; i < px.length; i++) {
            int c = px[i];
            luma[i] = (0.299f * ((c >> 16) & 0xFF) + 0.587f * ((c >> 8) & 0xFF) + 0.114f * (c & 0xFF)) / 255.0f;
        }
        float[] edge = new float[dw * dh];
        for (int y = 1; y < dh - 1; y++) {
            for (int x = 1; x < dw - 1; x++) {
                float gx = luma[y * dw + (x + 1)] - luma[y * dw + (x - 1)];
                float gy = luma[(y + 1) * dw + x] - luma[(y - 1) * dw + x];
                edge[y * dw + x] = Math.min(1.0f, (float) Math.sqrt(gx * gx + gy * gy) * 2.2f);
            }
        }
        float[] smoothEdge = edge;
        for (int pass = 0; pass < 6; pass++) {
            smoothEdge = boxBlur1(smoothEdge, dw, dh);
        }
        final float[] relief = smoothEdge;

        // Single opaque ARGB_8888 bitmap -> CinematicAiAiHelper replaces texture with full-res original photo
        int[] opaque = new int[16 * 16];
        Arrays.fill(opaque, 0xFFFFFFFF);
        Bitmap opaqueMask = Bitmap.createBitmap(opaque, 16, 16, Bitmap.Config.ARGB_8888);

        TexturedMesh mesh = buildGridMesh(opaqueMask, GRID_LANDSCAPE, GRID_LANDSCAPE, aspect,
                (u, v) -> {
                    // Bottom/foreground closer (-1.96), top/background farther (-2.56)
                    float persp = -2.56f + 0.44f * v;
                    float centerBoost = (float) Math.exp(-((u - 0.5f) * (u - 0.5f) + (v - 0.55f) * (v - 0.55f)) * 4.0);
                    float localFocus = sampleBilinear(relief, dw, dh, u, v);
                    return clamp(persp + 0.10f * centerBoost + 0.12f * localFocus, -2.62f, -1.94f);
                }, null, 0.0f);

        float[] worldAnchor = new float[]{0.0f, 0.0f, -2.18f};
        float[] uvAnchor = new float[]{0.5f, 0.5f};

        CameraAttributes startCam = new CameraAttributes.Builder(worldAnchor, uvAnchor)
                .setCameraOrbitYawDegrees(-2.0f)
                .setCameraOrbitPitchDegrees(-1.2f)
                .setDollyDistanceInWorldSpace(0.05f)
                .setVerticalFovDegrees(FOV_DEG)
                .setFrustumNearInWorldSpace(FRUSTUM_NEAR)
                .setFrustumFarInWorldSpace(FRUSTUM_FAR)
                .build();

        CameraAttributes endCam = new CameraAttributes.Builder(worldAnchor, uvAnchor)
                .setCameraOrbitYawDegrees(2.0f)
                .setCameraOrbitPitchDegrees(1.2f)
                .setDollyDistanceInWorldSpace(0.16f)
                .setVerticalFovDegrees(FOV_DEG)
                .setFrustumNearInWorldSpace(FRUSTUM_NEAR)
                .setFrustumFarInWorldSpace(FRUSTUM_FAR)
                .build();

        List<TexturedMesh> meshes = new ArrayList<>(1);
        meshes.add(mesh);

        return new CinematicEffectResponse.Builder(
                CinematicEffectResponse.CINEMATIC_EFFECT_STATUS_OK, taskId)
                .setImageContentType(CinematicEffectResponse.IMAGE_CONTENT_TYPE_LANDSCAPE)
                .setTexturedMeshes(meshes)
                .setStartKeyFrame(startCam)
                .setEndKeyFrame(endCam)
                .build();
    }

    @FunctionalInterface
    private interface DepthFn {
        float depthAt(float u, float v);
    }

    @FunctionalInterface
    private interface MaskFn {
        float alphaAt(float u, float v);
    }

    private static TexturedMesh buildGridMesh(
            Bitmap texture, int cols, int rows, float aspect,
            DepthFn depthFn, MaskFn maskFn, float cullThreshold) {

        int vxCount = (cols + 1) * (rows + 1);
        float[] vertices = new float[vxCount * 5];
        float[] vAlpha = (maskFn != null) ? new float[vxCount] : null;

        int vi = 0;
        for (int iy = 0; iy <= rows; iy++) {
            float fy = iy / (float) rows;   // 0 = bottom, 1 = top
            float v = 1.0f - fy;            // 1 = bottom, 0 = top (flipUV=false)
            for (int ix = 0; ix <= cols; ix++) {
                float u = ix / (float) cols; // 0 = left, 1 = right
                float z = depthFn.depthAt(u, v);
                float halfH = Math.abs(z) * TAN_HALF_FOV;
                float halfW = halfH * aspect;
                float x = (u - 0.5f) * 2.0f * halfW;
                float y = (0.5f - v) * 2.0f * halfH;

                int base = vi * 5;
                vertices[base] = x;
                vertices[base + 1] = y;
                vertices[base + 2] = z;
                vertices[base + 3] = u;
                vertices[base + 4] = v;
                if (vAlpha != null) {
                    vAlpha[vi] = maskFn.alphaAt(u, v);
                }
                vi++;
            }
        }

        int maxIndices = cols * rows * 6;
        int[] tmpIndices = new int[maxIndices];
        int idxCount = 0;
        int stride = cols + 1;

        for (int iy = 0; iy < rows; iy++) {
            for (int ix = 0; ix < cols; ix++) {
                int v0 = iy * stride + ix;       // bottom-left
                int v1 = v0 + 1;                 // bottom-right
                int v2 = v0 + stride;            // top-left
                int v3 = v2 + 1;                 // top-right

                if (vAlpha == null
                        || vAlpha[v2] > cullThreshold
                        || vAlpha[v0] > cullThreshold
                        || vAlpha[v1] > cullThreshold) {
                    tmpIndices[idxCount++] = v2;
                    tmpIndices[idxCount++] = v0;
                    tmpIndices[idxCount++] = v1;
                }
                if (vAlpha == null
                        || vAlpha[v2] > cullThreshold
                        || vAlpha[v1] > cullThreshold
                        || vAlpha[v3] > cullThreshold) {
                    tmpIndices[idxCount++] = v2;
                    tmpIndices[idxCount++] = v1;
                    tmpIndices[idxCount++] = v3;
                }
            }
        }

        if (idxCount == 0) {
            for (int iy = 0; iy < rows; iy++) {
                for (int ix = 0; ix < cols; ix++) {
                    int v0 = iy * stride + ix;
                    int v1 = v0 + 1;
                    int v2 = v0 + stride;
                    int v3 = v2 + 1;
                    tmpIndices[idxCount++] = v2;
                    tmpIndices[idxCount++] = v0;
                    tmpIndices[idxCount++] = v1;
                    tmpIndices[idxCount++] = v2;
                    tmpIndices[idxCount++] = v1;
                    tmpIndices[idxCount++] = v3;
                }
            }
        }

        int[] indices = (idxCount == maxIndices) ? tmpIndices : Arrays.copyOf(tmpIndices, idxCount);

        return new TexturedMesh.Builder(texture)
                .setVertices(vertices)
                .setIndices(indices)
                .setVerticesLayoutType(TexturedMesh.VERTICES_LAYOUT_POSITION3_UV2)
                .setIndicesLayoutType(TexturedMesh.INDICES_LAYOUT_TRIANGLES)
                .build();
    }

    /**
     * Edge-preserving 4-direction boundary continuation + soft blur inpainting.
     * Tightly dilates only 4px (in 512px mask space) to avoid halos, then extends nearest
     * clean left/right/top/bottom background pixels smoothly across the subject hole.
     */
    private static Bitmap buildInpaintedBackground(
            Bitmap src, int bgW, int bgH, float[] fgMask, int mw, int mh) {

        Bitmap scaled = Bitmap.createScaledBitmap(src, bgW, bgH, true);
        int[] srcPx = new int[bgW * bgH];
        scaled.getPixels(srcPx, 0, bgW, 0, 0, bgW, bgH);
        if (scaled != src) scaled.recycle();

        // Tight 4px dilation (~0.8% of width): clears anti-aliased fringe without creating halo
        int dilateR = Math.max(3, Math.min(mw, mh) / 110);
        float[] dilatedMask = dilateMask(fgMask, mw, mh, dilateR);

        int n = bgW * bgH;
        float[] bgConf = new float[n];
        float[] r = new float[n];
        float[] g = new float[n];
        float[] b = new float[n];

        for (int y = 0; y < bgH; y++) {
            float v = (y + 0.5f) / bgH;
            int row = y * bgW;
            for (int x = 0; x < bgW; x++) {
                float u = (x + 0.5f) / bgW;
                float fg = sampleBilinear(dilatedMask, mw, mh, u, v);
                bgConf[row + x] = clamp(1.0f - smoothstep(0.25f, 0.60f, fg), 0.0f, 1.0f);
                int c = srcPx[row + x];
                r[row + x] = (c >> 16) & 0xFF;
                g[row + x] = (c >> 8) & 0xFF;
                b[row + x] = c & 0xFF;
            }
        }

        // Accumulate 4-directional nearest-clean-background continuation (L, R, U, D)
        float[] accR = new float[n];
        float[] accG = new float[n];
        float[] accB = new float[n];
        float[] accW = new float[n];

        // Horizontal sweeps (left->right and right->left) — preserves horizontal horizons/lines!
        for (int y = 0; y < bgH; y++) {
            int row = y * bgW;
            int lastClean = -1;
            for (int x = 0; x < bgW; x++) {
                int idx = row + x;
                if (bgConf[idx] > 0.90f) {
                    lastClean = idx;
                } else if (lastClean >= 0) {
                    float d = (x - (lastClean - row)) + 1.0f;
                    float w = 1.6f / (d * d);
                    accR[idx] += r[lastClean] * w;
                    accG[idx] += g[lastClean] * w;
                    accB[idx] += b[lastClean] * w;
                    accW[idx] += w;
                }
            }
            lastClean = -1;
            for (int x = bgW - 1; x >= 0; x--) {
                int idx = row + x;
                if (bgConf[idx] > 0.90f) {
                    lastClean = idx;
                } else if (lastClean >= 0) {
                    float d = ((lastClean - row) - x) + 1.0f;
                    float w = 1.6f / (d * d);
                    accR[idx] += r[lastClean] * w;
                    accG[idx] += g[lastClean] * w;
                    accB[idx] += b[lastClean] * w;
                    accW[idx] += w;
                }
            }
        }

        // Vertical sweeps (top->bottom and bottom->top)
        for (int x = 0; x < bgW; x++) {
            int lastCleanY = -1;
            for (int y = 0; y < bgH; y++) {
                int idx = y * bgW + x;
                if (bgConf[idx] > 0.90f) {
                    lastCleanY = y;
                } else if (lastCleanY >= 0) {
                    int sIdx = lastCleanY * bgW + x;
                    float d = (y - lastCleanY) + 1.0f;
                    float w = 1.0f / (d * d);
                    accR[idx] += r[sIdx] * w;
                    accG[idx] += g[sIdx] * w;
                    accB[idx] += b[sIdx] * w;
                    accW[idx] += w;
                }
            }
            lastCleanY = -1;
            for (int y = bgH - 1; y >= 0; y--) {
                int idx = y * bgW + x;
                if (bgConf[idx] > 0.90f) {
                    lastCleanY = y;
                } else if (lastCleanY >= 0) {
                    int sIdx = lastCleanY * bgW + x;
                    float d = (lastCleanY - y) + 1.0f;
                    float w = 1.0f / (d * d);
                    accR[idx] += r[sIdx] * w;
                    accG[idx] += g[sIdx] * w;
                    accB[idx] += b[sIdx] * w;
                    accW[idx] += w;
                }
            }
        }

        // Composite directional fill into hole pixels
        float[] fillR = Arrays.copyOf(r, n);
        float[] fillG = Arrays.copyOf(g, n);
        float[] fillB = Arrays.copyOf(b, n);
        for (int i = 0; i < n; i++) {
            float c = bgConf[i];
            if (c < 0.999f && accW[i] > 1e-8f) {
                float ir = accR[i] / accW[i];
                float ig = accG[i] / accW[i];
                float ib = accB[i] / accW[i];
                fillR[i] = r[i] * c + ir * (1.0f - c);
                fillG[i] = g[i] * c + ig * (1.0f - c);
                fillB[i] = b[i] * c + ib * (1.0f - c);
            }
        }

        // Gentle 4-pass smoothing ONLY inside the filled hole so seams vanish while real background stays razor-sharp
        float[] smR = fillR, smG = fillG, smB = fillB;
        for (int pass = 0; pass < 4; pass++) {
            smR = boxBlur1(smR, bgW, bgH);
            smG = boxBlur1(smG, bgW, bgH);
            smB = boxBlur1(smB, bgW, bgH);
            for (int i = 0; i < n; i++) {
                float c = bgConf[i];
                if (c > 0.0f) {
                    smR[i] = r[i] * c + smR[i] * (1.0f - c);
                    smG[i] = g[i] * c + smG[i] * (1.0f - c);
                    smB[i] = b[i] * c + smB[i] * (1.0f - c);
                }
            }
        }

        int[] outPx = new int[n];
        for (int i = 0; i < n; i++) {
            int ri = clampInt(Math.round(smR[i]), 0, 255);
            int gi = clampInt(Math.round(smG[i]), 0, 255);
            int bi = clampInt(Math.round(smB[i]), 0, 255);
            outPx[i] = 0xFF000000 | (ri << 16) | (gi << 8) | bi;
        }
        return Bitmap.createBitmap(outPx, bgW, bgH, Bitmap.Config.ARGB_8888);
    }

    private static float[] dilateMask(float[] src, int w, int h, int radius) {
        float[] tmp = new float[w * h];
        for (int y = 0; y < h; y++) {
            int row = y * w;
            for (int x = 0; x < w; x++) {
                float m = 0f;
                int x0 = Math.max(0, x - radius);
                int x1 = Math.min(w - 1, x + radius);
                for (int k = x0; k <= x1; k++) {
                    float v = src[row + k];
                    if (v > m) m = v;
                }
                tmp[row + x] = m;
            }
        }
        float[] dst = new float[w * h];
        for (int x = 0; x < w; x++) {
            for (int y = 0; y < h; y++) {
                float m = 0f;
                int y0 = Math.max(0, y - radius);
                int y1 = Math.min(h - 1, y + radius);
                for (int k = y0; k <= y1; k++) {
                    float v = tmp[k * w + x];
                    if (v > m) m = v;
                }
                dst[y * w + x] = m;
            }
        }
        return dst;
    }

    private static float[] boxBlur1(float[] src, int w, int h) {
        float[] tmp = new float[w * h];
        for (int y = 0; y < h; y++) {
            int row = y * w;
            for (int x = 0; x < w; x++) {
                int xm = Math.max(0, x - 1);
                int xp = Math.min(w - 1, x + 1);
                tmp[row + x] = (src[row + xm] + src[row + x] * 2f + src[row + xp]) * 0.25f;
            }
        }
        float[] dst = new float[w * h];
        for (int y = 0; y < h; y++) {
            int ym = Math.max(0, y - 1) * w;
            int yc = y * w;
            int yp = Math.min(h - 1, y + 1) * w;
            for (int x = 0; x < w; x++) {
                dst[yc + x] = (tmp[ym + x] + tmp[yc + x] * 2f + tmp[yp + x]) * 0.25f;
            }
        }
        return dst;
    }

    private static float sampleBilinear(float[] data, int w, int h, float u, float v) {
        float fx = clamp(u * w - 0.5f, 0f, w - 1f);
        float fy = clamp(v * h - 0.5f, 0f, h - 1f);
        int x0 = (int) Math.floor(fx);
        int y0 = (int) Math.floor(fy);
        int x1 = Math.min(w - 1, x0 + 1);
        int y1 = Math.min(h - 1, y0 + 1);
        float tx = fx - x0;
        float ty = fy - y0;
        float a00 = data[y0 * w + x0];
        float a10 = data[y0 * w + x1];
        float a01 = data[y1 * w + x0];
        float a11 = data[y1 * w + x1];
        return (a00 * (1f - tx) + a10 * tx) * (1f - ty) + (a01 * (1f - tx) + a11 * tx) * ty;
    }

    private static Bitmap ensureSoftwareArgb8888(Bitmap bmp) {
        if (bmp.getConfig() == Bitmap.Config.ARGB_8888) {
            return bmp;
        }
        return bmp.copy(Bitmap.Config.ARGB_8888, false);
    }

    private static float smoothstep(float e0, float e1, float x) {
        float t = clamp((x - e0) / (e1 - e0), 0f, 1f);
        return t * t * (3f - 2f * t);
    }

    private static float clamp(float v, float lo, float hi) {
        return v < lo ? lo : (v > hi ? hi : v);
    }

    private static int clampInt(int v, int lo, int hi) {
        return v < lo ? lo : (v > hi ? hi : v);
    }
}
