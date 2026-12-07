import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'clash.dart';
import 'sources.dart';

void main() => runApp(const VpnApp());

class VpnApp extends StatelessWidget {
  const VpnApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'VPN',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.teal, brightness: Brightness.dark),
      builder: (context, child) => Directionality(textDirection: TextDirection.rtl, child: child!),
      home: const HomePage(),
    );
  }
}

/// What the UI remembers about each server of the running session.
class NodeInfo {
  final String tag, name, type, server;
  NodeInfo(this.tag, this.name, this.type, this.server);
  factory NodeInfo.from(Map<String, dynamic> m) =>
      NodeInfo('${m['tag']}', '${m['name']}', '${m['type']}', '${m['server']}');
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  static const _channel = MethodChannel('vpn_bridge');

  String _status = 'disconnected';
  String? _message;
  bool _busy = false;
  String _selected = 'auto';
  final _custom = TextEditingController();
  Timer? _timer;
  SharedPreferences? _prefs;
  int _tick = 0;

  // Running session
  ClashApi? _api;
  List<NodeInfo> _nodes = [];
  Map<String, int> _delays = {};
  String _selection = 'auto';
  String? _inUse;
  Map<String, String>? _ip;
  String? _speed;
  bool _testing = false;
  int _failures = 0;
  bool _healing = false;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      _prefs = p;
      setState(() {
        _selected = p.getString('selected') ?? 'auto';
        _custom.text = p.getString('custom') ?? '';
      });
      _restoreSession();
    });
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _onTick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _custom.dispose();
    super.dispose();
  }

  void _restoreSession() {
    final s = _prefs?.getString('session');
    if (s == null) return;
    try {
      final j = jsonDecode(s) as Map<String, dynamic>;
      _api = ClashApi(j['secret'] as String);
      _nodes = [for (final n in j['nodes'] as List) NodeInfo.from(n as Map<String, dynamic>)];
    } catch (_) {}
  }

  NodeInfo? _node(String? tag) {
    for (final n in _nodes) {
      if (n.tag == tag) return n;
    }
    return null;
  }

  bool get _active => _status == 'connected' || _status == 'connecting' || _status == 'reasserting';

  bool _inTick = false;

  Future<void> _onTick() async {
    if (_inTick) return;
    _inTick = true;
    _tick++;
    try {
      final s = await _channel.invokeMethod<String>('status');
      if (!mounted || s == null) return;
      final was = _status;
      setState(() => _status = s);
      if ((was == 'connecting' || was == 'connected') && s == 'disconnected') {
        final err = await _channel.invokeMethod<String>('lastError');
        if (mounted && err != null && err.isNotEmpty) setState(() => _message = 'انقطع: $err');
      }
      if (s == 'connected' && was != 'connected') {
        _ip = null;
        _speed = null;
        _failures = 0;
        Future.delayed(const Duration(seconds: 3), _afterConnect);
      }
      if (s != 'connected') return;
      if (_tick % 2 == 0) await _refreshClash();
      if (_tick % 10 == 0) await _healthCheck();
    } catch (_) {
    } finally {
      _inTick = false;
    }
  }

  Future<void> _refreshClash() async {
    final api = _api;
    if (api == null) return;
    try {
      final (sel, now) = await api.current();
      final d = await api.delays();
      if (!mounted) return;
      setState(() {
        _selection = sel;
        if (now != _inUse && _inUse != null) _ip = null;
        _inUse = now;
        _delays = d;
      });
      if (_ip == null) _loadIp();
    } catch (_) {}
  }

  Future<void> _afterConnect() async {
    await _refreshClash();
    if (!await internetWorks()) {
      await _heal('السيرفر الأول ما بيه نت، ديدور على غيره...');
    }
    _loadIp();
  }

  Future<void> _loadIp() async {
    try {
      final info = await ipInfo();
      if (mounted) setState(() => _ip = info);
    } catch (_) {}
  }

  /// If the internet stops working, test everything and move to the best server.
  Future<void> _healthCheck() async {
    if (_healing || _testing) return;
    if (await internetWorks()) {
      _failures = 0;
      return;
    }
    _failures++;
    if (_failures >= 2) await _heal('انقطع النت على هذا السيرفر، ديحوّل للأسرع...');
  }

  Future<void> _heal(String msg) async {
    final api = _api;
    if (api == null || _healing) return;
    _healing = true;
    setState(() => _message = msg);
    try {
      final results = await api.testAll([for (final n in _nodes) n.tag]);
      if (results.isEmpty) {
        setState(() => _message = 'ولا سيرفر بيه نت هسه 😕 اقطع وجرب قائمة ثانية');
      } else {
        final best = results.entries.reduce((a, b) => a.value <= b.value ? a : b).key;
        await api.select(best);
        setState(() {
          _delays = {..._delays, ...results};
          _message = 'تحوّل إلى: ${_node(best)?.name ?? best} (${results[best]}ms)';
          _ip = null;
        });
      }
      _failures = 0;
    } catch (e) {
      setState(() => _message = '$e');
    } finally {
      _healing = false;
    }
    await _refreshClash();
  }

  Future<void> _toggle() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (_active) {
        await _channel.invokeMethod('disconnect');
      } else {
        await _prefs?.setString('selected', _selected);
        await _prefs?.setString('custom', _custom.text);
        final source = sources.firstWhere((s) => s.id == _selected);
        final nodes = await buildNodes(source, _custom.text, (m) {
          if (mounted) setState(() => _message = m);
        });
        final secret = List.generate(16, (_) => Random.secure().nextInt(16).toRadixString(16)).join();
        _api = ClashApi(secret);
        _nodes = [for (final n in nodes) NodeInfo.from(n.toInfo())];
        _delays = {};
        _inUse = null;
        _selection = 'auto';
        await _prefs?.setString(
            'session', jsonEncode({'secret': secret, 'nodes': [for (final n in nodes) n.toInfo()]}));
        await _channel.invokeMethod('connect', {'config': buildConfig(nodes, secret)});
        setState(() => _message = 'لقى ${nodes.length} سيرفر شغال من تلفونك، ديتصل بالأسرع...');
      }
    } on PlatformException catch (e) {
      setState(() => _message = 'خطأ: ${e.message ?? e.code}');
    } catch (e) {
      setState(() => _message = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testAll() async {
    final api = _api;
    if (api == null || _testing) return;
    setState(() {
      _testing = true;
      _message = 'ديفحص كل السيرفرات...';
    });
    final r = await api.testAll([for (final n in _nodes) n.tag]);
    if (!mounted) return;
    setState(() {
      _delays = r;
      _testing = false;
      _message = 'شغالة: ${r.length} من ${_nodes.length}';
    });
  }

  Future<void> _choose(String tag) async {
    try {
      await _api?.select(tag);
      setState(() {
        _selection = tag;
        _ip = null;
        _speed = null;
        _message = tag == 'auto' ? 'رجع للاختيار التلقائي' : 'اخترت: ${_node(tag)?.name ?? tag}';
      });
      await _refreshClash();
    } catch (e) {
      setState(() => _message = '$e');
    }
  }

  Future<void> _runSpeed() async {
    setState(() => _speed = 'ديفحص...');
    try {
      final mbps = await speedTest();
      if (mounted) setState(() => _speed = '${mbps.toStringAsFixed(1)} Mbps');
    } catch (_) {
      if (mounted) setState(() => _speed = 'فشل الفحص');
    }
  }

  Future<void> _showLogs() async {
    String logs;
    try {
      logs = await _channel.invokeMethod<String>('logs') ?? '';
    } catch (e) {
      logs = '$e';
    }
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('السجل'),
        content: SingleChildScrollView(
          child: SelectableText(logs.isEmpty ? 'ماكو سجل (لازم يكون متصل)' : logs,
              textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 11)),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('سد'))],
      ),
    );
  }

  String get _label {
    switch (_status) {
      case 'connected':
        return 'متصل ✅';
      case 'connecting':
        return 'جاري الاتصال...';
      case 'disconnecting':
        return 'جاري قطع الاتصال...';
      case 'reasserting':
        return 'إعادة الاتصال...';
      default:
        return 'غير متصل';
    }
  }

  Color _delayColor(int? d) {
    if (d == null) return Colors.redAccent;
    if (d < 400) return Colors.greenAccent;
    if (d < 1000) return Colors.amber;
    return Colors.orange;
  }

  Widget _statusCard() {
    final n = _node(_inUse);
    final d = _delays[_inUse];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('السيرفر الحالي ${_selection == 'auto' ? '(تلقائي)' : '(يدوي)'}',
                style: const TextStyle(color: Colors.white60, fontSize: 12)),
            const SizedBox(height: 4),
            Text(n?.name ?? 'ديحدد...', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            if (n != null)
              Text('${n.type} · ${n.server}',
                  textDirection: TextDirection.ltr, style: const TextStyle(color: Colors.white60, fontSize: 12)),
            const Divider(),
            Row(children: [
              const Text('البلد: '),
              Expanded(
                child: Text(_ip == null
                    ? 'ديجيب المعلومات...'
                    : '${flagOf(_ip!['code'] ?? '')} ${_ip!['country']} - ${_ip!['city']}'),
              ),
            ]),
            if (_ip != null)
              Text('IP: ${_ip!['ip']}  ·  ${_ip!['isp']}', style: const TextStyle(color: Colors.white60, fontSize: 12)),
            const SizedBox(height: 6),
            Row(children: [
              Text('Ping: ', style: TextStyle(color: _delayColor(d))),
              Text(d == null ? '—' : '$d ms', style: TextStyle(color: _delayColor(d))),
              const SizedBox(width: 16),
              Text('السرعة: ${_speed ?? '—'}'),
              const Spacer(),
              FilledButton.tonal(onPressed: _runSpeed, child: const Text('فحص السرعة')),
            ]),
          ],
        ),
      ),
    );
  }

  Widget _nodeList() {
    final sorted = [..._nodes]..sort((a, b) => (_delays[a.tag] ?? 99999).compareTo(_delays[b.tag] ?? 99999));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [
          Text('السيرفرات (${_nodes.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const Spacer(),
          TextButton(onPressed: _testing ? null : _testAll, child: Text(_testing ? 'ديفحص...' : 'فحص الكل')),
        ]),
        ListTile(
          dense: true,
          leading: Icon(_selection == 'auto' ? Icons.check_circle : Icons.auto_mode, color: Colors.teal),
          title: const Text('تلقائي (يختار الأسرع ويحوّل وحده)'),
          onTap: () => _choose('auto'),
        ),
        for (final n in sorted)
          ListTile(
            dense: true,
            leading: Icon(
              _selection == n.tag ? Icons.check_circle : (_inUse == n.tag ? Icons.play_circle : Icons.circle_outlined),
              color: _inUse == n.tag ? Colors.teal : Colors.white38,
            ),
            title: Text(n.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(n.type, style: const TextStyle(fontSize: 11)),
            trailing: Text(_delays[n.tag] == null ? '✗' : '${_delays[n.tag]}ms',
                style: TextStyle(color: _delayColor(_delays[n.tag]))),
            onTap: () => _choose(n.tag),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final connected = _status == 'connected';
    return Scaffold(
      appBar: AppBar(
        title: const Text('VPN'),
        actions: [IconButton(onPressed: _showLogs, icon: const Icon(Icons.article_outlined))],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Center(
              child: GestureDetector(
                onTap: _toggle,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  width: 140,
                  height: 140,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: connected ? Colors.teal : Colors.grey.shade800,
                  ),
                  child: _busy
                      ? const Padding(padding: EdgeInsets.all(48), child: CircularProgressIndicator(color: Colors.white))
                      : const Icon(Icons.power_settings_new, size: 70, color: Colors.white),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Center(child: Text(_label, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold))),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(_message!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
              ),
            const SizedBox(height: 12),
            if (connected) ...[
              _statusCard(),
              const SizedBox(height: 8),
              _nodeList(),
            ] else ...[
              const Text('اختار المصدر:', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              for (final s in sources)
                RadioListTile<String>(
                  value: s.id,
                  groupValue: _selected,
                  onChanged: _active || _busy ? null : (v) => setState(() => _selected = v!),
                  title: Text(s.name),
                  subtitle: Text(s.desc),
                ),
              if (_selected == 'custom' || _selected == 'auto')
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: TextField(
                    controller: _custom,
                    enabled: !_active && !_busy,
                    maxLines: 3,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'رابطك (vless:// أو رابط اشتراك https://)',
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
