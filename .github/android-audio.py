# Lock screen, notification, headphone and car controls for audiobooks (just_audio_background / audio_service):
# the app needs a media playback service and its activity has to be an AudioServiceActivity.
# Runs after `flutter create` makes the android folder.
import glob, re

m = 'android/app/src/main/AndroidManifest.xml'
x = open(m).read()
perms = ['android.permission.WAKE_LOCK', 'android.permission.FOREGROUND_SERVICE',
         'android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK', 'android.permission.POST_NOTIFICATIONS']
for p in perms:
    if p not in x:
        x = x.replace('<application', f'<uses-permission android:name="{p}"/>\n    <application', 1)
if 'com.ryanheise.audioservice.AudioService' not in x:
    x = x.replace('</application>', '''    <service android:name="com.ryanheise.audioservice.AudioService"
            android:foregroundServiceType="mediaPlayback" android:exported="true">
            <intent-filter><action android:name="android.media.browse.MediaBrowserService" /></intent-filter>
        </service>
        <receiver android:name="com.ryanheise.audioservice.MediaButtonReceiver" android:exported="true">
            <intent-filter><action android:name="android.intent.action.MEDIA_BUTTON" /></intent-filter>
        </receiver>
    </application>''', 1)
open(m, 'w').write(x)

acts = glob.glob('android/app/src/main/kotlin/**/MainActivity.kt', recursive=True) + glob.glob('android/app/src/main/java/**/MainActivity.java', recursive=True)
assert acts, 'MainActivity not found'
for a in acts:
    s = open(a).read()
    s = s.replace('import io.flutter.embedding.android.FlutterActivity', 'import com.ryanheise.audioservice.AudioServiceActivity')
    s = re.sub(r'\bFlutterActivity\(\)', 'AudioServiceActivity()', s)
    s = re.sub(r'extends FlutterActivity\b', 'extends AudioServiceActivity', s)
    open(a, 'w').write(s)
    print(a); print(s)
print(open(m).read())
