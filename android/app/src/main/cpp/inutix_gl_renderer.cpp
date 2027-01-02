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
uniform float uSharpPixel;
uniform vec2 uTexSize;
uniform vec2 uScale;
void main() {
    vec2 uv = vUv;
    if (uSharpPixel > 0.5) {
        vec2 t = vUv * uTexSize - 0.5;
        vec2 fl = floor(t);
        vec2 fr = fract(t);
        vec2 frSharp = clamp((fr - 0.5) * uScale + 0.5, 0.0, 1.0);
        uv = (fl + 0.5 + frSharp) / uTexSize;
    }
    vec4 c = texture2D(uTex, uv);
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
    // GL_LINEAR + shader Sharp-Bilinear: píxeles nítidos sin shimmer ni letras borrosas
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

    glGenBuffers(1, &quadVbo_);
    glBindBuffer(GL_ARRAY_BUFFER, quadVbo_);
    glBufferData(GL_ARRAY_BUFFER, 16 * sizeof(float), nullptr, GL_DYNAMIC_DRAW);
    glBindBuffer(GL_ARRAY_BUFFER, 0);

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
    locSharpPixel_ = glGetUniformLocation(program_, "uSharpPixel");
    locScale_ = glGetUniformLocation(program_, "uScale");
    return true;
}

void GlRenderer::refreshSurfaceSize() {
    if (!ready_ || display_ == EGL_NO_DISPLAY || surface_ == EGL_NO_SURFACE) return;
    EGLint qW = 0, qH = 0;
    if (eglQuerySurface(display_, surface_, EGL_WIDTH, &qW) &&
        eglQuerySurface(display_, surface_, EGL_HEIGHT, &qH) &&
        qW > 16 && qH > 16) {
        surfaceW_ = static_cast<unsigned>(qW);
        surfaceH_ = static_cast<unsigned>(qH);
    }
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
                             unsigned rotation,
                             bool sharpPixel) {
    if (!ready_ || !program_ || tex == 0 || texW == 0 || texH == 0) return;

    if (surfaceW_ == 0 || surfaceH_ == 0) {
        refreshSurfaceSize();
        if (surfaceW_ == 0 || surfaceH_ == 0) {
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

    const unsigned rot = rotation & 3u;
    const bool swappedAxes = (rot == 1u || rot == 3u);
    (void)aspectRatio;

    // El quad cubre 100% del SurfaceTexture en opaco (alpha=1.0, blend OFF): omitir glClear
    // evita un pase completo de limpieza TBDR en GPUs Adreno/Mali cada fotograma.
    glViewport(0, 0, static_cast<GLsizei>(surfaceW_), static_cast<GLsizei>(surfaceH_));

    glUseProgram(program_);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, tex);
    glUniform1i(locTex_, 0);
    glUniform1f(locCrt_, crtFilter_ ? 1.0f : 0.0f);
    glUniform1f(locSharpPixel_, sharpPixel ? 1.0f : 0.0f);
    glUniform2f(locTexSize_, static_cast<float>(texW), static_cast<float>(texH));
    if (locScale_ >= 0) {
        const float sx = swappedAxes
            ? std::max(1.0f, static_cast<float>(surfaceH_) / static_cast<float>(texW))
            : std::max(1.0f, static_cast<float>(surfaceW_) / static_cast<float>(texW));
        const float sy = swappedAxes
            ? std::max(1.0f, static_cast<float>(surfaceW_) / static_cast<float>(texH))
            : std::max(1.0f, static_cast<float>(surfaceH_) / static_cast<float>(texH));
        glUniform2f(locScale_, sx, sy);
    }

    const float vTop = flipY ? vMax : 0.0f;
    const float vBot = flipY ? 0.0f : vMax;
    float verts[16];
    if (rot == 1u) {
        // 90° CCW (arcade vertical estándar FBNeo):
        // BL -> (0, vTop), BR -> (0, vBot), TL -> (uMax, vTop), TR -> (uMax, vBot)
        verts[0] = -1.0f; verts[1] = -1.0f; verts[2] = 0.0f;   verts[3] = vTop;
        verts[4] =  1.0f; verts[5] = -1.0f; verts[6] = 0.0f;   verts[7] = vBot;
        verts[8] = -1.0f; verts[9] =  1.0f; verts[10] = uMax;  verts[11] = vTop;
        verts[12] = 1.0f; verts[13] =  1.0f; verts[14] = uMax; verts[15] = vBot;
    } else if (rot == 2u) {
        // 180°
        verts[0] = -1.0f; verts[1] = -1.0f; verts[2] = uMax;   verts[3] = vTop;
        verts[4] =  1.0f; verts[5] = -1.0f; verts[6] = 0.0f;   verts[7] = vTop;
        verts[8] = -1.0f; verts[9] =  1.0f; verts[10] = uMax;  verts[11] = vBot;
        verts[12] = 1.0f; verts[13] =  1.0f; verts[14] = 0.0f; verts[15] = vBot;
    } else if (rot == 3u) {
        // 270° CCW (90° CW)
        verts[0] = -1.0f; verts[1] = -1.0f; verts[2] = uMax;   verts[3] = vBot;
        verts[4] =  1.0f; verts[5] = -1.0f; verts[6] = uMax;   verts[7] = vTop;
        verts[8] = -1.0f; verts[9] =  1.0f; verts[10] = 0.0f;  verts[11] = vBot;
        verts[12] = 1.0f; verts[13] =  1.0f; verts[14] = 0.0f; verts[15] = vTop;
    } else {
        // 0° (normal)
        verts[0] = -1.0f; verts[1] = -1.0f; verts[2] = 0.0f;   verts[3] = vBot;
        verts[4] =  1.0f; verts[5] = -1.0f; verts[6] = uMax;   verts[7] = vBot;
        verts[8] = -1.0f; verts[9] =  1.0f; verts[10] = 0.0f;  verts[11] = vTop;
        verts[12] = 1.0f; verts[13] =  1.0f; verts[14] = uMax; verts[15] = vTop;
    }

    if (isGles3_) {
        glBindVertexArray(0);
    }
    glBindBuffer(GL_ELEMENT_ARRAY_BUFFER, 0);
    if (quadVbo_ != 0) {
        glBindBuffer(GL_ARRAY_BUFFER, quadVbo_);
        glBufferSubData(GL_ARRAY_BUFFER, 0, sizeof(verts), verts);
        glEnableVertexAttribArray(static_cast<GLuint>(locPos_));
        glEnableVertexAttribArray(static_cast<GLuint>(locUv_));
        glVertexAttribPointer(static_cast<GLuint>(locPos_), 2, GL_FLOAT, GL_FALSE,
                              4 * sizeof(float), reinterpret_cast<const void*>(0));
        glVertexAttribPointer(static_cast<GLuint>(locUv_), 2, GL_FLOAT, GL_FALSE,
                              4 * sizeof(float), reinterpret_cast<const void*>(2 * sizeof(float)));
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        glDisableVertexAttribArray(static_cast<GLuint>(locPos_));
        glDisableVertexAttribArray(static_cast<GLuint>(locUv_));
        glBindBuffer(GL_ARRAY_BUFFER, 0);
    } else {
        glBindBuffer(GL_ARRAY_BUFFER, 0);
        glEnableVertexAttribArray(static_cast<GLuint>(locPos_));
        glEnableVertexAttribArray(static_cast<GLuint>(locUv_));
        glVertexAttribPointer(static_cast<GLuint>(locPos_), 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), verts);
        glVertexAttribPointer(static_cast<GLuint>(locUv_), 2, GL_FLOAT, GL_FALSE, 4 * sizeof(float), verts + 2);
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        glDisableVertexAttribArray(static_cast<GLuint>(locPos_));
        glDisableVertexAttribArray(static_cast<GLuint>(locUv_));
    }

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
    drawTexture(hwColorTex_, w, h, uMax, vMax, /*flipY=*/bottomLeftOrigin, 0.0f, 0u, /*sharpPixel=*/false);
}

void GlRenderer::presentHwFrameAspect(unsigned width, unsigned height, bool bottomLeftOrigin,
                                      float aspectRatio) {
    if (!ready_ || hwColorTex_ == 0 || hwW_ == 0 || hwH_ == 0) return;
    const unsigned w = width > 0 ? width : hwW_;
    const unsigned h = height > 0 ? height : hwH_;
    const float uMax = std::clamp(static_cast<float>(w) / static_cast<float>(hwW_), 0.01f, 1.0f);
    const float vMax = std::clamp(static_cast<float>(h) / static_cast<float>(hwH_), 0.01f, 1.0f);
    drawTexture(hwColorTex_, w, h, uMax, vMax, /*flipY=*/bottomLeftOrigin, aspectRatio, rotation_, /*sharpPixel=*/false);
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

    const void* uploadPtr = nullptr;
    GLenum glFmt = GL_RGBA;
    GLenum glType = GL_UNSIGNED_BYTE;
    GLint unpackAlign = 4;

    if (fmt == RETRO_PIXEL_FORMAT_RGB565) {
        // Camino nativo GPU RGB565: 0 divisiones CPU y 50% menos ancho de banda RAM->GPU.
        glFmt = GL_RGB;
        glType = GL_UNSIGNED_SHORT_5_6_5;
        unpackAlign = 2;
        const size_t rowBytes = static_cast<size_t>(width) * 2u;
        if (pitch == rowBytes) {
            uploadPtr = data;
        } else {
            rgb565Buf_.resize(static_cast<size_t>(width) * height);
            const auto* srcBase = static_cast<const uint8_t*>(data);
            auto* dstBase = reinterpret_cast<uint8_t*>(rgb565Buf_.data());
            for (unsigned y = 0; y < height; ++y) {
                std::memcpy(dstBase + y * rowBytes, srcBase + y * pitch, rowBytes);
            }
            uploadPtr = rgb565Buf_.data();
        }
    } else if (fmt == RETRO_PIXEL_FORMAT_XRGB8888) {
        rgbaBuf_.resize(static_cast<size_t>(width) * height);
        for (unsigned y = 0; y < height; ++y) {
            const auto* src = reinterpret_cast<const uint32_t*>(
                static_cast<const uint8_t*>(data) + y * pitch);
            uint32_t* dst = rgbaBuf_.data() + y * width;
            for (unsigned x = 0; x < width; ++x) {
                const uint32_t p = src[x];
                dst[x] = 0xFF000000u |
                         ((p & 0x000000FFu) << 16) |
                         (p & 0x0000FF00u) |
                         ((p & 0x00FF0000u) >> 16);
            }
        }
        uploadPtr = rgbaBuf_.data();
    } else {
        rgbaBuf_.resize(static_cast<size_t>(width) * height);
        for (unsigned y = 0; y < height; ++y) {
            const auto* src = reinterpret_cast<const uint16_t*>(
                static_cast<const uint8_t*>(data) + y * pitch);
            uint32_t* dst = rgbaBuf_.data() + y * width;
            for (unsigned x = 0; x < width; ++x) {
                const uint16_t p = src[x];
                const uint32_t r5 = (p >> 10) & 0x1Fu;
                const uint32_t g5 = (p >> 5) & 0x1Fu;
                const uint32_t b5 = p & 0x1Fu;
                const uint32_t r = (r5 << 3) | (r5 >> 2);
                const uint32_t g = (g5 << 3) | (g5 >> 2);
                const uint32_t b = (b5 << 3) | (b5 >> 2);
                dst[x] = 0xFF000000u | (b << 16) | (g << 8) | r;
            }
        }
        uploadPtr = rgbaBuf_.data();
    }

    if (isGles3_) {
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0);
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    }
    glBindTexture(GL_TEXTURE_2D, swTex_);
    glPixelStorei(GL_UNPACK_ALIGNMENT, unpackAlign);
    if (swW_ != width || swH_ != height || swGlFmt_ != glFmt || swGlType_ != glType) {
        glTexImage2D(GL_TEXTURE_2D, 0, static_cast<GLint>(glFmt), static_cast<GLsizei>(width),
                     static_cast<GLsizei>(height), 0, glFmt, glType, uploadPtr);
        swW_ = width;
        swH_ = height;
        swGlFmt_ = glFmt;
        swGlType_ = glType;
    } else {
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, static_cast<GLsizei>(width),
                        static_cast<GLsizei>(height), glFmt, glType, uploadPtr);
    }
    drawTexture(swTex_, width, height, 1.0f, 1.0f, /*flipY=*/false, aspectRatio, rotation_, /*sharpPixel=*/true);
}

void GlRenderer::destroy() {
    ready_ = false;
    if (display_ != EGL_NO_DISPLAY && context_ != EGL_NO_CONTEXT) {
        eglMakeCurrent(display_, surface_, surface_, context_);
        if (hwDepthStencilRb_) { glDeleteRenderbuffers(1, &hwDepthStencilRb_); hwDepthStencilRb_ = 0; }
        if (hwColorTex_) { glDeleteTextures(1, &hwColorTex_); hwColorTex_ = 0; }
        if (hwFbo_) { glDeleteFramebuffers(1, &hwFbo_); hwFbo_ = 0; }
        if (swTex_) { glDeleteTextures(1, &swTex_); swTex_ = 0; }
        if (quadVbo_) { glDeleteBuffers(1, &quadVbo_); quadVbo_ = 0; }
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
    swGlFmt_ = swGlType_ = 0;
}

} // namespace inutix
