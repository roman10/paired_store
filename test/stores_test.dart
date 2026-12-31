import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paired_store/paired_store.dart';

const _scheme = 'example-lan';

/// Two devices on this machine, over real TLS on loopback.
void main() {
  late _Network network;
  late _Device mac;
  late _Device phone;
  late _Memory files;
  late LanPairingCode code;

  setUp(() async {
    network = _Network();
    mac = _Device(network);
    phone = _Device(network);
    files = _Memory()..files['a.txt'] = Uint8List.fromList([1, 2]);
    code = await mac.invite('mac', files);
  });

  tearDown(() async {
    await phone.stores.close();
    await mac.stores.close();
  });

  test('pairs by code and shares the store', () async {
    final text = code.encode(scheme: _scheme);
    expect(text, startsWith('$_scheme://pair/v1?'));
    final (address, paired) = await phone.stores.pair(
      LanPairingCode.parse(text, scheme: _scheme),
      ' My phone ',
    );
    expect(address, code.endpoint);
    expect(paired.secret, 'what the app shares');
    expect(paired.hostName, 'My Mac');
    final host = mac.stores.hosting!.host;
    expect((await host.peers()).single.name, 'My phone');

    final pairing = _pairing(code, paired);
    await phone.stores.rememberPeer(pairing, paired.credential);
    final traffic = _Traffic();
    final store = LanStore(phone.stores.connect(pairing), traffic: traffic);
    addTearDown(store.close);
    expect(await store.read('a.txt'), [1, 2]);
    await store.write('folder/b.txt', Uint8List.fromList([3]));
    expect(await store.list('folder'), ['b.txt']);
    expect(files.files['folder/b.txt'], [3]);
    await store.delete('a.txt');
    expect(await store.read('a.txt'), isNull);
    await store.reportCompletion('Renamed');
    expect((await host.peers()).single.name, 'Renamed');
    expect(traffic.moves, ['in a.txt', 'out folder/b.txt']);
    expect(mac.traffic.moves, ['out a.txt', 'in folder/b.txt']);
    expect(phone.answered.toSet(), {'mac'});
  });

  test("another app's code means nothing", () {
    final text = code.encode(scheme: 'other-lan');
    expect(
      () => LanPairingCode.parse(text, scheme: _scheme),
      throwsFormatException,
    );
  });

  test('no path leads out of the store, and the app can narrow them', () async {
    final store = await phone.join(code);
    for (final path in ['../a', '/a', '.hidden', 'a//b', '']) {
      await expectLater(store.read(path), throwsArgumentError, reason: path);
    }
    await expectLater(store.write('private/x', Uint8List(1)), throwsException);
    expect(files.files.keys, ['a.txt']);
  });

  test('the app can tell which device is asking', () async {
    final asked = <(String, FileOperation)>[];
    final owners = <String, String>{};
    mac.rule = (peerId, operation, path) {
      asked.add((peerId, operation));
      return operation != FileOperation.delete || owners[path] == peerId;
    };
    final first = await phone.join(code);
    final firstId = phone.pairing!.peerId;
    final second = await phone.join(await mac.invite('mac', files));
    final secondId = phone.pairing!.peerId;
    expect(secondId, isNot(firstId));
    owners['a.txt'] = firstId;

    await expectLater(second.delete('a.txt'), throwsA(isA<LanProtocolError>()));
    expect(files.files, contains('a.txt'));
    await first.delete('a.txt');
    expect(files.files, isEmpty);
    await second.write('b.txt', Uint8List(1));
    await second.read('b.txt');
    await first.list('');
    expect(asked, [
      (secondId, FileOperation.delete),
      (firstId, FileOperation.delete),
      (secondId, FileOperation.write),
      (secondId, FileOperation.read),
      (firstId, FileOperation.list),
    ]);
  });

  test('keeps its secrets under names that never change', () async {
    await phone.join(code);
    expect(
      mac.secrets.values.keys,
      unorderedEquals([
        'sync.lan.identity.mac',
        'sync.lan.peers.mac',
        'sync.lan.recent.mac',
      ]),
    );
    final peer = phone.pairing!.peerId;
    expect(phone.secrets.values.keys, contains('sync-lan-client/mac/$peer'));
    final store = LanStore(phone.stores.connect(phone.pairing!));
    addTearDown(store.close);
    await store.read('a.txt');
    await store.reportCompletion('Phone');
    expect(
      phone.secrets.values['sync.lan.address.mac.$peer'],
      code.endpoint.toString(),
    );
    expect(
      phone.secrets.values['sync.lan.hints.mac.$peer'],
      code.endpoint.toString(),
    );
  });

  test('finds a host that moved, with the same identity', () async {
    await phone.join(code);
    await mac.stores.stopHosting();
    expect(network.advertised, isEmpty);
    // It gets any free port, so a different one.
    final again = await mac.invite('mac', files);
    expect(again.endpoint, isNot(code.endpoint));
    expect(again.fingerprint, code.fingerprint);
    final store = LanStore(phone.stores.connect(phone.pairing!));
    addTearDown(store.close);
    expect(await store.read('a.txt'), [1, 2]);
  });

  group('where discovery is blocked', () {
    late LanStore store;
    late int port;

    setUp(() async {
      store = await phone.join(code);
      port = code.endpoint!.port;
      network.blocksDiscovery = true;
    });

    /// A pairing whose own address is of no use.
    LanPairing neverHere() => LanPairing(
      hostId: phone.pairing!.hostId,
      peerId: phone.pairing!.peerId,
      fingerprint: phone.pairing!.fingerprint,
      endpoint: Uri.parse('https://127.0.0.1:1'),
    );

    void forgetWhatWorked() => phone.secrets.values.remove(
      'sync.lan.address.mac.${phone.pairing!.peerId}',
    );

    test('a host is found where it was before', () async {
      // The Mac moves on from the library, where it is 127.0.0.1, and tells
      // the phone about both at home.
      network.macAddresses = ['10.0.0.1'];
      await mac.invite('mac', files);
      await store.reportCompletion('Phone');
      expect(
        phone.secrets.values['sync.lan.hints.mac.${phone.pairing!.peerId}'],
        'https://10.0.0.1:$port\nhttps://127.0.0.1:$port',
      );
      forgetWhatWorked();
      final again = _Device(network, secrets: phone.secrets);
      addTearDown(again.stores.close);
      final there = LanStore(again.stores.connect(neverHere(), wifiOnly: true));
      addTearDown(there.close);
      expect(await there.read('a.txt'), [1, 2]);
    });

    test('someone else at an old address is not an alarm', () async {
      final other = _Device(network);
      addTearDown(other.stores.close);
      final theirs = await other.invite('other', _Memory());
      forgetWhatWorked();
      phone.secrets.values['sync.lan.hints.mac.${phone.pairing!.peerId}'] =
          '${theirs.endpoint}';
      final again = _Device(network, secrets: phone.secrets, relays: false);
      addTearDown(again.stores.close);
      final there = LanStore(again.stores.connect(neverHere()));
      addTearDown(there.close);
      await expectLater(
        there.read('a.txt'),
        throwsA(isA<LanHostUnavailable>()),
      );
      // At the address of the pairing it is.
      final paired = LanStore(
        again.stores.connect(
          LanPairing(
            hostId: 'mac',
            peerId: phone.pairing!.peerId,
            fingerprint: phone.pairing!.fingerprint,
            endpoint: theirs.endpoint,
          ),
        ),
      );
      addTearDown(paired.close);
      await expectLater(
        paired.read('a.txt'),
        throwsA(isA<LanIdentityMismatch>()),
      );
    });

    test('only the last few are kept, also after a restart', () async {
      for (var i = 1; i <= 9; i++) {
        network.macAddresses = ['10.0.0.$i', '169.254.1.$i', '8.8.8.$i'];
        await mac.invite('mac', files);
      }
      network.macAddresses = ['10.0.0.5'];
      await mac.invite('mac', files);
      await mac.stores.stopHosting();
      network.macAddresses = [];
      await mac.invite('mac', files);
      expect(mac.secrets.values['sync.lan.recent.mac']!.split('\n'), [
        for (final i in [5, 9, 8, 7, 6, 4]) '10.0.0.$i',
      ]);
      await mac.stores.hosting!.host.forget();
      expect(mac.secrets.values, isEmpty);
    });
  });

  test('another device at the address gets nothing', () async {
    await phone.join(code);
    await mac.stores.stopHosting();
    final other = _Device(network);
    addTearDown(other.stores.close);
    await other.invite('other', _Memory());
    network.advertised['mac'] = network.advertised['other']!;
    final store = LanStore(phone.stores.connect(phone.pairing!));
    addTearDown(store.close);
    await expectLater(
      store.read('a.txt'),
      throwsA(anyOf(isA<LanIdentityMismatch>(), isA<LanHostUnavailable>())),
    );
  });

  test('a removed device has no way back in', () async {
    final store = await phone.join(code);
    await mac.stores.hosting!.host.revoke(phone.pairing!.peerId);
    await expectLater(store.read('a.txt'), throwsA(isA<LanAccessRevoked>()));
  });

  test('leaving tells the host and forgets it', () async {
    await phone.join(code);
    await phone.stores.leave(phone.pairing!);
    expect(await mac.stores.hosting!.host.peers(), isEmpty);
    expect(phone.secrets.values, isEmpty);
  });

  test('leaving an absent host is finished by pairing again', () async {
    await phone.join(code);
    await mac.stores.stopHosting();
    await phone.stores.leave(phone.pairing!);
    expect(phone.secrets.values.keys, [
      'sync-lan-unrevoked/mac/${code.fingerprint}',
    ]);
    final next = await mac.invite('mac', files);
    expect(await mac.stores.hosting!.host.peers(), hasLength(1));
    await phone.join(next);
    expect(await mac.stores.hosting!.host.peers(), hasLength(1));
    expect(
      phone.secrets.values.keys,
      isNot(contains(startsWith('sync-lan-unrevoked/'))),
    );
  });

  group('without Wi-Fi', () {
    setUp(() async {
      await phone.join(code);
      network.phoneHasWifi = false;
      phone.relay.to = code.endpoint;
    });

    test('uses the relay', () async {
      final store = LanStore(phone.stores.connect(phone.pairing!));
      addTearDown(store.close);
      expect(await store.read('a.txt'), [1, 2]);
      expect(phone.relayed, ['mac']);
      expect(mac.relay.served, contains('mac'));
    });

    test('says so when the relay fails too, or is not wanted', () async {
      final store = LanStore(
        phone.stores.connect(phone.pairing!, wifiOnly: true),
      );
      addTearDown(store.close);
      await expectLater(store.read('a.txt'), throwsA(isA<LanNoWifi>()));
      phone.relay.to = null;
      final other = LanStore(phone.stores.connect(phone.pairing!));
      addTearDown(other.close);
      await expectLater(other.read('a.txt'), throwsA(isA<LanNoWifi>()));
      expect(phone.relayed, isEmpty);
    });
  });

  test('a phone stops hosting in the background', () async {
    await mac.stores.setHostForeground(false);
    expect(mac.stores.hosting, isNull);
    expect(mac.relay.served, isEmpty);
    await expectLater(
      mac.invite('mac', files),
      throwsA(isA<LanHostUnavailable>()),
    );
  });

  test('announces the names the app chose', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('paired_store');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add('${call.method} ${call.arguments}');
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const discovery = LanDiscovery(
      serviceType: '_example-sync._tcp',
      namePrefix: 'Example-',
    );
    await discovery.advertise('mac', 1234);
    expect(calls, [
      'advertise {type: _example-sync._tcp, name: Example-mac, port: 1234}',
    ]);
  });
}

LanPairing _pairing(LanPairingCode code, LanPairingResult paired) => LanPairing(
  hostId: code.hostId,
  peerId: paired.peerId,
  fingerprint: code.fingerprint,
  endpoint: code.endpoint,
);

final class _Network {
  final advertised = <String, int>{};
  bool phoneHasWifi = true;
  bool blocksDiscovery = false;
  List<String> macAddresses = ['127.0.0.1'];
}

final class _Device {
  _Device(this.network, {_Secrets? secrets, this.relays = true})
    : secrets = secrets ?? _Secrets();

  final _Network network;
  final _Secrets secrets;
  final bool relays;
  final relay = _Relay();
  final traffic = _Traffic();
  final answered = <String>[];
  final relayed = <String>[];
  LanPairing? pairing;

  LanPathRule rule = (_, _, path) => !path.startsWith('private');

  late final stores = LanStores(
    secrets: secrets,
    discovery: _Discovery(network),
    preferredPort: 0,
    relay: relays ? relay : null,
    onRelay: relayed.add,
    onAnswered: answered.add,
  );

  Future<LanPairingCode> invite(String id, FileStore files) async {
    final (:host, :port) = await stores.serve(
      id,
      () => LanHost(
        store: files,
        secrets: secrets,
        hostId: id,
        certificateName: 'Example',
        secret: () async => 'what the app shares',
        allows: (peerId, operation, path) => rule(peerId, operation, path),
        newTraffic: () => traffic,
        hostName: () async => 'My Mac',
      ),
    );
    return host.invite(Uri(scheme: 'https', host: '127.0.0.1', port: port));
  }

  Future<LanStore> join(LanPairingCode code) async {
    final (_, paired) = await stores.pair(code, 'Phone');
    final joined = pairing = _pairing(code, paired);
    await stores.rememberPeer(joined, paired.credential);
    final store = LanStore(stores.connect(joined));
    addTearDown(store.close);
    return store;
  }
}

final class _Discovery extends LanDiscovery {
  _Discovery(this.network)
    : super(serviceType: '_example-sync._tcp', namePrefix: 'Example-');

  final _Network network;
  String? _mine;

  @override
  Future<void> advertise(String hostId, int port) async {
    _mine = hostId;
    network.advertised[hostId] = port;
  }

  @override
  Future<void> stop() async => network.advertised.remove(_mine);

  @override
  Future<({String host, int port})?> resolve(String hostId) async =>
      network.blocksDiscovery
      ? null
      : switch (network.advertised[hostId]) {
          final port? => (host: '127.0.0.1', port: port),
          _ => null,
        };

  @override
  Future<LanAccess> access({bool request = false}) async => LanAccess.granted;

  @override
  Future<bool?> hasLocalNetwork() async => network.phoneHasWifi;

  @override
  Future<List<String>> localAddresses() async => network.macAddresses;
}

final class _Relay implements LanRelay {
  Uri? to;
  final served = <String>[];

  @override
  bool reaches(String hostId) => true;

  @override
  Future<Uri> connect(String hostId) async =>
      to ?? (throw const LanHostUnavailable());

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> hostServed(LanHosting hosting) async =>
      served.add(hosting.hostId);

  @override
  Future<void> hostStopped() async => served.clear();
}

final class _Traffic implements LanTraffic {
  final moves = <String>[];
  bool relayed = false;

  @override
  void heard({required bool relayed}) => this.relayed |= relayed;

  @override
  void moved(String path, {required bool incoming, required bool relayed}) =>
      moves.add('${incoming ? 'in' : 'out'} $path');
}

final class _Secrets implements SecretStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String name) async => values[name];

  @override
  Future<void> write(String name, String value) async => values[name] = value;

  @override
  Future<void> delete(String name) async => values.remove(name);
}

final class _Memory implements FileStore {
  final files = <String, Uint8List>{};

  @override
  Future<List<String>> list(String folder) async {
    final prefix = folder.isEmpty ? '' : '$folder/';
    return {
      for (final path in files.keys)
        if (path.startsWith(prefix))
          path.substring(prefix.length).split('/')[0],
    }.toList();
  }

  @override
  Future<Uint8List?> read(String path) async => files[path];

  @override
  Future<void> write(String path, Uint8List bytes) async =>
      files[path] = Uint8List.fromList(bytes);

  @override
  Future<void> delete(String path) async => files.remove(path);
}
