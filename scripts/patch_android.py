"""Wires the VPN service and sing-box core into the Flutter-generated Android project.
Usage: python3 patch_android.py app/   (after `flutter create --platforms=android`)"""
import pathlib
import re
import shutil
import sys

app = pathlib.Path(sys.argv[1])
android = app / "android"
over = app / "android_overrides"

# Manifest and Kotlin sources
shutil.copy(over / "AndroidManifest.xml", android / "app/src/main/AndroidManifest.xml")
kt_dir = android / "app/src/main/kotlin/com/gg0e/vpn_iphone"
kt_dir.mkdir(parents=True, exist_ok=True)
for f in (over / "kotlin").glob("*.kt"):
    shutil.copy(f, kt_dir / f.name)

# sing-box core
libs = android / "app/libs"
libs.mkdir(exist_ok=True)
shutil.copy(app.parent / "libbox.aar", libs / "libbox.aar")

# Gradle: minSdk 24 and the libbox dependency
kts = android / "app/build.gradle.kts"
groovy = android / "app/build.gradle"
gradle = kts if kts.exists() else groovy
text = gradle.read_text()
text, n = re.subn(r"minSdk(Version)?\s*=?\s*flutter\.minSdkVersion", "minSdk = 24", text)
if n == 0:
    raise SystemExit("minSdk line not found in " + str(gradle))
if gradle == kts:
    text += '\ndependencies {\n    implementation(files("libs/libbox.aar"))\n}\n'
else:
    text += "\ndependencies {\n    implementation files('libs/libbox.aar')\n}\n"
gradle.write_text(text)
print("patched", gradle)
