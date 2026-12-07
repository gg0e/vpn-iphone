// Free Cloudflare WARP: registers a device and returns a sing-box wireguard endpoint.
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const _prefsKey = 'warp_account_v1';

Future<Map<String, dynamic>> _register() async {
  final kp = await X25519().newKeyPair();
  final priv = await kp.extractPrivateKeyBytes();
  final pub = (await kp.extractPublicKey()).bytes;
  final res = await http
      .post(
        Uri.parse('https://api.cloudflareclient.com/v0a2158/reg'),
        headers: {
          'Content-Type': 'application/json; charset=UTF-8',
          'CF-Client-Version': 'a-6.11-2223',
          'User-Agent': 'okhttp/3.12.1',
        },
        body: jsonEncode({
          'key': base64.encode(pub),
          'install_id': '',
          'fcm_token': '',
          'tos': DateTime.now().toUtc().toIso8601String(),
          'model': 'PC',
          'type': 'Android',
          'locale': 'en_US',
        }),
      )
      .timeout(const Duration(seconds: 20));
  if (res.statusCode != 200) {
    throw Exception('تسجيل WARP فشل (${res.statusCode})');
  }
  final c = (jsonDecode(res.body) as Map<String, dynamic>)['config'] as Map<String, dynamic>;
  final peer = (c['peers'] as List).first as Map<String, dynamic>;
  final addr = (c['interface'] as Map<String, dynamic>)['addresses'] as Map<String, dynamic>;
  return {
    'private_key': base64.encode(priv),
    'peer_public_key': peer['public_key'],
    'v4': addr['v4'],
    'v6': addr['v6'],
    'reserved': base64.decode(c['client_id'] as String).toList(),
  };
}

/// WARP endpoints on several IP:port pairs, because Iran blocks some of them.
const warpPeers = [
  ['162.159.192.1', 2408],
  ['188.114.97.1', 878],
  ['162.159.195.10', 4500],
  ['188.114.98.224', 1701],
];

/// Returns sing-box wireguard endpoints tagged warp1..warp4 (registers once, then cached).
Future<List<Map<String, dynamic>>> warpEndpoints() async {
  final prefs = await SharedPreferences.getInstance();
  Map<String, dynamic> acc;
  final saved = prefs.getString(_prefsKey);
  if (saved != null) {
    acc = jsonDecode(saved) as Map<String, dynamic>;
  } else {
    acc = await _register();
    await prefs.setString(_prefsKey, jsonEncode(acc));
  }
  return [
    for (var i = 0; i < warpPeers.length; i++)
      {
        'type': 'wireguard',
        'tag': 'warp${i + 1}',
        'address': ['${acc['v4']}/32', '${acc['v6']}/128'],
        'private_key': acc['private_key'],
        'mtu': 1280,
        'peers': [
          {
            'address': warpPeers[i][0],
            'port': warpPeers[i][1],
            'public_key': acc['peer_public_key'],
            'allowed_ips': ['0.0.0.0/0', '::/0'],
            'reserved': acc['reserved'],
            'persistent_keepalive_interval': 25,
          }
        ],
      }
  ];
}
