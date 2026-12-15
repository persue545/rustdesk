import 'package:flutter/material.dart';

class SessionMoreButton extends StatelessWidget {
  const SessionMoreButton({super.key, required this.items, required this.onOpened});

  final PopupMenuItemBuilder<VoidCallback> items;
  final VoidCallback onOpened;

  @override
  Widget build(BuildContext context) => PopupMenuButton<VoidCallback>(
        icon: const Icon(Icons.more_vert, color: Colors.white),
        itemBuilder: items,
        onOpened: onOpened,
        onSelected: (action) => action(),
      );
}
