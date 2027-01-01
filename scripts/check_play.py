"""Check installed manifest and 64-bit ELF load segments before promoting an Android build."""
import re
import struct
import sys
import zipfile
from pathlib import Path

def verify(archive):
    libs = 0
    with zipfile.ZipFile(archive) as z:
        if 'alvzyo-driver' in archive or 'driver_app/' in archive:
            # Android may shorten resource paths during release shrinking.
            sounds = list((Path(__file__).resolve().parents[1]/'apps/driver_app/offer_alerts').glob('*.wav'))
            if len(sounds)!=3: raise SystemExit('Expected three Driver sounds')
            for sound in sounds:
                if not any(z.read(i)==sound.read_bytes() for i in z.infolist() if i.file_size==sound.stat().st_size):
                    raise SystemExit('Missing Driver ringtone: '+sound.name)
            print('Verified all three original Driver ringtone files')
        for name in z.namelist():
            if not re.search(r'(^|/)lib/(arm64-v8a|x86_64)/[^/]+\.so$',name):
                continue
            data=z.read(name)
            if data[:6]!=b'\x7fELF\x02\x01':
                raise SystemExit(f'Invalid ELF: {name}')
            start=struct.unpack_from('<Q',data,32)[0]
            size,count=struct.unpack_from('<HH',data,54)
            loads=0
            for i in range(count):
                kind,_,offset,addr,_,_,_,alignment=struct.unpack_from('<IIQQQQQQ',data,start+i*size)
                if kind==1:
                    loads+=1
                    if alignment<16384 or (addr-offset)%16384:
                        raise SystemExit(f'16 KB alignment failed: {name}')
            if not loads: raise SystemExit(f'No loadable segments: {name}')
            libs+=1
    if not libs:raise SystemExit('No 64-bit libraries found')
    print('Verified 16 KB ELF alignment for',libs,'libraries')

if __name__=='__main__':
    verify(sys.argv[1])
    if len(sys.argv)>2:
        manifest=Path(sys.argv[2]).read_text()
        version=re.search(r"targetSdkVersion:'(\d+)'",manifest)
        if not version or int(version[1])<36: raise SystemExit('Play requires target SDK 36 or higher')
        print('Target SDK',version[1])
        permissions=set(re.findall(r"uses-permission[^:]*: name='([^']+)'",manifest))
        denied={'READ_SMS','READ_CALL_LOG','MANAGE_EXTERNAL_STORAGE','READ_MEDIA_IMAGES','READ_MEDIA_VIDEO','QUERY_ALL_PACKAGES','REQUEST_INSTALL_PACKAGES'}
        if sys.argv[3]!='driver':denied.add('ACCESS_BACKGROUND_LOCATION')
        if sys.argv[3]!='customer':denied.add('RECORD_AUDIO')
        unexpected=permissions & {'android.permission.'+p for p in denied}
        if unexpected:raise SystemExit('Unexpected permissions: '+str(unexpected))
        print('Merged permissions',sorted(permissions))
