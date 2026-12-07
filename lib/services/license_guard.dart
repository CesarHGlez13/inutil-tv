import 'package:flutter/foundation.dart';

import 'app_integrity_service.dart';
import 'firebase_auth_service.dart';
import 'inutix_license_ticket_service.dart';

/// Capacidad protegida sobre la que se ejecuta un check independiente de
/// licencia (Fase 1.3 — defensa en profundidad con ≥5 puntos dispersos).
enum ProtectedFeature {
  vodPlaybackOnline,
  vodPlaybackOffline,
  liveTvChannel,
  offlineDownload,
  watchParty,
  cloudBackup,
  qrPairingApproval,
}

/// Resultado de una verificación independiente de [LicenseGuard].
@immutable
class LicenseGuardVerdict {
  const LicenseGuardVerdict({
    required this.allowed,
    required this.feature,
    this.reason = '',
    this.code = '',
  });

  final bool allowed;
  final ProtectedFeature feature;
  final String reason;
  final String code;
}

/// Guardián disperso e independiente de licencia y firma del APK (Fase 1.3).
///
/// Aunque un atacante parchee el gate de pantalla de login (`InutilAuthGate`),
/// cada capacidad crítica (reproducción VOD, sintonía de TV en vivo, descargas
/// offline, Salas de Cine, respaldo en la nube y vinculación QR) vuelve a
/// verificar de manera independiente:
/// 1. Sesión autenticada con `uid` real.
/// 2. Ausencia de expulsión, pausa por inactividad o rechazo del servidor.
/// 3. Integridad del APK en runtime ([AppIntegrityService]).
/// 4. Vigencia local y firma criptográfica ES256 del ticket del servidor
///    ([InutixLicenseTicketService]).
abstract final class LicenseGuard {
  /// Evalúa si la capacidad [feature] está autorizada en este instante.
  static LicenseGuardVerdict check(
    ProtectedFeature feature, {
    InutilAuthService? authOverride,
    AppIntegrityService? integrityOverride,
    InutixLicenseTicketService? ticketOverride,
  }) {
    final auth = authOverride ?? InutilAuthService.instance;
    final integrity = integrityOverride ?? AppIntegrityService.instance;
    final ticket = ticketOverride ?? auth.licenseTicket;

    // En modo de pruebas unitarias sin servidor de tickets, respetar la bandera
    // explícita de tests sin romper los suites existentes.
    if (auth.isOnlineValidationDisabled &&
        authOverride == null &&
        integrityOverride == null &&
        ticketOverride == null) {
      return LicenseGuardVerdict(allowed: true, feature: feature);
    }

    final user = auth.currentUser;
    if (user == null || user.uid.trim().isEmpty) {
      return LicenseGuardVerdict(
        allowed: false,
        feature: feature,
        code: 'UNAUTHENTICATED',
        reason: 'Inicia sesión con una cuenta activa para usar Inutix TV.',
      );
    }

    if (ticket.hasServerRejection) {
      return LicenseGuardVerdict(
        allowed: false,
        feature: feature,
        code: ticket.lastServerRejectionCode,
        reason: ticket.lastServerRejectionMessage.isNotEmpty
            ? ticket.lastServerRejectionMessage
            : 'Tu licencia fue rechazada por el servidor.',
      );
    }

    if (auth.isKickedOut) {
      return LicenseGuardVerdict(
        allowed: false,
        feature: feature,
        code: 'KICKED_OUT',
        reason: auth.kickedOutReason.isNotEmpty
            ? auth.kickedOutReason
            : 'Tu sesión fue cerrada en este dispositivo.',
      );
    }

    if (auth.isInactivityPaused) {
      return LicenseGuardVerdict(
        allowed: false,
        feature: feature,
        code: 'INACTIVITY_PAUSED',
        reason: 'Tu cuenta se encuentra pausada por inactividad.',
      );
    }

    if (!user.isAdmin && !user.licenseValid) {
      return LicenseGuardVerdict(
        allowed: false,
        feature: feature,
        code: 'LICENSE_INVALID',
        reason: auth.blockedReason.isNotEmpty
            ? auth.blockedReason
            : 'Tu licencia no está activa o ha vencido.',
      );
    }

    // APK re-firmado / modificado detectado en runtime:
    // Degradar agresivamente bloqueando descargas offline, reproducción
    // sin conexión y vinculación de otros dispositivos.
    if (integrity.isTampered) {
      final blocksOfflineOrSensitive =
          feature == ProtectedFeature.vodPlaybackOffline ||
              feature == ProtectedFeature.offlineDownload ||
              feature == ProtectedFeature.qrPairingApproval ||
              feature == ProtectedFeature.watchParty;
      if (blocksOfflineOrSensitive) {
        return LicenseGuardVerdict(
          allowed: false,
          feature: feature,
          code: 'TAMPERED_APK',
          reason:
              'Versión no oficial de Inutix TV detectada. Instala el APK oficial.',
        );
      }
      // Incluso para reproducción online, exigir ticket ES256 válido del
      // servidor (que rechazará la huella del APK con 403 INVALID_APP_SIGNATURE).
      if (!ticket.isOnlineStreamingAuthorized(
        uid: user.uid,
        deviceId: auth.deviceId,
      )) {
        return LicenseGuardVerdict(
          allowed: false,
          feature: feature,
          code: 'TAMPERED_APK_NO_TICKET',
          reason:
              'Versión no oficial de Inutix TV detectada. Instala el APK oficial.',
        );
      }
    }

    switch (feature) {
      case ProtectedFeature.vodPlaybackOnline:
      case ProtectedFeature.liveTvChannel:
        if (!auth.canStreamOnline) {
          return LicenseGuardVerdict(
            allowed: false,
            feature: feature,
            code: 'ONLINE_STREAM_DENIED',
            reason: auth.blockedReason.isNotEmpty
                ? auth.blockedReason
                : 'Conéctate a internet para validar tu licencia oficial.',
          );
        }
        return LicenseGuardVerdict(allowed: true, feature: feature);

      case ProtectedFeature.vodPlaybackOffline:
        if (!auth.canPlay) {
          return LicenseGuardVerdict(
            allowed: false,
            feature: feature,
            code: 'OFFLINE_PLAYBACK_DENIED',
            reason: auth.blockedReason.isNotEmpty
                ? auth.blockedReason
                : 'Necesitas validar tu licencia en línea para reproducir descargas.',
          );
        }
        return LicenseGuardVerdict(allowed: true, feature: feature);

      case ProtectedFeature.offlineDownload:
        if (!auth.canStreamOnline) {
          return LicenseGuardVerdict(
            allowed: false,
            feature: feature,
            code: 'DOWNLOAD_LICENSE_REQUIRED',
            reason: auth.blockedReason.isNotEmpty
                ? auth.blockedReason
                : 'Necesitas una licencia activa verificada para descargar contenido.',
          );
        }
        return LicenseGuardVerdict(allowed: true, feature: feature);

      case ProtectedFeature.watchParty:
      case ProtectedFeature.cloudBackup:
      case ProtectedFeature.qrPairingApproval:
        if (!auth.isAccessAllowed) {
          return LicenseGuardVerdict(
            allowed: false,
            feature: feature,
            code: 'ACCESS_DENIED',
            reason: auth.blockedReason.isNotEmpty
                ? auth.blockedReason
                : 'Tu cuenta debe estar activa para usar esta función.',
          );
        }
        // En modo estricto con ticket activo, verificar también el binding
        // criptográfico si no estamos en bypass de pruebas.
        if (!auth.isOnlineValidationDisabled &&
            ticket.isStrictEnforcementActive &&
            !ticket.isOfflinePlaybackAuthorized(
              uid: user.uid,
              deviceId: auth.deviceId,
            )) {
          return LicenseGuardVerdict(
            allowed: false,
            feature: feature,
            code: 'TICKET_REQUIRED',
            reason: auth.blockedReason.isNotEmpty
                ? auth.blockedReason
                : 'Conéctate a internet para validar tu licencia oficial.',
          );
        }
        return LicenseGuardVerdict(allowed: true, feature: feature);
    }
  }

  /// Atajo booleano para verificación rápida.
  static bool isAllowed(
    ProtectedFeature feature, {
    InutilAuthService? authOverride,
    AppIntegrityService? integrityOverride,
    InutixLicenseTicketService? ticketOverride,
  }) =>
      check(
        feature,
        authOverride: authOverride,
        integrityOverride: integrityOverride,
        ticketOverride: ticketOverride,
      ).allowed;
}
