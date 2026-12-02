import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tubotv/services/network_config_service.dart';
import 'package:tubotv/services/tunnel_vpn_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('inutil_tv/tunnel_vpn');
  final calls = <MethodCall>[];

  setUp(() async {
    calls.clear();
    SharedPreferences.setMockInitialValues({});
    NetworkConfigService.instance.resetForTest();
    await NetworkConfigService.instance.setProxy('');
    await NetworkConfigService.instance.setTlsFallbackEnabled(true);
    TunnelVpnService.instance.resetForTest();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      switch (call.method) {
        case 'prepare':
          return true;
        case 'start':
          return true;
        case 'stop':
          return true;
        case 'status':
          return <String, dynamic>{
            'running': true,
            'connected': true,
            'tlsTolerantUsed': true,
            'upPackets': 7,
            'downPackets': 9,
            'lastError': '',
          };
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TunnelVpnService.instance.resetForTest();
    NetworkConfigService.instance.resetForTest();
    await NetworkConfigService.instance.setProxy('');
  });

  group('VPN real en redes corporativas (v3.3.65)', () {
    test('filtra IPs de sumidero DNS para dominios públicos', () {
      expect(TunnelVpnService.isSinkholeIp('0.0.0.0', 'api.inutix.com'), isTrue);
      expect(
          TunnelVpnService.isSinkholeIp('127.0.0.1', 'api.inutix.com'), isTrue);
      expect(
          TunnelVpnService.isSinkholeIp('127.0.0.53', 'api.inutix.com'), isTrue);
      expect(TunnelVpnService.isSinkholeIp('::1', 'api.inutix.com'), isTrue);
      expect(TunnelVpnService.isSinkholeIp('104.21.7.108', 'api.inutix.com'),
          isFalse);
      // En pruebas locales contra localhost sí se permite loopback
      expect(TunnelVpnService.isSinkholeIp('127.0.0.1', 'localhost'), isFalse);
      expect(TunnelVpnService.isSinkholeIp('127.0.0.1', '127.0.0.1'), isFalse);
    });

    test('extrae correctamente el host de proxys con/sin esquema y auth', () {
      expect(TunnelVpnService.extractProxyHost('192.168.1.10:3128'),
          '192.168.1.10');
      expect(TunnelVpnService.extractProxyHost('http://proxy.corp.local:8080/'),
          'proxy.corp.local');
      expect(
          TunnelVpnService.extractProxyHost('user:pass@proxy.corp.local:8080'),
          'proxy.corp.local');
    });

    test('start envía tlsTolerant y endpointIps limpios en red directa',
        () async {
      final vpn = TunnelVpnService.instance;
      vpn.configureEndpointForTest(
        host: 'api.inutix.com',
        port: 443,
        tls: true,
        tokenProvider: ({bool forceRefresh = false}) async => 'jwt-test-1',
        ipResolver: (host) async =>
            <String>['0.0.0.0', '127.0.0.1', '104.21.7.108', '172.67.130.32'],
      );

      final ok = await vpn.enable();
      expect(ok, isTrue);

      final startCall = calls.firstWhere((c) => c.method == 'start');
      final args = Map<String, dynamic>.from(startCall.arguments as Map);
      expect(args['host'], 'api.inutix.com');
      expect(args['port'], 443);
      expect(args['tls'], isTrue);
      expect(args['token'], 'jwt-test-1');
      expect(args['tlsTolerant'], isTrue);
      expect(args['proxyHostPort'], '');
      expect(args['proxyIps'], isEmpty);
      expect(args['endpointIps'], <String>['104.21.7.108', '172.67.130.32']);
    });

    test('start envía proxyHostPort y proxyIps cuando hay proxy corporativo',
        () async {
      final net = NetworkConfigService.instance;
      net.setSystemProxyForTest('proxy.empresa.local:8080');
      await net.setTlsFallbackEnabled(false);

      final vpn = TunnelVpnService.instance;
      final resolvedHosts = <String>[];
      vpn.configureEndpointForTest(
        host: 'api.inutix.com',
        port: 443,
        tls: true,
        tokenProvider: ({bool forceRefresh = false}) async => 'jwt-corp-2',
        ipResolver: (host) async {
          resolvedHosts.add(host);
          return <String>['10.20.30.40'];
        },
      );

      final ok = await vpn.enable();
      expect(ok, isTrue);

      // Con proxy corporativo se resuelve el host del proxy, no api.inutix.com
      expect(resolvedHosts, <String>['proxy.empresa.local']);

      final startCall = calls.firstWhere((c) => c.method == 'start');
      final args = Map<String, dynamic>.from(startCall.arguments as Map);
      expect(args['tlsTolerant'], isFalse);
      expect(args['proxyHostPort'], 'proxy.empresa.local:8080');
      expect(args['proxyIps'], <String>['10.20.30.40']);
      expect(args['endpointIps'], isEmpty);
    });

    test('status refleja tlsTolerantUsed y contadores del lado Kotlin',
        () async {
      final vpn = TunnelVpnService.instance;
      await vpn.status();
      expect(vpn.connected, isTrue);
      expect(vpn.tlsTolerantUsed, isTrue);
      expect(vpn.upPackets, 7);
      expect(vpn.downPackets, 9);
    });

    test('regresión nativa: sin NEW_TASK en startActivityForResult y con CA de usuario',
        () {
      final pluginSrc = File(
              'android/app/src/main/kotlin/dev/cesar/tubotv/InutixTunnelVpnPlugin.kt')
          .readAsStringSync();
      // Nunca combinar FLAG_ACTIVITY_NEW_TASK con startActivityForResult
      final startIdx = pluginSrc.indexOf('activity.startActivityForResult');
      expect(startIdx, greaterThan(0));
      final snippetBefore =
          pluginSrc.substring(startIdx - 220, startIdx).toLowerCase();
      expect(snippetBefore, isNot(contains('intent.addflags')));

      final nsc = File('android/app/src/main/res/xml/network_security_config.xml')
          .readAsStringSync();
      expect(nsc, contains('<certificates src="system"'));
      expect(nsc, contains('<certificates src="user"'));
      expect(nsc, contains('cleartextTrafficPermitted="true"'));

      final manifest =
          File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest,
          contains('android:networkSecurityConfig="@xml/network_security_config"'));

      final svcSrc = File(
              'android/app/src/main/kotlin/dev/cesar/tubotv/TunnelVpnService.kt')
          .readAsStringSync();
      expect(svcSrc, contains('addDnsServer("1.1.1.1")'));
      expect(svcSrc, contains('protect(plain)'));
      expect(svcSrc, contains('httpConnectProxy'));
      expect(svcSrc, contains('createTolerantSslContext'));
      // v3.3.67: cascada multiprotocolo (WS + H3 + H2), puertos alternos y caché por red
      expect(svcSrc, contains('TransportKind.H3_UDP'));
      expect(svcSrc, contains('TransportKind.H2_TCP'));
      expect(svcSrc, contains('8443'));
      expect(svcSrc, contains('2053'));
      expect(svcSrc, contains('2083'));
      expect(svcSrc, contains('2096'));
      expect(svcSrc, contains('inutix_vpn_transport_cache'));

      final h3Src = File(
              'android/app/src/main/kotlin/dev/cesar/tubotv/H3TunnelClient.kt')
          .readAsStringSync();
      expect(h3Src, contains('enum class Mode { H3_UDP, H2_TCP }'));
      expect(h3Src, contains('enableQuic(isQuic)'));
      expect(h3Src, contains('enableHttp2(!isQuic)'));
      // v3.3.68: IP dinámica multi-usuario (/24)
      expect(h3Src, contains('&multi=1'));
      expect(h3Src, contains('x-inutix-client-ip'));
      expect(svcSrc, contains('rebuildTunIfNeeded'));
      // v3.3.69: failover multinodo (Huawei + Oracle Cloud N2 + workers.dev)
      expect(svcSrc, contains('vpn2.inutix.com'));
      expect(svcSrc, contains('inutix-vpn-oracle.scada-xiaomi-server.workers.dev'));
      // v3.3.70: un único interruptor "Modo VPN Inutix" conectado al VPN real
      final settingsSrc = File('lib/screens/settings_screen.dart').readAsStringSync();
      expect(settingsSrc, contains("'Modo VPN Inutix'"));
      expect(settingsSrc, isNot(contains("'VPN real (solo esta app)'")));
      expect(settingsSrc, isNot(contains('_toggleVpnTunnel')));
      final emptySrc = File('lib/widgets/catalog_empty_state.dart').readAsStringSync();
      expect(emptySrc, contains('setVpnRealEnabled(true)'));
    });
  });
}
