import 'dart:async';
import 'display_datagrams.dart';
import 'dart:math';
import 'package:get/get.dart';
import '../../models/platform_model.dart';

const wallNames = {
  'black': '纯黑',
  'train': '末班站台',
  'tide': '潮声将晚',
  'lantern': '对岸一盏灯',
  'cloud': '风从云下过',
  'night': '夜山',
  'jade': '墨绿潮汐',
  'amber': '琥珀沙丘',
  'cogito': '我思，故我在'
};

enum PrivacyIndicator { idle, pending, protected, restoring, unknown }

class PrivacyWallpaper {
  PrivacyWallpaper(this.host, this.allowed, {bool Function()? canSwitch})
      : canSwitch = canSwitch ?? allowed;
  final bool Function() canSwitch;
  final String? host;
  final bool Function() allowed;
  final indicator = PrivacyIndicator.idle.obs;
  final selected = 'off'.obs;
  final message = ''.obs;
  final busy = false.obs;
  static String _newToken() {
    final random = Random.secure();
    return List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }

  final String _token = _newToken();
  Worker? _nativeWatcher;
  Timer? _nativeTimeout;
  String? _afterGuard;
  void Function()? _releaseNative;
  String? get confirmedStyle =>
      indicator.value == PrivacyIndicator.protected && selected.value != 'off'
          ? selected.value
          : null;
  String get requested => _afterGuard ?? _want;

  void switchFromNative(
      String style, RxString native, void Function() turnOff) {
    if (_disposed ||
        busy.value ||
        !canSwitch() ||
        native.isEmpty ||
        !wallNames.containsKey(style)) return;
    _clearNativeWait();
    _afterGuard = style;
    _releaseNative = () {
      turnOff();
      if (native.isEmpty && _afterGuard != null) choose(style);
    };
    _nativeWatcher = ever<String>(native, (value) {
      if (value.isEmpty &&
          _releaseNative == null &&
          _afterGuard != null &&
          allowed()) choose(style);
    });
    choose('guard');
  }

  void _clearNativeWait() {
    _afterGuard = null;
    _releaseNative = null;
    _nativeWatcher?.dispose();
    _nativeWatcher = null;
    _nativeTimeout?.cancel();
    _nativeTimeout = null;
  }

  String _want = 'off';
  bool _fallback = false;
  int _revision = 0;
  DisplayDatagrams? _channel;
  Timer? _timer;
  final _age = Stopwatch();
  bool _disposed = false;

  String get _preference => 'remote-privacy-wallpaper-$host';

  void restorePreference() {
    if (host == null || _disposed || engaged || !allowed()) return;
    final saved = bind.mainGetLocalOption(key: _preference);
    final style = saved == 'chrome' ? 'train' : saved;
    if (wallNames.containsKey(style)) choose(style);
  }

  bool get engaged => busy.value || selected.value != 'off';
  Future<void> choose(String style) async {
    final guard = style == 'guard' && _afterGuard != null && canSwitch();
    if (_disposed ||
        host == null ||
        (!guard &&
            style != 'off' &&
            (!allowed() || !wallNames.containsKey(style)))) return;
    if (!guard) _clearNativeWait();
    if (style == 'off') bind.mainSetLocalOption(key: _preference, value: '');
    _fallback = false;
    _revision++;
    indicator.value =
        style == 'off' && indicator.value == PrivacyIndicator.protected
            ? PrivacyIndicator.restoring
            : PrivacyIndicator.pending;
    _want = style;
    busy.value = true;
    message.value = style == 'off' ? '正在恢复本地桌面…' : '正在等待电脑确认各屏幕…';
    _age
      ..reset()
      ..start();
    _channel ??= DisplayDatagrams(host!, _reply, onUnavailable: () {
      indicator.value = PrivacyIndicator.unknown;
      message.value = '显示助手连接中断，正在重试';
    });
    _send();
    _timer ??= Timer.periodic(const Duration(seconds: 2), (_) => _tick());
  }

  void _reply(String messageText) {
    final words = messageText.split(' ');
    if (words.length != 2 || words[1] != _token) return;
    final parts = words[0].split(':');
    if (parts.length < 2 || int.tryParse(parts[1]) != _revision) return;
    if (parts[0] == 'shown' && parts.length == 3 && _want != 'off') {
      final count = int.tryParse(parts[2]);
      if (count == null || count < 1) return;
      _age.reset();
      indicator.value = PrivacyIndicator.protected;
      if (_want == 'guard') {
        final release = _releaseNative;
        if (release != null && canSwitch()) {
          _releaseNative = null;
          _nativeTimeout = Timer(const Duration(seconds: 12), () {
            message.value = indicator.value == PrivacyIndicator.protected
                ? '原遮罩关闭未确认，电脑继续保持纯黑'
                : '原遮罩关闭未确认，当前保护状态未知';
            busy.value = false;
          });
          release();
        }
        return;
      }
      if (selected.value != _want)
        bind.mainSetLocalOption(key: _preference, value: _want);
      selected.value = _want;
      message.value = _fallback
          ? '壁纸加载失败，已确认 $count 块屏幕保持纯黑'
          : '${wallNames[_want]} · 电脑已确认覆盖 $count 块活动屏幕';
      busy.value = false;
    } else if (parts[0] == 'off' && _want == 'off') {
      _finish('');
    } else if (parts[0] == 'black' &&
        _want != 'guard' &&
        _want != 'off' &&
        allowed()) {
      final count = parts.length == 3 ? int.tryParse(parts[2]) : null;
      if (count == null || count < 1) return;
      indicator.value = PrivacyIndicator.protected;
      _want = 'black';
      _revision++;
      _age.reset();
      selected.value = 'black';
      busy.value = false;
      message.value = '壁纸加载失败，电脑已回退到纯黑，可重新选图';
      _fallback = true;
      _send();
    } else if (parts[0] == 'retry') {
      // A retry is not confirmation. Do not extend the UI deadline.
      indicator.value = PrivacyIndicator.unknown;
      message.value = '电脑正在重新检查遮挡，保护状态未确认';
    } else if (parts[0] == 'failed' || parts[0] == 'black') {
      _finish('电脑未确认壁纸保护，请检查显示布局或使用系统隐私遮罩');
    }
  }

  void _tick() {
    if (_want != 'off' && !(_want == 'guard' ? canSwitch() : allowed())) {
      choose('off');
      return;
    }
    if (_age.elapsed.inSeconds >= 10) {
      indicator.value = PrivacyIndicator.unknown;
      if (_want == 'guard' && _releaseNative != null) {
        _finish('电脑未确认全屏黑色遮挡，已保留原隐私模式');
        return;
      }
      // Restore and retry responses used to lock the controls indefinitely.
      // Keep retrying until confirmed or superseded by a newer user action.
      busy.value = false;
      message.value = _want == 'off' ? '恢复本地显示尚未确认，正在重试' : '电脑响应超时，保护未确认，正在重试';
      _revision++;
      _age.reset();
    }
    _send();
  }

  void _send() => _channel?.send('wall:$_revision:$_want $_token');
  void _finish(String text) {
    _clearNativeWait();
    _timer?.cancel();
    _timer = null;
    _channel?.close();
    _channel = null;
    indicator.value =
        text.isEmpty ? PrivacyIndicator.idle : PrivacyIndicator.unknown;
    _want = 'off';
    selected.value = 'off';
    busy.value = false;
    message.value = text;
  }

  void dispose() {
    _disposed = true;
    if (_channel != null) {
      _want = 'off';
      _revision++;
      _send();
    }
    _finish('');
  }
}
