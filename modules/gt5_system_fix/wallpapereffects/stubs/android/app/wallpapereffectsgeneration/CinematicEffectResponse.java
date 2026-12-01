package android.app.wallpapereffectsgeneration;

import java.util.List;

public final class CinematicEffectResponse {
    public static final int CINEMATIC_EFFECT_STATUS_ERROR = 0;
    public static final int CINEMATIC_EFFECT_STATUS_OK = 1;
    public static final int CINEMATIC_EFFECT_STATUS_NOT_READY = 2;
    public static final int CINEMATIC_EFFECT_STATUS_PENDING = 3;
    public static final int CINEMATIC_EFFECT_STATUS_TOO_MANY_REQUESTS = 4;
    public static final int CINEMATIC_EFFECT_STATUS_FEATURE_DISABLED = 5;
    public static final int CINEMATIC_EFFECT_STATUS_IMAGE_FORMAT_NOT_SUITABLE = 6;
    public static final int CINEMATIC_EFFECT_STATUS_CONTENT_UNSUPPORTED = 7;
    public static final int CINEMATIC_EFFECT_STATUS_CONTENT_TARGET_ERROR = 8;
    public static final int CINEMATIC_EFFECT_STATUS_CONTENT_TOO_FLAT = 9;
    public static final int CINEMATIC_EFFECT_STATUS_ANIMATION_FAILURE = 10;

    public static final int IMAGE_CONTENT_TYPE_UNKNOWN = 0;
    public static final int IMAGE_CONTENT_TYPE_PEOPLE_PORTRAIT = 1;
    public static final int IMAGE_CONTENT_TYPE_LANDSCAPE = 2;
    public static final int IMAGE_CONTENT_TYPE_OTHER = 3;

    public static final class Builder {
        public Builder(int statusCode, String taskId) {
            throw new RuntimeException("Stub!");
        }

        public Builder setImageContentType(int imageContentType) {
            throw new RuntimeException("Stub!");
        }

        public Builder setTexturedMeshes(List<TexturedMesh> texturedMeshes) {
            throw new RuntimeException("Stub!");
        }

        public Builder setStartKeyFrame(CameraAttributes startKeyFrame) {
            throw new RuntimeException("Stub!");
        }

        public Builder setEndKeyFrame(CameraAttributes endKeyFrame) {
            throw new RuntimeException("Stub!");
        }

        public CinematicEffectResponse build() {
            throw new RuntimeException("Stub!");
        }
    }
}
