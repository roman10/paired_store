import 'dart:io';

import 'package:flutter/services.dart';

/// Whether the system lets the app reach other devices on the local network.
enum LanAccess {
  /// Allowed, or the platform does not say.
  granted,

  /// Not allowed yet: a request can show the system's prompt.
  denied,

  /// Refused for good: only system settings can allow it.
  blocked,
}

/// Advertises and finds hosts with Bonjour (DNS-SD), as `<namePrefix><hostId>`
/// of type [serviceType]. Whoever connects still checks the fingerprint saved
/// at pairing: a name on the network proves nothing.
class LanDiscovery {
  const LanDiscovery({required this.serviceType, required this.namePrefix});

  /// Such as `_example-sync._tcp`. Apple platforms also need it listed under
  /// `NSBonjourServices` in Info.plist.
  final String serviceType;
  final String namePrefix;

  static const _channel = MethodChannel('paired_store');

  /// Publishes the running listener via DNS-SD.
  Future<void> advertise(String hostId, int port) =>
      _channel.invokeMethod<void>('advertise', {
        'type': serviceType,
        'name': '$namePrefix$hostId',
        'port': port,
      });

  /// Withdraws the listener's advertisement.
  Future<void> stop() => _channel.invokeMethod<void>('stop');

  /// The host’s preferred local IPv4 address for the pairing QR, the first of
  /// [localAddresses].
  Future<String?> localAddress() async => (await localAddresses()).firstOrNull;

  /// Every local IPv4 address a phone host listens on, the preferred one
  /// first. Phones and Linux list their addresses for [pickLocalAddresses];
  /// macOS picks one itself. Computers listen on every interface anyway.
  Future<List<String>> localAddresses() async {
    final listed = await _ask<List<Object?>>('localAddresses');
    if (listed == null) {
      return [?await _channel.invokeMethod<String>('localAddress')];
    }
    return pickLocalAddresses([
      for (final entry in listed) ?LocalInterfaceAddress.fromMap(entry),
    ]);
  }

  /// Android 17's local network permission. Without [request] nothing is ever
  /// shown to the person. iOS and macOS ask by themselves and don't report the
  /// answer.
  Future<LanAccess> access({bool request = false}) async =>
      switch (await _ask<String>(
        request ? 'requestLocalNetwork' : 'localNetworkAccess',
      )) {
        'denied' => LanAccess.denied,
        'blocked' => LanAccess.blocked,
        _ => LanAccess.granted,
      };

  /// Whether Wi-Fi or another local network is up; null when the platform
  /// can't say for certain.
  Future<bool?> hasLocalNetwork() => _ask<bool>('hasLocalNetwork');

  Future<void> openWifiSettings() => _ask<bool>('openWifiSettings');

  Future<void> openBluetoothSettings() => _ask<bool>('openBluetoothSettings');

  /// Null on platforms that don't implement [method].
  Future<T?> _ask<T>(String method) async {
    try {
      return await _channel.invokeMethod<T>(method);
    } on MissingPluginException {
      return null;
    }
  }

  /// Finds the selected host over DNS-SD.
  Future<({String host, int port})?> resolve(String hostId) async {
    final endpoint = await _channel.invokeMapMethod<String, Object?>(
      'resolve',
      {'type': serviceType, 'name': '$namePrefix$hostId'},
    );
    if (endpoint case {'host': final String host, 'port': final int port}) {
      return (host: host, port: port);
    }
    return null;
  }
}

/// One IPv4 address on this device, as Android, iOS or Linux reports it.
class LocalInterfaceAddress {
  const LocalInterfaceAddress({
    required this.address,
    this.interface = '',
    this.wifi = false,
    this.broadcast = false,
    this.pointToPoint = false,
    this.excluded = false,
  });

  /// Null for anything that isn't an entry with an address.
  static LocalInterfaceAddress? fromMap(Object? entry) {
    if (entry is! Map || entry['address'] is! String) return null;
    bool flag(String key) => entry[key] == true;
    return LocalInterfaceAddress(
      address: entry['address'] as String,
      interface: entry['interface'] is String
          ? entry['interface'] as String
          : '',
      wifi: flag('wifi'),
      broadcast: flag('broadcast'),
      pointToPoint: flag('pointToPoint'),
      excluded: flag('excluded'),
    );
  }

  final String address;
  final String interface;

  /// On a Wi-Fi network the system joined. On Linux, of any network card.
  final bool wifi;

  /// The interface has a broadcast address, as a local network does and
  /// mobile data and VPN interfaces don't.
  final bool broadcast;
  final bool pointToPoint;

  /// The system says this interface carries mobile data or a VPN. On Linux, it
  /// is made by software and hasn't got the default route.
  final bool excluded;
}

/// The addresses a phone host listens on, the first of which its QR and
/// Bonjour put forward: Wi-Fi first, in the order listed (the active network
/// first), then the device's own hotspot, which the system doesn't list as a
/// network. A phone on Wi-Fi that shares its hotspot is reached on both. Mobile
/// data and VPN never count. Link-local addresses come last of their kind,
/// and a pairing code lists them only when there is nothing else
/// (`pairingEndpoints`).
List<String> pickLocalAddresses(Iterable<LocalInterfaceAddress> addresses) {
  final usable = [
    for (final candidate in addresses)
      if (_isPrivateIPv4(candidate.address)) candidate,
  ];
  final wifi = usable.where((it) => it.wifi);
  final hotspot = usable.where(
    (it) => !it.wifi && !it.excluded && it.broadcast && !it.pointToPoint,
  );
  return {
    for (final group in [wifi, hotspot])
      for (final linkLocal in [false, true])
        for (final candidate in group)
          if (candidate.address.startsWith('169.254.') == linkLocal)
            candidate.address,
  }.toList();
}

/// The preferred one of [pickLocalAddresses].
String? pickLocalAddress(Iterable<LocalInterfaceAddress> addresses) =>
    pickLocalAddresses(addresses).firstOrNull;

bool _isPrivateIPv4(String text) {
  final address = InternetAddress.tryParse(text);
  if (address?.type != InternetAddressType.IPv4 || address!.address != text) {
    return false;
  }
  final [first, second, _, _] = address.rawAddress.toList();
  return first == 10 ||
      first == 172 && second >= 16 && second <= 31 ||
      first == 192 && second == 168 ||
      first == 169 && second == 254;
}
