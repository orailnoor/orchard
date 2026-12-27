import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'network.dart';

/// Only discovery and transport are platform-specific. The existing TLS, SRP,
/// certificate pinning and authenticated worker protocol run over both paths.
abstract final class DirectWifi {
  static const _channel = MethodChannel('orchard_mesh/direct_wifi');
  static final _links = <String, String>{};

  static bool get supported =>
      Platform.isMacOS || Platform.isIOS || Platform.isAndroid;
  static String get label =>
      Platform.isAndroid ? 'Wi-Fi Direct' : 'Apple peer-to-peer Wi-Fi';
  static String get help => Platform.isAndroid
      ? 'Use on two Android devices. Turn on Wi-Fi and Location, then accept '
            'the connection on the worker. One direct worker at a time.'
      : 'Enable on both Apple devices. They can connect without a router. '
            'Apple may use an existing network when available.';

  static Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _channel.invokeMethod<T>(method, args);
    } on MissingPluginException {
      throw const FormatException(
        'Direct Wi-Fi is unavailable in this build. Use the local network.',
      );
    } on PlatformException catch (e) {
      throw FormatException(
        e.message ?? 'Direct Wi-Fi failed. Try the local network.',
      );
    }
  }

  static Future<void> advertise(Pairing pairing) async {
    if (_links.isNotEmpty && Platform.isAndroid) {
      throw const FormatException(
        'Remove the Wi-Fi Direct worker before starting another group.',
      );
    }
    await _call<void>('advertise', {
      'port': pairing.port,
      'id': pairing.pin.substring(0, 12),
      'name': pairing.name,
    });
  }

  static Future<Pairing?> pair(
    BuildContext context,
    String code,
    Set<String> pairedPins,
  ) async {
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      throw const FormatException(
        'Enter the six-digit number shown on the worker.',
      );
    }
    if (_links.isNotEmpty && Platform.isAndroid) {
      throw const FormatException(
        'Remove the existing Wi-Fi Direct worker or use the local network.',
      );
    }
    final results = await _call<List>('discover') ?? [];
    final candidates = results.cast<Map>().where((row) {
      final id = row['id'] as String;
      return !pairedPins.any((pin) => pin.startsWith(id));
    }).toList();
    if (!context.mounted) return null;
    if (candidates.isEmpty) {
      throw FormatException('No new workers found. $help');
    }
    final chosen = candidates.length == 1
        ? candidates.single
        : await showDialog<Map>(
            context: context,
            builder: (context) => SimpleDialog(
              title: const Text('Choose a nearby worker'),
              children: [
                for (final item in candidates)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(context, item),
                    child: Text('${item["name"]} · ${item["id"]}'),
                  ),
              ],
            ),
          );
    if (chosen == null || !context.mounted) return null;
    final id = chosen['id'] as String;
    var keep = false;
    try {
      final endpoint = await _call<Map>('connect', id);
      if (endpoint == null || !context.mounted) return null;
      final address = endpoint['address'] as String;
      final port = endpoint['port'] as int;
      final peer = await pairWorkerAt(code, address, port);
      if (!context.mounted) return null;
      if (!peer.pin.startsWith(id) || pairedPins.contains(peer.pin)) {
        throw const FormatException(
          'The selected worker changed or is already paired.',
        );
      }
      // Apple uses an ephemeral loopback tunnel. Its port is valid only on
      // this host, so never combine it with the worker's original addresses.
      final direct = Pairing(
        peer.name,
        peer.device,
        port,
        peer.pin,
        peer.key,
        [(address: address, interface: label)],
        platform: peer.platform,
        supportsSession: peer.supportsSession,
        supportsMesh: peer.supportsMesh,
      );
      _links[peer.pin] = id;
      keep = true;
      return direct;
    } finally {
      if (!keep) await _cleanup('close', id);
    }
  }

  static Future<void> _cleanup(String method, [String? id]) async {
    if (!supported) return;
    try {
      await _call<void>(method, id);
    } on FormatException {
      // Best effort during teardown, including older platform runners.
    }
  }

  static Future<void> close(Pairing pairing) async {
    final id = _links.remove(pairing.pin);
    if (id != null) await _cleanup('close', id);
  }

  static Future<void> stopAdvertising() => _cleanup('stopAdvertising');

  static Future<void> dispose() {
    _links.clear();
    return _cleanup('dispose');
  }
}
