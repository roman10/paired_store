import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:synchronized/synchronized.dart';

import 'client.dart';
import 'discovery.dart';
import 'host.dart';
import 'pairing_code.dart';
import 'probe.dart';
import 'protocol.dart';
import 'relay.dart';
import 'routes.dart';
import 'secret_store.dart';

/// A host this device is paired with. The app keeps it; the credential that
/// goes with it is in the keystore.
final class LanPairing {
  const LanPairing({
    required this.hostId,
    required this.peerId,
    required this.fingerprint,
    this.endpoint,
  });

  final String hostId;

  /// The ID the host gave this device.
  final String peerId;
  final String fingerprint;

  /// The last scanned address, tried after the ones that worked since.
  final Uri? endpoint;
}

/// Connects paired devices over local Wi-Fi: pairs with hosts, finds them
/// again as addresses change, and serves this device's own store. Make one
/// and keep it for the life of the app: it holds the listener and what it
/// learned about addresses.
///
/// Keeps in [SecretStore], by names that stay the same in every version:
///
/// - `sync-lan-client/<hostId>/<peerId>`: this device's credential.
/// - `sync.lan.address.<hostId>.<peerId>`: addresses that worked.
/// - `sync.lan.hints.<hostId>.<peerId>`: addresses the host says it had.
/// - `sync-lan-unrevoked/<hostId>/<fingerprint>`: the credential of a host
///   this device left while it was away, handed in when pairing again.
/// - What [LanHost] keeps.
final class LanStores {
  /// [preferredPort] is where a host listens when it is free, so an address
  /// keeps working on networks that block Bonjour. Pick one for the app; 0
  /// takes any. [onRelay] hears of a host about to be asked through the
  /// relay, [onAnswered] of each answer from a host.
  LanStores({
    required SecretStore secrets,
    required LanDiscovery discovery,
    required int preferredPort,
    LanRelay? relay,
    void Function(String hostId)? onRelay,
    void Function(String hostId)? onAnswered,
  }) : _secrets = secrets,
       _discovery = discovery,
       _preferredPort = preferredPort,
       _relay = relay,
       _onRelay = onRelay,
       _onAnswered = onAnswered;

  final SecretStore _secrets;
  final LanDiscovery _discovery;
  final int _preferredPort;
  final LanRelay? _relay;
  final void Function(String hostId)? _onRelay;
  final void Function(String hostId)? _onAnswered;
  final _addresses = <String, _AddressCache>{};
  final _addressLock = Lock();
  final _listenerLock = Lock();
  bool _hostForeground = true;
  _Hosting? _hosting;

  // Wi-Fi and permission

  /// Local network access. Only with [request], after the person asked for
  /// something that needs it, may the system show a prompt.
  Future<LanAccess> localNetworkAccess({bool request = false}) =>
      _discovery.access(request: request);

  Future<LanWifiProblem?> _accessProblem() async =>
      switch (await _discovery.access()) {
        LanAccess.granted => null,
        LanAccess.denied => const LanPermissionDenied(blocked: false),
        LanAccess.blocked => const LanPermissionDenied(blocked: true),
      };

  Future<LanWifiProblem?> _clientProblem({required bool dialed}) async {
    if (await _accessProblem() case final problem?) return problem;
    final connected =
        await _discovery.hasLocalNetwork() ??
        // An address list that misses some networks (an iPhone's hotspot)
        // explains a failure but must not prevent the attempt.
        (!dialed || await hasWifiAddress());
    return connected ? null : const LanNoWifi();
  }

  /// Whether a client could use Wi-Fi now, checked without connecting.
  Future<bool> hasWifi() async =>
      await _clientProblem(dialed: true) is! LanNoWifi;

  /// Whether this device has an address that others could reach.
  Future<bool> hasWifiAddress() async {
    try {
      return await _discovery.localAddress() != null;
    } on Exception {
      return true; // Not known.
    }
  }

  /// This device's local addresses (Wi-Fi, its own hotspot), empty without
  /// any. Unlike [localAddresses] it throws when the system can't tell.
  Future<List<String>> readLocalAddresses() => _discovery.localAddresses();

  Future<String?> localAddress() async => (await localAddresses()).firstOrNull;

  /// Where a phone host listens, the preferred address first.
  Future<List<String>> localAddresses() async {
    try {
      return await _discovery.localAddresses();
    } on PlatformException {
      // Surface the same actionable state if the network is unavailable.
      return const [];
    }
  }

  // Client

  /// The way to [pairing]'s host, for a [LanStore]. With [wifiOnly] the
  /// relay is left alone.
  LanConnection connect(LanPairing pairing, {bool wifiOnly = false}) {
    final name = _addressKey(pairing);
    final cache = _addresses.putIfAbsent(name, _AddressCache.new);
    Future<String?> credential() => _secrets.read(_credentialName(pairing));
    final routes = _routes(
      pairing.hostId,
      pairing.fingerprint,
      wifiOnly: wifiOnly,
      wifi: () => _knownAddresses(pairing, cache.recent),
      hints: () => _savedAddresses(_hintsKey(pairing)),
      onWifi: (address) => cache.recent = address,
      wifiOverRelay: (relay, session) async => LanClient.wifiEndpoint(
        relay: relay,
        fingerprint: pairing.fingerprint,
        credential: await credential() ?? (throw const LanAccessRevoked()),
        session: session,
      ),
    );
    return LanConnection(
      fingerprint: pairing.fingerprint,
      credential: credential,
      route: <T>(send) async {
        final answer = await routes.request<T>(send);
        _onAnswered?.call(pairing.hostId);
        return answer;
      },
      rememberWifi: (address) => _rememberAddress(name, cache, address),
      learnAddresses: (addresses) => _learnHints(pairing, cache, addresses),
    );
  }

  /// Tries a code of an already paired host, whose [endpoints] give Wi-Fi a
  /// fresh candidate. Returns the address that actually answered to the
  /// paired credential, which may come from discovery; null when it was the
  /// relay.
  Future<Uri?> verify(
    LanPairing pairing,
    List<Uri> endpoints,
    Future<void> Function(LanConnection connection) use,
  ) async {
    Uri? verifiedAddress;
    final routes = _routes(
      pairing.hostId,
      pairing.fingerprint,
      checkWifi: endpoints.isNotEmpty,
      wifi: () async => endpoints,
      onWifi: (address) => verifiedAddress = address,
    );
    try {
      await use(
        LanConnection(
          fingerprint: pairing.fingerprint,
          credential: () => _secrets.read(_credentialName(pairing)),
          route: routes.request,
        ),
      );
      return verifiedAddress;
    } finally {
      routes.close();
    }
  }

  /// Puts [pairing]'s endpoint first, after [verify] or pairing.
  Future<void> rememberAddress(LanPairing pairing) async {
    final address = pairing.endpoint;
    if (address == null) return;
    final name = _addressKey(pairing);
    final cache = _addresses[name] = _AddressCache()..recent = address;
    await _rememberAddress(name, cache, address);
  }

  static const _maxSavedAddresses = 4;

  static String _addressKey(LanPairing pairing) =>
      'sync.lan.address.${pairing.hostId}.${pairing.peerId}';

  static String _hintsKey(LanPairing pairing) =>
      'sync.lan.hints.${pairing.hostId}.${pairing.peerId}';

  Future<void> _learnHints(
    LanPairing pairing,
    _AddressCache cache,
    List<Uri> addresses,
  ) => _addressLock.synchronized(() async {
    // As in [_rememberAddress].
    if (!identical(_addresses[_addressKey(pairing)], cache)) return;
    final value = addresses.take(lanMaxHostAddresses).join('\n');
    final name = _hintsKey(pairing);
    try {
      if (value.isEmpty || await _secrets.read(name) == value) return;
      await _secrets.write(name, value);
    } on Exception {
      // The next sync tries again.
    }
  });

  Future<List<Uri>> _knownAddresses(LanPairing pairing, Uri? recent) async => [
    ?recent,
    ...await _savedAddresses(_addressKey(pairing)),
    ?pairing.endpoint,
  ];

  /// One address per line, the last one that worked first. Earlier versions
  /// saved a single address.
  Future<List<Uri>> _savedAddresses(String name) async {
    try {
      final value = await _secrets.read(name);
      return [
        for (final line in (value ?? '').split('\n'))
          if (Uri.tryParse(line) case final endpoint?
              when isLanEndpoint(endpoint))
            endpoint,
      ];
    } on Exception {
      // A cache failure must not prevent reconnection.
      return [];
    }
  }

  Future<void> _rememberAddress(
    String name,
    _AddressCache cache,
    Uri address,
  ) => _addressLock.synchronized(() async {
    // A Wi-Fi operation that started before QR repair or leave may finish later.
    if (!identical(_addresses[name], cache)) return;
    try {
      final saved = await _savedAddresses(name);
      if (saved.firstOrNull == address) return;
      // Someone moving between networks gets back to each one without
      // discovery, which some networks block.
      final addresses = {address, ...saved}.take(_maxSavedAddresses);
      await _secrets.write(name, addresses.join('\n'));
    } on Exception {
      // Keep the working address in memory if persistence is unavailable.
    }
  });

  LanRoutes _routes(
    String hostId,
    String fingerprint, {
    required Future<Iterable<Uri>> Function() wifi,
    Future<Iterable<Uri>> Function()? hints,
    bool race = true,
    void Function(Uri)? onWifi,
    Future<Uri?> Function(Uri, LanHttpSession)? wifiOverRelay,
    // A code without an address comes from a host that has only a relay.
    bool checkWifi = true,
    bool wifiOnly = false,
  }) {
    final relay = switch (_relay) {
      final relay? when relay.reaches(hostId) => relay,
      _ => null,
    };
    return LanRoutes(
      wifiProblem: checkWifi ? _clientProblem : null,
      wifi: wifi,
      hints: hints,
      rediscover: () => discoverEndpoint(hostId),
      probe: race
          ? (endpoint, canceled) =>
                probeLanHost(endpoint, fingerprint, canceled: canceled)
          : null,
      relay: wifiOnly || relay == null ? null : () => relay.connect(hostId),
      fingerprint: fingerprint,
      disconnectRelay: relay?.disconnect,
      onWifi: onWifi,
      wifiOverRelay: relay == null ? null : wifiOverRelay,
      onRelay: () => _onRelay?.call(hostId),
    );
  }

  /// Uses the invitation in [code]. Returns the address that worked and what
  /// the host gave. Save them as a [LanPairing] and with [rememberPeer], or
  /// give the pairing up with [discardPeer].
  Future<(Uri?, LanPairingResult)> pair(
    LanPairingCode code,
    String deviceName,
  ) async {
    final unrevoked = _unrevokedName(code.hostId, code.fingerprint);
    final replaces = await _unrevokedCredential(unrevoked);
    final routes = _routes(
      code.hostId,
      code.fingerprint,
      checkWifi: code.endpoint != null,
      // Whichever of the host's networks this device shares answers the
      // probe first and gets the invitation; the others don't hold it up.
      wifi: () => answeringFirst(
        code.endpoints,
        (endpoint, canceled) =>
            probeLanHost(endpoint, code.fingerprint, canceled: canceled),
      ),
      // The request retries the scanned address while iOS asks for local
      // network access. A probe would fail at once and skip that.
      race: false,
    );
    try {
      final paired = await routes.request(
        (endpoint, session) async => (
          session == null ? endpoint : code.endpoint,
          await LanClient.pair(
            code,
            endpoint: endpoint,
            deviceName: deviceName,
            replaces: replaces,
            session: session,
          ),
        ),
      );
      if (replaces != null) await _forgetUnrevoked(unrevoked);
      return paired;
    } finally {
      routes.close();
    }
  }

  Future<void> rememberPeer(LanPairing pairing, String credential) =>
      _secrets.write(_credentialName(pairing), credential);

  /// The host has already authorized the peer, even if saving its credential
  /// on this device was the step that failed.
  Future<void> discardPeer(LanPairing pairing, String credential) =>
      _leave(pairing, credential);

  /// Leaves the host: tells it so, or keeps what tells it so when pairing
  /// with it again, and forgets everything else.
  Future<void> leave(LanPairing pairing) => _leave(pairing, null);

  static String _credentialName(LanPairing pairing) =>
      'sync-lan-client/${pairing.hostId}/${pairing.peerId}';

  /// Where the credential of a peer its host may still list is kept after
  /// leaving. The fingerprint keeps a code that only borrows the host's ID
  /// from receiving it.
  static String _unrevokedName(String hostId, String fingerprint) =>
      'sync-lan-unrevoked/$hostId/$fingerprint';

  Future<String?> _unrevokedCredential(String name) async {
    try {
      return await _secrets.read(name);
    } on Exception {
      return null; // Pairing still works; the host keeps the old entry.
    }
  }

  Future<void> _keepUnrevoked(String name, String credential) async {
    try {
      await _secrets.write(name, credential);
    } on Exception {
      // The host can still revoke the peer by hand.
    }
  }

  Future<void> _forgetUnrevoked(String name) async {
    try {
      await _secrets.delete(name);
    } on Exception {
      // The host no longer accepts it and ignores it in a later pairing.
    }
  }

  Future<void> _leave(LanPairing pairing, String? uncommitted) async {
    final addressKey = _addressKey(pairing);
    final cached = _addresses.remove(addressKey)?.recent;
    final name = _credentialName(pairing);
    try {
      final credential = uncommitted ?? await _secrets.read(name);
      if (credential != null) {
        // Kept first, so it survives the app being closed while an absent
        // host is tried.
        final unrevoked = _unrevokedName(pairing.hostId, pairing.fingerprint);
        await _keepUnrevoked(unrevoked, credential);
        final routes = _routes(
          pairing.hostId,
          pairing.fingerprint,
          wifi: () => _knownAddresses(pairing, cached),
          hints: () => _savedAddresses(_hintsKey(pairing)),
        );
        try {
          await routes.request(
            (endpoint, session) => LanClient.revokeSelf(
              endpoint: endpoint,
              fingerprint: pairing.fingerprint,
              credential: credential,
              session: session,
            ),
          );
        } on LanAccessRevoked {
          // The host has already removed this peer.
        } finally {
          routes.close();
        }
        await _forgetUnrevoked(unrevoked);
      }
    } on Exception {
      // An offline client can still leave. The host can revoke its peer, or
      // pairing again replaces it.
    } finally {
      await _relay?.disconnect();
      await _secrets.delete(name);
      await _addressLock.synchronized(() async {
        try {
          await _secrets.delete(addressKey);
          await _secrets.delete(_hintsKey(pairing));
        } on Exception {
          // An unused per-peer cache cannot prevent leaving the host.
        }
      });
    }
  }

  /// Where Bonjour says the host is; null when it doesn't.
  Future<Uri?> discoverEndpoint(String hostId) async {
    try {
      final found = await _discovery.resolve(hostId);
      if (found != null) {
        return Uri(scheme: 'https', host: found.host, port: found.port);
      }
    } on PlatformException {
      // A scanned endpoint can still work on networks that block multicast.
      // Missing access is reported by [_clientProblem] if nothing answers.
    }
    return null;
  }

  // Host

  bool get canListen => _hostForeground;

  /// A phone app can't listen in the background: going there stops the host.
  Future<void> setHostForeground(bool foreground) async {
    _hostForeground = foreground;
    if (!foreground) await stopHosting();
  }

  /// The host being served, if any.
  LanHosting? get hosting => _hosting;

  /// Serves the host with [hostId], which [create] makes unless it is served
  /// already, and announces it. Call it again whenever the host is needed, and
  /// now and then while it is served: it follows a phone onto new networks,
  /// notes the addresses that paired devices are told of, and retries what
  /// failed.
  ///
  /// An ID that starts with [phoneLanHostPrefix] is a phone's.
  Future<({H host, int port})> serve<H extends LanHost>(
    String hostId,
    H Function() create,
  ) => _listenerLock.synchronized(() async {
    if (!_hostForeground) throw const LanHostUnavailable();
    final phone = isPhoneLanHost(hostId);
    final addresses = phone ? await localAddresses() : const <String>[];
    final problem = phone
        ? await _accessProblem() ??
              (addresses.isEmpty ? const LanNoWifi() : null)
        : null;
    if (!_hostForeground || problem != null) {
      if (phone) await _stopListening(hostId);
      throw _hostForeground ? problem! : const LanHostUnavailable();
    }
    if (_hosting case final active?) {
      if (hostId != active.hostId) throw StateError('Another host is served');
      if (phone) await _moveListeners(active, addresses);
      final port = await active.port;
      await _noteAddresses(active);
      await _advertise(active, port);
      await _relay?.hostServed(active);
      return (host: active.host as H, port: port);
    }
    final host = create();
    final active = _Hosting(hostId, host, _listen(host, addresses));
    _hosting = active;
    try {
      final port = await active.port;
      active.addresses = host.addresses;
      await _noteAddresses(active);
      await _advertise(active, port);
      await _relay?.hostServed(active);
      return (host: host, port: port);
    } on Object {
      if (identical(_hosting?.host, host)) _hosting = null;
      await host.close();
      rethrow;
    }
  });

  Future<void> _noteAddresses(_Hosting active) async {
    try {
      await active.host.noteAddresses(await localAddresses());
    } on Exception {
      // Discovery and the pairing code don't depend on it.
    }
  }

  /// Uses the host with [hostId], served or not: its list of devices needs
  /// no listener.
  Future<T> withHost<T, H extends LanHost>(
    String hostId,
    H Function() create,
    Future<T> Function(H host) use,
  ) => _listenerLock.synchronized(() {
    final active = _hosting;
    return use(
      active != null && active.hostId == hostId ? active.host as H : create(),
    );
  });

  Future<int> _listen(LanHost host, List<String> addresses) async {
    // A phone listens only on its local networks, each on the same port.
    if (addresses.isNotEmpty) {
      return host.listenOn([
        for (final address in addresses) InternetAddress(address),
      ], preferredPort: _preferredPort);
    }
    // Keep the endpoint useful on networks that block Bonjour. If another
    // process owns the port, Bonjour and the pairing QR carry the new port.
    try {
      return await host.start(port: _preferredPort);
    } on SocketException {
      return host.start();
    }
  }

  /// Follows a phone host onto the networks it has now, keeping the
  /// listeners (and the syncs on them) of networks that stayed. A change is
  /// announced again, so Bonjour reaches a hotspot that just started, and
  /// ends a code that no one has used: it lists the old addresses.
  Future<void> _moveListeners(_Hosting active, List<String> addresses) async {
    final int port;
    try {
      port = await active.port;
      if (_sameAddresses(active.addresses, addresses)) return;
      final moved = await _listen(active.host, addresses);
      active.port = Future.value(moved);
    } on Object {
      await _stopListening(active.hostId);
      rethrow;
    }
    final listening = active.host.addresses;
    if (_sameAddresses(active.addresses, listening) &&
        port == await active.port) {
      return; // An address that couldn't be had is tried again next time.
    }
    active.addresses = listening;
    await active.host.dropUnusedInvitation();
    if (active.advertisement != null) {
      active.advertisement = null;
      try {
        await _discovery.stop();
      } on PlatformException {
        // Announcing again replaces the old record.
      }
    }
  }

  /// The same networks, whichever comes first: a new order alone keeps the
  /// listeners and any code on screen, which still lists working addresses.
  static bool _sameAddresses(List<String> a, List<String> b) =>
      a.length == b.length && a.toSet().containsAll(b);

  Future<void> _advertise(_Hosting active, int port) async {
    if (!identical(_hosting, active)) return;
    final pending = active.advertisement ??= _discovery.advertise(
      active.hostId,
      port,
    );
    try {
      await pending;
    } on PlatformException {
      // Retry the next time the host is used. An initial permission prompt
      // or a network transition can outlast Bonjour's publication timeout.
      if (identical(active.advertisement, pending)) {
        active.advertisement = null;
      }
      // A QR can still connect by address when discovery is unavailable.
    }
  }

  /// Stops listening, without forgetting the host or its paired devices.
  /// With [hostId], only if that is the host being served. Returns the host
  /// that stopped.
  Future<LanHost?> stopHosting([String? hostId]) =>
      _listenerLock.synchronized(() => _stopListening(hostId));

  Future<LanHost?> _stopListening(String? hostId) async {
    final active = _hosting;
    if (active == null || (hostId != null && active.hostId != hostId)) {
      return null;
    }
    _hosting = null;
    try {
      await active.port;
    } on Object {
      // The listener may have failed during startup.
    }
    try {
      await active.host.close();
    } finally {
      await _relay?.hostStopped();
      try {
        await _discovery.stop();
      } on PlatformException {
        // The listener is closed even if the advertisement couldn't be removed.
      }
    }
    return active.host;
  }

  /// Stops hosting and the relay. Nothing saved is lost.
  Future<void> close() async {
    await stopHosting();
    await _relay?.disconnect();
  }
}

final class _AddressCache {
  Uri? recent;
}

final class _Hosting implements LanHosting {
  _Hosting(this.hostId, this.host, this.port);

  @override
  final String hostId;
  @override
  final LanHost host;

  /// Where a phone host listens, the preferred address first; empty on a
  /// desktop, which listens on every interface.
  List<String> addresses = const [];
  @override
  Future<int> port;
  Future<void>? advertisement;
}
