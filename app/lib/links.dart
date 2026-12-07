// Parses share links (vless, vmess, trojan, ss, hysteria2) into sing-box 1.11
// outbound objects. Anything sing-box might reject is skipped, because one bad
// outbound would stop the whole config from starting.
import 'dart:convert';

String b64Decode(String s) {
  var t = s.trim().replaceAll('-', '+').replaceAll('_', '/').replaceAll(RegExp(r'\s'), '');
  while (t.length % 4 != 0) {
    t += '=';
  }
  return utf8.decode(base64.decode(t), allowMalformed: true);
}

/// Splits a subscription body (plain text or base64) into share links.
List<String> splitLinks(String body) {
  var text = body.trim();
  if (!text.contains('://')) {
    try {
      text = b64Decode(text);
    } catch (_) {}
  }
  return text
      .split(RegExp(r'[\r\n]+'))
      .map((l) => l.trim())
      .where((l) => l.contains('://') && !l.startsWith('#'))
      .toList();
}

final _uuidRe = RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');
final _hexRe = RegExp(r'^[0-9a-fA-F]*$');
final _keyRe = RegExp(r'^[A-Za-z0-9_\-+/]{43}=?$');
const _fingerprints = {'chrome', 'firefox', 'edge', 'safari', '360', 'qq', 'ios', 'android', 'random', 'randomized'};
const _ssMethods = {'aes-128-gcm', 'aes-192-gcm', 'aes-256-gcm', 'chacha20-ietf-poly1305', 'xchacha20-ietf-poly1305'};
const _vmessSecurity = {'auto', 'none', 'zero', 'aes-128-gcm', 'chacha20-poly1305', 'aes-128-ctr'};

String _dec(String s) {
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

class _Parts {
  final String user;
  final String host;
  final int port;
  final Map<String, String> q;
  _Parts(this.user, this.host, this.port, this.q);
}

_Parts _split(String link) {
  var rest = link.substring(link.indexOf('://') + 3);
  final hash = rest.indexOf('#');
  if (hash >= 0) rest = rest.substring(0, hash);
  final q = <String, String>{};
  final qi = rest.indexOf('?');
  if (qi >= 0) {
    for (final kv in rest.substring(qi + 1).split('&')) {
      if (kv.isEmpty) continue;
      final e = kv.indexOf('=');
      if (e < 0) {
        q[kv] = '';
      } else {
        q[kv.substring(0, e)] = _dec(kv.substring(e + 1));
      }
    }
    rest = rest.substring(0, qi);
  }
  final at = rest.lastIndexOf('@');
  final user = at >= 0 ? _dec(rest.substring(0, at)) : '';
  var hp = at >= 0 ? rest.substring(at + 1) : rest;
  final slash = hp.indexOf('/');
  if (slash >= 0) hp = hp.substring(0, slash);
  String host;
  int port;
  if (hp.startsWith('[')) {
    final e = hp.indexOf(']');
    host = hp.substring(1, e);
    port = int.parse(hp.substring(e + 2));
  } else {
    final c = hp.lastIndexOf(':');
    host = hp.substring(0, c);
    port = int.parse(hp.substring(c + 1));
  }
  if (host.isEmpty || port <= 0 || port > 65535) throw const FormatException('bad host');
  return _Parts(user, host, port, q);
}

bool _isEmpty(String? s) => s == null || s.isEmpty;

/// Returns null to skip, {} for plain TCP, or a sing-box transport object.
Map<String, dynamic>? _transport(String type, String? host, String? path, String? serviceName, String? headerType) {
  switch (type) {
    case '':
    case 'tcp':
    case 'raw':
      if (!_isEmpty(headerType) && headerType != 'none') return null;
      return {};
    case 'ws':
      var p = _isEmpty(path) ? '/' : path!;
      final t = <String, dynamic>{'type': 'ws'};
      final ed = RegExp(r'[?&]ed=(\d+)').firstMatch(p);
      if (ed != null) {
        p = p.replaceFirst(RegExp(r'[?&]ed=\d+'), '');
        t['max_early_data'] = int.parse(ed.group(1)!);
        t['early_data_header_name'] = 'Sec-WebSocket-Protocol';
      }
      t['path'] = p.startsWith('/') ? p : '/$p';
      if (!_isEmpty(host)) t['headers'] = {'Host': host};
      return t;
    case 'grpc':
      return {'type': 'grpc', 'service_name': serviceName ?? ''};
    case 'httpupgrade':
      return {
        'type': 'httpupgrade',
        if (!_isEmpty(host)) 'host': host,
        'path': _isEmpty(path) ? '/' : path,
      };
    default:
      return null; // xhttp, kcp, quic, splithttp... not supported by sing-box
  }
}

/// Returns null to skip the node, {} for no TLS, or a sing-box tls object.
Map<String, dynamic>? _tls(String security, String host, Map<String, String> q) {
  if (security != 'tls' && security != 'reality' && security != 'xtls') return {};
  final sni = !_isEmpty(q['sni']) ? q['sni']! : (!_isEmpty(q['peer']) ? q['peer']! : (!_isEmpty(q['host']) ? q['host']! : host));
  final t = <String, dynamic>{'enabled': true, 'server_name': sni};
  if (q['allowInsecure'] == '1' || q['allowInsecure'] == 'true' || q['insecure'] == '1') t['insecure'] = true;
  if (!_isEmpty(q['alpn'])) {
    t['alpn'] = q['alpn']!.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  }
  var fp = (q['fp'] ?? '').toLowerCase();
  if (security == 'reality') {
    final pbk = q['pbk'] ?? '';
    final sid = q['sid'] ?? '';
    if (!_keyRe.hasMatch(pbk)) return null;
    if (sid.length > 16 || sid.length.isOdd || !_hexRe.hasMatch(sid)) return null;
    t['reality'] = {'enabled': true, 'public_key': pbk, 'short_id': sid};
    if (fp.isEmpty) fp = 'chrome';
  }
  if (fp.isNotEmpty) {
    t['utls'] = {'enabled': true, 'fingerprint': _fingerprints.contains(fp) ? fp : 'chrome'};
  }
  return t;
}

Map<String, dynamic>? _vlessTrojan(String link, String tag, String type) {
  final p = _split(link);
  final q = p.q;
  final net = (q['type'] ?? 'tcp').toLowerCase();
  var security = (q['security'] ?? (type == 'trojan' ? 'tls' : 'none')).toLowerCase();
  if (type == 'vless') {
    if (!_uuidRe.hasMatch(p.user)) return null;
    final enc = q['encryption'] ?? 'none';
    if (enc.isNotEmpty && enc != 'none') return null;
  } else if (p.user.isEmpty) {
    return null;
  }
  final transport = _transport(net, q['host'], q['path'], q['serviceName'], q['headerType']);
  if (transport == null) return null;
  final tls = _tls(security, p.host, q);
  if (tls == null) return null;
  final o = <String, dynamic>{'type': type, 'tag': tag, 'server': p.host, 'server_port': p.port};
  if (type == 'vless') {
    o['uuid'] = p.user;
    final flow = q['flow'] ?? '';
    if (flow == 'xtls-rprx-vision' && transport.isEmpty) o['flow'] = flow;
    o['packet_encoding'] = 'xudp';
  } else {
    o['password'] = p.user;
  }
  if (tls.isNotEmpty) o['tls'] = tls;
  if (transport.isNotEmpty) o['transport'] = transport;
  return o;
}

Map<String, dynamic>? _vmess(String link, String tag) {
  final j = jsonDecode(b64Decode(link.substring(8).split('#').first)) as Map<String, dynamic>;
  String s(String k) => (j[k] ?? '').toString();
  final id = s('id');
  if (!_uuidRe.hasMatch(id)) return null;
  final port = int.tryParse(s('port')) ?? 0;
  if (s('add').isEmpty || port <= 0 || port > 65535) return null;
  final net = s('net').toLowerCase();
  final transport = _transport(net, s('host'), s('path'), s('path'), s('type'));
  if (transport == null) return null;
  final q = <String, String>{'sni': s('sni'), 'host': s('host'), 'alpn': s('alpn'), 'fp': s('fp')};
  final tls = _tls(s('tls').toLowerCase(), s('add'), q);
  if (tls == null) return null;
  final scy = s('scy').isEmpty ? 'auto' : s('scy');
  if (!_vmessSecurity.contains(scy)) return null;
  return {
    'type': 'vmess',
    'tag': tag,
    'server': s('add'),
    'server_port': port,
    'uuid': id,
    'security': scy,
    'alter_id': int.tryParse(s('aid')) ?? 0,
    'packet_encoding': 'xudp',
    if (tls.isNotEmpty) 'tls': tls,
    if (transport.isNotEmpty) 'transport': transport,
  };
}

Map<String, dynamic>? _ss(String link, String tag) {
  var body = link.substring(5).split('#').first;
  if (body.contains('plugin=')) return null;
  body = body.split('?').first;
  String method, password, hostPort;
  if (body.contains('@')) {
    final at = body.lastIndexOf('@');
    var userinfo = _dec(body.substring(0, at));
    hostPort = body.substring(at + 1);
    if (!userinfo.contains(':')) userinfo = b64Decode(userinfo);
    final c = userinfo.indexOf(':');
    method = userinfo.substring(0, c);
    password = userinfo.substring(c + 1);
  } else {
    final decoded = b64Decode(body);
    final at = decoded.lastIndexOf('@');
    final userinfo = decoded.substring(0, at);
    hostPort = decoded.substring(at + 1);
    final c = userinfo.indexOf(':');
    method = userinfo.substring(0, c);
    password = userinfo.substring(c + 1);
  }
  method = method.toLowerCase();
  if (!_ssMethods.contains(method) || password.isEmpty) return null;
  final p = _split('ss://x@${hostPort.replaceAll('/', '')}');
  return {
    'type': 'shadowsocks',
    'tag': tag,
    'server': p.host,
    'server_port': p.port,
    'method': method,
    'password': password,
  };
}

Map<String, dynamic>? _hy2(String link, String tag) {
  final p = _split(link);
  final q = p.q;
  if (p.user.isEmpty) return null;
  final o = <String, dynamic>{
    'type': 'hysteria2',
    'tag': tag,
    'server': p.host,
    'server_port': p.port,
    'password': p.user,
    'tls': {
      'enabled': true,
      'server_name': _isEmpty(q['sni']) ? p.host : q['sni'],
      'insecure': q['insecure'] == '1' || q['insecure'] == 'true',
      'alpn': ['h3'],
    },
  };
  final obfs = q['obfs'] ?? '';
  if (obfs.isNotEmpty) {
    if (obfs != 'salamander' || _isEmpty(q['obfs-password'])) return null;
    o['obfs'] = {'type': 'salamander', 'password': q['obfs-password']};
  }
  return o;
}

/// Converts one share link to a sing-box outbound, or null if unsupported.
Map<String, dynamic>? parseLink(String link, String tag) {
  try {
    final scheme = link.substring(0, link.indexOf('://')).toLowerCase();
    switch (scheme) {
      case 'vless':
        return _vlessTrojan(link, tag, 'vless');
      case 'trojan':
        return _vlessTrojan(link, tag, 'trojan');
      case 'vmess':
        return _vmess(link, tag);
      case 'ss':
        return _ss(link, tag);
      case 'hysteria2':
      case 'hy2':
        return _hy2(link, tag);
    }
  } catch (_) {}
  return null;
}

/// The display name (the part after '#') of a share link.
String remarkOf(String link) {
  try {
    if (link.startsWith('vmess://')) {
      final j = jsonDecode(b64Decode(link.substring(8).split('#').first)) as Map<String, dynamic>;
      final ps = (j['ps'] ?? '').toString();
      if (ps.isNotEmpty) return ps;
    }
    final i = link.indexOf('#');
    if (i >= 0) return _dec(link.substring(i + 1)).trim();
  } catch (_) {}
  return '';
}
