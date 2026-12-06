// Server sources: free public lists, WARP, and the user's own link.
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import 'links.dart';
import 'warp.dart';

enum SourceKind { auto, warp, freeList, custom }

class Source {
  final String id;
  final String name;
  final String desc;
  final SourceKind kind;
  final String? githubPath; // owner/repo/branch/path
  const Source(this.id, this.name, this.desc, this.kind, [this.githubPath]);
}

const sources = <Source>[
  Source('auto', 'تلقائي (الأسرع)', 'يجمع كل السيرفرات المجانية ويختار الأسرع', SourceKind.auto),
  Source('warp', 'Cloudflare WARP', 'مجاني وسريع، ساعات ينحظر', SourceKind.warp),
  Source('free1', 'مجاني 1 (الأسرع)', 'مفحوصة ومحدّثة كل 15 دقيقة', SourceKind.freeList,
      '0xRadikal/Free-v2ray-Configs/main/fast/configs.txt'),
  Source('free2', 'مجاني 2 (خاص لإيران)', 'Reality و Hysteria2، سيرفرات قريبة (ألمانيا، هولندا، تركيا)', SourceKind.freeList,
      'morpheusadam/v2ray-config/main/subs/bundles/iran.txt'),
  Source('free3', 'مجاني 3 (VLESS)', 'قائمة مفلترة', SourceKind.freeList,
      'MatinGhanbari/v2ray-configs/main/subscriptions/filtered/subs/vless.txt'),
  Source('free4', 'مجاني 4 (Hysteria2)', 'سريع على النت الضعيف', SourceKind.freeList,
      '0xRadikal/Free-v2ray-Configs/main/protocols/hysteria2.txt'),
  Source('custom', 'سيرفري الخاص', 'رابط VLESS أو اشتراك تلصقه انت', SourceKind.custom),
];

/// GitHub raw is often blocked in Iran, so try mirrors too.
List<Uri> _mirrors(String path) {
  final parts = path.split('/');
  final owner = parts[0], repo = parts[1], branch = parts[2];
  final file = parts.sublist(3).join('/');
  final raw = 'https://raw.githubusercontent.com/$path';
  return [
    Uri.parse(raw),
    Uri.parse('https://cdn.jsdelivr.net/gh/$owner/$repo@$branch/$file'),
    Uri.parse('https://ghfast.top/$raw'),
  ];
}

Future<String> _fetch(List<Uri> urls) async {
  Object? lastError;
  for (final u in urls) {
    try {
      final r = await http.get(u).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200 && r.body.length > 20) return utf8.decode(r.bodyBytes, allowMalformed: true);
      lastError = 'HTTP ${r.statusCode}';
    } catch (e) {
      lastError = e;
    }
  }
  throw Exception('ما كدرت أحمّل القائمة: $lastError');
}

int _counter = 0;

/// Parses links into outbounds, keeping a random sample of at most [limit].
List<Map<String, dynamic>> _outbounds(List<String> links, int limit) {
  final shuffled = [...links]..shuffle(Random());
  final out = <Map<String, dynamic>>[];
  for (final l in shuffled) {
    if (out.length >= limit) break;
    final o = parseLink(l, 'n${++_counter}');
    if (o != null) out.add(o);
  }
  return out;
}

Future<List<String>> _freeLinks(Source s) async {
  try {
    return splitLinks(await _fetch(_mirrors(s.githubPath!)));
  } catch (_) {
    // Fall back to the list baked into the app at build time.
    return splitLinks(await rootBundle.loadString('assets/fallback.txt'));
  }
}

Future<List<String>> _customLinks(String input) async {
  final text = input.trim();
  if (text.startsWith('http://') || text.startsWith('https://')) {
    return splitLinks(await _fetch([Uri.parse(text)]));
  }
  return splitLinks(text);
}

class Built {
  final List<Map<String, dynamic>> outbounds;
  final Map<String, dynamic>? warp;
  Built(this.outbounds, this.warp);
}

/// Collects the outbounds for the chosen source.
Future<Built> buildSource(Source s, String customInput) async {
  switch (s.kind) {
    case SourceKind.warp:
      return Built([], await warpEndpoint());
    case SourceKind.freeList:
      final o = _outbounds(await _freeLinks(s), 30);
      if (o.isEmpty) throw Exception('ما لقيت سيرفرات صالحة بهذي القائمة');
      return Built(o, null);
    case SourceKind.custom:
      if (customInput.trim().isEmpty) throw Exception('الصق رابطك أول');
      final o = _outbounds(await _customLinks(customInput), 50);
      if (o.isEmpty) throw Exception('الرابط مو مدعوم أو غلط');
      return Built(o, null);
    case SourceKind.auto:
      final lists = await Future.wait(sources
          .where((x) => x.kind == SourceKind.freeList)
          .map((x) => _freeLinks(x).catchError((_) => <String>[])));
      final out = <Map<String, dynamic>>[];
      for (final l in lists) {
        out.addAll(_outbounds(l, 12));
      }
      if (customInput.trim().isNotEmpty) {
        try {
          out.addAll(_outbounds(await _customLinks(customInput), 20));
        } catch (_) {}
      }
      Map<String, dynamic>? warp;
      try {
        warp = await warpEndpoint();
      } catch (_) {}
      if (out.isEmpty && warp == null) throw Exception('ما كدرت أجيب أي سيرفر');
      return Built(out, warp);
  }
}

/// Builds the full sing-box 1.11 config.
String buildConfig(Built b) {
  final tags = [for (final o in b.outbounds) o['tag'], if (b.warp != null) 'warp'];
  final cfg = <String, dynamic>{
    'log': {'level': 'warn'},
    'dns': {
      'servers': [
        {'tag': 'remote', 'address': 'https://1.1.1.1/dns-query', 'detour': 'proxy'},
        {'tag': 'local', 'address': 'local'},
      ],
      'rules': [
        {'outbound': 'any', 'server': 'local'},
      ],
      'final': 'remote',
      'strategy': 'ipv4_only',
    },
    'inbounds': [
      {
        'type': 'tun',
        'tag': 'tun-in',
        'address': ['172.19.0.1/30'],
        'auto_route': true,
        'strict_route': true,
      }
    ],
    'outbounds': [
      {
        'type': 'urltest',
        'tag': 'proxy',
        'outbounds': tags,
        'url': 'https://www.gstatic.com/generate_204',
        'interval': '5m',
        'tolerance': 150,
      },
      ...b.outbounds,
      {'type': 'direct', 'tag': 'direct'},
    ],
    if (b.warp != null) 'endpoints': [b.warp],
    'route': {
      'rules': [
        {'action': 'sniff'},
        {'protocol': 'dns', 'action': 'hijack-dns'},
        {'ip_is_private': true, 'outbound': 'direct'},
      ],
      'final': 'proxy',
      'auto_detect_interface': true,
    },
  };
  return jsonEncode(cfg);
}
