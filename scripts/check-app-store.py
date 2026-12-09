#!/usr/bin/env python3
"""Offline release checks. Optionally inspect an already-built .xcarchive."""
import argparse
import json
import plistlib
import struct
from pathlib import Path

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('--archive', type=Path)
args = parser.parse_args()

def read_plist(path):
    with path.open('rb') as file:
        return plistlib.load(file)

info = read_plist(root / 'App/Info.plist')
assert info['CFBundleDisplayName'] == 'NIU-Life'
assert info['CFBundleShortVersionString'] == '$(MARKETING_VERSION)'
assert info['CFBundleVersion'] == '$(CURRENT_PROJECT_VERSION)'
assert info['ITSAppUsesNonExemptEncryption'] is False
# No broad insecure-transport exception; only the temporary ccsys1 one (see check-school-trust.py).
assert info.get('NSAppTransportSecurity', {}) == {'NSExceptionDomains': {'ccsys1.niu.edu.tw': {
    'NSExceptionAllowsInsecureHTTPLoads': True, 'NSIncludesSubdomains': False}}}
for key in ['NSCameraUsageDescription', 'NSCalendarsWriteOnlyUsageDescription']:
    assert info.get(key, '').strip(), key
# iPhone Duo resizes the app between its outer and inner displays.
assert 'UILaunchScreen' in info and not info.get('UIRequiresFullScreen'), 'iPhone Duo needs a resizable scene'

icons = root / 'Resources/Assets.xcassets/AppIcon.appiconset'
for entry in json.loads((icons / 'Contents.json').read_text())['images']:
    if entry.get('platform') != 'ios' or 'filename' not in entry:
        continue
    data = (icons / entry['filename']).read_bytes()
    assert data[:8] == b'\x89PNG\r\n\x1a\n'
    width, height, depth, color = struct.unpack('>IIBB', data[16:26])
    assert (width, height) == (1024, 1024)
    assert color == 2, 'Marketing icon must be opaque RGB'

for manifest in ['Resources/PrivacyInfo.xcprivacy', 'NIU-LiveActivities/PrivacyInfo.xcprivacy']:
    privacy = read_plist(root / manifest)
    assert privacy['NSPrivacyTracking'] is False
    defaults = next(api for api in privacy['NSPrivacyAccessedAPITypes']
                    if api['NSPrivacyAccessedAPIType'] == 'NSPrivacyAccessedAPICategoryUserDefaults')
    assert {'CA92.1', '1C8F.1'} <= set(defaults['NSPrivacyAccessedAPITypeReasons'])

state = (root / 'Core/Models/AppState.swift').read_text()
assert 'your-domain.com' not in state and 'pushType: .token' not in state
assert 'uploadScheduleToBackend' not in state and 'uploadToken' not in state
assert state.count('pushType: LiveActivityRemoteClient.enabled ? .token : nil') == 2
remote_activity = (root / 'Core/Services/LiveActivityRemoteClient.swift').read_text()
assert 'static let consentKey' in remote_activity
assert 'UserDefaults.standard.bool(forKey: consentKey)' in remote_activity
sources = [p.read_text() for p in (root / 'Features').rglob('*.swift')]
assert sum(s.count('URL(string: "https://niu-life.app/privacy")') for s in sources) == 1
assert not any('PrivacyPolicyView' in s for s in sources), 'Privacy policy is the public page only'
for path in ['Features/Home/Views/SettingsView.swift', 'Features/Authentication/Views/LoginView.swift']:
    assert 'Link(destination: PrivacyPolicy.url)' in (root / path).read_text(), path
print('PASS: app metadata, opaque icons, privacy manifests, consent-gated activities and shared policy')

if args.archive:
    apps = list((args.archive / 'Products/Applications').glob('*.app'))
    assert len(apps) == 1
    app = apps[0]
    built = read_plist(app / 'Info.plist')
    assert built['CFBundleIdentifier'] == 'dev.chienniuapp'
    assert built['CFBundleDisplayName'] == 'NIU-Life'
    assert built['ITSAppUsesNonExemptEncryption'] is False
    # The iOS 27.0 SDK leaves iPhone Duo without full-screen layout and vertical bars.
    sdk = tuple(int(part) for part in built['DTPlatformVersion'].split('.'))
    assert sdk >= (27, 1), f"Archive built with iOS {built['DTPlatformVersion']} SDK; iPhone Duo needs 27.1+"
    assert (app / 'PrivacyInfo.xcprivacy').is_file()
    extensions = list((app / 'PlugIns').glob('*.appex'))
    assert len(extensions) == 1
    extension = read_plist(extensions[0] / 'Info.plist')
    assert extension['CFBundleIdentifier'] == 'dev.chienniuapp.NIU-LiveActivities'
    for key in ['CFBundleVersion', 'CFBundleShortVersionString', 'MinimumOSVersion']:
        assert built[key] == extension[key], key
    assert (extensions[0] / 'PrivacyInfo.xcprivacy').is_file()
    executable = (app / built['CFBundleExecutable']).read_bytes()
    assert b'your-domain.com' not in executable
    assert '模擬 QR Code 過期'.encode() not in executable
    assert b'scanner allocated' not in executable
    print(f"PASS: archive {built['CFBundleShortVersionString']} ({built['CFBundleVersion']}), "
          f"iOS {built['MinimumOSVersion']}, SDK {built['DTPlatformVersion']}, embedded extension/manifests, no DEBUG attendance controls")

    # The in-app update prompt compares the binary's version with the store listing, so the
    # App Store Connect version must equal this archive's. 1.8.1 shipped a 1.8.0 binary and
    # prompted every user to "update" to the version they already had.
    import subprocess
    version = built['CFBundleShortVersionString']
    try:
        # curl uses the system trust store; python.org builds may ship without CA certificates.
        lookup = subprocess.run(['curl', '-sf', '--max-time', '10',
                                 'https://itunes.apple.com/lookup?bundleId=dev.chienniuapp&country=tw'],
                                capture_output=True, check=True).stdout
        live = json.loads(lookup)['results'][0]['version']
    except Exception as error:
        print(f'SKIP: App Store version lookup failed ({error})')
    else:
        as_tuple = lambda text: tuple(int(part) for part in text.split('.'))
        assert as_tuple(version) > as_tuple(live), f'archive {version} must be newer than App Store {live}'
        print(f'PASS: archive {version} is newer than App Store {live}; '
              f'create App Store Connect version {version} exactly')
