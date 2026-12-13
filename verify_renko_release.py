from pathlib import Path
from hashlib import sha256
import json,sqlite3,zipfile
root=Path(__file__).resolve().parent
stage=root/'PackageStage'
out=root/'Output'
setup=out/'Synaptix_Prime_Setup.exe'
def digest(p):
    return sha256(p.read_bytes()).hexdigest()
assert 'Installer build complete' in (root/'build_renko_rc.log').read_text(encoding='utf8',errors='replace').replace(chr(0),'')
assert setup.stat().st_mtime >= (stage/'E/SynaptixPrime.ex5').stat().st_mtime
assert setup.read_bytes()[:2]==b'MZ'
assert '0 errors, 0 warnings' in (root/'build/rc-compile/compile.log').read_text(encoding='utf16')
for src in [root/'MultiBotPro.mq5',*root.glob('MultiBotPro*.mqh')]:
    assert digest(src)==digest(root/'build/rc-compile'/src.name),src
    assert src.stat().st_mtime <= (root/'build/rc-compile/MultiBotPro.ex5').stat().st_mtime,src
pairs={'E/SynaptixPrime.ex5':'build/rc-compile/MultiBotPro.ex5','L/accel.dll':'accel.dll','E/runtime_v3.json':'runtime_v3.json'}
for n in ['ShadowMaster.exe','init_database.exe']:
    pairs['E/PythonApp/'+n]='build/python-dist/'+n
for a,b in pairs.items():
    assert digest(stage/a)==digest(root/b),a
files=[p for p in stage.rglob('*') if p.is_file()]
assert all(p.suffix.lower() in {'.dll','.ex5','.ico','.bmp','.exe','.json','.db','.set'} for p in files),files
for db in stage.rglob('*.db'):
    with sqlite3.connect(db.as_uri()+'?mode=ro&immutable=1',uri=True) as conn:
        assert conn.execute('pragma integrity_check').fetchone()==('ok',)
manifest={str(p.relative_to(stage)):digest(p) for p in files}
manifest[setup.name]=digest(setup)
print(*manifest,sep='\n')
print(setup.stat().st_size,manifest[setup.name])
(out/'RenkoV3-RC-sha256.json').write_text(json.dumps(manifest,indent=2))
with zipfile.ZipFile(setup.with_suffix('.zip'),'w') as z:
    z.write(setup,setup.name)
with zipfile.ZipFile(setup.with_suffix('.zip')) as z:
    assert sha256(z.read(setup.name)).hexdigest()==manifest[setup.name]

