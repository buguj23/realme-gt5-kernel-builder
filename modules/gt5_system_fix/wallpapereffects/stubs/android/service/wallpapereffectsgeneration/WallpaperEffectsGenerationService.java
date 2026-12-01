package android.service.wallpapereffectsgeneration;

import android.app.Service;
import android.app.wallpapereffectsgeneration.CinematicEffectRequest;
import android.app.wallpapereffectsgeneration.CinematicEffectResponse;
import android.content.Intent;
import android.os.IBinder;

public abstract class WallpaperEffectsGenerationService extends Service {
    public static final String SERVICE_INTERFACE =
            "android.service.wallpapereffectsgeneration.WallpaperEffectsGenerationService";

    public abstract void onGenerateCinematicEffect(CinematicEffectRequest request);

    public final void returnCinematicEffectResponse(CinematicEffectResponse response) {
        throw new RuntimeException("Stub!");
    }

    @Override
    public void onCreate() {
        throw new RuntimeException("Stub!");
    }

    @Override
    public final IBinder onBind(Intent intent) {
        throw new RuntimeException("Stub!");
    }
}
