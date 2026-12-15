"""Package the patched Flutter AOT and input layer with RustDesk 1.5.5 for arm64."""
from pathlib import Path
import argparse
import getpass
import hashlib
import json
import os
import re
import shutil
import subprocess
import struct
import sys
import tempfile
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

sys.stdout.reconfigure(encoding='utf-8', errors='replace')

BASE = Path(__file__).resolve().parent
OFFICIAL = BASE.parent / 'android44/rustdesk-1.5.5-aarch64-signed.apk'
ORIGINAL_SHA256 = '44070174170b24618cb8539355173fa2e5bb158835a408a751ac52c58baea67f'
APP_LIB = 'lib/arm64-v8a/libapp.so'
OLD_ID = 'com.carriez.flutter_hbb'
HELPER_ID = OLD_ID + '.pad7fix'
NEW_ID = HELPER_ID
APP_LABEL = 'RustDesk Remote Input'
TEST_FLAVOR = False
APP = BASE / 'decoded-app-155'
FRAMEWORK = BASE / 'framework'
TOOLS = BASE / 'tools'
JDK = Path(os.environ.get('PAD7_JDK', r'C:\Program Files\Java\jdk-26')) / 'bin'
JAVA = JDK / 'java.exe'
JAVAC = JDK / 'javac.exe'
APKTOOL = TOOLS / 'apktool_3.0.3.jar'
ANDROID = D8 = APKSIGNER = ZIPALIGN = None
ARTIFACTS = BASE / 'artifacts'
ARTIFACTS.mkdir(exist_ok=True)


def run(*args):
    command = [str(x) for x in args]
    print('RUN', ' '.join(command[:5]), flush=True)
    result = subprocess.run(command, cwd=BASE, capture_output=True)
    output = (result.stdout + result.stderr).decode('utf-8', 'replace').replace('\r\n', '\n')
    print(output, flush=True)
    if result.returncode:
        raise RuntimeError('Command failed: ' + command[0])
    return output


def sha(path):
    with Path(path).open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def prepare_inputs():
    global ANDROID, D8, APKSIGNER, ZIPALIGN
    TOOLS.mkdir(exist_ok=True)
    packages = json.loads((BASE / 'tool-downloads.json').read_text(encoding='utf-8'))
    selected = [x for x in packages if x['package'] in ['build-tools;35.0.0', 'apktool']
                or x['url'].endswith('platform-35_r02.zip')]
    selected.append({'package': 'original-apk',
        'url': 'https://github.com/rustdesk/rustdesk/releases/download/1.5.5/rustdesk-1.5.5-aarch64-signed.apk',
        'sha256': ORIGINAL_SHA256})
    for item in selected:
        destination = OFFICIAL if item['package'] == 'original-apk' else TOOLS / item['url'].rsplit('/',1)[-1]
        destination.parent.mkdir(parents=True, exist_ok=True)
        algorithm = 'sha256' if 'sha256' in item else 'sha1'
        def matches():
            if not destination.exists(): return False
            with destination.open('rb') as stream:
                return hashlib.file_digest(stream, algorithm).hexdigest() == item[algorithm]
        if not matches():
            print('Downloading verified build input:', destination.name, flush=True)
            request = urllib.request.Request(item['url'], headers={'User-Agent':'RustDesk-Pad7-Local-Build'})
            with urllib.request.urlopen(request, timeout=60) as response, destination.open('wb') as stream:
                while block := response.read(262144): stream.write(block)
            assert matches(), 'Build input checksum mismatch: ' + destination.name
        folder = 'platform' if item['package'].startswith('platforms;') else 'build-tools'
        if item['package'] in ['platforms;android-35', 'build-tools;35.0.0'] and not (TOOLS / folder).exists():
            output = (TOOLS / folder).resolve()
            output.mkdir(exist_ok=True)
            with zipfile.ZipFile(destination) as archive:
                for entry in archive.infolist():
                    assert (output / entry.filename).resolve().is_relative_to(output), 'Unsafe ZIP entry'
                archive.extractall(output)
    ANDROID = next((TOOLS / 'platform').rglob('android.jar'))
    D8 = next((TOOLS / 'build-tools').rglob('d8.jar'))
    APKSIGNER = next((TOOLS / 'build-tools').rglob('apksigner.jar'))
    ZIPALIGN = next((TOOLS / 'build-tools').rglob('zipalign.exe'))
    if sha(OFFICIAL) != ORIGINAL_SHA256:
        raise ValueError("Official APK checksum mismatch")
    if not APP.exists():
        run(JAVA, '-jar', APKTOOL, 'd', '-p', FRAMEWORK, '-o', APP, OFFICIAL)


def compile_sources():
    # Never mix generated classes or smali from two revisions.
    with tempfile.TemporaryDirectory(prefix='rd-input-', dir=BASE) as tmp:
        _compile_sources(Path(tmp))


def _compile_sources(scratch):
    classes = scratch / 'classes'
    tests = scratch / 'test-classes'
    dex = scratch / 'helper-dex'
    for folder in (classes, tests, dex):
        folder.mkdir()
    sources = sorted((BASE / 'src').rglob('*.java'))
    run(JAVAC, '--release', '8', '-encoding', 'UTF-8', '-cp', ANDROID,
        '-d', classes, *sources)
    run(JAVAC, '-cp', f'{classes};{ANDROID}', '-d', tests,
        BASE / 'tests/TrackpadGestureTest.java')
    result = run(JAVA, '-cp', f'{tests};{classes};{ANDROID}',
                 'com.carriez.flutter_hbb.pad7fix.TrackpadGestureTest')
    (BASE / 'test-results.txt').write_text(result, encoding='utf-8')
    run(JAVA, '-cp', D8, 'com.android.tools.r8.D8', '--release', '--min-api', '22',
        '--lib', ANDROID, '--output', dex, *sorted(classes.rglob('*.class')))

    # Apktool's slim release does not expose baksmali's CLI. A minimal
    # intermediate APK lets its supported decode command disassemble our DEX.
    helper_apk = scratch / 'helper-only.apk'
    with zipfile.ZipFile(OFFICIAL) as source, zipfile.ZipFile(helper_apk, 'w') as target:
        for name in ['AndroidManifest.xml', 'resources.arsc']:
            target.writestr(name, source.read(name))
        target.write(dex / 'classes.dex', 'classes.dex')
    helper_out = scratch / 'decoded'
    run(JAVA, '-jar', APKTOOL, 'd', '-r', '--no-assets', '-p', FRAMEWORK,
        '-o', helper_out, helper_apk)
    helper_package = Path('com/carriez/flutter_hbb/pad7fix')
    for existing in (APP / 'smali_classes3' / helper_package).glob('*.smali'):
        if not (helper_out / 'smali' / helper_package / existing.name).exists():
            existing.unlink()
    for source in (helper_out / 'smali').rglob('*.smali'):
        target = APP / 'smali_classes3' / source.relative_to(helper_out / 'smali')
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)


def patch_activity():
    path = APP / 'smali/com/carriez/flutter_hbb/MainActivity.smali'
    original_backup = BASE / 'MainActivity.155.original.smali'
    if not original_backup.exists():
        shutil.copy2(path, original_backup)
    text = original_backup.read_text(encoding='utf-8')
    parent = re.search(r'^\.super (L[^;]+;)', text, re.M).group(1)
    text = text.replace('# annotations', '.implements Lcom/carriez/flutter_hbb/pad7fix/TrackpadBridge$WheelSink;\n\n# annotations', 1)
    text += """
.method public remoteWheel(IZ)V
    .locals 3
    sget-object v0, Lcom/carriez/flutter_hbb/MainActivity;->w:Lz2/k;
    if-eqz v0, :done
    const-string v1, "remote_wheel"
    if-eqz p2, :wheel_axis_ready
    const-string v1, "remote_wheel_horizontal"
    :wheel_axis_ready
    invoke-static {p1}, Ljava/lang/Integer;->valueOf(I)Ljava/lang/Integer;
    move-result-object v2
    invoke-virtual {v0, v1, v2}, Lz2/k;->c(Ljava/lang/String;Ljava/lang/Object;)V
    :done
    return-void
.end method
"""
    # Register the preference on RustDesk's existing mChannel. v13 is the call
    # name; v14 is assigned by the original method immediately after this block.
    hook = '    :cond_0\n    iget-object v13, v0, Lz2/j;->a:Ljava/lang/String;\n'
    assert text.count(hook) == 1
    text = text.replace(hook, hook + '''
    const-string v14, "remote_input_focus"
    invoke-virtual {v14, v13}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
    move-result v14
    if-eqz v14, :pad7_settings
    iget-object v14, v0, Lz2/j;->b:Ljava/lang/Object;
    check-cast v14, Ljava/lang/Boolean;
    invoke-static {v2, v14}, Lcom/carriez/flutter_hbb/pad7fix/SessionKeys;->setRemoteFocus(Landroid/app/Activity;Ljava/lang/Boolean;)V
    sget-object v14, Ljava/lang/Boolean;->TRUE:Ljava/lang/Boolean;
    invoke-interface {v5, v14}, Lz2/k$d;->a(Ljava/lang/Object;)V
    return-void
    :pad7_settings
    const-string v14, "route_library_dir"
    invoke-virtual {v14, v13}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
    move-result v14
    if-eqz v14, :pad7_input_settings
    invoke-virtual {v2}, Landroid/content/Context;->getApplicationInfo()Landroid/content/pm/ApplicationInfo;
    move-result-object v14
    iget-object v14, v14, Landroid/content/pm/ApplicationInfo;->nativeLibraryDir:Ljava/lang/String;
    invoke-interface {v5, v14}, Lz2/k$d;->a(Ljava/lang/Object;)V
    return-void
    :pad7_input_settings
    const-string v14, "open_input_settings"
    invoke-virtual {v14, v13}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
    move-result v14
    if-eqz v14, :pad7_canvas_preference
    invoke-static {v2}, Lcom/carriez/flutter_hbb/pad7fix/InputSettings;->open(Landroid/content/Context;)V
    sget-object v14, Ljava/lang/Boolean;->TRUE:Ljava/lang/Boolean;
    invoke-interface {v5, v14}, Lz2/k$d;->a(Ljava/lang/Object;)V
    return-void
    :pad7_canvas_preference
    const-string v14, "canvas_priority"
    invoke-virtual {v14, v13}, Ljava/lang/String;->equals(Ljava/lang/Object;)Z
    move-result v14
    if-eqz v14, :original_channel_method
    iget-object v14, v0, Lz2/j;->b:Ljava/lang/Object;
    check-cast v14, Ljava/lang/Boolean;
    invoke-static {v2, v14}, Lcom/carriez/flutter_hbb/pad7fix/InputSettings;->canvasPriority(Landroid/content/Context;Ljava/lang/Boolean;)Ljava/lang/Boolean;
    move-result-object v14
    invoke-interface {v5, v14}, Lz2/k$d;->a(Ljava/lang/Object;)V
    return-void
    :original_channel_method
''')
    marker = '.method public dispatchKeyEvent(Landroid/view/KeyEvent;)Z\n    .locals 1'
    assert text.count(marker) == 1, 'Unexpected keyboard dispatcher'
    text = text.replace(marker, marker + '''
    invoke-static {p0, p1}, Lcom/carriez/flutter_hbb/pad7fix/SessionKeys;->normalize(Landroid/app/Activity;Landroid/view/KeyEvent;)Landroid/view/KeyEvent;
    move-result-object p1
''')
    assert 'dispatchGenericMotionEvent(Landroid/view/MotionEvent;)Z' not in text
    assert 'dispatchTouchEvent(Landroid/view/MotionEvent;)Z' not in text
    assert re.search(r'^\.method .* onPause\(\)V', text, re.M) is None
    for method, bridge in [('dispatchGenericMotionEvent', 'onGeneric'), ('dispatchTouchEvent', 'onTouch')]:
        text += f'''
.method public {method}(Landroid/view/MotionEvent;)Z
    .locals 1
    invoke-static {{p0, p1}}, Lcom/carriez/flutter_hbb/pad7fix/TrackpadBridge;->{bridge}(Landroid/app/Activity;Landroid/view/MotionEvent;)I
    move-result v0
    if-ltz v0, :pad7_original
    return v0
    :pad7_original
    invoke-super {{p0, p1}}, {parent}->{method}(Landroid/view/MotionEvent;)Z
    move-result v0
    return v0
.end method
'''
    text += f'''
.method public onWindowFocusChanged(Z)V
    .locals 0
    invoke-static {{p0, p1}}, Lcom/carriez/flutter_hbb/pad7fix/VpnRecovery;->focus(Landroid/app/Activity;Z)V
    if-nez p1, :keep_input
    invoke-static {{p0}}, Lcom/carriez/flutter_hbb/pad7fix/SessionKeys;->reset(Landroid/app/Activity;)V
    invoke-static {{p0}}, Lcom/carriez/flutter_hbb/pad7fix/TrackpadBridge;->reset(Landroid/app/Activity;)V
    :keep_input
    invoke-super {{p0, p1}}, {parent}->onWindowFocusChanged(Z)V
    return-void
.end method

.method public onPause()V
    .locals 0
    invoke-static {{p0}}, Lcom/carriez/flutter_hbb/pad7fix/TrackpadBridge;->reset(Landroid/app/Activity;)V
    invoke-static {{p0}}, Lcom/carriez/flutter_hbb/pad7fix/SessionKeys;->reset(Landroid/app/Activity;)V
    invoke-super {{p0}}, {parent}->onPause()V
    return-void
.end method
'''
    path.write_text(text, encoding='utf-8')


def patch_manifest():
    path = APP / 'AndroidManifest.xml'
    backup = BASE / 'AndroidManifest.155.original.xml'
    if not backup.exists():
        shutil.copy2(path, backup)
    tree = ET.parse(backup)
    root = tree.getroot()
    ns = 'http://schemas.android.com/apk/res/android'
    ET.register_namespace('android', ns)
    def attr(name): return '{' + ns + '}' + name
    root.set('package', NEW_ID)
    application = root.find('application')
    application.set(attr('label'), APP_LABEL)
    component_tags = {'application', 'activity', 'activity-alias', 'service', 'receiver', 'provider'}
    for element in root.iter():
        if element.tag in component_tags:
            for name in ['name', 'targetActivity', 'backupAgent', 'appComponentFactory']:
                value = element.get(attr(name))
                if value and value.startswith('.'):
                    element.set(attr(name), OLD_ID + value)
                elif value and '.' not in value:
                    element.set(attr(name), OLD_ID + '.' + value)
        if element.tag in {'permission', 'uses-permission'}:
            value = element.get(attr('name'), '')
            if value.startswith(OLD_ID + '.'):
                element.set(attr('name'), NEW_ID + value[len(OLD_ID):])
        authority = element.get(attr('authorities'))
        if authority:
            element.set(attr('authorities'), authority.replace(OLD_ID, NEW_ID))
    ET.SubElement(application, 'activity', {
        attr('name'): HELPER_ID + '.InputSettings',
        attr('label'): '远控输入设置',
        attr('theme'): '@android:style/Theme.Material.Light',
        attr('exported'): 'false',
    })
    launchers = root.findall(".//category[@" + attr('name') + "='android.intent.category.LAUNCHER']")
    assert len(launchers) == 1
    tree.write(path, encoding='utf-8', xml_declaration=True)
    config = APP / 'apktool.yml'
    text = config.read_text(encoding='utf-8')
    text = re.sub(r'(?m)^  versionCode:.*$', '  versionCode: 2071045', text)
    text = re.sub(r'(?m)^  versionName:.*$', '  versionName: 1.5.5-input.45', text)
    text = re.sub(r'(?m)^- assets/dexopt/baseline\.profm?\r?\n', '', text)
    config.write_text(text, encoding='utf-8')
    for name in ['baseline.prof', 'baseline.profm']:
        profile = APP / 'assets/dexopt' / name
        if profile.exists(): profile.unlink()


def check_aot(aot):
    data = aot.read_bytes()
    if (data[:6] != b'\x7fELF\x02\x01' or struct.unpack_from('<H', data, 18)[0] != 183
            or b'canvas_priority' not in data):
        raise ValueError('Expected the patched Android arm64 AOT (canvas_priority).')
    # Compare both Dart snapshot headers to the build loaded by the stock
    # engine. The bytes cover the snapshot ABI plus CPU, OS and VM options.
    header = rb'\xf5\xf5\xdc\xdc.{16}([a-f0-9]{32}product [^\x00]+)\x00'
    with zipfile.ZipFile(OFFICIAL) as official:
        expected = re.findall(header, official.read(APP_LIB), re.S)
    if len(expected) != 2 or expected != re.findall(header, data, re.S):
        raise ValueError('Dart snapshot ABI or build options differ from the original APK.')
    return data


def sign_and_verify(aot, prepare_only=False):
    unsigned = ARTIFACTS / 'rustdesk-pad7-fix-unsigned.apk'
    aligned = ARTIFACTS / 'rustdesk-pad7-fix-aligned.apk'
    signed = ARTIFACTS / ('RustDesk-r45.apk' if TEST_FLAVOR else 'RustDesk-Remote-Input-1.5.5-r45.apk')
    patched_aot = check_aot(aot)
    previews = BASE.parents[1] / 'flutter/assets/privacy'
    preview_dir = 'assets/flutter_assets/assets/privacy'
    shutil.copytree(previews, APP / preview_dir, dirs_exist_ok=True)
    font_asset = 'assets/flutter_assets/fonts/MaterialIcons-Regular.otf'
    font = aot.parent.parent / 'flutter_assets/fonts/MaterialIcons-Regular.otf'
    shutil.copyfile(font, APP / font_asset)
    route_client = Path(os.environ.get('PAD7_ROUTE_CLIENT', BASE.parent / 'r45/librouteclient.so'))
    shutil.copyfile(route_client, APP / 'lib/arm64-v8a/librouteclient.so')
    (APP / APP_LIB).write_bytes(patched_aot)
    run(JAVA, '-jar', APKTOOL, 'b', '-p', FRAMEWORK, '-o', unsigned, APP)
    run(ZIPALIGN, '-P', '16', '-f', '4', unsigned, aligned)
    if prepare_only:
        with zipfile.ZipFile(aligned) as apk:
            assert apk.testzip() is None
            assert apk.read('lib/arm64-v8a/librouteclient.so') == route_client.read_bytes()
            assert apk.read(APP_LIB) == patched_aot
            assert b'route_library_dir' in apk.read('classes.dex')
        print('Prepared aligned APK; release signature is still required.', flush=True)
        return
    keystore = Path(os.environ['ROUTE_TEST_KEYSTORE']) if TEST_FLAVOR else BASE / 'pad7-local-signing.p12'
    if not TEST_FLAVOR and not keystore.is_file(): raise RuntimeError('Original release signing key is required')
    password = os.environ.get('PAD7_SIGNING_PASSWORD') or getpass.getpass('Local signing password: ')
    environment = dict(os.environ, PAD7_SIGNING_PASSWORD=password)
    if not keystore.exists():
        subprocess.run([JDK / 'keytool.exe', '-genkeypair', '-keystore', keystore, '-storetype', 'PKCS12',
            '-alias', 'pad7fix', '-keyalg', 'RSA', '-keysize', '3072', '-validity', '3650',
            '-storepass:env', 'PAD7_SIGNING_PASSWORD', '-keypass:env', 'PAD7_SIGNING_PASSWORD',
            '-dname', 'CN=Local RustDesk Pad7 Trackpad Fix, O=Personal Compatibility Build, C=CN'],
            check=True, env=environment)
    # Keep signing credentials out of process output and the distributed source.
    result = subprocess.run([str(JAVA), '-jar', str(APKSIGNER), 'sign', '--ks', str(keystore),
        '--ks-key-alias', 'pad7fix', '--ks-pass', 'env:PAD7_SIGNING_PASSWORD',
        '--key-pass', 'env:PAD7_SIGNING_PASSWORD', '--v1-signing-enabled', 'true',
        '--v2-signing-enabled', 'true', '--v3-signing-enabled', 'true', '--out', str(signed),
        str(aligned)], env=environment, capture_output=True)
    print((result.stdout + result.stderr).decode('utf-8', 'replace'))
    if result.returncode: raise RuntimeError('APK signing failed')
    verification = run(JAVA, '-jar', APKSIGNER, 'verify', '--verbose', '--print-certs', signed)
    for scheme in ['v1', 'v2', 'v3']:
        assert re.search(rf'^Verified using {scheme} scheme .*: true$', verification, re.M)
    certificate_pattern = r'^Signer #1 certificate SHA-256 digest: ([0-9a-f]+)'
    cert_digest = re.search(certificate_pattern, verification, re.M).group(1)
    previous = ARTIFACTS / 'RustDesk-Remote-Input-1.5.3-r35.apk'
    if TEST_FLAVOR:
        previous = BASE.parent.parent / 'outputs/RustDesk-r44.apk'
    if previous.is_file():
        previous_signature = run(JAVA, '-jar', APKSIGNER, 'verify', '--print-certs', previous)
        assert cert_digest == re.search(certificate_pattern, previous_signature, re.M).group(1)
    (ARTIFACTS / 'signature-verification.txt').write_text(verification, encoding='utf-8')
    run(ZIPALIGN, '-c', '-P', '16', '4', signed)
    with zipfile.ZipFile(OFFICIAL) as official, zipfile.ZipFile(signed) as patched:
        for preview in previews.glob('*.webp'):
            assert patched.read(preview_dir + '/' + preview.name) == preview.read_bytes()
        assert patched.read('lib/arm64-v8a/librouteclient.so') == route_client.read_bytes()
        assert patched.testzip() is None
        assert patched.read(font_asset) == font.read_bytes()
        unchanged = [name for name in official.namelist()
                     if name not in (APP_LIB, font_asset) and name.startswith(('lib/', 'assets/flutter_assets/'))]
        for name in unchanged:
            assert official.read(name) == patched.read(name), 'Unexpected change: ' + name
        assert patched.read(APP_LIB) == patched_aot and patched_aot != official.read(APP_LIB)
        for method in (b'remote_wheel', b'canvas_priority', b'remote_input_focus', b'open_input_settings'):
            assert method in patched.read('classes.dex') and method in patched_aot
        assert b'setRemoteFocus' in patched.read('classes3.dex')
        assert b'CanvasControls' not in patched.read('classes3.dex')
    aapt = next((TOOLS / 'build-tools').rglob('aapt2.exe'))
    badging = run(aapt, 'dump', 'badging', signed)
    assert "package: name='" + NEW_ID + "'" in badging
    assert "versionCode='2071045' versionName='1.5.5-input.45'" in badging
    assert "application-label:'" + APP_LABEL + "'" in badging
    assert "launchable-activity: name='com.carriez.flutter_hbb.MainActivity'" in badging
    (ARTIFACTS / 'package-verification.txt').write_text(badging, encoding='utf-8')
    report = {
        'original_apk_sha256': ORIGINAL_SHA256,
        'patched_apk_sha256': sha(signed),
        'package': NEW_ID,
        'version': '1.5.5-input.45',
        'signer_sha256': cert_digest,
        'flutter_aot_sha256': sha(aot),
        'unchanged_native_and_flutter_entries': len(unchanged),
        'input_tests': (BASE / 'test-results.txt').read_text().strip(),
        'android_device_tested': False,
        'note': 'Rebuilt Flutter interface and Android input layer. Original RustDesk Rust library and Flutter engine verified.',
    }
    (ARTIFACTS / 'build-verification.json').write_text(json.dumps(report, indent=2), encoding='utf-8')
    print('BUILT', signed, report['patched_apk_sha256'], flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--aot', type=Path, required=True, help='Patched Flutter arm64 release libapp.so or app.so')
    parser.add_argument('--prepare-only', action='store_true')
    parser.add_argument('--test-flavor', action='store_true')
    args = parser.parse_args()
    if args.test_flavor:
        TEST_FLAVOR = True
        NEW_ID = HELPER_ID + '.routetest'
        APP_LABEL = 'RustDesk'
    if not __debug__:
        parser.error('Optimized Python disables release integrity checks')
    prepare_inputs()
    check_aot(args.aot)
    compile_sources()
    patch_activity()
    patch_manifest()
    sign_and_verify(args.aot, args.prepare_only)
