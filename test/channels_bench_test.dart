@Tags(['live'])
library;

import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tubotv/models/models.dart';

void main() {
  test('Benchmark Channel.fromJson parse speed (1,200 canales sintéticos)', () {
    final sw = Stopwatch()..start();
    final synthetic = List.generate(
      1200,
      (i) => {
        'id': 'ch_$i',
        'name': 'Canal HD $i',
        'logo': '',
        'group': 'México',
        'country': 'MX',
        'sources': [
          {'url': 'https://cdn.example/live/$i.m3u8', 'quality': 'HD'},
        ],
      },
    );
    final str = json.encode(synthetic);
    final jsonList = json.decode(str) as List;
    final channels = jsonList
        .map((e) => Channel.fromJson(e as Map<String, dynamic>))
        .toList();

    sw.stop();
    debugPrint('SUCCESS: Parsed ${channels.length} channels in ${sw.elapsedMilliseconds} ms!');
    expect(channels.length, 1200);
  });
}
