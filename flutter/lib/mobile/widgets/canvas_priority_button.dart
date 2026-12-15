import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The existing gesture tile is also the toggle, so its hit area follows the
/// tile when the help panel wraps on narrow screens.
class CanvasPriorityButton extends StatefulWidget {
  const CanvasPriorityButton(
      {super.key, required this.child, required this.preference});

  final Widget child;
  final Future<bool?> Function(bool?) preference;

  @override
  State<CanvasPriorityButton> createState() => _CanvasPriorityButtonState();
}

class _CanvasPriorityButtonState extends State<CanvasPriorityButton> {
  bool? _selected;
  bool _pending = true;

  @override
  void initState() {
    super.initState();
    _update(null);
  }

  Future<void> _update(bool? value) async {
    if (value != null) setState(() => _pending = true);
    bool? selected = _selected;
    try {
      selected = await widget.preference(value);
    } on PlatformException catch (e) {
      debugPrint('Canvas priority: ${e.code}');
    } on MissingPluginException {
      // An Android host without the input helper displays a plain gesture tile.
    }
    if (mounted) {
      setState(() {
        _selected = selected;
        _pending = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_selected == null) return widget.child;
    final color = Theme.of(context).colorScheme.primary;
    final radius = BorderRadius.circular(8);
    return Semantics(
      button: true,
      toggled: _selected,
      child: Material(
        color: _selected! ? color.withOpacity(0.14) : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: _pending ? null : () => _update(!_selected!),
          child: widget.child,
        ),
      ),
    );
  }
}
