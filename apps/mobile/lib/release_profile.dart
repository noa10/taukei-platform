// Public routing information only. Never grants staff or device authority.
class ReleaseProfile {
  final String installation;
  final Uri origin;
  const ReleaseProfile._(this.installation, this.origin);

  static ReleaseProfile? parse(String site, String host, String transport) {
    if (transport != 'mtls' ||
        !RegExp(r'^[a-z][a-z0-9-]{2,31}$').hasMatch(site) ||
        site.contains('synthetic') ||
        host.length > 253 ||
        !RegExp(r'^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$')
            .hasMatch(host)) {
      return null;
    }
    return ReleaseProfile._(site, Uri.https(host, ''));
  }
}
