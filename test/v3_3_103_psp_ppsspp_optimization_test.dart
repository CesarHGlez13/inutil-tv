import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PSP (PPSSPP) — Optimización C++ / EGL / Kotlin / Dart', () {
    final engineCpp =
        File('android/app/src/main/cpp/inutix_retro_engine.cpp').readAsStringSync();
    final glCpp =
        File('android/app/src/main/cpp/inutix_gl_renderer.cpp').readAsStringSync();
    final pluginKt =
        File('android/app/src/main/kotlin/dev/cesar/tubotv/InutixRetroPlugin.kt')
            .readAsStringSync();
    final serviceDart =
        File('lib/services/arcade_native_retro_service.dart').readAsStringSync();
    final screenDart =
        File('lib/screens/arcade_emulator_screen.dart').readAsStringSync();

    test('Opciones PPSSPP usan exactamente el case requerido por strcmp en libretro_ppsspp.so', () {
      // Case-sensitive en libretro_ppsspp.so: "JIT" (no "jit"), "Spanish" (no "spanish"), "Fast"
      expect(engineCpp, contains('coreVars["ppsspp_cpu_core"] = "JIT"'));
      expect(engineCpp, isNot(contains('coreVars["ppsspp_cpu_core"] = "jit"')));
      expect(engineCpp, contains('coreVars["ppsspp_language"] = "Spanish"'));
      expect(engineCpp, contains('coreVars["ppsspp_backend"] = "opengl"'));
      expect(engineCpp, contains('coreVars["ppsspp_software_rendering"] = "disabled"'));
      expect(engineCpp, contains('coreVars["ppsspp_fast_memory"] = "enabled"'));
      expect(engineCpp, contains('coreVars["ppsspp_io_timing_method"] = "Fast"'));
      expect(engineCpp, contains('coreVars["ppsspp_skip_gpu_readbacks"] = "enabled"'));
      expect(engineCpp, contains('coreVars["ppsspp_inflight_frames"] = "Up to 2"'));
      expect(engineCpp, contains('coreVars["ppsspp_depth_raster"] = "off"'));
      expect(engineCpp, contains('coreVars["ppsspp_lower_resolution_for_effects"] = "Balanced"'));
      expect(engineCpp, contains('coreVars["ppsspp_texture_anisotropic_filtering"] = "4x"'));
      expect(engineCpp, contains('coreVars["ppsspp_locked_cpu_speed"] = "333MHz"'));
      expect(engineCpp, contains('coreVars["ppsspp_frameskip"] = "disabled"'));
      expect(engineCpp, contains('coreVars["ppsspp_auto_frameskip"] = "disabled"'));
    });

    test('Contexto HW_RENDER solicita OpenGL ES 3.0+ (sin degradar PPSSPP a ES 2.0) y resuelve símbolos con dlsym', () {
      expect(engineCpp, contains('const bool wantGles3 = gEngine.hwRenderEnabled;'));
      expect(
        engineCpp,
        isNot(contains('gEngine.hwCallback.context_type != RETRO_HW_CONTEXT_OPENGLES2')),
      );
      expect(glCpp, contains('dlopen("libGLESv3.so"'));
      expect(glCpp, contains('dlsym(sGles3Lib, sym)'));
      expect(engineCpp, contains('RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION'));
    });

    test('Cero glReadPixels periódico durante juego activo y prioridad alta en hilo de emulación', () {
      expect(engineCpp, contains('setpriority(PRIO_PROCESS, 0, -10)'));
      expect(engineCpp, contains('gEngine.wantThumb.exchange(false'));
      expect(engineCpp, isNot(contains('thumbFrameCounter) % 15u')));
    });

    test('perfMode (auto / performance / quality) está conectado de Dart -> Kotlin -> C++', () {
      expect(serviceDart, contains("String perfMode = 'auto'"));
      expect(serviceDart, contains("'perfMode': perfMode"));
      expect(screenDart, contains('perfMode: _perfMode.id'));
      expect(pluginKt, contains('perfMode: String'));
      expect(pluginKt, contains('surfaceBufferSizeFor'));
      expect(pluginKt, contains('"quality" -> 1440 to 816'));
      expect(pluginKt, contains('"performance" -> 480 to 272'));
    });
  });
}
