// Cloudflare clean-IP scanner (the CFScanner idea): many free servers sit behind
// Cloudflare, but the Cloudflare IPs they resolve to are often blocked in Iran.
// We test random Cloudflare IPs from the phone (TCP + a real TLS handshake) and
// point those servers at the fastest IP that works from here.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

const _ranges = [
  '104.16.0.0/13', '104.24.0.0/14', '172.64.0.0/13', '162.159.0.0/16', '188.114.96.0/20',
  '108.162.192.0/18', '141.101.64.0/18', '190.93.240.0/20', '198.41.128.0/17',
  '173.245.48.0/20', '103.21.244.0/22', '103.22.200.0/22', '103.31.4.0/22', '131.0.72.0/22',
];

int _ipToInt(String ip) => ip.split('.').map(int.parse).fold(0, (a, b) => (a << 8) | b);
String _intToIp(int v) => [24, 16, 8, 0].map((s) => (v >> s) & 255).join('.');

final _parsed = [
  for (final r in _ranges)
    (base: _ipToInt(r.split('/')[0]), bits: int.parse(r.split('/')[1])),
];

bool isCloudflareIp(String ip) {
  if (!RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(ip)) return false;
  final v = _ipToInt(ip);
  for (final r in _parsed) {
    final mask = r.bits == 0 ? 0 : (0xFFFFFFFF << (32 - r.bits)) & 0xFFFFFFFF;
    if ((v & mask) == (r.base & mask)) return true;
  }
  return false;
}

List<String> _sample(int n) {
  final rnd = Random();
  return List.generate(n, (_) {
    final r = _parsed[rnd.nextInt(_parsed.length)];
    final size = 1 << (32 - r.bits);
    return _intToIp(r.base + 1 + rnd.nextInt(size - 2));
  });
}

/// Time (ms) for TCP connect + TLS handshake to Cloudflare through [ip], or null.
Future<int?> _testIp(String ip) async {
  final sw = Stopwatch()..start();
  Socket? raw;
  try {
    raw = await Socket.connect(ip, 443, timeout: const Duration(seconds: 2));
    final tls = await SecureSocket.secure(raw, host: 'speed.cloudflare.com', onBadCertificate: (_) => true)
        .timeout(const Duration(seconds: 3));
    final ms = sw.elapsedMilliseconds;
    tls.destroy();
    return ms;
  } catch (_) {
    raw?.destroy();
    return null;
  }
}

const _cacheKey = 'clean_ips_v1';

/// Returns the fastest Cloudflare IPs that work from this network (cached 3 h).
Future<List<String>> findCleanIps(void Function(String) progress, {int tries = 160, int keep = 4}) async {
  final prefs = await SharedPreferences.getInstance();
  final cached = prefs.getString(_cacheKey);
  if (cached != null) {
    final j = jsonDecode(cached) as Map<String, dynamic>;
    final age = DateTime.now().millisecondsSinceEpoch - (j['t'] as int);
    if (age < 3 * 3600 * 1000) return (j['ips'] as List).cast<String>();
  }
  final ips = _sample(tries);
  final found = <(String, int)>[];
  for (var i = 0; i < ips.length; i += 40) {
    await Future.wait(ips.skip(i).take(40).map((ip) async {
      final ms = await _testIp(ip);
      if (ms != null) found.add((ip, ms));
    }));
    progress('سكانر آيبيات Cloudflare النظيفة: ${min(i + 40, ips.length)} / ${ips.length} (لقى ${found.length})');
  }
  found.sort((a, b) => a.$2.compareTo(b.$2));
  final best = [for (final f in found.take(keep)) f.$1];
  if (best.isNotEmpty) {
    await prefs.setString(_cacheKey, jsonEncode({'t': DateTime.now().millisecondsSinceEpoch, 'ips': best}));
  }
  return best;
}
