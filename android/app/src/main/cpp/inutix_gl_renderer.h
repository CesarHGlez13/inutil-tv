#ifndef INUTIX_GL_RENDERER_H
#define INUTIX_GL_RENDERER_H

#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <android/native_window.h>

#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "libretro.h"

namespace inutix {

/// Renderizador hardware unificado EGL 1.4 + OpenGL ES 3.0 (con fallback GLES 2.0):
/// - Para núcleos 2D/PS1/Arcade/DS (software framebuffer): sube a textura GPU y
///   dibuja un quad hardware con filtro nítido o scanlines CRT en vivo.
/// - Para núcleos 3D hardware (PSP PPSSPP y Nintendo 64 Mupen64Plus-Next GLES3):
///   provee contexto GLES3 real + FBO offscreen (`RETRO_ENVIRONMENT_SET_HW_RENDER`)
///   con profundidad/stencil de 24 bits y blit directo a Flutter `SurfaceTexture`.
class GlRenderer {
public:
    GlRenderer();
    ~GlRenderer();

    bool init(ANativeWindow* window, bool requestGles3);
    /// Recrea únicamente el EGLSurface tras volver de segundo plano sin reiniciar el juego.
    /// Devuelve 0 = fallo, 1 = surface recreada (contexto intacto), 2 = contexto GL recreado.
    int recoverSurface(ANativeWindow* newWindow);
    void destroy();

    bool isReady() const { return ready_; }
    bool isGles3() const { return isGles3_; }
    bool needsSurfaceRecovery() const { return surfaceLost_; }
    const std::string& rendererName() const { return rendererName_; }

    /// Configura/redimensiona el FBO offscreen para núcleos `HW_RENDER` (PSP / N64).
    bool ensureHwFramebuffer(unsigned width, unsigned height, bool depth, bool stencil);
    uintptr_t hwFramebufferId() const { return static_cast<uintptr_t>(hwFbo_); }
    unsigned hwWidth() const { return hwW_; }
    unsigned hwHeight() const { return hwH_; }
    unsigned surfaceWidth() const { return surfaceW_; }
    unsigned surfaceHeight() const { return surfaceH_; }

    /// Activa o desactiva filtro visual CRT retro (scanlines sutiles).
    void setCrtFilter(bool enabled) { crtFilter_ = enabled; }

    /// Presenta un fotograma renderizado por GPU (`RETRO_HW_FRAME_BUFFER_VALID`).
    void presentHwFrame(unsigned width, unsigned height, bool bottomLeftOrigin);

    /// Sube y presenta un framebuffer software (`RGB565`, `XRGB8888`, `0RGB1555`).
    void presentSoftwareFrame(const void* data,
                              unsigned width,
                              unsigned height,
                              size_t pitch,
                              enum retro_pixel_format fmt);

    /// Presenta un fotograma software con relación de aspecto explícita del juego
    /// (ej. 4:3 para arcade vertical, 16:9 para PS1/N64).
    void presentSoftwareFrameAspect(const void* data,
                                    unsigned width,
                                    unsigned height,
                                    size_t pitch,
                                    enum retro_pixel_format fmt,
                                    float aspectRatio);

    /// Presenta un fotograma HW_RENDER con relación de aspecto explícita del juego.
    void presentHwFrameAspect(unsigned width, unsigned height, bool bottomLeftOrigin,
                              float aspectRatio);

    /// Activa rotación 90° CW del framebuffer vertical (arcade vertical -> horizontal).
    /// RetroArch/GGPOZ: FBNeo entrega 240x320 (alto) y el frontend lo rota 90° para
    /// mostrarlo en horizontal. Sin esto, el juego se ve de lado.
    void setRotate90Cw(bool enabled) { rotate90Cw_ = enabled; }
    bool rotate90Cw() const { return rotate90Cw_; }

    static retro_proc_address_t getProcAddress(const char* sym);

private:
    bool buildShaders();
    void drawTexture(GLuint tex,
                     unsigned texW,
                     unsigned texH,
                     float uMax,
                     float vMax,
                     bool flipY,
                     float aspectRatio = 0.0f,
                     bool rotate90Cw = false);

    ANativeWindow* window_ = nullptr;
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLConfig config_ = nullptr;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLSurface surface_ = EGL_NO_SURFACE;
    bool ready_ = false;
    bool isGles3_ = false;
    bool crtFilter_ = false;
    bool surfaceLost_ = false;
    bool rotate90Cw_ = false;

    GLuint program_ = 0;
    GLint locPos_ = -1;
    GLint locUv_ = -1;
    GLint locTex_ = -1;
    GLint locCrt_ = -1;
    GLint locTexSize_ = -1;

    // Textura para núcleos software
    GLuint swTex_ = 0;
    unsigned swW_ = 0;
    unsigned swH_ = 0;
    std::vector<uint32_t> rgbaBuf_;

    // FBO offscreen para núcleos 3D HW_RENDER (PSP / N64)
    GLuint hwFbo_ = 0;
    GLuint hwColorTex_ = 0;
    GLuint hwDepthStencilRb_ = 0;
    unsigned hwW_ = 0;
    unsigned hwH_ = 0;
    unsigned surfaceW_ = 0;
    unsigned surfaceH_ = 0;
    std::string rendererName_;
};

} // namespace inutix

#endif // INUTIX_GL_RENDERER_H
