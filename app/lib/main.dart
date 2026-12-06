import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() => runApp(const VpnApp());

class VpnApp extends StatelessWidget {
  const VpnApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'VPN',
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.teal,
        brightness: Brightness.dark,
      ),
      builder: (context, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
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
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final s = await _channel.invokeMethod<String>('status');
      if (mounted && s != null) setState(() => _status = s);
    } catch (_) {}
  }

  Future<void> _toggle() async {
    setState(() => _error = null);
    try {
      if (_status == 'connected' || _status == 'connecting') {
        await _channel.invokeMethod('disconnect');
      } else {
        await _channel.invokeMethod('connect');
      }
    } on PlatformException catch (e) {
      setState(() => _error = '${e.message ?? e.code}');
    }
    _refresh();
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
      case 'invalid':
        return 'غير مُعد';
      default:
        return 'غير متصل';
    }
  }

  @override
  Widget build(BuildContext context) {
    final connected = _status == 'connected';
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('نسخة تجربة الشهادة',
                    style: TextStyle(fontSize: 16, color: Colors.white70)),
                const SizedBox(height: 32),
                GestureDetector(
                  onTap: _toggle,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    width: 180,
                    height: 180,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: connected ? Colors.teal : Colors.grey.shade800,
                    ),
                    child: const Icon(Icons.power_settings_new,
                        size: 90, color: Colors.white),
                  ),
                ),
                const SizedBox(height: 24),
                Text(_label,
                    style: const TextStyle(
                        fontSize: 24, fontWeight: FontWeight.bold)),
                const SizedBox(height: 16),
                if (connected)
                  const Text(
                    'إذا طلع رمز VPN فوق بالشاشة، شهادتك تدعم الـVPN 👍',
                    textAlign: TextAlign.center,
                  ),
                if (_error != null)
                  Text('خطأ: $_error',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.redAccent)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
