# paired_store

Pair devices by QR code and share an encrypted connection to one file store over local Wi-Fi. No server.

**Not ready for others yet.** It comes from [Trayzero](https://github.com/roman10/trayzero), where it syncs phones and computers. The API may still change.

## What it does

- One device hosts a store. Others pair by scanning its QR code.
- Connections use TLS, and each device checks the host's certificate against the QR code.
- Every paired device has its own access, which the host can take away.
- Devices find each other again after their addresses change. The host tells them the last few addresses it had, so they also find it where a network blocks discovery, if it was on that network before.
- A phone can host too, on its Wi-Fi or its own hotspot.

It moves files and nothing else. The app decides when to sync, encrypts what is in the files, and merges changes. The host and anyone with access to it can read the files as the app wrote them.

Works on Android, iOS, macOS and Linux. Linux can only host. Windows can connect by address, without discovery.

## Use

The app provides a `SecretStore` (Keychain, Android Keystore) and, on the host, a `FileStore`.

```dart
final stores = LanStores(
  secrets: secrets,
  discovery: const LanDiscovery(
    serviceType: '_example-sync._tcp',
    namePrefix: 'Example-',
  ),
  preferredPort: 45871,
);

// Host: show the code as a QR.
final (:host, :port) = await stores.serve(
  hostId,
  () => LanHost(
    store: files,
    secrets: secrets,
    hostId: hostId,
    certificateName: 'Example',
    secret: () async => encryptionKey,
  ),
);
final address = await stores.localAddress();
final code = await host.invite(
  address == null ? null : Uri(scheme: 'https', host: address, port: port),
);
showQr(code.encode(scheme: 'example-lan'));

// Client: pair once, then use the store.
final scanned = LanPairingCode.parse(text, scheme: 'example-lan');
final (endpoint, paired) = await stores.pair(scanned, 'My phone');
final pairing = LanPairing(
  hostId: scanned.hostId,
  peerId: paired.peerId,
  fingerprint: scanned.fingerprint,
  endpoint: endpoint,
);
await stores.rememberPeer(pairing, paired.credential);
final remote = LanStore(stores.connect(pairing));
```

A paired device can read, replace and delete every file in the store. To limit that, give `LanHost` an `allows` rule. It gets the ID of the device that asks, what it wants to do, and the path.

Choose the scheme, service type, name prefix, host IDs and port once. Released apps and saved pairings depend on them.

For another way to the host when Wi-Fi fails, such as Bluetooth, pass a `LanRelay`.

### App settings

- **iOS and macOS:** list the service type under `NSBonjourServices` in Info.plist, and explain the access in `NSLocalNetworkUsageDescription`. A sandboxed Mac app needs the network client and server entitlements.
- **Android:** `INTERNET`, `ACCESS_NETWORK_STATE`, `CHANGE_WIFI_MULTICAST_STATE` and, on versions that have it, `ACCESS_LOCAL_NETWORK`. Android 17 asks the person only when the app calls `stores.localNetworkAccess(request: true)`. Call it before pairing or hosting, or both are refused.
- **Linux:** devices find the host through Avahi. Without it, they only connect to the addresses they know. A firewall has to let `preferredPort` through.

## Licence

[Apache 2.0](LICENSE)
