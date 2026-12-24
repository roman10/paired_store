import 'host.dart';

/// Another way to a host when Wi-Fi fails, such as Bluetooth, provided by the
/// app. It carries the same TLS connection as a stream of bytes, so it is
/// trusted with nothing: the client still checks the host's certificate.
///
/// On the client's side a relay listens on loopback and passes what it gets
/// to the host's device. There, it connects to the host's port on loopback.
abstract interface class LanRelay {
  /// Whether this relay could reach the host at all.
  bool reaches(String hostId);

  /// The loopback address that leads to the host. Throws a
  /// [LanRelayProblem], or `LanHostUnavailable` when the host isn't near.
  Future<Uri> connect(String hostId);

  /// Ends the client's side.
  Future<void> disconnect();

  /// [hosting] is listening. Called each time it is served, so a relay that
  /// is already up has nothing to do.
  Future<void> hostServed(LanHosting hosting);

  /// The host stopped listening.
  Future<void> hostStopped();
}

/// Why a relay can't be used, for the person to put right: Bluetooth is off,
/// or the app may not use it.
abstract interface class LanRelayProblem implements Exception {}

/// A host that this device is serving.
abstract interface class LanHosting {
  String get hostId;
  LanHost get host;

  /// The port it listens on, once it does.
  Future<int> get port;
}
