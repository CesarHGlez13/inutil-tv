import 'package:flutter/foundation.dart';

/// Plan de suscripción inmutable retornado por `GET /v1/subscriptions/plans`.
@immutable
class SubscriptionPlan {
  const SubscriptionPlan({
    required this.id,
    required this.name,
    this.cycleDays = 0,
    this.price = 0,
    this.currency = 'MXN',
    this.provider = '',
    String? productId,
    bool? isFree,
    this.apps = const <String>[],
    this.deviceLimit = 0,
    this.lifetime = false,
  })  : productId = (productId == null || productId == '') ? id : productId,
        isFree = isFree ?? (price <= 0 || id == 'free_active_15d');

  final String id;
  final String name;
  final int cycleDays;
  final double price;
  final String currency;
  final String provider;
  final String productId;
  final bool isFree;
  final List<String> apps;
  final int deviceLimit;
  final bool lifetime;

  String get planId => id;
  String get title => name;
  int get durationDays => cycleDays;

  /// `free_active_15d` y planes gratuitos ($0) son estrictamente informativos:
  /// nunca deben enviarse a `POST /v1/subscriptions/checkout`.
  bool get isCheckoutEligible =>
      !isFree && price > 0 && id != 'free_active_15d' && !lifetime;

  bool appliesToApp(String app) {
    if (apps.isEmpty) return true;
    final target = app.trim().toLowerCase();
    if (target.isEmpty) return true;
    return apps.contains(target);
  }

  bool get appliesToTv => appliesToApp('tv');
  bool get appliesToMusic => appliesToApp('music');
  bool get isCombo => apps.contains('tv') && apps.contains('music');
  bool get isAnnual => cycleDays >= 360;

  String formattedPrice() {
    if (isFree || price <= 0) return 'Gratis';
    final normalizedCurrency = currency.trim().toUpperCase();
    final isWhole = price == price.roundToDouble();
    final rawAmount =
        isWhole ? price.toInt().toString() : price.toStringAsFixed(2);
    final amount = _formatWithThousands(rawAmount);
    if (normalizedCurrency.isEmpty) return '\$$amount';
    return '\$$amount $normalizedCurrency';
  }

  static String _formatWithThousands(String numeric) {
    final parts = numeric.split('.');
    final intPart = parts[0];
    final buf = StringBuffer();
    for (var i = 0; i < intPart.length; i++) {
      final fromRight = intPart.length - i;
      if (i > 0 && fromRight % 3 == 0) buf.write(',');
      buf.write(intPart[i]);
    }
    if (parts.length > 1) {
      buf.write('.${parts[1]}');
    }
    return buf.toString();
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'planId': id,
        'name': name,
        'cycleDays': cycleDays,
        'price': price,
        'currency': currency,
        'provider': provider,
        'productId': productId,
        'isFree': isFree,
        'apps': apps,
        'deviceLimit': deviceLimit,
        'lifetime': lifetime,
      };

  static SubscriptionPlan? tryFromJson(dynamic raw) {
    if (raw is! Map) return null;
    final map = raw is Map<String, dynamic>
        ? raw
        : raw.map((key, value) => MapEntry(key.toString(), value));

    final id = _readFirstString(map, const ['id', 'planId', 'productId']);
    if (id.isEmpty) return null;

    final name = _readFirstString(map, const ['name', 'title']);
    final cycleDays = _readFirstInt(
      map,
      const ['cycleDays', 'durationDays', 'days'],
      fallback: 0,
    );
    final price =
        _readFirstDouble(map, const ['price', 'amount'], fallback: 0);
    final rawCurrency = _readFirstString(map, const ['currency', 'moneda']);
    final currency =
        rawCurrency.isNotEmpty ? rawCurrency.toUpperCase() : 'MXN';
    final provider = _readFirstString(map, const ['provider']);
    final productId = _readFirstString(
      map,
      const ['productId', 'providerProductId', 'planId', 'id'],
    );
    final isFree = _readFirstBool(map, const ['isFree', 'free']) ??
        (price <= 0 || id == 'free_active_15d');
    final apps = _readStringList(map['apps']);
    final deviceLimit = _readFirstInt(
      map,
      const ['deviceLimit', 'maxDevices'],
      fallback: 0,
    );
    final lifetime =
        _readFirstBool(map, const ['lifetime', 'isLifetime']) ?? false;

    return SubscriptionPlan(
      id: id,
      name: name.isNotEmpty ? name : id,
      cycleDays: cycleDays < 0 ? 0 : cycleDays,
      price: price < 0 ? 0 : price,
      currency: currency,
      provider: provider,
      productId: productId.isNotEmpty ? productId : id,
      isFree: isFree,
      apps: apps,
      deviceLimit: deviceLimit < 0 ? 0 : deviceLimit,
      lifetime: lifetime,
    );
  }

  static List<SubscriptionPlan> listFromJson(dynamic raw) {
    final items = _extractPlanList(raw);
    if (items == null) return const <SubscriptionPlan>[];
    final result = <SubscriptionPlan>[];
    for (final entry in items) {
      final parsed = tryFromJson(entry);
      if (parsed != null) result.add(parsed);
    }
    return List<SubscriptionPlan>.unmodifiable(result);
  }

  static List<String> providersFromJson(dynamic raw) {
    if (raw is! Map) return const <String>[];
    final list = raw['providers'];
    if (list is! List) return const <String>[];
    final out = <String>[];
    for (final item in list) {
      final s = item?.toString().trim().toLowerCase() ?? '';
      if (s.isNotEmpty && !out.contains(s)) out.add(s);
    }
    return List<String>.unmodifiable(out);
  }

  static List<dynamic>? _extractPlanList(dynamic raw) {
    if (raw is List) return raw;
    if (raw is Map) {
      final plans = raw['plans'];
      if (plans is List) return plans;
      final data = raw['data'];
      if (data is List) return data;
      if (data is Map && data['plans'] is List) {
        return data['plans'] as List;
      }
    }
    return null;
  }

  static String _readFirstString(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value == null) continue;
      final trimmed = value.toString().trim();
      if (trimmed.isNotEmpty) return trimmed;
    }
    return '';
  }

  static int _readFirstInt(
    Map<String, dynamic> map,
    List<String> keys, {
    required int fallback,
  }) {
    for (final key in keys) {
      final value = map[key];
      if (value == null) continue;
      if (value is int) return value;
      if (value is num) return value.toInt();
      final parsed = int.tryParse(value.toString().trim());
      if (parsed != null) return parsed;
      final parsedDouble = double.tryParse(value.toString().trim());
      if (parsedDouble != null) return parsedDouble.toInt();
    }
    return fallback;
  }

  static double _readFirstDouble(
    Map<String, dynamic> map,
    List<String> keys, {
    required double fallback,
  }) {
    for (final key in keys) {
      final value = map[key];
      if (value == null) continue;
      if (value is num) return value.toDouble();
      final parsed = double.tryParse(value.toString().trim());
      if (parsed != null) return parsed;
    }
    return fallback;
  }

  static bool? _readFirstBool(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value == null) continue;
      if (value is bool) return value;
      if (value is num) return value != 0;
      final normalized = value.toString().trim().toLowerCase();
      if (normalized == 'true' || normalized == '1') return true;
      if (normalized == 'false' || normalized == '0') return false;
    }
    return null;
  }

  static List<String> _readStringList(dynamic raw) {
    if (raw is! List) return const <String>[];
    final out = <String>[];
    for (final entry in raw) {
      final trimmed = entry?.toString().trim().toLowerCase() ?? '';
      if (trimmed.isNotEmpty) out.add(trimmed);
    }
    return List<String>.unmodifiable(out);
  }
}

/// Catálogo de planes y proveedores activos (`GET /v1/subscriptions/plans`).
@immutable
class SubscriptionCatalog {
  const SubscriptionCatalog({
    this.plans = const <SubscriptionPlan>[],
    this.providers = const <String>[],
  });

  final List<SubscriptionPlan> plans;
  final List<String> providers;

  bool get isEmpty => plans.isEmpty;
  bool get hasMercadoPago =>
      providers.isEmpty || providers.contains('mercadopago');

  String get defaultProvider =>
      providers.contains('mercadopago')
          ? 'mercadopago'
          : (providers.isNotEmpty ? providers.first : 'mercadopago');
}

/// Resultado de `POST /v1/subscriptions/checkout`.
@immutable
class SubscriptionCheckoutResult {
  const SubscriptionCheckoutResult({
    required this.ok,
    this.initPoint = '',
    this.preapprovalId = '',
    this.provider = 'mercadopago',
    this.planId = '',
    this.uid = '',
    this.statusCode = 0,
    this.errorMessage,
  });

  final bool ok;
  final String initPoint;
  final String preapprovalId;
  final String provider;
  final String planId;
  final String uid;
  final int statusCode;
  final String? errorMessage;

  bool get hasValidInitPoint {
    final uri = Uri.tryParse(initPoint);
    return ok && uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
  }
}
