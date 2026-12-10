# Makes the Flutter Android release build use the repo's own signing key (app/badwolf.keystore)
# instead of a throwaway debug key. With the same key every build, a new APK installs over the old one.
# Run from the flutter/ folder after `flutter create`.
import os
import re
import sys

p = 'android/app/build.gradle.kts'
s = open(p).read()
ks = os.path.join(os.environ.get('GITHUB_WORKSPACE', os.path.abspath('..')), 'app', 'badwolf.keystore').replace('\\', '/')
if not os.path.exists(ks):
    sys.exit('Signing key not found: ' + ks)

block = '''    signingConfigs {
        create("release") {
            storeFile = file("%s")
            storePassword = "badwolfkey"
            keyAlias = "badwolf"
            keyPassword = "badwolfkey"
        }
    }

''' % ks

if 'create("release")' not in s:
    if '    buildTypes {' not in s:
        sys.exit('Could not find buildTypes in ' + p)
    s = s.replace('    buildTypes {', block + '    buildTypes {', 1)

s, n = re.subn(r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)', 'signingConfig = signingConfigs.getByName("release")', s)
if n == 0 and 'signingConfigs.getByName("release")' not in s:
    sys.exit('Could not find the release signing line in ' + p)

open(p, 'w').write(s)
print('Release builds are signed with', ks)
