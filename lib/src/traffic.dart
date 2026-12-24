/// Follows what one device moves, so the app can show progress. Both sides
/// can have one: a client for itself, a host for the device that just paired.
///
/// `relayed` is whether it went through a relay instead of Wi-Fi.
abstract interface class LanTraffic {
  /// The other device was heard from.
  void heard({required bool relayed});

  /// The file at [path] moved whole: into this device when [incoming], else
  /// out of it.
  void moved(String path, {required bool incoming, required bool relayed});
}
