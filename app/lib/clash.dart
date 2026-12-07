// Talks to sing-box's Clash API (127.0.0.1:9090, served by the tunnel) to see
// which server is in use, test servers and switch between them.
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'sources.dart' show testUrl;

class ClashApi {
  final String secret;
  ClashApi(this.secret);

  Uri _u(String path, [Map<String, String>? q]) => Uri.http('127.0.0.1:9090', path, q);
  Map<String, String> get _h => {'Authorization': 'Bearer $secret', 'Content-Type': 'application/json'};

  Future<Map<String, dynamic>> _get(String path, [Map<String, String>? q, int seconds = 4]) async {
    final r = await http.get(_u(path, q), headers: _h).timeout(Duration(seconds: seconds));
    if (r.statusCode != 200) throw Exception('clash ${r.statusCode}');
    return jsonDecode(r.body) as Map<String, dynamic>;
  }

  /// Returns (manual selection or "auto", node actually in use).
  Future<(String, String?)> current() async {
    final p = await _get('/proxies/proxy');
    final sel = (p['now'] ?? 'auto') as String;
    if (sel != 'auto') return (sel, sel);
    final a = await _get('/proxies/auto');
    return (sel, a['now'] as String?);
  }

  /// Last measured delay (ms) of each node; missing = failed or untested.
  Future<Map<String, int>> delays() async {
    final j = await _get('/proxies');
    final out = <String, int>{};
    (j['proxies'] as Map<String, dynamic>).forEach((k, v) {
      final h = (v as Map<String, dynamic>)['history'] as List? ?? const [];
      if (h.isNotEmpty) {
        final d = (h.last as Map<String, dynamic>)['delay'];
        if (d is int && d > 0) out[k] = d;
      }
    });
    return out;
  }

  /// Tests one node through the tunnel; null = no internet through it.
  Future<int?> test(String tag) async {
    try {
      final j = await _get('/proxies/${Uri.encodeComponent(tag)}/delay', {'url': testUrl, 'timeout': '5000'}, 7);
      final d = j['delay'];
      return d is int && d > 0 ? d : null;
    } catch (_) {
      return null;
    }
  }

  /// Tests many nodes, 8 at a time.
  Future<Map<String, int>> testAll(List<String> tags) async {
    final out = <String, int>{};
    for (var i = 0; i < tags.length; i += 8) {
      await Future.wait(tags.skip(i).take(8).map((t) async {
        final d = await test(t);
        if (d != null) out[t] = d;
      }));
    }
    return out;
  }

  Future<void> select(String tag) async {
    final r = await http
        .put(_u('/proxies/proxy'), headers: _h, body: jsonEncode({'name': tag}))
        .timeout(const Duration(seconds: 4));
    if (r.statusCode >= 300) throw Exception('select ${r.statusCode}');
  }
}

/// Public IP, country and ISP as seen through the tunnel.
Future<Map<String, String>> ipInfo() async {
  try {
    final r = await http.get(Uri.parse('https://ipwho.is/')).timeout(const Duration(seconds: 8));
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    if (j['success'] == true) {
      return {
        'ip': '${j['ip']}',
        'country': '${j['country']}',
        'code': '${j['country_code']}',
        'city': '${j['city']}',
        'isp': '${(j['connection'] as Map?)?['isp'] ?? ''}',
      };
    }
  } catch (_) {}
  final r = await http.get(Uri.parse('http://ip-api.com/json/')).timeout(const Duration(seconds: 8));
  final j = jsonDecode(r.body) as Map<String, dynamic>;
  return {
    'ip': '${j['query']}',
    'country': '${j['country']}',
    'code': '${j['countryCode']}',
    'city': '${j['city']}',
    'isp': '${j['isp']}',
  };
}

/// True if the internet works through the tunnel right now.
Future<bool> internetWorks() async {
  try {
    final r = await http.get(Uri.parse(testUrl)).timeout(const Duration(seconds: 8));
    return r.statusCode == 204 || r.statusCode == 200;
  } catch (_) {
    return false;
  }
}

/// Download speed in Mbps (up to ~10 MB or 12 s).
Future<double> speedTest() async {
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse('https://speed.cloudflare.com/__down?bytes=10000000'));
    final res = await client.send(req).timeout(const Duration(seconds: 10));
    final sw = Stopwatch()..start();
    var bytes = 0;
    await for (final chunk in res.stream.timeout(const Duration(seconds: 8))) {
      bytes += chunk.length;
      if (sw.elapsed.inSeconds >= 12) break;
    }
    final secs = sw.elapsedMilliseconds / 1000.0;
    return secs <= 0 ? 0 : bytes * 8 / secs / 1e6;
  } finally {
    client.close();
  }
}

/// "DE" -> 🇩🇪
String flagOf(String code) {
  if (code.length != 2) return '🌐';
  final c = code.toUpperCase().codeUnits;
  return String.fromCharCodes([0x1F1E6 + c[0] - 65, 0x1F1E6 + c[1] - 65]);
}
