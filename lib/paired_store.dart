/// Pair devices by QR code and share an encrypted connection to one file
/// store over local Wi-Fi.
///
/// Start with [LanStores]. A host gives it a [LanHost] around a [FileStore];
/// a client pairs with a [LanPairingCode] and then uses a [LanStore].
library;

export 'src/client.dart' show LanConnection, LanPairingResult, LanStore;
export 'src/device_name.dart';
export 'src/discovery.dart' show LanAccess, LanDiscovery;
export 'src/file_store.dart';
export 'src/host.dart' show LanHost, LanInvitationState, LanPeer;
export 'src/pairing_code.dart';
export 'src/protocol.dart'
    show
        LanAccessRevoked,
        LanBodyTooLarge,
        LanHostUnavailable,
        LanIdentityMismatch,
        LanNoWifi,
        LanPairingExpired,
        LanPermissionDenied,
        LanProtocolError,
        LanTransferStalled,
        LanWifiProblem,
        LanWrongCode;
export 'src/relay.dart';
export 'src/secret_store.dart';
export 'src/stores.dart';
export 'src/traffic.dart';
