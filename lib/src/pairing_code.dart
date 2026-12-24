import 'dart:io';

/// Starts the ID of a host that runs on a phone. Such a host listens only on
/// its Wi-Fi and its own hotspot, never on mobile data. Any other host
/// listens on every interface.
const phoneLanHostPrefix = 'phone-';

bool isPhoneLanHost(String hostId) => hostId.startsWith(phoneLanHostPrefix);

/// A one-time invitation to one host on the local network, shown as a QR
/// code. The certificate pin authenticates the first connection before the
/// invitation token is sent.
///
/// The app picks the URI scheme, so that one app's codes mean nothing to
/// another. Codes have one form in every app and version:
/// `<scheme>://pair/v1?endpoint=…&pin=…&host=…&token=…`, or `/v2` without an
/// endpoint for a host that is only reached through a relay.
///
/// A v1 code names one endpoint. A phone host that listens on several
/// networks (its Wi-Fi and its own hotspot) lists the others in `alt`, as
/// addresses on the same port. Trayzero before 1.0.13 accepts no parameter it
/// doesn't know, so `alt` is left out unless there is another address.
class LanPairingCode {
  LanPairingCode({
    required this.endpoint,
    required this.fingerprint,
    required this.hostId,
    required this.token,
    List<Uri> alternates = const [],
  }) : alternates = List.unmodifiable(alternates) {
    if ((endpoint != null && !isLanEndpoint(endpoint!)) ||
        alternates.length > maxAlternates ||
        alternates.any(
          (it) =>
              endpoint == null ||
              it.port != endpoint!.port ||
              it == endpoint ||
              !isLanEndpoint(it),
        ) ||
        !_fingerprint.hasMatch(fingerprint) ||
        !_hostId.hasMatch(hostId) ||
        !_token.hasMatch(token)) {
      throw const FormatException('Invalid pairing code');
    }
  }

  /// Reads what [encode] wrote; throws [FormatException] for anything else.
  factory LanPairingCode.parse(String text, {required String scheme}) {
    // A genuine invitation fits easily in this bound.
    if (text.length > 1024) {
      throw const FormatException('Pairing code is too long');
    }
    final uri = Uri.parse(text);
    final v1 = uri.path == '/v1';
    final fields = uri.queryParametersAll;
    if (uri.scheme != scheme ||
        uri.authority != 'pair' ||
        (!v1 && uri.path != '/v2') ||
        uri.hasFragment ||
        // Later versions may add what this one can do without.
        !(v1 ? _v1Fields : _v2Fields).every(fields.containsKey) ||
        fields.values.any((values) => values.length != 1)) {
      throw const FormatException('Not a pairing code of this app');
    }
    String field(String name) => fields[name]!.single;
    final endpoint = v1 ? Uri.parse(field('endpoint')) : null;
    return LanPairingCode(
      endpoint: endpoint,
      fingerprint: field('pin'),
      hostId: field('host'),
      token: field('token'),
      alternates: endpoint == null
          ? const []
          : _alternates(endpoint, fields['alt']?.single),
    );
  }

  static const _v2Fields = ['pin', 'host', 'token'];
  static const _v1Fields = ['endpoint', ..._v2Fields];

  /// More than a phone has networks to share, and few enough to keep the QR
  /// easy to scan.
  static const maxAlternates = 3;

  /// An address this version can't use is skipped: the pin still decides
  /// which host answers, and the code's other addresses may work.
  static List<Uri> _alternates(Uri endpoint, String? hosts) {
    if (hosts == null || !isLanEndpoint(endpoint)) return const [];
    final usable = <Uri>{};
    for (final host in hosts.split(',')) {
      final Uri candidate;
      try {
        candidate = endpoint.replace(host: host);
      } on FormatException {
        continue;
      }
      if (candidate != endpoint && isLanEndpoint(candidate)) {
        usable.add(candidate);
      }
    }
    return usable.take(maxAlternates).toList();
  }

  static final _fingerprint = RegExp(r'^[0-9a-f]{64}$');
  static final _hostId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$');
  static final _token = RegExp(r'^[A-Za-z0-9_-]{43}$');

  final Uri? endpoint;

  /// The host's other addresses, on [endpoint]'s port.
  final List<Uri> alternates;

  /// Where the host may answer, the address it prefers first.
  List<Uri> get endpoints => [?endpoint, ...alternates];
  final String fingerprint;
  final String hostId;
  final String token;

  String encode({required String scheme}) => Uri(
    scheme: scheme,
    host: 'pair',
    path: endpoint == null ? '/v2' : '/v1',
    queryParameters: {
      if (endpoint != null) 'endpoint': endpoint.toString(),
      if (alternates.isNotEmpty)
        'alt': [for (final address in alternates) address.host].join(','),
      'pin': fingerprint,
      'host': hostId,
      'token': token,
    },
  ).toString();
}

/// What a pairing code lists of the [endpoints] a host listens on, the
/// preferred one first, at most an endpoint and [LanPairingCode.maxAlternates]
/// others. Link-local addresses (`169.254.x.x`, such as the USB link of an
/// iPhone charging from a Mac) are left out: other devices practically never
/// reach a host there, and one in `alt` would make a code that Trayzero
/// before 1.0.13 can't read. The host still listens on them. One stays, as
/// the endpoint, only when the host has no other address.
List<Uri> pairingEndpoints(Iterable<Uri> endpoints) {
  final routable = [
    for (final endpoint in endpoints)
      if (!endpoint.host.startsWith('169.254.')) endpoint,
  ];
  return (routable.isEmpty ? endpoints.take(1) : routable)
      .take(1 + LanPairingCode.maxAlternates)
      .toList();
}

/// Clients connect only to literal private IPv4 addresses. Discovery can
/// supply a new address, but cannot change the pinned host identity.
bool isLanEndpoint(Uri uri) {
  if (uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.port < 1 ||
      uri.port > 65535 ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      uri.hasQuery ||
      uri.hasFragment) {
    return false;
  }
  final address = InternetAddress.tryParse(uri.host);
  if (address?.type != InternetAddressType.IPv4 ||
      address!.address != uri.host) {
    return false;
  }
  final [first, second, _, _] = address.rawAddress.toList();
  return first == 10 ||
      first == 172 && second >= 16 && second <= 31 ||
      first == 192 && second == 168 ||
      first == 169 && second == 254 ||
      uri.host == '127.0.0.1';
}
