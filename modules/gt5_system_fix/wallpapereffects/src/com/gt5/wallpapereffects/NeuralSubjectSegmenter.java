package com.gt5.wallpapereffects;

import android.content.Context;
import android.graphics.Bitmap;
import android.util.Log;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.HashMap;
import java.util.Map;

/**
 * Zero-bloat neural foreground subject segmenter.
 * Reuses Google's on-device Mosaic DM1 TFLite model and libtensorflowlite_jni.so
 * already present in /system/system_ext/priv-app/MagicPortraitWallpapers.
 */
final class NeuralSubjectSegmenter {
    private static final String TAG = "Gt5CinematicSeg";
    private static final String MAGIC_PORTRAIT_PKG = "com.google.android.apps.magicportrait";
    private static final String MODEL_ASSET = "mobile_bg_removal_mosaic_dm1_w_metadata.f16.tflite";

    static final class MaskResult {
        final int width;
        final int height;
        final float[] alpha; // row-major [0..1]
        final boolean neural;

        MaskResult(int width, int height, float[] alpha, boolean neural) {
            this.width = width;
            this.height = height;
            this.alpha = alpha;
            this.neural = neural;
        }
    }

    private final Context appContext;
    private Object interpreter;
    private int inputH = 512;
    private int inputW = 512;
    private int outputCount = 0;
    private int[][] outputShapes;
    private Method runMethod;
    private boolean initAttempted = false;

    NeuralSubjectSegmenter(Context context) {
        this.appContext = context.getApplicationContext();
    }

    private synchronized boolean ensureInitialized() {
        if (interpreter != null) return true;
        if (initAttempted) return false;
        initAttempted = true;

        try {
            Context mpCtx = appContext.createPackageContext(
                    MAGIC_PORTRAIT_PKG,
                    Context.CONTEXT_INCLUDE_CODE | Context.CONTEXT_IGNORE_SECURITY);
            File modelFile = ensureModelCached(mpCtx);
            if (modelFile == null) {
                Log.w(TAG, "Model file not available in MagicPortraitWallpapers");
                return false;
            }

            ClassLoader cl = mpCtx.getClassLoader();
            Class<?> interpCls = cl.loadClass("org.tensorflow.lite.Interpreter");
            Class<?> optsCls = cl.loadClass("org.tensorflow.lite.Interpreter$Options");

            Object opts = optsCls.getDeclaredConstructor().newInstance();
            Field numThreadsField = optsCls.getField("numThreads");
            numThreadsField.setInt(opts, 4);

            Constructor<?> ctor = interpCls.getConstructor(File.class, optsCls);
            Object interp = ctor.newInstance(modelFile, opts);

            Method getInputTensor = interpCls.getMethod("getInputTensor", int.class);
            Method getOutputTensorCount = interpCls.getMethod("getOutputTensorCount");
            Method getOutputTensor = interpCls.getMethod("getOutputTensor", int.class);
            Method runMulti = interpCls.getMethod("runForMultipleInputsOutputs", Object[].class, Map.class);

            Object inTensor = getInputTensor.invoke(interp, 0);
            int[] inShape = readTensorShape(inTensor);
            if (inShape != null && inShape.length >= 3) {
                inputH = inShape[1];
                inputW = inShape[2];
            }

            int outCnt = (Integer) getOutputTensorCount.invoke(interp);
            int[][] shapes = new int[outCnt][];
            for (int i = 0; i < outCnt; i++) {
                Object ot = getOutputTensor.invoke(interp, i);
                shapes[i] = readTensorShape(ot);
            }

            this.interpreter = interp;
            this.outputCount = outCnt;
            this.outputShapes = shapes;
            this.runMethod = runMulti;

            Log.i(TAG, "Loaded Google Mosaic DM1 TFLite model: input=" + inputW + "x" + inputH
                    + ", outputs=" + outCnt);
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "Neural segmenter init failed, will use depth fallback", t);
            return false;
        }
    }

    private static int[] readTensorShape(Object tensor) throws Exception {
        try {
            Method m = tensor.getClass().getMethod("shape");
            return (int[]) m.invoke(tensor);
        } catch (NoSuchMethodException e) {
            Field f = tensor.getClass().getField("shapeCopy");
            return (int[]) f.get(tensor);
        }
    }

    private File ensureModelCached(Context mpCtx) {
        try {
            File dir = new File(appContext.getCacheDir(), "models");
            if (!dir.exists()) dir.mkdirs();
            File dst = new File(dir, MODEL_ASSET);
            if (dst.exists() && dst.length() > 1_000_000L) {
                return dst;
            }
            File tmp = new File(dir, MODEL_ASSET + ".tmp");
            try (InputStream is = mpCtx.getAssets().open(MODEL_ASSET);
                 FileOutputStream fos = new FileOutputStream(tmp)) {
                byte[] buf = new byte[65536];
                int n;
                while ((n = is.read(buf)) > 0) {
                    fos.write(buf, 0, n);
                }
            }
            if (!tmp.renameTo(dst)) {
                return tmp;
            }
            return dst;
        } catch (Throwable t) {
            Log.w(TAG, "Failed to cache model from MagicPortraitWallpapers", t);
            return null;
        }
    }

    synchronized MaskResult segment(Bitmap srcBitmap) {
        if (!ensureInitialized()) {
            return null;
        }
        try {
            long t0 = System.nanoTime();
            Bitmap scaled = Bitmap.createScaledBitmap(srcBitmap, inputW, inputH, true);
            int[] pixels = new int[inputW * inputH];
            scaled.getPixels(pixels, 0, inputW, 0, 0, inputW, inputH);
            if (scaled != srcBitmap) {
                scaled.recycle();
            }

            // RaidSegmentationInference feeds FLOAT32 RGB in 0..255 range (CastOp(FLOAT32) without dividing by 255)
            ByteBuffer inBuf = ByteBuffer.allocateDirect(inputW * inputH * 3 * 4)
                    .order(ByteOrder.nativeOrder());
            for (int px : pixels) {
                inBuf.putFloat((float) ((px >> 16) & 0xFF));
                inBuf.putFloat((float) ((px >> 8) & 0xFF));
                inBuf.putFloat((float) (px & 0xFF));
            }
            inBuf.rewind();

            Map<Integer, Object> outputs = new HashMap<>(outputCount);
            ByteBuffer[] outBufs = new ByteBuffer[outputCount];
            for (int i = 0; i < outputCount; i++) {
                int elems = 1;
                if (outputShapes[i] != null) {
                    for (int d : outputShapes[i]) elems *= Math.max(1, d);
                }
                outBufs[i] = ByteBuffer.allocateDirect(elems * 4).order(ByteOrder.nativeOrder());
                outputs.put(i, outBufs[i]);
            }

            runMethod.invoke(interpreter, new Object[]{new Object[]{inBuf}, outputs});

            // Output tensor 1 is the foreground probability mask [1, outH, outW, 1] in [0..1]
            int maskIdx = outputCount > 1 ? 1 : 0;
            int[] maskShape = outputShapes[maskIdx];
            int outH = (maskShape != null && maskShape.length >= 3) ? maskShape[1] : inputH;
            int outW = (maskShape != null && maskShape.length >= 3) ? maskShape[2] : inputW;
            int ch = (maskShape != null && maskShape.length >= 4) ? maskShape[3] : 1;

            ByteBuffer maskBuf = outBufs[maskIdx];
            maskBuf.rewind();
            int total = outW * outH;
            float[] alpha = new float[total];
            for (int i = 0; i < total; i++) {
                float v = maskBuf.getFloat();
                for (int c = 1; c < ch; c++) {
                    maskBuf.getFloat();
                }
                if (v < 0.0f) v = 0.0f;
                else if (v > 1.0f) v = 1.0f;
                alpha[i] = v;
            }

            long ms = (System.nanoTime() - t0) / 1_000_000L;
            Log.i(TAG, "Neural segmentation done in " + ms + "ms (" + outW + "x" + outH + ")");
            return new MaskResult(outW, outH, alpha, true);
        } catch (Throwable t) {
            Log.w(TAG, "Neural inference error, falling back to continuous depth mesh", t);
            return null;
        }
    }

    synchronized void close() {
        if (interpreter != null) {
            try {
                interpreter.getClass().getMethod("close").invoke(interpreter);
            } catch (Throwable ignored) {
            }
            interpreter = null;
        }
    }
}
