// Server sources: free public lists, WARP, and the user's own link.
// Nodes are probed from the phone (inside Iran's network) before connecting,
// so servers that are blocked or dead from here are dropped.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import 'cleanip.dart';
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
  Source('auto', 'تلقائي (الأسرع)', 'يجمع كل السيرفرات، يفحصها من تلفونك ويختار الأسرع', SourceKind.auto),
  Source('warp', 'Cloudflare WARP', 'مجاني، 4 منافذ مختلفة', SourceKind.warp),
  Source('mine', 'قائمتي المفحوصة ⭐⭐', 'روبوت يفحصها كل 3 ساعات: بس الشغالة والأسرع، من مصادر قليلة الضغط', SourceKind.freeList,
      'release:servers/best.txt'),
  Source('coreforge', 'مجاني 0 (مفحوص بالسرعة) ⭐', 'مرتبة حسب سرعة التنزيل، أنواع تعبر فلترة إيران', SourceKind.freeList,
      'paranoideveloper/CoreForge-Collector2/main/subscription_raw.txt'),
  Source('free1', 'مجاني 1 (الأسرع)', 'محدّثة كل 15 دقيقة', SourceKind.freeList,
      '0xRadikal/Free-v2ray-Configs/main/fast/configs.txt'),
  Source('free2', 'مجاني 2 (خاص لإيران)', 'Reality و Hysteria2، سيرفرات قريبة', SourceKind.freeList,
      'morpheusadam/v2ray-config/main/subs/bundles/iran.txt'),
  Source('free3', 'مجاني 3 (VLESS قليل الضغط)', 'مستودع صغير ما يعرفه أحد', SourceKind.freeList,
      'looomix/Node-Configs/main/configs/protocols/Vless.txt'),
  Source('free4', 'مجاني 4 (Hysteria2)', 'سريع على النت الضعيف', SourceKind.freeList,
      '0xRadikal/Free-v2ray-Configs/main/protocols/hysteria2.txt'),
  Source('custom', 'سيرفري الخاص', 'رابط VLESS أو اشتراك تلصقه انت', SourceKind.custom),
];

/// One server: its sing-box object plus what the UI shows about it.
class Node {
  final Map<String, dynamic> object;
  String name;
  final bool endpoint; // WARP endpoints go in "endpoints", not "outbounds"
  int? tcpMs;
  bool cdn = false; // behind Cloudflare: can be moved to a clean IP
  Node(this.object, this.name, {this.endpoint = false});

  String get tag => object['tag'] as String;
  String get type => object['type'] as String;
  String get server => (object['server'] ?? (object['peers'] as List?)?.first['address'] ?? '').toString();
  int get port => (object['server_port'] ?? (object['peers'] as List?)?.first['port'] ?? 0) as int;
  bool get udp => type == 'hysteria2' || type == 'wireguard';

  Map<String, dynamic> toInfo() => {'tag': tag, 'name': name, 'type': type, 'server': server};
}

/// GitHub raw is often blocked in Iran, so try mirrors too.
List<Uri> _mirrors(String path) {
  if (path.startsWith('release:')) {
    final gh = 'https://github.com/gg0e/vpn-iphone/releases/download/${path.substring(8)}';
    return [Uri.parse(gh), Uri.parse('https://ghfast.top/$gh'), Uri.parse('https://gh-proxy.com/$gh')];
  }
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

/// Parses up to [limit] random links into nodes.
List<Node> _parse(List<String> links, int limit) {
  final shuffled = [...links]..shuffle(Random());
  final out = <Node>[];
  final seen = <String>{};
  for (final l in shuffled) {
    if (out.length >= limit) break;
    final o = parseLink(l, 'n${++_counter}');
    if (o == null) continue;
    final key = '${o['server']}:${o['server_port']}';
    if (!seen.add(key)) continue;
    var name = remarkOf(l);
    if (name.length > 45) name = name.substring(0, 45);
    out.add(Node(o, name.isEmpty ? key : name));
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

bool _cdnCandidate(Node n) {
  final t = n.object['transport'] as Map<String, dynamic>?;
  final tls = n.object['tls'] as Map<String, dynamic>?;
  if (t == null || tls == null || tls['reality'] != null) return false;
  return const {'ws', 'grpc', 'httpupgrade'}.contains(t['type']);
}

/// Points a Cloudflare-fronted node at [ip], keeping its SNI and Host.
void _useCleanIp(Node n, String ip) {
  final o = n.object;
  final tls = o['tls'] as Map<String, dynamic>;
  final t = o['transport'] as Map<String, dynamic>;
  final host = (tls['server_name'] ?? o['server']).toString();
  tls['server_name'] = host;
  if (t['type'] == 'ws') {
    final h = (t['headers'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    h['Host'] ??= host;
    t['headers'] = h;
  } else if (t['type'] == 'httpupgrade') {
    t['host'] ??= host;
  }
  o['server'] = ip;
  if (!n.name.contains('☁️')) n.name = '☁️ ${n.name}';
}

/// TCP-connects to every TCP node from the phone and records the time.
/// Blocked or dead servers fail here and are dropped. Cloudflare-fronted
/// servers are moved to a clean Cloudflare IP found from this network.
Future<void> _probe(List<Node> nodes, void Function(String) progress) async {
  // 1) Find Cloudflare-fronted nodes.
  final cands = nodes.where(_cdnCandidate).toList();
  if (cands.isNotEmpty) {
    progress('ديتأكد أي سيرفرات ورا Cloudflare...');
    for (var i = 0; i < cands.length; i += 40) {
      await Future.wait(cands.skip(i).take(40).map((n) async {
        // Cloudflare Workers/Pages (e.g. a BPB panel): their DNS is often poisoned in Iran.
        final sni = ((n.object['tls'] as Map<String, dynamic>)['server_name'] ?? '').toString();
        if ([n.server, sni].any((h) => h.endsWith('.workers.dev') || h.endsWith('.pages.dev'))) {
          n.cdn = true;
          return;
        }
        try {
          var ip = n.server;
          if (!RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(ip)) {
            final r = await InternetAddress.lookup(ip, type: InternetAddressType.IPv4)
                .timeout(const Duration(seconds: 3));
            ip = r.first.address;
          }
          n.cdn = isCloudflareIp(ip);
        } catch (_) {}
      }));
    }
  }
  final cdn = nodes.where((n) => n.cdn).toList();
  if (cdn.isNotEmpty) {
    final clean = await findCleanIps(progress);
    if (clean.isNotEmpty) {
      for (var i = 0; i < cdn.length; i++) {
        _useCleanIp(cdn[i], clean[i % clean.length]);
      }
    }
  }
  // 2) TCP probe everything else.
  final tcp = nodes.where((n) => !n.udp).toList();
  var done = 0;
  for (var i = 0; i < tcp.length; i += 50) {
    await Future.wait(tcp.skip(i).take(50).map((n) async {
      final sw = Stopwatch()..start();
      try {
        final s = await Socket.connect(n.server, n.port, timeout: const Duration(seconds: 3));
        n.tcpMs = sw.elapsedMilliseconds;
        s.destroy();
      } catch (_) {}
      done++;
    }));
    progress('فحص السيرفرات من تلفونك: $done / ${tcp.length}');
  }
}

/// Keeps the fastest reachable TCP nodes plus a few UDP ones.
List<Node> _pick(List<Node> nodes, {int tcp = 25, int udp = 6}) {
  final ok = nodes.where((n) => !n.udp && n.tcpMs != null).toList()..sort((a, b) => a.tcpMs!.compareTo(b.tcpMs!));
  final u = nodes.where((n) => n.udp).take(udp).toList();
  // Clean-IP Cloudflare nodes all have the same TCP time, so keep up to 10 of them on top.
  final cdn = ok.where((n) => n.cdn).take(10).toList();
  final rest = ok.where((n) => !n.cdn).take(max(0, tcp - cdn.length)).toList();
  return [...rest, ...cdn, ...u];
}

Future<List<Node>> _warpNodes() async {
  final eps = await warpEndpoints();
  return [
    for (var i = 0; i < eps.length; i++)
      Node(eps[i], 'Cloudflare WARP ${i + 1} (${warpPeers[i][0]}:${warpPeers[i][1]})', endpoint: true),
  ];
}

/// Collects, probes and picks the nodes for the chosen source.
Future<List<Node>> buildNodes(Source s, String customInput, void Function(String) progress) async {
  List<Node> nodes;
  switch (s.kind) {
    case SourceKind.warp:
      progress('تجهيز WARP...');
      return _warpNodes();
    case SourceKind.freeList:
      progress('تحميل القائمة...');
      nodes = _parse(await _freeLinks(s), 150);
      if (nodes.isEmpty) throw Exception('ما لقيت سيرفرات صالحة بهذي القائمة');
      await _probe(nodes, progress);
      nodes = _pick(nodes);
    case SourceKind.custom:
      if (customInput.trim().isEmpty) throw Exception('الصق رابطك أول');
      progress('تحميل رابطك...');
      nodes = _parse(await _customLinks(customInput), 100);
      if (nodes.isEmpty) throw Exception('الرابط مو مدعوم أو غلط');
      await _probe(nodes, progress);
      // Keep the user's own servers even if the probe failed: they know them.
      nodes = [..._pick(nodes, tcp: 50, udp: 50), ...nodes.where((n) => !n.udp && n.tcpMs == null)];
    case SourceKind.auto:
      progress('تحميل كل القوائم...');
      final lists = await Future.wait(sources
          .where((x) => x.kind == SourceKind.freeList)
          .map((x) => _freeLinks(x).catchError((_) => <String>[])));
      // The robot-tested list gets the biggest share.
      final ids = sources.where((x) => x.kind == SourceKind.freeList).map((x) => x.id).toList();
      nodes = [for (var i = 0; i < lists.length; i++) ..._parse(lists[i], ids[i] == 'mine' ? 80 : 40)];
      if (customInput.trim().isNotEmpty) {
        try {
          nodes.addAll(_parse(await _customLinks(customInput), 30));
        } catch (_) {}
      }
      await _probe(nodes, progress);
      nodes = _pick(nodes, tcp: 30, udp: 8);
      try {
        nodes.addAll(await _warpNodes());
      } catch (_) {}
  }
  if (nodes.isEmpty) throw Exception('كل السيرفرات بهذي القائمة محظورة أو ميتة، جرب قائمة ثانية');
  return nodes;
}

const testUrl = 'https://www.gstatic.com/generate_204';

/// Builds the full sing-box 1.11 config. "proxy" is a selector (auto + every
/// node) so the app can switch servers through the Clash API.
String buildConfig(List<Node> nodes, String secret) {
  final tags = [for (final n in nodes) n.tag];
  final cfg = <String, dynamic>{
    'log': {'level': 'warn'},
    'dns': {
      'servers': [
        {'tag': 'remote', 'address': 'https://1.1.1.1/dns-query', 'detour': 'proxy'},
        {'tag': 'local', 'address': 'local'},
      ],
      'rules': [
        {'outbound': 'any', 'server': 'local'},
        {'domain_suffix': ['.ir'], 'server': 'local'},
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
        'type': 'selector',
        'tag': 'proxy',
        'outbounds': ['auto', ...tags],
        'default': 'auto',
        'interrupt_exist_connections': true,
      },
      {
        'type': 'urltest',
        'tag': 'auto',
        'outbounds': tags,
        'url': testUrl,
        'interval': '1m',
        'tolerance': 80,
        'interrupt_exist_connections': true,
      },
      for (final n in nodes)
        if (!n.endpoint) n.object,
      {'type': 'direct', 'tag': 'direct'},
    ],
    if (nodes.any((n) => n.endpoint)) 'endpoints': [for (final n in nodes) if (n.endpoint) n.object],
    'route': {
      'rules': [
        {'action': 'sniff'},
        {'protocol': 'dns', 'action': 'hijack-dns'},
        {'ip_is_private': true, 'outbound': 'direct'},
        // Iranian sites (banks, payment, local services) go direct: faster and they block foreign IPs.
        {'domain_suffix': ['.ir'], 'outbound': 'direct'},
      ],
      'final': 'proxy',
      'auto_detect_interface': true,
    },
    'experimental': {
      'clash_api': {'external_controller': '127.0.0.1:9090', 'secret': secret},
    },
  };
  return jsonEncode(cfg);
}
