import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../models/subscription_plan.dart';
import '../services/firebase_auth_service.dart';
import '../services/subscriptions_service.dart';
import '../services/tv_mode_service.dart';
import '../theme/app_colors.dart';
import 'tv_focusable.dart';

/// Abre la vista de planes y suscripción de Inutix TV (Mercado Pago Live).
///
/// - En móvil: hoja modal inferior deslizable.
/// - En Smart TV: diálogo centrado navegable con D-Pad.
Future<bool?> showSubscriptionSheet(
  BuildContext context, {
  SubscriptionsService? service,
}) {
  final isTv = TvModeService.of(context);
  if (isTv) {
    return showDialog<bool>(
      context: context,
      builder: (dialogContext) => Dialog(
        backgroundColor: AppColors.cardSurfaceFor(dialogContext),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: AppColors.cardBorderFor(dialogContext)),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 660),
          child: SubscriptionSheet(service: service),
        ),
      ),
    );
  }
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: AppColors.cardSurfaceFor(context),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    builder: (_) => SubscriptionSheet(service: service),
  );
}

class SubscriptionSheet extends StatefulWidget {
  const SubscriptionSheet({
    super.key,
    this.service,
    this.userOverride,
  });

  final SubscriptionsService? service;

  /// Usuario fijo opcional para pruebas de widget deterministas.
  final InutilUser? userOverride;

  @override
  State<SubscriptionSheet> createState() => _SubscriptionSheetState();
}

class _SubscriptionSheetState extends State<SubscriptionSheet>
    with WidgetsBindingObserver {
  SubscriptionsService get _service =>
      widget.service ?? SubscriptionsService.instance;

  SubscriptionCatalog _catalog = const SubscriptionCatalog();
  bool _loadingPlans = true;
  bool _loadFailed = false;
  bool _showMusicOnlyPlans = false;

  String? _busyPlanId;
  bool _checkingStatus = false;
  bool _awaitingPaymentReturn = false;
  bool _lastLaunchFailed = false;
  String? _pendingInitPoint;
  String? _pendingPlanName;
  String _pendingPlanId = '';
  InutilUser? _checkoutBeforeUser;
  bool _checkoutBeforePaid = false;
  String? _statusMessage;
  bool _statusIsError = false;
  bool _statusIsSuccess = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadCatalog(forceRefresh: false));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _awaitingPaymentReturn &&
        !_checkingStatus &&
        mounted) {
      unawaited(_checkSubscriptionStatus(fromResume: true));
    }
  }

  Future<void> _loadCatalog({required bool forceRefresh}) async {
    if (mounted) {
      setState(() {
        _loadingPlans = true;
        _loadFailed = false;
      });
    }
    final catalog = await _service.fetchCatalog(forceRefresh: forceRefresh);
    if (!mounted) return;
    setState(() {
      _catalog = catalog;
      _loadingPlans = false;
      _loadFailed = catalog.isEmpty;
    });
  }

  Future<void> _startCheckout(SubscriptionPlan plan) async {
    if (!plan.isCheckoutEligible || _busyPlanId != null) return;
    final isTv = TvModeService.instance.isTv;
    final beforeUser =
        widget.userOverride ?? InutilAuthService.instance.currentUser;
    setState(() {
      _busyPlanId = plan.id;
      _statusMessage = null;
      _statusIsError = false;
      _statusIsSuccess = false;
    });

    final beforePaid = await _service.checkSubscriptionPaidNow();
    final result = await _service.createCheckout(
      plan: plan,
      provider: _catalog.defaultProvider,
    );
    if (!mounted) return;

    if (!result.ok || !result.hasValidInitPoint) {
      setState(() {
        _busyPlanId = null;
        _statusMessage = result.errorMessage ??
            'No pudimos abrir Mercado Pago. Inténtalo de nuevo.';
        _statusIsError = true;
        _statusIsSuccess = false;
      });
      return;
    }

    // En Smart TV siempre mostramos QR escaneable; en móvil abrimos en
    // Chrome Custom Tabs (LaunchMode.inAppBrowserView, con fallback a
    // externalApplication si no está disponible) y si falla mostramos QR.
    bool launched = false;
    if (!isTv) {
      launched = await _service.openCheckoutUrl(result.initPoint);
    }
    if (!mounted) return;

    setState(() {
      _busyPlanId = null;
      _awaitingPaymentReturn = true;
      _lastLaunchFailed = !launched;
      _pendingInitPoint = result.initPoint;
      _pendingPlanName = plan.name;
      _pendingPlanId = plan.id;
      _checkoutBeforeUser = beforeUser;
      _checkoutBeforePaid = beforePaid;
      _statusIsError = false;
      _statusIsSuccess = false;
      _statusMessage = launched
          ? 'Abrimos Mercado Pago en tu navegador. Al completar el pago vuelve aquí y tu cuenta se activará automáticamente.'
          : isTv
              ? 'Escanea el código QR con tu celular para completar el pago en Mercado Pago y luego pulsa «Comprobar estado».'
              : 'No se encontró un navegador compatible. Escanea el código QR o copia el enlace de Mercado Pago.';
    });
  }

  Future<void> _checkSubscriptionStatus({bool fromResume = false}) async {
    if (_checkingStatus) return;
    final awaitingCheckout = _awaitingPaymentReturn;
    setState(() {
      _checkingStatus = true;
      if (!fromResume) {
        _statusMessage = 'Verificando estado de tu cuenta…';
        _statusIsError = false;
        _statusIsSuccess = false;
      }
    });

    final status = await _service.refreshSubscriptionStatus();
    if (!mounted) return;

    if (!awaitingCheckout) {
      setState(() {
        _checkingStatus = false;
        if (!fromResume) {
          _statusMessage = 'Estado de tu cuenta actualizado.';
          _statusIsError = false;
          _statusIsSuccess = false;
        }
      });
      return;
    }

    final afterUser = status.user ?? widget.userOverride;
    final activated = SubscriptionsService.isCheckoutConfirmed(
      beforeUser: _checkoutBeforeUser,
      afterUser: afterUser,
      beforeSubscriptionPaid: _checkoutBeforePaid,
      afterSubscriptionPaid: status.subscriptionPaid,
      targetPlanId: _pendingPlanId,
    );
    setState(() {
      _checkingStatus = false;
      if (activated) {
        _awaitingPaymentReturn = false;
        _lastLaunchFailed = false;
        _pendingInitPoint = null;
        _statusMessage =
            '¡Suscripción confirmada! Tu cuenta Inutix ya está activa.';
        _statusIsError = false;
        _statusIsSuccess = true;
      } else {
        _statusMessage = fromResume
            ? 'No se detectó ningún pago todavía. Si regresaste sin pagar, puedes elegir un plan cuando quieras; si ya pagaste, pulsa «Comprobar estado» en unos segundos.'
            : 'Todavía no llega la confirmación de pago de Mercado Pago. Si ya autorizaste el cobro, reintenta en unos segundos.';
        _statusIsError = false;
        _statusIsSuccess = false;
      }
    });

    if (activated && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text('¡Suscripción activada! Bienvenido a Inutix Pro.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  List<SubscriptionPlan> _orderedVisiblePlans() {
    // Muestra estrictamente los planes pagados (price > 0), ignorando
    // `free_active_15d` en botones de cobro.
    final tvAndCombo = <SubscriptionPlan>[];
    final musicOnly = <SubscriptionPlan>[];

    for (final p in _catalog.plans) {
      if (!p.isCheckoutEligible || p.price <= 0) continue;
      if (p.appliesToTv) {
        tvAndCombo.add(p);
      } else {
        musicOnly.add(p);
      }
    }

    // Orden estilo Inutix Music: Semanal -> Mensual -> Anual destacado ("Mejor valor").
    tvAndCombo.sort((a, b) {
      int weight(SubscriptionPlan p) {
        if (p.id == 'inutix_weekly') return 0;
        if (p.id == 'inutix_monthly') return 1;
        if (p.id == 'inutix_annual') return 2;
        if (p.id == 'inutix_combo_monthly') return 3;
        if (p.id == 'inutix_combo_annual') return 4;
        return 5;
      }

      return weight(a).compareTo(weight(b));
    });

    return <SubscriptionPlan>[
      ...tvAndCombo,
      if (_showMusicOnlyPlans) ...musicOnly,
    ];
  }

  String _resolveCurrentPlanLabel(InutilUser? user) {
    if (user == null) return 'Sin cuenta';
    if (user.isTrialing) {
      final days = user.accountDurationDays > 0 ? user.accountDurationDays : 3;
      return 'Prueba gratis ($days días)';
    }
    final pid = user.planId.trim();
    if (pid.isEmpty) {
      if (user.isAdmin || user.isPermanent) return 'Licencia Permanente';
      return user.licenseValid ? 'Cuenta activa' : 'Sin plan activo';
    }
    for (final p in _catalog.plans) {
      if (p.id == pid) return p.name;
    }
    return pid;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: InutilAuthService.instance,
      builder: (context, _) {
        final user = widget.userOverride ?? InutilAuthService.instance.currentUser;
        final accent = AppColors.accentFor(context);
        final onAccent = AppColors.onAccentFor(context);
        final heading = AppColors.contentHeadingFor(context);
        final sub = AppColors.contentSubtitleFor(context);
        final elevated = AppColors.elevatedSurfaceFor(context);
        final border = AppColors.cardBorderFor(context);
        final isTv = TvModeService.of(context);
        final maxHeight = MediaQuery.sizeOf(context).height * (isTv ? 0.86 : 0.88);
        final visiblePlans = _orderedVisiblePlans();
        final hasMusicOnly = _catalog.plans.any(
          (p) => !p.isFree && !p.appliesToTv && p.appliesToMusic,
        );

        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Cabecera estilo Inutix Music
                Row(
                  children: [
                    Icon(
                      Icons.workspace_premium_rounded,
                      color: accent,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Plan y suscripción',
                        style: TextStyle(
                          color: heading,
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.35,
                        ),
                      ),
                    ),
                    TvFocusable(
                      onTap: () => Navigator.of(context).pop(_statusIsSuccess),
                      borderRadius: BorderRadius.circular(20),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Icon(Icons.close_rounded, color: sub, size: 22),
                      ),
                    ),
                  ],
                ),

                if (user != null) ...[
                  const SizedBox(height: 10),
                  _CurrentAccountSummaryCard(
                    user: user,
                    planLabel: _resolveCurrentPlanLabel(user),
                    accent: accent,
                    heading: heading,
                    sub: sub,
                    surface: elevated,
                    border: border,
                  ),
                ],

                if (_statusMessage != null) ...[
                  const SizedBox(height: 12),
                  _StatusBanner(
                    message: _statusMessage!,
                    isError: _statusIsError,
                    isSuccess: _statusIsSuccess,
                    showCheckButton: false,
                    checking: _checkingStatus,
                    accent: accent,
                    onAccent: onAccent,
                    heading: heading,
                    onCheckPressed: () =>
                        unawaited(_checkSubscriptionStatus(fromResume: false)),
                  ),
                ],

                const SizedBox(height: 12),
                Container(
                  key: const ValueKey('subscription-bundle-notice'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: accent.withValues(alpha: 0.34),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.devices_rounded,
                        size: 18,
                        color: accent,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Una sola suscripción incluye Inutix Music + Inutix TV',
                          style: TextStyle(
                            color: heading,
                            fontSize: 12.6,
                            fontWeight: FontWeight.w700,
                            height: 1.28,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                if (_pendingInitPoint != null &&
                    (isTv || _lastLaunchFailed)) ...[
                  const SizedBox(height: 12),
                  _CheckoutQrFallbackCard(
                    initPoint: _pendingInitPoint!,
                    planName: _pendingPlanName ?? 'Suscripción Inutix',
                    isTv: isTv,
                    accent: accent,
                    onAccent: onAccent,
                    heading: heading,
                    sub: sub,
                    surface: elevated,
                    border: border,
                    onOpenBrowser: () =>
                        unawaited(_service.openCheckoutUrl(_pendingInitPoint!)),
                    onCopyLink: () {
                      Clipboard.setData(ClipboardData(text: _pendingInitPoint!));
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                        const SnackBar(
                          content: Text('Enlace de Mercado Pago copiado'),
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                  ),
                ],

                const SizedBox(height: 12),

                // Lista de planes
                Flexible(
                  child: _loadingPlans
                      ? Padding(
                          padding: const EdgeInsets.symmetric(vertical: 38),
                          child: Center(
                            child: CircularProgressIndicator(
                              key: const ValueKey('subscription-plans-loading'),
                              color: accent,
                            ),
                          ),
                        )
                      : (_loadFailed || visiblePlans.isEmpty)
                          ? _EmptyPlansCard(
                              accent: accent,
                              onAccent: onAccent,
                              heading: heading,
                              sub: sub,
                              onRetry: () =>
                                  unawaited(_loadCatalog(forceRefresh: true)),
                            )
                          : ListView.separated(
                              shrinkWrap: true,
                              itemCount: visiblePlans.length +
                                  (hasMusicOnly ? 1 : 0),
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (context, idx) {
                                if (idx == visiblePlans.length) {
                                  return Center(
                                    child: TextButton.icon(
                                      key: const ValueKey(
                                        'subscription-toggle-music-plans',
                                      ),
                                      onPressed: () => setState(() {
                                        _showMusicOnlyPlans =
                                            !_showMusicOnlyPlans;
                                      }),
                                      icon: Icon(
                                        _showMusicOnlyPlans
                                            ? Icons.expand_less_rounded
                                            : Icons.expand_more_rounded,
                                        size: 18,
                                        color: accent,
                                      ),
                                      label: Text(
                                        _showMusicOnlyPlans
                                            ? 'Ocultar planes solo Inutix Music'
                                            : 'Ver también planes solo Inutix Music',
                                        style: TextStyle(
                                          color: accent,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  );
                                }

                                final plan = visiblePlans[idx];
                                final isCurrent = user != null &&
                                    user.planId.trim().isNotEmpty &&
                                    user.planId.trim() == plan.id;
                                return _PlanCard(
                                  plan: plan,
                                  isCurrent: isCurrent,
                                  isBusy: _busyPlanId == plan.id,
                                  anyBusy: _busyPlanId != null,
                                  accent: accent,
                                  onAccent: onAccent,
                                  heading: heading,
                                  sub: sub,
                                  surface: elevated,
                                  border: border,
                                  onSubscribe: plan.isCheckoutEligible
                                      ? () => unawaited(_startCheckout(plan))
                                      : null,
                                );
                              },
                            ),
                ),

                const SizedBox(height: 12),
                TvFocusable(
                  key: const ValueKey('subscription-check-status-btn'),
                  onTap: _checkingStatus
                      ? null
                      : () => unawaited(
                            _checkSubscriptionStatus(fromResume: false),
                          ),
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 16,
                    ),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: border.withValues(alpha: 0.9),
                        width: 1.0,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_checkingStatus)
                          SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: accent,
                            ),
                          )
                        else
                          Icon(Icons.sync_rounded, size: 18, color: heading),
                        const SizedBox(width: 8),
                        Text(
                          _checkingStatus
                              ? 'Comprobando…'
                              : 'Comprobar estado',
                          style: TextStyle(
                            color: heading,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CurrentAccountSummaryCard extends StatelessWidget {
  const _CurrentAccountSummaryCard({
    required this.user,
    required this.planLabel,
    required this.accent,
    required this.heading,
    required this.sub,
    required this.surface,
    required this.border,
  });

  final InutilUser user;
  final String planLabel;
  final Color accent;
  final Color heading;
  final Color sub;
  final Color surface;
  final Color border;

  @override
  Widget build(BuildContext context) {
    final isPending = user.status == 'pending' && !user.isAdmin;
    final isSuspended = !user.isAdmin && !user.isActive && !isPending;
    final isExpired = !user.isAdmin && !isPending && user.isExpired;

    final String badgeText;
    final Color badgeColor;
    if (isSuspended) {
      badgeText = 'Suspendida';
      badgeColor = Colors.redAccent;
    } else if (isPending) {
      badgeText = 'Pendiente';
      badgeColor = accent;
    } else if (isExpired) {
      badgeText = 'Vencida';
      badgeColor = Colors.redAccent;
    } else if (user.isTrialing) {
      final d = user.trialDaysRemaining;
      badgeText = 'Prueba · $d ${d == 1 ? 'día' : 'días'}';
      badgeColor = accent;
    } else if (user.isAdmin || user.isPermanent) {
      badgeText = 'Permanente';
      badgeColor = accent;
    } else {
      badgeText = '${user.daysRemaining}d restantes';
      badgeColor = accent;
    }

    return Container(
      key: const ValueKey('subscription-current-plan'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Plan actual',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: sub,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  planLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: heading,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: badgeColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: badgeColor.withValues(alpha: 0.35)),
            ),
            child: Text(
              badgeText,
              style: TextStyle(
                color: badgeColor,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.message,
    required this.isError,
    required this.isSuccess,
    required this.showCheckButton,
    required this.checking,
    required this.accent,
    required this.onAccent,
    required this.heading,
    required this.onCheckPressed,
  });

  final String message;
  final bool isError;
  final bool isSuccess;
  final bool showCheckButton;
  final bool checking;
  final Color accent;
  final Color onAccent;
  final Color heading;
  final VoidCallback onCheckPressed;

  @override
  Widget build(BuildContext context) {
    final tone = isError
        ? Colors.redAccent
        : isSuccess
            ? const Color(0xFF10B981)
            : accent;
    return Container(
      key: const ValueKey('subscription-status-banner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withValues(alpha: 0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                isError
                    ? Icons.error_outline_rounded
                    : isSuccess
                        ? Icons.check_circle_rounded
                        : Icons.open_in_browser_rounded,
                color: tone,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(
                    color: heading,
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          if (showCheckButton) ...[
            const SizedBox(height: 10),
            TvFocusable(
              key: const ValueKey('subscription-check-status-btn'),
              onTap: checking ? null : onCheckPressed,
              borderRadius: BorderRadius.circular(999),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (checking)
                      SizedBox.square(
                        dimension: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: onAccent,
                        ),
                      )
                    else
                      Icon(Icons.refresh_rounded, size: 16, color: onAccent),
                    const SizedBox(width: 6),
                    Text(
                      checking ? 'Comprobando…' : 'Comprobar estado',
                      style: TextStyle(
                        color: onAccent,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CheckoutQrFallbackCard extends StatelessWidget {
  const _CheckoutQrFallbackCard({
    required this.initPoint,
    required this.planName,
    required this.isTv,
    required this.accent,
    required this.onAccent,
    required this.heading,
    required this.sub,
    required this.surface,
    required this.border,
    required this.onOpenBrowser,
    required this.onCopyLink,
  });

  final String initPoint;
  final String planName;
  final bool isTv;
  final Color accent;
  final Color onAccent;
  final Color heading;
  final Color sub;
  final Color surface;
  final Color border;
  final VoidCallback onOpenBrowser;
  final VoidCallback onCopyLink;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('subscription-checkout-qr-card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
            ),
            child: QrImageView(
              data: initPoint,
              size: isTv ? 104 : 78,
              backgroundColor: Colors.white,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  planName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: heading,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  'Escanea con tu celular o abre Mercado Pago para autorizar.',
                  style: TextStyle(color: sub, fontSize: 11.2, height: 1.3),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    TvFocusable(
                      onTap: onOpenBrowser,
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Text(
                          'Abrir navegador',
                          style: TextStyle(
                            color: accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                    if (!isTv)
                      TvFocusable(
                        onTap: onCopyLink,
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: border),
                          ),
                          child: Text(
                            'Copiar enlace',
                            style: TextStyle(
                              color: sub,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.plan,
    required this.isCurrent,
    required this.isBusy,
    required this.anyBusy,
    required this.accent,
    required this.onAccent,
    required this.heading,
    required this.sub,
    required this.surface,
    required this.border,
    required this.onSubscribe,
  });

  final SubscriptionPlan plan;
  final bool isCurrent;
  final bool isBusy;
  final bool anyBusy;
  final Color accent;
  final Color onAccent;
  final Color heading;
  final Color sub;
  final Color surface;
  final Color border;
  final VoidCallback? onSubscribe;

  @override
  Widget build(BuildContext context) {
    final isAnnualFeatured =
        plan.id == 'inutix_annual' && plan.isCheckoutEligible;
    final meta = <String>[
      if (plan.cycleDays > 0)
        plan.cycleDays >= 360
            ? '1 año'
            : '${plan.cycleDays} días',
      if (plan.deviceLimit > 0)
        plan.deviceLimit == 1
            ? '1 dispositivo'
            : '${plan.deviceLimit} dispositivos',
      if (plan.apps.length > 1)
        plan.apps.map((a) => a.toUpperCase()).join(' + ')
      else if (plan.appliesToTv)
        'TV'
      else
        'MUSIC',
    ];

    return Container(
      key: ValueKey('subscription-plan-${plan.id}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isCurrent
            ? accent.withValues(alpha: 0.16)
            : isAnnualFeatured
                ? accent.withValues(alpha: 0.12)
                : surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: (isCurrent || isAnnualFeatured)
              ? accent.withValues(alpha: isAnnualFeatured ? 0.85 : 0.6)
              : border,
          width: isAnnualFeatured ? 1.6 : 0.9,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      plan.name,
                      style: TextStyle(
                        color: heading,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (isAnnualFeatured)
                      Container(
                        key: ValueKey('subscription-badge-${plan.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Mejor valor',
                          style: TextStyle(
                            color: onAccent,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    if (isCurrent)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          'Tu plan',
                          style: TextStyle(
                            color: accent,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  plan.formattedPrice(),
                  style: TextStyle(
                    color: plan.isCheckoutEligible ? accent : sub,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (isAnnualFeatured) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Ahorras \$201 · 2 meses gratis',
                    key: ValueKey('subscription-savings-${plan.id}'),
                    style: TextStyle(
                      color: accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    meta.join(' · '),
                    style: TextStyle(color: sub, fontSize: 12, height: 1.3),
                  ),
                ],
                if (!plan.isCheckoutEligible) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Solo informativo · No requiere pago en Mercado Pago.',
                    key: ValueKey('subscription-info-only-${plan.id}'),
                    style: TextStyle(
                      color: sub,
                      fontSize: 10.8,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (plan.isCheckoutEligible)
            TvFocusable(
              key: ValueKey('subscription-buy-${plan.id}'),
              onTap: anyBusy ? null : onSubscribe,
              borderRadius: BorderRadius.circular(999),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: isAnnualFeatured
                      ? (anyBusy && !isBusy
                          ? accent.withValues(alpha: 0.45)
                          : accent)
                      : accent.withValues(
                          alpha: anyBusy && !isBusy ? 0.08 : 0.18,
                        ),
                  borderRadius: BorderRadius.circular(999),
                  border: isAnnualFeatured
                      ? null
                      : Border.all(
                          color: accent.withValues(alpha: 0.25),
                          width: 0.8,
                        ),
                ),
                child: isBusy
                    ? SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: isAnnualFeatured ? onAccent : accent,
                        ),
                      )
                    : Text(
                        'Comprar',
                        style: TextStyle(
                          color: isAnnualFeatured ? onAccent : heading,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
              ),
            )
          else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: border),
              ),
              child: Text(
                'Informativo',
                style: TextStyle(
                  color: sub,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _EmptyPlansCard extends StatelessWidget {
  const _EmptyPlansCard({
    required this.accent,
    required this.onAccent,
    required this.heading,
    required this.sub,
    required this.onRetry,
  });

  final Color accent;
  final Color onAccent;
  final Color heading;
  final Color sub;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      key: const ValueKey('subscription-plans-empty'),
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off_rounded, size: 36, color: sub),
          const SizedBox(height: 10),
          Text(
            'No pudimos cargar los planes en este momento.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: heading,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 14),
          TvFocusable(
            key: const ValueKey('subscription-plans-retry'),
            onTap: onRetry,
            borderRadius: BorderRadius.circular(999),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'Reintentar',
                style: TextStyle(
                  color: onAccent,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Formatea el aviso exacto de prueba gratis de 3 días:
/// `"Prueba gratis activa · te quedan X días (vence el DD/MM)"`.
String formatTrialBannerText(InutilUser user) {
  final days = user.trialDaysRemaining;
  final daysPart = days == 1 ? 'te queda 1 día' : 'te quedan $days días';
  final expiry = user.trialExpiryShortLabel;
  if (expiry.isNotEmpty) {
    return 'Prueba gratis activa · $daysPart (vence el $expiry)';
  }
  return 'Prueba gratis activa · $daysPart';
}

/// Banner no invasivo de prueba gratis (3 días) visible al entrar (Home) y en
/// Perfil / Ajustes **únicamente** cuando `subscriptionStatus == "trialing"` o
/// `planId == "trial"` en `users/{uid}`.
///
/// Para cuentas en `free_active_15d`, pagas o permanentes devuelve `SizedBox.shrink()`.
class TrialStatusBanner extends StatelessWidget {
  const TrialStatusBanner({
    super.key,
    this.horizontalPadding = 16,
    this.compact = false,
    this.userOverride,
    this.service,
  });

  final double horizontalPadding;
  final bool compact;
  final InutilUser? userOverride;
  final SubscriptionsService? service;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: InutilAuthService.instance,
      builder: (context, _) {
        final user = userOverride ?? InutilAuthService.instance.currentUser;
        if (user == null || !user.isTrialing) {
          return const SizedBox.shrink();
        }
        final accent = AppColors.accentFor(context);
        final heading = AppColors.contentHeadingFor(context);

        return Padding(
          key: const ValueKey('trial-status-banner'),
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            compact ? 0 : 2,
            horizontalPadding,
            compact ? 12 : 14,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: accent.withValues(alpha: 0.36),
                width: 1.0,
              ),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isCompactLayout = compact || constraints.maxWidth < 430;
                final header = Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.timer_outlined,
                        color: accent,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        formatTrialBannerText(user),
                        key: const ValueKey('trial-status-banner-text'),
                        style: TextStyle(
                          color: heading,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                        ),
                      ),
                    ),
                  ],
                );

                final cta = TvFocusable(
                  key: const ValueKey('trial-status-banner-cta'),
                  onTap: () => showSubscriptionSheet(
                    context,
                    service: service,
                  ),
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.20),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: accent.withValues(alpha: 0.26),
                        width: 0.8,
                      ),
                    ),
                    child: Text(
                      'Ver planes / Suscribirme',
                      style: TextStyle(
                        color: heading,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                );

                if (isCompactLayout) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      header,
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: cta,
                      ),
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(child: header),
                    const SizedBox(width: 12),
                    cta,
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}

/// Sección embebida de planes pagados de Mercado Pago para la pantalla de
/// licencia vencida o pendiente (`LICENSE_EXPIRED` / `LICENSE_PENDING`),
/// permitiendo pagar directamente sin pasos extra ni depender del administrador.
class InlineSubscriptionCheckoutSection extends StatefulWidget {
  const InlineSubscriptionCheckoutSection({
    super.key,
    this.service,
    this.onActivated,
  });

  final SubscriptionsService? service;
  final VoidCallback? onActivated;

  @override
  State<InlineSubscriptionCheckoutSection> createState() =>
      _InlineSubscriptionCheckoutSectionState();
}

class _InlineSubscriptionCheckoutSectionState
    extends State<InlineSubscriptionCheckoutSection>
    with WidgetsBindingObserver {
  SubscriptionsService get _service =>
      widget.service ?? SubscriptionsService.instance;

  SubscriptionCatalog _catalog = const SubscriptionCatalog();
  bool _loading = true;
  String? _busyPlanId;
  bool _awaitingReturn = false;
  bool _lastLaunchFailed = false;
  bool _checking = false;
  String? _pendingInitPoint;
  String? _pendingPlanName;
  String _pendingPlanId = '';
  InutilUser? _checkoutBeforeUser;
  bool _checkoutBeforePaid = false;
  String? _statusMessage;
  bool _statusIsError = false;
  bool _statusIsSuccess = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadPlans(forceRefresh: false));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _awaitingReturn &&
        !_checking &&
        mounted) {
      unawaited(_recheck(fromResume: true));
    }
  }

  Future<void> _loadPlans({required bool forceRefresh}) async {
    if (mounted) setState(() => _loading = true);
    final cat = await _service.fetchCatalog(forceRefresh: forceRefresh);
    if (!mounted) return;
    setState(() {
      _catalog = cat;
      _loading = false;
    });
  }

  List<SubscriptionPlan> _paidPlans() {
    final paid = _catalog.plans
        .where((p) => p.isCheckoutEligible && p.price > 0 && p.appliesToTv)
        .toList();
    paid.sort((a, b) {
      int w(SubscriptionPlan p) => switch (p.id) {
            'inutix_weekly' => 0,
            'inutix_monthly' => 1,
            'inutix_annual' => 2,
            _ => 3,
          };
      return w(a).compareTo(w(b));
    });
    return paid;
  }

  Future<void> _checkout(SubscriptionPlan plan) async {
    if (_busyPlanId != null || !plan.isCheckoutEligible) return;
    final isTv = TvModeService.instance.isTv;
    final beforeUser = InutilAuthService.instance.currentUser;
    setState(() {
      _busyPlanId = plan.id;
      _statusMessage = null;
      _statusIsError = false;
      _statusIsSuccess = false;
    });
    final beforePaid = await _service.checkSubscriptionPaidNow();
    final res = await _service.createCheckout(
      plan: plan,
      provider: _catalog.defaultProvider,
    );
    if (!mounted) return;
    if (!res.ok || !res.hasValidInitPoint) {
      setState(() {
        _busyPlanId = null;
        _statusMessage =
            res.errorMessage ?? 'No pudimos abrir Mercado Pago. Reintenta.';
        _statusIsError = true;
      });
      return;
    }
    bool launched = false;
    if (!isTv) {
      launched = await _service.openCheckoutUrl(res.initPoint);
    }
    if (!mounted) return;
    setState(() {
      _busyPlanId = null;
      _awaitingReturn = true;
      _lastLaunchFailed = !launched;
      _pendingInitPoint = res.initPoint;
      _pendingPlanName = plan.name;
      _pendingPlanId = plan.id;
      _checkoutBeforeUser = beforeUser;
      _checkoutBeforePaid = beforePaid;
      _statusIsError = false;
      _statusMessage = launched
          ? 'Abrimos Mercado Pago en tu navegador. Al completar el pago, vuelve y activaremos tu cuenta automáticamente.'
          : isTv
              ? 'Escanea el QR con tu celular para pagar en Mercado Pago y pulsa «Comprobar estado».'
              : 'Escanea el QR o abre el enlace de Mercado Pago para completar el pago.';
    });
  }

  Future<void> _recheck({bool fromResume = false}) async {
    if (_checking) return;
    setState(() => _checking = true);
    final res = await _service.refreshSubscriptionStatus();
    if (!mounted) return;
    final active = SubscriptionsService.isCheckoutConfirmed(
      beforeUser: _checkoutBeforeUser,
      afterUser: res.user,
      beforeSubscriptionPaid: _checkoutBeforePaid,
      afterSubscriptionPaid: res.subscriptionPaid,
      targetPlanId: _pendingPlanId,
    );
    setState(() {
      _checking = false;
      if (active) {
        _awaitingReturn = false;
        _pendingInitPoint = null;
        _statusIsSuccess = true;
        _statusIsError = false;
        _statusMessage = '¡Pago confirmado! Tu suscripción ya está activa.';
      } else {
        _statusIsError = false;
        _statusMessage = fromResume
            ? 'No se detectó ningún pago todavía. Si regresaste sin pagar, elige un plan para continuar o pulsa «Comprobar estado» si ya pagaste.'
            : 'Aún no llega la confirmación de Mercado Pago. Reintenta en unos segundos.';
      }
    });
    if (active) widget.onActivated?.call();
  }

  @override
  Widget build(BuildContext context) {
    final accent = AppColors.accentFor(context);
    final onAccent = AppColors.onAccentFor(context);
    final heading = AppColors.contentHeadingFor(context);
    final sub = AppColors.contentSubtitleFor(context);
    final surface = AppColors.cardSurfaceFor(context);
    final border = AppColors.cardBorderFor(context);
    final isTv = TvModeService.of(context);
    final plans = _paidPlans();

    return Column(
      key: const ValueKey('blocked-inline-subscriptions'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Una sola suscripción incluye Inutix Music + Inutix TV',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: heading,
            fontSize: 12.8,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 10),
        if (_statusMessage != null) ...[
          _StatusBanner(
            message: _statusMessage!,
            isError: _statusIsError,
            isSuccess: _statusIsSuccess,
            showCheckButton: _awaitingReturn,
            checking: _checking,
            accent: accent,
            onAccent: onAccent,
            heading: heading,
            onCheckPressed: () => unawaited(_recheck(fromResume: false)),
          ),
          const SizedBox(height: 10),
        ],
        if (_pendingInitPoint != null && (isTv || _lastLaunchFailed)) ...[
          _CheckoutQrFallbackCard(
            initPoint: _pendingInitPoint!,
            planName: _pendingPlanName ?? 'Suscripción Inutix',
            isTv: isTv,
            accent: accent,
            onAccent: onAccent,
            heading: heading,
            sub: sub,
            surface: surface,
            border: border,
            onOpenBrowser: () =>
                unawaited(_service.openCheckoutUrl(_pendingInitPoint!)),
            onCopyLink: () {
              Clipboard.setData(ClipboardData(text: _pendingInitPoint!));
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                const SnackBar(
                  content: Text('Enlace de Mercado Pago copiado'),
                  duration: Duration(seconds: 2),
                ),
              );
            },
          ),
          const SizedBox(height: 10),
        ],
        if (_loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: CircularProgressIndicator(color: accent, strokeWidth: 2.2),
            ),
          )
        else if (plans.isEmpty)
          _EmptyPlansCard(
            accent: accent,
            onAccent: onAccent,
            heading: heading,
            sub: sub,
            onRetry: () => unawaited(_loadPlans(forceRefresh: true)),
          )
        else
          for (var i = 0; i < plans.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            _PlanCard(
              plan: plans[i],
              isCurrent: false,
              isBusy: _busyPlanId == plans[i].id,
              anyBusy: _busyPlanId != null,
              accent: accent,
              onAccent: onAccent,
              heading: heading,
              sub: sub,
              surface: surface,
              border: border,
              onSubscribe: () => unawaited(_checkout(plans[i])),
            ),
          ],
      ],
    );
  }
}
