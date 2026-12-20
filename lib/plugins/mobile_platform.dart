import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/plugins/harmony_service.dart';
import 'package:fl_clash/plugins/mobile_service.dart';
import 'package:fl_clash/plugins/service.dart';

MobileService get mobileService =>
    system.isHarmony ? harmonyService : Service();
