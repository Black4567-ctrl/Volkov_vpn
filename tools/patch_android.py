#!/usr/bin/env python3
"""Дорабатывает проект, созданный `flutter create`, под Volkov_VPN.

Запускать из корня проекта после `flutter create --platforms=android ...`
и после того, как libbox.aar лежит в android_libs/.
"""
import pathlib
import re
import shutil
import sys

ROOT = pathlib.Path(".")
ANDROID = ROOT / "android"
APP = ANDROID / "app"
PACKAGE_PATH = "com/volkov/volkov_vpn"


def fail(msg: str) -> None:
    print(f"ОШИБКА: {msg}", file=sys.stderr)
    sys.exit(1)


# 1. Kotlin-исходники: убираем шаблонный MainActivity, кладём свои.
templates = list((APP / "src/main/kotlin").rglob("MainActivity.kt"))
if not templates:
    fail("не найден шаблонный MainActivity.kt — запустите flutter create с Kotlin")
kotlin_dir = templates[0].parent
if not kotlin_dir.as_posix().endswith(PACKAGE_PATH):
    fail(f"пакет {kotlin_dir} не совпадает с {PACKAGE_PATH}; "
         "используйте --org com.volkov --project-name volkov_vpn")
for old in kotlin_dir.glob("*.kt"):
    old.unlink()
for src in (ROOT / "android_src/kotlin").glob("*.kt"):
    shutil.copy(src, kotlin_dir / src.name)

# 2. libbox.aar
libs = APP / "libs"
libs.mkdir(exist_ok=True)
aar = ROOT / "android_libs/libbox.aar"
if not aar.exists():
    fail("нет android_libs/libbox.aar — сначала соберите ядро (см. README)")
shutil.copy(aar, libs / "libbox.aar")

# 2b. Иконки и прочие ресурсы приложения
res_src = ROOT / "android_src/res"
if res_src.exists():
    shutil.copytree(res_src, APP / "src/main/res", dirs_exist_ok=True)

# 3. AndroidManifest.xml
manifest = APP / "src/main/AndroidManifest.xml"
text = manifest.read_text(encoding="utf-8")
if "VolkovVpnService" not in text:
    permissions = """    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.CHANGE_NETWORK_STATE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_SYSTEM_EXEMPTED" />
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS" />

"""
    service = """        <service
            android:name=".VolkovVpnService"
            android:exported="false"
            android:foregroundServiceType="systemExempted"
            android:permission="android.permission.BIND_VPN_SERVICE">
            <intent-filter>
                <action android:name="android.net.VpnService" />
            </intent-filter>
        </service>
"""
    if "<application" not in text or "</application>" not in text:
        fail("в AndroidManifest.xml нет <application>")
    text = text.replace("<application", permissions + "    <application", 1)
    text = text.replace("</application>", service + "    </application>", 1)
    text = re.sub(r'android:label="[^"]*"', 'android:label="Volkov_VPN"', text, count=1)
    manifest.write_text(text, encoding="utf-8")

# 4. Gradle: minSdk 24 и подключение libbox.aar
gradle = None
is_kts = False
for name in ("build.gradle.kts", "build.gradle"):
    if (APP / name).exists():
        gradle = APP / name
        is_kts = name.endswith(".kts")
        break
if gradle is None:
    fail("не найден android/app/build.gradle(.kts)")

g = gradle.read_text(encoding="utf-8")
g2 = re.sub(r"(minSdk(?:Version)?)(\s*=\s*|\s+)flutter\.minSdkVersion", r"\g<1>\g<2>24", g)
if g2 == g and not re.search(r"minSdk(?:Version)?\s*=?\s*24\b", g):
    print("предупреждение: minSdk не найден, добавляю отдельный блок")
    g2 += ("\nandroid {\n    defaultConfig {\n        minSdk = 24\n    }\n}\n" if is_kts
           else "\nandroid {\n    defaultConfig {\n        minSdkVersion 24\n    }\n}\n")
if "libs/libbox.aar" not in g2:
    g2 += ('\ndependencies {\n    implementation(files("libs/libbox.aar"))\n}\n' if is_kts
           else "\ndependencies {\n    implementation files('libs/libbox.aar')\n}\n")
gradle.write_text(g2, encoding="utf-8")

print("Android-проект подготовлен:", kotlin_dir)
