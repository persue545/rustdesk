import 'privacy_wallpaper.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

const virtualPrivacy = 'privacy_mode_impl_virtual_display';
class WallpaperGalleryActions extends StatelessWidget {
  const WallpaperGalleryActions({super.key, required this.wall, required this.onDone, this.nativeState, this.releaseNative});
  final PrivacyWallpaper wall;
  final VoidCallback onDone;
  final RxString? nativeState;
  final VoidCallback? releaseNative;

  @override
  Widget build(BuildContext context) => Wrap(alignment: WrapAlignment.end, spacing: 16,
    children: [
      Obx(() {
        final active = wall.selected.value != 'off';
        final waiting = wall.busy.value;
        final native = nativeState?.isNotEmpty ?? false;
        return TextButton.icon(icon: const Icon(Icons.visibility_outlined),
          label: const Text('恢复本地显示'),
          onPressed: (active || native || wall.indicator.value == PrivacyIndicator.unknown) && !waiting ? () {
            if (native) releaseNative?.call();
            if (!wall.busy.value && (active || wall.indicator.value == PrivacyIndicator.unknown)) wall.choose('off');
          } : null);
      }),
      TextButton(onPressed: onDone, child: const Text('完成')),
    ]);
}

class PrivacyToolbarButton extends StatelessWidget {
  const PrivacyToolbarButton({super.key, required this.onBlack, required this.onGallery,
    required this.status});
  final VoidCallback? onBlack;
  final VoidCallback onGallery;
  final PrivacyIndicator status;

  @override
  Widget build(BuildContext context) {
    final protected = status == PrivacyIndicator.protected || status == PrivacyIndicator.restoring;
    final unknown = status == PrivacyIndicator.unknown;
    final pending = status == PrivacyIndicator.pending || status == PrivacyIndicator.restoring;
    final label = const {
      PrivacyIndicator.idle: '隐私保护',
      PrivacyIndicator.pending: '确认中',
      PrivacyIndicator.protected: '已保护',
      PrivacyIndicator.restoring: '恢复中',
      PrivacyIndicator.unknown: '未确认',
    }[status]!;
    final ink = protected ? const Color(0xff063d2c) : unknown ? const Color(0xff512e00) : Colors.white;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Tooltip(message: '立即遮黑', child: TextButton(
        style: TextButton.styleFrom(minimumSize: const Size(48, 48), foregroundColor: ink, backgroundColor: protected ? const Color(0xff9cf5c9)
            : unknown ? const Color(0xffffcf82) : Colors.transparent),
        onPressed: onBlack, onLongPress: onGallery,
        child: pending ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : Icon(protected ? Icons.visibility_off : Icons.visibility_off_outlined),
      )),
      TextButton.icon(onPressed: onGallery,
        style: TextButton.styleFrom(foregroundColor: Colors.white),
        icon: const Icon(Icons.arrow_drop_down),
        label: Text(status == PrivacyIndicator.idle ? '选壁纸' : '选壁纸 · $label')),
    ]);
  }
}

class WallpaperGallery extends StatelessWidget {
  const WallpaperGallery({super.key, required this.selectedStyle, required this.pendingStyle,
    required this.onSelect});
  final String? selectedStyle, pendingStyle;
  final ValueChanged<String>? onSelect;
  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final columns = width < 320 ? 1 : width < 550 ? 2 : 3;
    final entries = wallNames.entries.toList(growable: false);
    return Table(defaultColumnWidth: const FlexColumnWidth(), children: [
      for (int start = 0; start < entries.length; start += columns)
        TableRow(children: [
          for (int i = start; i < start + columns; i++)
            if (i >= entries.length) const SizedBox.shrink() else
              Padding(padding: const EdgeInsets.all(4), child: _WallpaperTile(
                style: entries[i].key, name: entries[i].value,
                selected: selectedStyle == entries[i].key,
                loading: pendingStyle == entries[i].key,
                onTap: onSelect == null ? null : () => onSelect!(entries[i].key),
              )),
        ]),
    ]);
  }
}

class _WallpaperTile extends StatelessWidget {
  const _WallpaperTile({required this.style, required this.name, required this.selected,
    required this.loading, required this.onTap});
  final String style, name;
  final bool selected, loading;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    return Semantics(button: true, selected: selected, enabled: onTap != null,
      label: name, value: loading ? '正在应用' : null, onTap: onTap,
      child: ExcludeSemantics(child: Material(color: Colors.black,
        borderRadius: radius, clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: AspectRatio(aspectRatio: 16 / 9,
          child: Stack(fit: StackFit.expand, children: [
            if (style != 'black')
              Image(
                image: ExactAssetImage('assets/privacy/$style.webp'),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const ColoredBox(
                  color: Color(0xff263442),
                  child: Center(child: Icon(Icons.wallpaper, color: Colors.white54)),
                ),
              ),
            const DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(
              begin: Alignment.center, end: Alignment.bottomCenter,
              colors: [Colors.transparent, Colors.black87]))),
            Positioned(left: 10, bottom: 8, right: 8, child: Text(name, maxLines: 1,
              overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600))),
            if (selected || loading) Positioned(top: 5, right: 5,
              child: CircleAvatar(radius: 12, backgroundColor: loading ? Colors.black87 : const Color(0xff9cf5c9),
                child: loading ? const SizedBox.square(dimension: 14,
                  child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                  : const Icon(Icons.check, color: Color(0xff063d2c), size: 17))),
            if (selected) IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(borderRadius: radius,
              border: Border.all(color: const Color(0xff9cf5c9), width: 2)))),
          ]))),
      )));
  }
}
