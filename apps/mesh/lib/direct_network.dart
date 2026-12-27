import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import 'network.dart';

/// A private Wi-Fi network hosted by one device, with no router in between.
/// Android and Windows can create it. Every platform joins it as ordinary
/// WPA2 Wi-Fi, which is the only direct link macOS shares with them. It carries
/// the existing TLS and pairing protocol, so either role can own the network.
class DirectNetwork {
  DirectNetwork._(this.name, this.password, this.address, this.isHub);

  final String name;
  final String? password;

  /// This device's address on the direct network, when it is known.
  final String? address;
  final bool isHub;

  static const _channel = MethodChannel('orchard_mesh/direct_network');
  static const manualHelp =
      'Join it from this device\'s Wi-Fi settings, then choose "Find joined network".';

  static bool get canCreate => Platform.isAndroid || Platform.isWindows;
  static bool get canJoin =>
      Platform.isAndroid || Platform.isWindows || Platform.isMacOS;

  // Android assigns 192.168.49.0/24 and Windows 192.168.137.0/24.
  static const _subnets = ['192.168.49.', '192.168.137.'];

  /// Reports a network that disappeared. Android only: other platforms fall
  /// back to their usual Wi-Fi, which the person can see for themselves.
  static void listen(void Function()? onLost) => _channel.setMethodCallHandler(
    onLost == null
        ? null
        : (call) async {
            if (call.method == 'lost') onLost();
          },
  );

  static Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      throw const FormatException(
        'Direct networks are unavailable in this build. $manualHelp',
      );
    } on PlatformException catch (e) {
      throw FormatException(e.message ?? 'The direct network failed.');
    }
  }

  // A failed attempt can leave a half-open group or saved profile behind.
  static Future<Map?> _open(String method, Object args) async {
    try {
      return await _call<Map>(method, args);
    } on FormatException {
      await leave();
      rethrow;
    }
  }

  static Future<DirectNetwork> create() async {
    const letters = 'abcdefghjkmnpqrstuvwxyz23456789';
    final random = Random.secure();
    String pick(int n) =>
        List.generate(n, (_) => letters[random.nextInt(letters.length)]).join();
    final before = await _addresses();
    // Android requires the DIRECT-xy prefix. It may substitute its own values.
    final made = await _open('create', {
      'name': 'DIRECT-OM-${pick(4)}',
      'password': pick(12),
    });
    if (made == null) throw const FormatException('No network was created.');
    return DirectNetwork._(
      made['name'] as String,
      made['password'] as String,
      made['address'] as String? ?? await _newAddress(before),
      true,
    );
  }

  static Future<DirectNetwork> join(String name, String password) async {
    final ssid = name.trim();
    final key = password.trim();
    if (ssid.isEmpty || ssid.length > 32) {
      throw const FormatException('Enter the network name shown on the hub.');
    }
    if (key.length < 8 || key.length > 63) {
      throw const FormatException('Enter the password shown on the hub.');
    }
    final before = await _addresses();
    final reply = await _open('join', {'name': ssid, 'password': key});
    final address = reply?['address'] as String? ?? await _newAddress(before);
    if (address == null) {
      await leave();
      throw const FormatException(
        'The network gave this device no address. Try joining again.',
      );
    }
    if (Platform.isMacOS) await _call<void>('joined', address);
    return DirectNetwork._(ssid, null, address, false);
  }

  /// Uses a direct network the person joined in the system's Wi-Fi settings.
  static Future<DirectNetwork> detect() async {
    final address = pickAddress(await _addresses());
    if (address == null) {
      throw const FormatException(
        'This device is not on a direct network yet. Join it in Wi-Fi settings first.',
      );
    }
    if (Platform.isAndroid) await _open('attach', address);
    return DirectNetwork._('Direct network', null, address, false);
  }

  static String? pickAddress(
    Iterable<String> current, [
    Set<String> before = const {},
  ]) {
    final fresh = current.where((a) => !before.contains(a)).toList();
    bool known(String a) => _subnets.any(a.startsWith);
    return fresh.where(known).firstOrNull ??
        current.where(known).firstOrNull ??
        (before.isEmpty ? null : fresh.firstOrNull);
  }

  static Future<Set<String>> _addresses() async => {
    for (final route in await localRoutes())
      if (!route.address.startsWith('127.') &&
          !route.address.startsWith('169.254.'))
        route.address,
  };

  static Future<String?> _newAddress(Set<String> before) async {
    for (var i = 0; i < 30; i++) {
      final fresh = (await _addresses()).difference(before);
      final address = pickAddress(fresh, before);
      if (address != null) return address;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    // This device may have been on the network already.
    return pickAddress(await _addresses());
  }

  /// Windows can take a while to assign the hub's own address, so look again.
  Future<String?> currentAddress() async =>
      address ?? pickAddress(await _addresses());

  static Future<void> leave([DirectNetwork? network]) async {
    if (!canJoin) return;
    try {
      await _call<void>('leave', network?.address);
    } on FormatException {
      // Best effort during teardown.
    }
  }
}
