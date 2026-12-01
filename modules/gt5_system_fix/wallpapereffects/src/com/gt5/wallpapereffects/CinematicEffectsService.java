package com.gt5.wallpapereffects;

import android.app.wallpapereffectsgeneration.CinematicEffectRequest;
import android.app.wallpapereffectsgeneration.CinematicEffectResponse;
import android.graphics.Bitmap;
import android.service.wallpapereffectsgeneration.WallpaperEffectsGenerationService;
import android.util.Log;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Offline on-device Android 16 WallpaperEffectsGenerationService for Realme GT5 (RMX3820).
 * Provides 3D Cinematic Wallpaper depth & multi-layer mesh generation for MagicPortraitWallpapers
 * without requiring Google Android System Intelligence (com.google.android.as) or cloud downloads.
 */
public final class CinematicEffectsService extends WallpaperEffectsGenerationService {
    private static final String TAG = "Gt5CinematicSvc";
    private static final String TASK_PROBE = "cinematic-task-probe";
    private static final String TASK_DOWNLOAD = "cinematic-task-ml-download";

    private ExecutorService executor;
    private NeuralSubjectSegmenter segmenter;

    @Override
    public void onCreate() {
        super.onCreate();
        executor = Executors.newSingleThreadExecutor();
        segmenter = new NeuralSubjectSegmenter(this);
        Log.i(TAG, "Gt5CinematicEffectsService created");
    }

    @Override
    public void onDestroy() {
        if (executor != null) {
            executor.shutdownNow();
            executor = null;
        }
        if (segmenter != null) {
            segmenter.close();
            segmenter = null;
        }
        super.onDestroy();
    }

    @Override
    public void onGenerateCinematicEffect(CinematicEffectRequest request) {
        if (request == null) return;
        final String taskId = request.getTaskId();
        final Bitmap bitmap = request.getBitmap();
        Log.i(TAG, "onGenerateCinematicEffect: taskId=" + taskId
                + (bitmap != null ? (" bmp=" + bitmap.getWidth() + "x" + bitmap.getHeight() + "/" + bitmap.getConfig()) : " bmp=null"));

        // Model probe & download probes immediately report READY (100% offline, zero cloud download)
        if (TASK_PROBE.equals(taskId) || TASK_DOWNLOAD.equals(taskId)
                || (bitmap != null && bitmap.getWidth() <= 2 && bitmap.getHeight() <= 2)) {
            returnCinematicEffectResponse(
                    new CinematicEffectResponse.Builder(
                            CinematicEffectResponse.CINEMATIC_EFFECT_STATUS_OK, taskId)
                            .build());
            return;
        }

        if (bitmap == null || bitmap.getWidth() < 16 || bitmap.getHeight() < 16) {
            returnCinematicEffectResponse(
                    new CinematicEffectResponse.Builder(
                            CinematicEffectResponse.CINEMATIC_EFFECT_STATUS_IMAGE_FORMAT_NOT_SUITABLE, taskId)
                            .build());
            return;
        }

        executor.execute(() -> {
            try {
                CinematicEffectResponse resp = CinematicMeshGenerator.generate(taskId, bitmap, segmenter);
                returnCinematicEffectResponse(resp);
            } catch (Throwable t) {
                Log.e(TAG, "Failed to generate 3D cinematic effect for task=" + taskId, t);
                try {
                    returnCinematicEffectResponse(
                            new CinematicEffectResponse.Builder(
                                    CinematicEffectResponse.CINEMATIC_EFFECT_STATUS_ERROR, taskId)
                                    .build());
                } catch (Throwable ignored) {
                }
            }
        });
    }
}
