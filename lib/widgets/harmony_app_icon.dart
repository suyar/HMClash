import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:fl_clash/ui/ui.dart';
import 'package:fl_clash/widgets/record.dart';
import 'package:flutter/widgets.dart';

class HarmonyAppIcon extends StatelessWidget {
  const HarmonyAppIcon({
    super.key,
    required this.bundle,
    required this.size,
    this.label,
  });

  final String bundle;
  final double size;
  final String? label;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: harmonyCatalog,
      builder: (context, apps, _) {
        final entry = apps[bundle];
        final icon = entry?.icon;
        final own = bundle == HarmonyHost.bundle && system.isHarmony;
        if (own || icon != null) {
          return SizedBox.square(
            dimension: size,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: AppShape.all(AppCorner.fit(size)),
                image: DecorationImage(
                  image: icon == null
                      ? const AssetImage('assets/images/hm_background.png')
                      : MemoryImage(icon),
                  fit: BoxFit.cover,
                ),
              ),
              child: own ? Image.asset('assets/images/icon.png') : null,
            ),
          );
        }
        final text = entry?.label ?? label ?? bundle.split('.').last;
        return InsetWell(
          size: size,
          label: text.isEmpty ? '' : text.characters.first.toUpperCase(),
          style: AppTextStyle.body.of(context, emphasized: true),
        );
      },
    );
  }
}
