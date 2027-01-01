"""Exercise both renderer configurations without real credentials."""
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from check_firebase_config import APPS, PROJECT, SENDER

for role in APPS:
    for native in (False, True):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'src/main/AndroidManifest.xml'
            path.parent.mkdir(parents=True)
            activity = path.parent / "kotlin/com/alvzyo/ride" / role.lower() / "MainActivity.kt"
            activity.parent.mkdir(parents=True)
            activity.write_text("class MainActivity : FlutterActivity()")
            path.write_text('<manifest xmlns:android="http://schemas.android.com/apk/res/android"><application><activity android:name=".MainActivity"/></application></manifest>')
            env = dict(PATH=os.environ['PATH'], FIREBASE_PROJECT_ID=PROJECT,
                       FIREBASE_MESSAGING_SENDER_ID=SENDER, FIREBASE_API_KEY='fixture')
            env.update({'FIREBASE_APP_ID_'+k:v for k,v in APPS.items()})
            env['GOOGLE_MAPS_ENABLED']='true' if native else 'false'
            env['ANDROID_MAPS_KEY_'+role] = 'AIza'+'x'*35
            subprocess.run([sys.executable, 'scripts/configure_android_manifest.py',
                            str(path), 'com.alvzyo.ride.'+role.lower()], env=env, check=True)
            assert ('com.google.android.geo.API_KEY' in path.read_text()) == (native and role!="ADMIN")
            assert APPS[role] in (path.parent/'res/values/firebase.xml').read_text()
            assert "android:debuggable" not in path.read_text()
            for attribute in ('allowBackup','usesCleartextTraffic'):
                assert f'android:{attribute}="false"' in path.read_text()

            sounds = list((path.parent/'res/raw').glob('*.wav'))
            assert len(sounds) == (3 if role == 'DRIVER' else 0)
            assert ('offerTones.attach' in activity.read_text()) == (role == 'DRIVER')
            if role == 'DRIVER':
                import wave
                native_file = (activity.parent/'DriverTones.kt').read_text()
                for sound in sounds:
                    assert 'R.raw.' + sound.stem in native_file
                    with wave.open(str(sound)) as audio:
                        assert audio.getnchannels()==1 and audio.getsampwidth()==2
                        assert 3 < audio.getnframes()/audio.getframerate() < 4
