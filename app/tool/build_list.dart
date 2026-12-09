// Builds the curated server list: collects links from many sources, tests every
// server through a real sing-box connection (delay + download speed), drops the
// dead ones and writes the fastest to out/best.txt.
//
// Usage: dart run tool/build_list.dart <sources.txt> <sing-box binary> <out dir>
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'package:vpn_iphone/links.dart';

const keep = 80;
const maxTest = 2500;
const speedCandidates = 60;

class Cand {
  final String link;
  final String source;
  final Map<String, dynamic> out;
  int? delay;
  double? mbps;
  String country = '';
  String code = '';
  Cand(this.link, this.source, this.out);
  String get tag => out['tag'] as String;
}

Future<String?> fetch(String url) async {
  try {
    final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 30));
    if (r.statusCode == 200) return utf8.decode(r.bodyBytes, allowMalformed: true);
    stderr.writeln('HTTP ${r.statusCode} $url');
  } catch (e) {
    stderr.writeln('fetch failed $url: $e');
  }
  return null;
}

final _skip = RegExp(r'\.(py|md|ya?ml|json|go|js|ts|png|jpe?g|svg|html|css|sh|toml|lock|mod|sum|ini|cfg|csv|db|dart|kt|swift|java|ps1|bat|gitignore|txt\.bak)$|license|requirements|readme|clash|singbox|sing-box|surge|quantumult', caseSensitive: false);
final _want = RegExp(r'vless|mix|all|sub|config|v2ray|merged|base64|hy2|hysteria|trojan|reality|normal|iran', caseSensitive: false);

/// Lists up to 3 likely subscription files of a GitHub repo, via the API.
Future<List<String>> repoFiles(String repo) async {
  final token = Platform.environment['GITHUB_TOKEN'];
  final h = {'Accept': 'application/vnd.github+json', if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token'};
  try {
    final info = jsonDecode((await http.get(Uri.parse('https://api.github.com/repos/$repo'), headers: h)).body) as Map;
    final branch = info['default_branch'] ?? 'main';
    final pushed = DateTime.tryParse('${info['pushed_at']}');
    if (pushed == null || DateTime.now().difference(pushed).inDays > 14) {
      stderr.writeln('stale or missing repo $repo');
      return [];
    }
    final tree = jsonDecode((await http.get(Uri.parse('https://api.github.com/repos/$repo/git/trees/$branch?recursive=1'), headers: h)).body) as Map;
    final files = [
      for (final f in (tree['tree'] as List? ?? []))
        if (f['type'] == 'blob' && (f['size'] ?? 0) > 2000 && (f['size'] ?? 0) < 3000000 && !_skip.hasMatch(f['path']) && _want.hasMatch(f['path'])) f
    ];
    int score(Map f) {
      final p = (f['path'] as String).toLowerCase();
      return (p.contains('vless') ? 4 : 0) + (p.contains('mix') || p.contains('all') ? 3 : 0) + (p.contains('base64') ? -2 : 0) + (p.split('/').length == 1 ? 1 : 0);
    }
    files.sort((a, b) => score(b).compareTo(score(a)));
    final out = [for (final f in files.take(3)) 'https://raw.githubusercontent.com/$repo/$branch/${f['path']}'];
    stdout.writeln('$repo -> $out');
    return out;
  } catch (e) {
    stderr.writeln('repo list failed $repo: $e');
    return [];
  }
}

Map<String, dynamic> config(List<Cand> cands) => {
      'log': {'level': 'error'},
      'dns': {
        'servers': [
          {'tag': 'g', 'address': '8.8.8.8'},
        ],
      },
      'inbounds': [
        {'type': 'mixed', 'tag': 'in', 'listen': '127.0.0.1', 'listen_port': 2080},
      ],
      'outbounds': [
        {'type': 'selector', 'tag': 'sel', 'outbounds': [for (final c in cands) c.tag], 'interrupt_exist_connections': true},
        for (final c in cands) c.out,
        {'type': 'direct', 'tag': 'direct'},
      ],
      'route': {'final': 'sel'},
      'experimental': {
        'clash_api': {'external_controller': '127.0.0.1:9090'},
      },
    };

/// Removes outbounds sing-box rejects until `sing-box check` passes.
Future<List<Cand>> makeValid(List<Cand> cands, String singBox, String cfgPath) async {
  for (var round = 0; round < 200; round++) {
    await File(cfgPath).writeAsString(jsonEncode(config(cands)));
    final r = await Process.run(singBox, ['check', '-c', cfgPath]);
    if (r.exitCode == 0) return cands;
    final err = '${r.stderr}${r.stdout}';
    final idx = RegExp(r'outbounds\[(\d+)\]').firstMatch(err);
    final tag = RegExp(r'\[(t\d+)\]').firstMatch(err);
    if (idx != null) {
      final i = int.parse(idx.group(1)!) - 1; // index 0 is the selector
      if (i >= 0 && i < cands.length) {
        cands.removeAt(i);
        continue;
      }
    }
    if (tag != null) {
      final before = cands.length;
      cands.removeWhere((c) => c.tag == tag.group(1));
      if (cands.length < before) continue;
    }
    throw Exception('sing-box check failed: $err');
  }
  throw Exception('too many invalid outbounds');
}

Future<int?> delay(String tag) async {
  try {
    final r = await http
        .get(Uri.http('127.0.0.1:9090', '/proxies/$tag/delay',
            {'url': 'https://www.gstatic.com/generate_204', 'timeout': '5000'}))
        .timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) return null;
    final d = (jsonDecode(r.body) as Map<String, dynamic>)['delay'];
    return d is int && d > 0 ? d : null;
  } catch (_) {
    return null;
  }
}

Future<double?> speed(String tag) async {
  try {
    await http
        .put(Uri.http('127.0.0.1:9090', '/proxies/sel'), body: jsonEncode({'name': tag}))
        .timeout(const Duration(seconds: 5));
    final client = HttpClient()..findProxy = (_) => 'PROXY 127.0.0.1:2080';
    client.connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse('https://speed.cloudflare.com/__down?bytes=3000000'));
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      final sw = Stopwatch()..start();
      var bytes = 0;
      await for (final chunk in res.timeout(const Duration(seconds: 6))) {
        bytes += chunk.length;
        if (sw.elapsed.inSeconds >= 10) break;
      }
      final s = sw.elapsedMilliseconds / 1000.0;
      return s <= 0 ? null : bytes * 8 / s / 1e6;
    } finally {
      client.close(force: true);
    }
  } catch (_) {
    return null;
  }
}

String flag(String code) {
  if (code.length != 2) return '🌐';
  final c = code.toUpperCase().codeUnits;
  return String.fromCharCodes([0x1F1E6 + c[0] - 65, 0x1F1E6 + c[1] - 65]);
}

/// Replaces the link's display name.
String rename(String link, String name) {
  if (link.startsWith('vmess://')) {
    try {
      final j = jsonDecode(b64Decode(link.substring(8).split('#').first)) as Map<String, dynamic>;
      j['ps'] = name;
      return 'vmess://${base64.encode(utf8.encode(jsonEncode(j)))}';
    } catch (_) {}
  }
  return '${link.split('#').first}#${Uri.encodeComponent(name)}';
}

Future<void> main(List<String> args) async {
  final sourcesFile = args[0], singBox = args[1], outDir = args[2];
  await Directory(outDir).create(recursive: true);
  final sources = (await File(sourcesFile).readAsLines())
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && !l.startsWith('#'))
      .toList();
  // "gh:owner/repo" lines are expanded to that repo's subscription files.
  for (final l in sources.where((l) => l.startsWith('gh:')).toList()) {
    sources.remove(l);
    sources.addAll(await repoFiles(l.substring(3)));
  }

  // 1) Collect
  final cands = <Cand>[];
  final seen = <String>{};
  final stats = <String, Map<String, int>>{};
  var n = 0;
  for (final src in sources) {
    final body = await fetch(src);
    final st = stats[src] = {'links': 0, 'parsed': 0, 'alive': 0, 'kept': 0};
    if (body == null) continue;
    final links = splitLinks(body);
    st['links'] = links.length;
    for (final l in links) {
      final o = parseLink(l, 't${++n}');
      if (o == null) continue;
      final key = '${o['type']}|${o['server']}|${o['server_port']}';
      if (!seen.add(key)) continue;
      st['parsed'] = st['parsed']! + 1;
      cands.add(Cand(l, src, o));
    }
  }
  stdout.writeln('collected ${cands.length} unique servers');
  cands.shuffle(Random());
  var test = cands.take(maxTest).toList();

  // 2) Validate config and start sing-box
  final cfgPath = '$outDir/test.json';
  test = await makeValid(test, singBox, cfgPath);
  stdout.writeln('valid for sing-box: ${test.length}');
  final proc = await Process.start(singBox, ['run', '-c', cfgPath]);
  proc.stderr.transform(utf8.decoder).listen((_) {});
  proc.stdout.transform(utf8.decoder).listen((_) {});
  await Future.delayed(const Duration(seconds: 4));

  try {
    // 3) Real delay test, 64 at a time
    for (var i = 0; i < test.length; i += 64) {
      await Future.wait(test.skip(i).take(64).map((c) async => c.delay = await delay(c.tag)));
      stdout.writeln('delay tested ${min(i + 64, test.length)}/${test.length}');
    }
    final alive = test.where((c) => c.delay != null).toList()..sort((a, b) => a.delay!.compareTo(b.delay!));
    stdout.writeln('alive: ${alive.length}');
    for (final c in alive) {
      stats[c.source]!['alive'] = stats[c.source]!['alive']! + 1;
    }

    // 4) Download speed for the lowest-delay ones (spread across protocols)
    final speedTest = alive.take(speedCandidates).toList();
    for (final c in speedTest) {
      c.mbps = await speed(c.tag);
      stdout.writeln('speed ${c.tag} ${c.out['type']} ${c.delay}ms ${c.mbps?.toStringAsFixed(1)} Mbps');
    }

    // 5) Rank: measured speed first, then delay
    final ranked = [...alive]..sort((a, b) {
        final sa = a.mbps ?? 0, sb = b.mbps ?? 0;
        if ((sa > 0) != (sb > 0)) return sa > 0 ? -1 : 1;
        if (sa != sb) return sb.compareTo(sa);
        return a.delay!.compareTo(b.delay!);
      });
    final best = ranked.take(keep).toList();

    // 6) Country lookup (ip-api batch accepts IPs and hostnames)
    try {
      final r = await http
          .post(Uri.parse('http://ip-api.com/batch?fields=status,countryCode,country,query'),
              body: jsonEncode([for (final c in best) c.out['server']]))
          .timeout(const Duration(seconds: 20));
      final list = jsonDecode(r.body) as List;
      for (var i = 0; i < best.length && i < list.length; i++) {
        final m = list[i] as Map<String, dynamic>;
        if (m['status'] == 'success') {
          best[i].code = '${m['countryCode']}';
          best[i].country = '${m['country']}';
        }
      }
    } catch (e) {
      stderr.writeln('geo lookup failed: $e');
    }

    final lines = <String>[];
    for (final c in best) {
      stats[c.source]!['kept'] = stats[c.source]!['kept']! + 1;
      final sp = c.mbps != null && c.mbps! > 0 ? ' · ${c.mbps!.toStringAsFixed(1)}Mbps' : '';
      lines.add(rename(c.link, '${flag(c.code)} ${c.country.isEmpty ? '?' : c.country}$sp · ${c.delay}ms · ${c.out['type']}'));
    }
    await File('$outDir/best.txt').writeAsString('${lines.join('\n')}\n');

    final report = StringBuffer()
      ..writeln('# Server list ${DateTime.now().toUtc().toIso8601String()}')
      ..writeln()
      ..writeln('Tested ${test.length}, alive ${alive.length}, kept ${best.length}.')
      ..writeln()
      ..writeln('| source | links | parsed | alive | alive % | kept |')
      ..writeln('|---|---|---|---|---|---|');
    final srcSorted = stats.entries.toList()..sort((a, b) => b.value['alive']!.compareTo(a.value['alive']!));
    for (final e in srcSorted) {
      final v = e.value;
      final pct = v['parsed']! == 0 ? 0 : (100 * v['alive']! / min(v['parsed']!, maxTest)).round();
      report.writeln('| ${e.key.replaceFirst('https://raw.githubusercontent.com/', '')} | ${v['links']} | ${v['parsed']} | ${v['alive']} | $pct | ${v['kept']} |');
    }
    await File('$outDir/report.md').writeAsString(report.toString());
    stdout.writeln(report);
  } finally {
    proc.kill();
  }
}
