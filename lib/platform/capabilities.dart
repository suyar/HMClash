import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/platform/contracts/capabilities.dart';

final platformCapabilities = system.isHarmony
    ? PlatformCapabilities.harmony
    : system.isAndroid
    ? PlatformCapabilities.android
    : system.isDesktop
    ? PlatformCapabilities.desktop
    : PlatformCapabilities.other;
