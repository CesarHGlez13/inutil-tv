#include "inutix_gl_renderer.h"

#include <android/log.h>
#include <dlfcn.h>
#include <algorithm>
#include <cstring>

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "InutixGL", __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, "InutixGL", __VA_ARGS__)

namespace inutix {

static const char* kVertShaderSrc = R"GLSL(
attribute vec2 aPos;
attribute vec2 aUv;
varying vec2 vUv;
void main() {
    vUv = aUv;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)GLSL";

static const char* kFragShaderSrc = R"GLSL(
precision mediump float;
varying vec2 vUv;
uniform sampler2D uTex;
uniform float uCrt;
uniform vec2 uTexSize;
void main() {
    vec4 c = texture2D(uTex, vUv);
    if (uCrt > 0.5) {
        float scan = sin(vUv.y * uTexSize.y * 3.14159265) * 0.5 + 0.5;
        float shade = mix(0.84, 1.04, scan);
        c.rgb *= shade;
    }
    gl_FragColor = vec4(c.rgb, 1.0);
}
)GLSL";

GlRenderer::GlRenderer() = default;

GlRenderer::~GlRenderer() {
    destroy();
}

retro_proc_address_t GlRenderer::getProcAddress(const char* sym) {
    if (!sym) return nullptr;
    auto* p = reinterpret_cast<void*>(eglGetProcAddress(sym));
    if (p) return reinterpret_cast<retro_proc_address_t>(p);
    // En drivers Android EGL sin EGL_KHR_get_all_proc_addresses, eglGetProcAddress
    // puede devolver nullptr para símbolos core GLES 3.x (glBlitFramebuffer,
    // glGenVertexArrays, glMapBufferRange, etc.). Resolver por dlsym garantiza
    // que PPSSPP active el camino completo GLES 3.0/3.2 hardware.
    static void* sGles3Lib = dlopen("libGLESv3.so", RTLD_LAZY | RTLD_LOCAL);
    static void* sGles2Lib = dlopen("libGLESv2.so", RTLD_LAZY | RTLD_LOCAL);
    if (sGles3Lib) {
        p = dlsym(sGles3Lib, sym);
        if (p) return reinterpret_cast<retro_proc_address_t>(p);
    }
    if (sGles2Lib) {
        p = dlsym(sGles2Lib, sym);
        if (p) return reinterpret_cast<retro_proc_address_t>(p);
    }
    return reinterpret_cast<retro_proc_address_t>(dlsym(RTLD_DEFAULT, sym));
}

bool GlRenderer::init(ANativeWindow* window, bool requestGles3) {
    destroy();
    if (!window) return false;
    window_ = window;

    display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (display_ == EGL_NO_DISPLAY) {
        LOGE("eglGetDisplay failed");
        return false;
    }
    EGLint major = 0, minor = 0;
    if (!eglInitialize(display_, &major, &minor)) {
        LOGE("eglInitialize failed");
        destroy();
        return false;
    }

    const EGLint renderableBit = requestGles3 ? EGL_OPENGL_ES3_BIT : EGL_OPENGL_ES2_BIT;
    const EGLint attribs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, renderableBit,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_DEPTH_SIZE, 16,
        EGL_STENCIL_SIZE, 8,
        EGL_NONE
    };
    EGLint numConfigs = 0;
    if (!eglChooseConfig(display_, attribs, &config_, 1, &numConfigs) || numConfigs == 0) {
        // Fallback seguro a GLES2 sin stencil si GPU muy antigua
        const EGLint fallbackAttribs[] = {
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
            EGL_RED_SIZE, 8,
            EGL_GREEN_SIZE, 8,
            EGL_BLUE_SIZE, 8,
            EGL_NONE
        };
        if (!eglChooseConfig(display_, fallbackAttribs, &config_, 1, &numConfigs) || numConfigs == 0) {
            LOGE("eglChooseConfig failed");
            destroy();
            return false;
        }
        requestGles3 = false;
    }

    EGLint ctxAttribs3[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
    EGLint ctxAttribs2[] = { EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE };
    if (requestGles3) {
        context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, ctxAttribs3);
        isGles3_ = (context_ != EGL_NO_CONTEXT);
    }
    if (context_ == EGL_NO_CONTEXT) {
        context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, ctxAttribs2);
        isGles3_ = false;
    }
    if (context_ == EGL_NO_CONTEXT) {
        LOGE("eglCreateContext failed");
        destroy();
        return false;
    }

    surface_ = eglCreateWindowSurface(display_, config_, window_, nullptr);
    if (surface_ == EGL_NO_SURFACE) {
        LOGE("eglCreateWindowSurface failed");
        destroy();
        return false;
    }

    if (!eglMakeCurrent(display_, surface_, surface_, context_)) {
        LOGE("eglMakeCurrent failed");
        destroy();
        return false;
    }
    eglSwapInterval(display_, 0); // pacing exacto controlado por el bucle determinista

    EGLint qW = 0, qH = 0;
    eglQuerySurface(display_, surface_, EGL_WIDTH, &qW);
    eglQuerySurface(display_, surface_, EGL_HEIGHT, &qH);
    surfaceW_ = qW > 16 ? static_cast<unsigned>(qW) : 960;
    surfaceH_ = qH > 16 ? static_cast<unsigned>(qH) : 720;

    if (!buildShaders()) {
        destroy();
        return false;
    }

    glGenTextures(1, &swTex_);
    glBindTexture(GL_TEXTURE_2D, swTex_);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

    ready_ = true;
    surfaceLost_ = false;
    const char* glVer = reinterpret_cast<const char*>(glGetString(GL_VERSION));
    const char* glRen = reinterpret_cast<const char*>(glGetString(GL_RENDERER));
    rendererName_ = glRen ? glRen : "";
    LOGI("EGL/GLES initialized (GLES%d, EGL %d.%d, ver=%s, gpu=%s)",
         isGles3_ ? 3 : 2, major, minor,
         glVer ? glVer : "unknown", glRen ? glRen : "unknown");
    return true;
}

int GlRenderer::recoverSurface(ANativeWindow* newWindow) {
    ANativeWindow* target = newWindow ? newWindow : window_;
    if (!target) return 0;
    window_ = target;

    if (display_ != EGL_NO_DISPLAY && context_ != EGL_NO_CONTEXT && config_ != nullptr) {
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (surface_ != EGL_NO_SURFACE) {
            eglDestroySurface(display_, surface_);
            surface_ = EGL_NO_SURFACE;
        }
        surface_ = eglCreateWindowSurface(display_, config_, window_, nullptr);
        if (surface_ != EGL_NO_SURFACE &&
            eglMakeCurrent(display_, surface_, surface_, context_)) {
            eglSwapInterval(display_, 0);
            EGLint qW = 0, qH = 0;
            eglQuerySurface(display_, surface_, EGL_WIDTH, &qW);
            eglQuerySurface(display_, surface_, EGL_HEIGHT, &qH);
            surfaceW_ = qW > 16 ? static_cast<unsigned>(qW) : 960;
            surfaceH_ = qH > 16 ? static_cast<unsigned>(qH) : 720;
            ready_ = true;
            surfaceLost_ = false;
            LOGI("EGL surface recovered seamlessly (%ux%u)", surfaceW_, surfaceH_);
            return 1;
        }
    }
    LOGI("EGL context lost on resume; performing full GL re-init");
    const bool wantGles3 = isGles3_;
    if (init(target, wantGles3)) {
        return 2;
    }
    return 0;
}

static GLuint compileShader(GLenum type, const char* src) {
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, nullptr);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        glDeleteShader(s);
        return 0;
    }
    return s;
}

bool GlRenderer::buildShaders() {
    GLuint vs = compileShader(GL_VERTEX_SHADER, kVertShaderSrc);
    GLuint fs = compileShader(GL_FRAGMENT_SHADER, kFragShaderSrc);
    if (!vs || !fs) {
        if (vs) glDeleteShader(vs);
        if (fs) glDeleteShader(fs);
        return false;
    }
    program_ = glCreateProgram();
    glAttachShader(program_, vs);
    glAttachShader(program_, fs);
    glLinkProgram(program_);
    glDeleteShader(vs);
    glDeleteShader(fs);

    GLint ok = 0;
    glGetProgramiv(program_, GL_LINK_STATUS, &ok);
    if (!ok) {
        glDeleteProgram(program_);
        program_ = 0;
        return false;
    }
    locPos_ = glGetAttribLocation(program_, "aPos");
    locUv_ = glGetAttribLocation(program_, "aUv");
    locTex_ = glGetUniformLocation(program_, "uTex");
    locCrt_ = glGetUniformLocation(program_, "uCrt");
    locTexSize_ = glGetUniformLocation(program_, "uTexSize");
    return true;
}

bool GlRenderer::ensureHwFramebuffer(unsigned width, unsigned height, bool depth, bool stencil) {
    if (!ready_ || width == 0 || height == 0) return false;
    if (hwFbo_ != 0 && hwW_ == width && hwH_ == height) return true;

    if (hwDepthStencilRb_) { glDeleteRenderbuffers(1, &hwDepthStencilRb_); hwDepthStencilRb_ = 0; }
    if (hwColorTex_) { glDeleteTextures(1, &hwColorTex_); hwColorTex_ = 0; }
    if (hwFbo_) { glDeleteFramebuffers(1, &hwFbo_); hwFbo_ = 0; }

    glGenFramebuffers(1, &hwFbo_);
    glBindFramebuffer(GL_FRAMEBUFFER, hwFbo_);

    glGenTextures(1, &hwColorTex_);
    glBindTexture(GL_TEXTURE_2D, hwColorTex_);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, static_cast<GLsizei>(width),
                 static_cast<GLsizei>(height), 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, hwColorTex_, 0);

    if (depth || stencil) {
        glGenRenderbuffers(1, &hwDepthStencilRb_);
        glBindRenderbuffer(GL_RENDERBUFFER, hwDepthStencilRb_);
        if (isGles3_ && depth && stencil) {
            glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8,
                                  static_cast<GLsizei>(width), static_cast<GLsizei>(height));
            glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT,
                                      GL_RENDERBUFFER, hwDepthStencilRb_);
        } else {
            glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT16,
                                  static_cast<GLsizei>(width), static_cast<GLsizei>(height));
            glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_ATTACHMENT,
                                      GL_RENDERBUFFER, hwDepthStencilRb_);
        }
    }

    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    if (status != GL_FRAMEBUFFER_COMPLETE) {
        LOGE("HW FBO incomplete: 0x%x (%ux%u)", status, width, height);
        return false;
    }
    hwW_ = width;
    hwH_ = height;
    LOGI("HW FBO ready: %ux%u (fbo=%u)", width, height, hwFbo_);
    return true;
}

void GlRenderer::drawTexture(GLuint tex,
                             unsigned texW,
                             unsigned texH,
                             float uMax,
                             float vMax,
                             bool flipY,
                             float aspectRatio,
                             bool rotate90Cw) {
    if (!ready_ || !program_ || tex == 0 || texW == 0 || texH == 0) return;

    // Re-consultar siempre la superficie EGL: si setDefaultBufferSize cambió en vivo
    // (ej. gobernador FPS / cambio de tier PS2), el viewport debe seguir al tamaño real.
    {
        EGLint qW = 0, qH = 0;
        if (eglQuerySurface(display_, surface_, EGL_WIDTH, &qW) &&
            eglQuerySurface(display_, surface_, EGL_HEIGHT, &qH) &&
            qW > 16 && qH > 16) {
            surfaceW_ = static_cast<unsigned>(qW);
            surfaceH_ = static_cast<unsigned>(qH);
        } else if (surfaceW_ == 0 || surfaceH_ == 0) {
            surfaceW_ = 960;
            surfaceH_ = 720;
        }
    }

    // Restablecer estado mínimo por si un core HW_RENDER (PSP/N64) dejó scissor/blend/cull activos
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    glDisable(GL_SCISSOR_TEST);
    glDisable(GL_DEPTH_TEST);
    glDisable(GL_STENCIL_TEST);
    glDisable(GL_BLEND);
    glDisable(GL_CULL_FACE);
    glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);

    // ── ROTACIÓN 90° CW (arcade vertical -> horizontal) ──────────────────────────────────
    // RetroArch/GGPOZ: FBNeo entrega el framebuffer 240x320 (alto). El frontend lo rota
    // 90° en sentido horario para mostrarlo en horizontal (320x240). Sin rotación, el
    // juego se ve de lado. La rotación se aplica en el quad de vértices/UV (0 costo GPU).
    // Mapeo CW: (x,y) -> (h-1-y, x); en UV: u' = 1 - v, v' = u.
    const bool rot = rotate90Cw || rotate90Cw_;
    const unsigned dispW = rot ? texH : texW;
    const unsigned dispH = rot ? texW : texH;

    // ── ASPECT-RATIO FIT (letterbox/pillarbox): nunca estirar ──────────────────────────────
    // Tras rotar 90°, el aspect_ratio reportado (vertical, <1) se invierte:
    // sin esto el viewport quedaba en columna vertical aunque el quad rotara.
    float ar = aspectRatio > 0.1f ? (rot ? 1.0f / aspectRatio : aspectRatio)
                                  : static_cast<float>(dispW) / static_cast<float>(dispH);
    float surfAr = static_cast<float>(surfaceW_) / static_cast<float>(surfaceH_);
    float vpW = static_cast<float>(surfaceW_);
    float vpH = static_cast<float>(surfaceH_);
    if (ar > surfAr) {
        vpH = vpW / ar;
    } else if (ar < surfAr) {
        vpW = vpH * ar;
    }
    unsigned vpWi = static_cast<unsigned>(vpW);
    unsigned vpHi = static_cast<unsigned>(vpH);
    if (vpWi < 16) vpWi = 16;
    if (vpHi < 16) vpHi = 16;
    if (vpWi > surfaceW_) vpWi = surfaceW_;
    if (vpHi > surfaceH_) vpHi = surfaceH_;
    const unsigned vpX = (surfaceW_ - vpWi) / 2;
    const unsigned vpY = (surfaceH_ - vpHi) / 2;

    glViewport(static_cast<GLsizei>(vpX), static_cast<GLsizei>(vpY),
               static_cast<GLsizei>(vpWi), static_cast<GLsizei>(vpHi));
    glClearColor(0.0f, 0.0f, 0.0f, 1.0f);
    glClear(GL_COLOR_BUFFER_BIT);

    glUseProgram(program_);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, tex);
    glUniform1i(locTex_, 0);
    glUniform1f(locCrt_, crtFilter_ ? 1.0f : 0.0f);
    glUniform2f(locTexSize_, static_cast<float>(texW), static_cast<float>(texH));

    const float vTop = flipY ? vMax : 0.0f;
    const float vBot = flipY ? 0.0f : vMax;
    float verts[16];
    if (rot) {
        // CW 90°: esquina inferior izquierda de la pantalla muestra la esquina superior
        // izquierda de la textura original (u=0, v=vTop).
        verts[0] = -1.0f; verts[1] = -1.0f; verts[2] = 0.0f;    verts[3] = vTop;
        verts[4] =  1.0f; verts[5] = -1.0f; verts[6] = 0.0f;    verts[7] = vBot;
        verts[8] = -1.0f; verts[9] =  1.0f; verts[10] = uMax;   verts[11] = vTop;
        verts[12] = 1.0f; verts[13] =  1.0f; verts[14] = uMax;  verts[15] = vBot;
    } else {
        verts[0] = -1.0f; verts[1] = -1.0f; verts[2] = 0.0f;   verts[3] = vBot;
        verts[4] =  1.0f; verts[5] = -1.0f; verts[6] = uMax;   verts[7] = vBot;
        verts[8] = -1.0f; verts[9] =  1.0f; verts[10] = 0.0f;  verts[11] = vTop;
        verts[12] = 1.0f; verts[13] =  1.0f; verts[14] = uMax; verts[15] = vTop;
    }

    if (isGles3_) {
        glBindVertexArray(0);
    }
    glBindBuffer(GL_ARRAY_BUFFER, 0);
    glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, 0);
    glEnableVertexAttribArray(static_cast<GLuint>(locPos_));
    glEnableVertexAttribArray(static_cast<GLuint>(locUv_));
    glVertexAttribPointer(static_cast<GLuint>(locPos_), 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), verts);
    glVertexAttribPointer(static_cast<GLuint>(locUv_), 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), verts + 2);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glDisableVertexAttribArray(static_cast<GLuint>(locPos_));
    glDisableVertexAttribArray(static_cast<GLuint>(locUv_));

    if (!eglSwapBuffers(display_, surface_)) {
        EGLint err = eglGetError();
        if (err == EGL_BAD_SURFACE || err == EGL_CONTEXT_LOST || err == EGL_BAD_NATIVE_WINDOW) {
            surfaceLost_ = true;
            LOGE("eglSwapBuffers failed (0x%x); scheduling surface recovery", err);
        }
    }
}

void GlRenderer::presentHwFrame(unsigned width, unsigned height, bool bottomLeftOrigin) {
    if (!ready_ || hwColorTex_ == 0 || hwW_ == 0 || hwH_ == 0) return;
    const unsigned w = width > 0 ? width : hwW_;
    const unsigned h = height > 0 ? height : hwH_;
    const float uMax = std::clamp(static_cast<float>(w) / static_cast<float>(hwW_), 0.01f, 1.0f);
    const float vMax = std::clamp(static_cast<float>(h) / static_cast<float>(hwH_), 0.01f, 1.0f);
    drawTexture(hwColorTex_, w, h, uMax, vMax, /*flipY=*/bottomLeftOrigin);
}

void GlRenderer::presentHwFrameAspect(unsigned width, unsigned height, bool bottomLeftOrigin,
                                      float aspectRatio) {
    if (!ready_ || hwColorTex_ == 0 || hwW_ == 0 || hwH_ == 0) return;
    const unsigned w = width > 0 ? width : hwW_;
    const unsigned h = height > 0 ? height : hwH_;
    const float uMax = std::clamp(static_cast<float>(w) / static_cast<float>(hwW_), 0.01f, 1.0f);
    const float vMax = std::clamp(static_cast<float>(h) / static_cast<float>(hwH_), 0.01f, 1.0f);
    drawTexture(hwColorTex_, w, h, uMax, vMax, /*flipY=*/bottomLeftOrigin, aspectRatio, rotate90Cw_);
}

void GlRenderer::presentSoftwareFrame(const void* data,
                                      unsigned width,
                                      unsigned height,
                                      size_t pitch,
                                      enum retro_pixel_format fmt) {
    presentSoftwareFrameAspect(data, width, height, pitch, fmt, 0.0f);
}

void GlRenderer::presentSoftwareFrameAspect(const void* data,
                                            unsigned width,
                                            unsigned height,
                                            size_t pitch,
                                            enum retro_pixel_format fmt,
                                            float aspectRatio) {
    if (!ready_ || !data || width == 0 || height == 0) return;

    rgbaBuf_.resize(static_cast<size_t>(width) * height);
    if (fmt == RETRO_PIXEL_FORMAT_RGB565) {
        for (unsigned y = 0; y < height; ++y) {
            const auto* src = reinterpret_cast<const uint16_t*>(
                static_cast<const uint8_t*>(data) + y * pitch);
            uint32_t* dst = rgbaBuf_.data() + y * width;
            for (unsigned x = 0; x < width; ++x) {
                uint16_t p = src[x];
                uint32_t r = ((p >> 11) & 0x1F) * 255 / 31;
                uint32_t g = ((p >> 5) & 0x3F) * 255 / 63;
                uint32_t b = (p & 0x1F) * 255 / 31;
                dst[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
        }
    } else if (fmt == RETRO_PIXEL_FORMAT_XRGB8888) {
        for (unsigned y = 0; y < height; ++y) {
            const auto* src = reinterpret_cast<const uint32_t*>(
                static_cast<const uint8_t*>(data) + y * pitch);
            uint32_t* dst = rgbaBuf_.data() + y * width;
            for (unsigned x = 0; x < width; ++x) {
                uint32_t p = src[x];
                uint32_t r = (p >> 16) & 0xFF;
                uint32_t g = (p >> 8) & 0xFF;
                uint32_t b = p & 0xFF;
                dst[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
        }
    } else {
        for (unsigned y = 0; y < height; ++y) {
            const auto* src = reinterpret_cast<const uint16_t*>(
                static_cast<const uint8_t*>(data) + y * pitch);
            uint32_t* dst = rgbaBuf_.data() + y * width;
            for (unsigned x = 0; x < width; ++x) {
                uint16_t p = src[x];
                uint32_t r = ((p >> 10) & 0x1F) * 255 / 31;
                uint32_t g = ((p >> 5) & 0x1F) * 255 / 31;
                uint32_t b = (p & 0x1F) * 255 / 31;
                dst[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
        }
    }

    if (isGles3_) {
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    }
    glBindTexture(GL_TEXTURE_2D, swTex_);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    if (swW_ != width || swH_ != height) {
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, static_cast<GLsizei>(width),
                     static_cast<GLsizei>(height), 0, GL_RGBA, GL_UNSIGNED_BYTE, rgbaBuf_.data());
        swW_ = width;
        swH_ = height;
    } else {
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, static_cast<GLsizei>(width),
                        static_cast<GLsizei>(height), GL_RGBA, GL_UNSIGNED_BYTE, rgbaBuf_.data());
    }
    drawTexture(swTex_, width, height, 1.0f, 1.0f, /*flipY=*/false, aspectRatio, rotate90Cw_);
}

void GlRenderer::destroy() {
    ready_ = false;
    if (display_ != EGL_NO_DISPLAY && context_ != EGL_NO_CONTEXT) {
        eglMakeCurrent(display_, surface_, surface_, context_);
        if (hwDepthStencilRb_) { glDeleteRenderbuffers(1, &hwDepthStencilRb_); hwDepthStencilRb_ = 0; }
        if (hwColorTex_) { glDeleteTextures(1, &hwColorTex_); hwColorTex_ = 0; }
        if (hwFbo_) { glDeleteFramebuffers(1, &hwFbo_); hwFbo_ = 0; }
        if (swTex_) { glDeleteTextures(1, &swTex_); swTex_ = 0; }
        if (program_) { glDeleteProgram(program_); program_ = 0; }
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }
    if (display_ != EGL_NO_DISPLAY) {
        if (surface_ != EGL_NO_SURFACE) eglDestroySurface(display_, surface_);
        if (context_ != EGL_NO_CONTEXT) eglDestroyContext(display_, context_);
        eglTerminate(display_);
    }
    display_ = EGL_NO_DISPLAY;
    surface_ = EGL_NO_SURFACE;
    context_ = EGL_NO_CONTEXT;
    config_ = nullptr;
    window_ = nullptr;
    swW_ = swH_ = hwW_ = hwH_ = surfaceW_ = surfaceH_ = 0;
}

} // namespace inutix
