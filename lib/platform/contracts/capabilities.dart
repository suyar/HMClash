enum PlatformCapabilities {
  desktop,
  android,
  harmony,
  other;

  bool get mobileVpn => this == android || this == harmony;
  bool get autoLaunch => this == desktop || this == android;
  bool get hideFromRecents => this == android;
  bool get allowBypass => this != harmony;
  bool get vpnSystemProxy => this != harmony;
  bool get systemNetworkSettings => this == harmony;
  bool get notificationPermission => this == harmony;
  bool get appCatalog => this == harmony;
  bool get wifiExclusions => this == harmony;

  bool get extensionBackground => this == harmony;
  int? get mtuLimit => this == harmony ? 1500 : null;

  int effectiveMtu(int mtu, int minimum) {
    final maximum = mtuLimit;
    if (maximum == null) return mtu;
    return mtu == 0 ? maximum : mtu.clamp(minimum, maximum);
  }
}
