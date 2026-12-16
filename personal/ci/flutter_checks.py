"""Run bridge-independent tests from the actual client in a throwaway package."""

from pathlib import Path
import shutil
import subprocess
import tempfile


CLIENT = Path(__file__).resolve().parents[2] / "flutter"
MODULES = (
    "models/android_mouse_release",
    "models/wan_stream",
    "mobile/widgets/adaptive_route",
    "mobile/widgets/canvas_priority_button",
    "mobile/widgets/route_status",
)
TESTS = (
    "android_mouse_release",
    "wan_stream",
    "adaptive_route_validation",
    "canvas_priority_button",
    "route_status",
)


def main():
    flutter = shutil.which("flutter")
    if not flutter:
        raise SystemExit("Flutter 3.24.5 must be on PATH")
    with tempfile.TemporaryDirectory(prefix="personal-flutter-") as temp:
        root = Path(temp)
        (root / "pubspec.yaml").write_text(
            """name: flutter_hbb
publish_to: none
environment:
  sdk: '>=3.5.0 <4.0.0'
dependencies:
  flutter:
    sdk: flutter
dev_dependencies:
  flutter_test:
    sdk: flutter
flutter:
  uses-material-design: true
""",
            encoding="utf-8",
        )
        files = [f"lib/{module}.dart" for module in MODULES]
        files.extend(f"test/{name}_test.dart" for name in TESTS)
        for file in files:
            target = root / file
            target.parent.mkdir(exist_ok=True, parents=True)
            shutil.copyfile(CLIENT / file, target)
        # The route tests bind loopback sockets. Keep suites sequential.
        subprocess.run(
            [flutter, "test", "--concurrency=1", "--reporter=expanded", "--timeout=2m"],
            cwd=root,
            check=True,
        )


if __name__ == "__main__":
    main()
