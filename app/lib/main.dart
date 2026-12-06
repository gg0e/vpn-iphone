import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      _prefs = p;
      setState(() {
        _selected = p.getString('selected') ?? 'auto';
        _custom.text = p.getString('custom') ?? '';
      });
    });
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _custom.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final s = await _channel.invokeMethod<String>('status');
      if (!mounted || s == null) return;
      final wasActive = _status == 'connecting' || _status == 'connected';
      setState(() => _status = s);
      if (wasActive && s == 'disconnected') {
        final err = await _channel.invokeMethod<String>('lastError');
        if (mounted && err != null && err.isNotEmpty) setState(() => _message = 'انقطع: $err');
      }
    } catch (_) {}
  }

  bool get _active => _status == 'connected' || _status == 'connecting' || _status == 'reasserting';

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
        setState(() => _message = 'جاري تجهيز السيرفرات...');
        final source = sources.firstWhere((s) => s.id == _selected);
        final built = await buildSource(source, _custom.text);
        final count = built.outbounds.length + (built.warp != null ? 1 : 0);
        await _channel.invokeMethod('connect', {'config': buildConfig(built)});
        setState(() => _message = 'تم تجهيز $count سيرفر، يختار الأسرع تلقائياً');
      }
    } on PlatformException catch (e) {
      setState(() => _message = 'خطأ: ${e.message ?? e.code}');
    } catch (e) {
      setState(() => _message = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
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
          padding: const EdgeInsets.all(20),
          children: [
            Center(
              child: GestureDetector(
                onTap: _toggle,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  width: 160,
                  height: 160,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: connected ? Colors.teal : Colors.grey.shade800,
                  ),
                  child: _busy
                      ? const Padding(padding: EdgeInsets.all(55), child: CircularProgressIndicator(color: Colors.white))
                      : const Icon(Icons.power_settings_new, size: 80, color: Colors.white),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Center(child: Text(_label, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold))),
            if (_message != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_message!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
              ),
            const SizedBox(height: 24),
            const Text('اختار السيرفر:', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            for (final s in sources)
              RadioListTile<String>(
                value: s.id,
                groupValue: _selected,
                onChanged: _active ? null : (v) => setState(() => _selected = v!),
                title: Text(s.name),
                subtitle: Text(s.desc),
              ),
            if (_selected == 'custom' || _selected == 'auto')
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextField(
                  controller: _custom,
                  enabled: !_active,
                  maxLines: 3,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    labelText: 'رابطك (vless:// أو رابط اشتراك https://)',
                  ),
                ),
              ),
            const SizedBox(height: 12),
            const Text(
              'ملاحظة: إذا سيرفر ما اشتغل، اقطع وجرب غيره.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
