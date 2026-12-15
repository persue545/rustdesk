import 'package:flutter/material.dart';

class SessionSecurity extends StatefulWidget {
  const SessionSecurity({super.key, required this.read, required this.save});

  // Only expose whether a password exists. A null replacement preserves it.
  final Future<({bool lock, bool unlock, bool hasPassword})> Function() read;
  final Future<void> Function(bool lock, bool unlock, String? replacement) save;

  @override
  State<SessionSecurity> createState() => _SessionSecurityState();
}

class _SessionSecurityState extends State<SessionSecurity> {
  final password = TextEditingController();
  bool ready = false, busy = false, lock = false, unlock = false;
  bool hasPassword = false, editing = false;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final v = await widget.read();
      if (!mounted) return;
      setState(() {
        lock = v.lock;
        unlock = v.lock && v.unlock;
        hasPassword = v.hasPassword;
        ready = true;
        error = null;
      });
    } catch (_) {
      if (mounted) setState(() => error = '读取失败，请重新打开安全设置');
    }
  }

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy || !ready) return;
    final change = unlock && (editing || !hasPassword);
    if (change && password.text.isEmpty) {
      setState(() => error = '请输入这台电脑的 Windows 登录密码');
      return;
    }
    setState(() {busy = true; error = null;});
    try {
      await widget.save(lock, unlock, change ? password.text : null);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() {busy = false; error = '保存失败，请重试';});
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('安全'),
    content: SizedBox(width: 380, child: Column(mainAxisSize: MainAxisSize.min, children: [
      if (!ready && error == null) const LinearProgressIndicator(),
      if (ready) ...[
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('断开时锁屏'),
          value: lock, onChanged: busy ? null : (v) => setState(() {
            lock = v;
            if (!v) unlock = false;
          })),
        SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('连接时自动解锁'),
          subtitle: const Text('启用后也会开启断开锁屏'), value: unlock,
          onChanged: busy ? null : (v) => setState(() {
            unlock = v;
            if (v) lock = true;
          })),
        if (unlock && hasPassword && !editing)
          ListTile(contentPadding: EdgeInsets.zero, title: const Text('Windows 登录密码已设置'),
            trailing: TextButton(onPressed: busy ? null : () => setState(() => editing = true),
              child: const Text('更改'))),
        if (unlock && (!hasPassword || editing))
          TextField(controller: password, enabled: !busy, obscureText: true,
            autocorrect: false, enableSuggestions: false,
            decoration: const InputDecoration(labelText: 'Windows 登录密码')),
      ],
      if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
    ])),
    actions: [
      TextButton(onPressed: busy ? null : () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: ready && !busy ? submit : null, child: const Text('保存')),
    ],
  );
}
